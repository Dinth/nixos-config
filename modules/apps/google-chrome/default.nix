{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.graphical;
  baseFlags = [
    "--ozone-platform=wayland"
    "--enable-wayland-ime"
  ];
  tabletFlags =
    baseFlags
    ++ [
      # VA-API decode via intel-media-driver — offloading video to the iGPU
      # is a battery win on the fanless tablet. Kept inside the single
      # --enable-features flag: Chrome doesn't merge repeated
      # --enable-features, the last one silently wins. The desktop's
      # Vulkan/ANGLE experiments are deliberately not carried over
      # (dGPU-oriented, unproven on Gen9 graphics).
      # Feature names as of Chrome 158: VA-API decode is on by default
      # (AcceleratedVideoDecoder), so only the driver-check override is
      # needed; the old VaapiVideoDecoder name no longer exists and was
      # silently ignored.
      "--enable-features=TouchpadOverscrollHistoryNavigation,SmoothScrolling,VaapiIgnoreDriverChecks"
      "--touch-events=enabled"
      "--force-device-scale-factor=1.25"
    ];
  desktopFlags =
    baseFlags
    ++ [
      "--enable-gpu-rasterization"
      "--enable-zero-copy"
      "--ignore-gpu-blocklist"
      # Feature names as of Chrome 158. Gone, and silently ignored when
      # passed: VaapiVideoDecoder (decode is on by default as
      # AcceleratedVideoDecoder), VaapiVideoEncoder (now
      # AcceleratedVideoEncoder, off by default), CanvasOopRasterization and
      # WebRTCPipeWireCapturer (both simply the default now).
      "--enable-features=VaapiIgnoreDriverChecks,Vulkan,DefaultANGLEVulkan,VulkanFromANGLE,AcceleratedVideoEncoder"
      "--force-color-profile=srgb"
    ];
  chromeFlags =
    if machineType == "tablet"
    then builtins.concatStringsSep " " tabletFlags
    else if machineType == "desktop"
    then builtins.concatStringsSep " " desktopFlags
    else "";
  # Catppuccin Chrome themes (github.com/catppuccin/chrome), one Web Store
  # item per flavor; follows theme.flavor. On the Macs Chrome policy comes from
  # Mosyle/Chrome cloud management instead, not from here.
  catppuccinChromeTheme =
    {
      latte = "jhjnalhegpceacdhbplhnakmkdliaddd";
      frappe = "olhelnoplefjdmncknfphenjclimckaf";
      macchiato = "cmpdlhmnmjhihmcfnigoememnffkimlk";
      mocha = "bkkmolkhemgaeaeggcmfbghljjjoofoh";
    }.${
      config.theme.flavor
    };
  extensionsPolicy = builtins.toJSON {
    PolicyListMultipleSourceMergeList = ["ExtensionInstallForcelist"];
    ExtensionInstallForcelist =
      [
        "${catppuccinChromeTheme};https://clients2.google.com/service/update2/crx"
      ]
      ++ lib.optionals (config.kde.enable or false) [
        "cimiefiiaegbelhefglklhhakcgmhkai;https://clients2.google.com/service/update2/crx"
      ]
      ++ lib.optionals languagetool [
        "${languagetoolExtension};https://clients2.google.com/service/update2/crx"
      ];
  };

  # LanguageTool extension pointed at the omv server (modules/apps/languagetool);
  # Chrome's own spellcheck keeps working when omv is unreachable. apiServerUrl
  # is from the extension's own managed_settings.json schema.
  languagetool = config.languagetool.enable or false;
  languagetoolExtension = "oldceeleldhonbafppcapldpdifcinji";
  languagetoolPolicy = builtins.toJSON {
    "3rdparty".extensions.${languagetoolExtension} = {
      apiServerUrl = "${config.languagetool.url}/v2";
      disablePrivacyConfirmation = true;
    };
  };

  # Chrome never touches the system hunspell dictionaries — it ships its own
  # .bdic files and downloads one per language enabled for spell check. Enabling
  # a language under Settings > Languages only adds it to accept_languages; the
  # spellcheck list is separate, which is why Polish text went unchecked.
  # SpellcheckLanguage force-enables both and triggers the pl bdic download.
  spellcheckPolicy = builtins.toJSON {
    SpellcheckEnabled = true;
    SpellcheckLanguage = ["en-GB" "pl"];
  };

  # mailto links open a Gmail compose window. graphical.nix makes Chrome the
  # system's mailto handler; this tells Chrome what to do with the link, the
  # same registration Gmail asks for in the address bar. Chrome accepts
  # RegisteredProtocolHandlers as a recommended policy only (never mandatory),
  # hence the recommended/ directory below; the URL is the one Gmail
  # registers itself.
  protocolHandlersPolicy = builtins.toJSON {
    RegisteredProtocolHandlers = [
      {
        protocol = "mailto";
        url = "https://mail.google.com/mail/?extsrc=mailto&url=%s";
        default = true;
      }
    ];
  };

  chromePackage = pkgs.google-chrome.override {
    commandLineArgs = chromeFlags;
  };
in {
  config = mkIf cfg.enable {
    environment.systemPackages = [
      chromePackage
    ];
    environment.sessionVariables.NO_AT_BRIDGE = "1";
    environment.etc =
      {
        "/opt/chrome/policies/enrollment/CloudManagementEnrollmentToken".source =
          config.age.secrets.chrome-enrolment.path;
        "/opt/chrome/policies/enrollment/CloudManagementEnrollmentOptions".text = "Mandatory";
        "opt/chrome/policies/managed/extensions.json".text = extensionsPolicy;
        "opt/chrome/policies/managed/spellcheck.json".text = spellcheckPolicy;
        "opt/chrome/policies/recommended/protocol-handlers.json".text = protocolHandlersPolicy;
      }
      // lib.optionalAttrs languagetool {
        "opt/chrome/policies/managed/languagetool.json".text = languagetoolPolicy;
      }
      // lib.optionalAttrs (config.kde.enable or false) {
        "opt/chrome/native-messaging-hosts/org.kde.plasma.browser_integration.json".source = "${pkgs.kdePackages.plasma-browser-integration}/etc/chromium/native-messaging-hosts/org.kde.plasma.browser_integration.json";
      };
  };
}
