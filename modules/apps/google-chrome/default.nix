{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.graphical;
  tablet = machineType == "tablet";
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
      # No --force-device-scale-factor: Chrome takes its scale from the
      # display, which Plasma is given in modules/system/kde.nix.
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
    if tablet
    then builtins.concatStringsSep " " tabletFlags
    else if machineType == "desktop"
    then builtins.concatStringsSep " " desktopFlags
    else "";

  # An ExtensionInstallForcelist entry for a Chrome Web Store item.
  fromWebStore = id: "${id};https://clients2.google.com/service/update2/crx";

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
  plasmaIntegrationExtension = "cimiefiiaegbelhefglklhhakcgmhkai";

  # LanguageTool extension pointed at the omv server (modules/apps/languagetool);
  # Chrome's own spellcheck keeps working when omv is unreachable. apiServerUrl
  # is from the extension's own managed_settings.json schema.
  languagetool = config.languagetool.enable or false;
  languagetoolExtension = "oldceeleldhonbafppcapldpdifcinji";

  chromePackage = pkgs.google-chrome.override {
    commandLineArgs = chromeFlags;
  };
in {
  config = mkIf cfg.enable {
    environment.systemPackages = [
      chromePackage
    ];
    environment.sessionVariables.NO_AT_BRIDGE = "1";

    # Chrome browser cloud management enrolment. programs.chromium below has
    # no option for these two files.
    environment.etc = {
      "opt/chrome/policies/enrollment/CloudManagementEnrollmentToken".source =
        config.age.secrets.chrome-enrolment.path;
      "opt/chrome/policies/enrollment/CloudManagementEnrollmentOptions".text = "Mandatory";
    };

    # Chrome policy. The module writes these under /etc/opt/chrome (and the
    # same files for Chromium and Brave, which are not installed): extensions
    # go to policies/managed/default.json, extraOpts to
    # policies/managed/extra.json and extraOptsRecommended to
    # policies/recommended/extra.json. Where one of them conflicts with a
    # policy from cloud management, the file here wins (Chrome's default,
    # CloudPolicyOverridesPlatformPolicy unset).
    programs.chromium = {
      enable = true;
      # The native messaging host the Plasma Integration extension talks to.
      enablePlasmaBrowserIntegration = config.kde.enable or false;

      # ExtensionInstallForcelist.
      extensions =
        [(fromWebStore catppuccinChromeTheme)]
        ++ lib.optionals (config.kde.enable or false) [(fromWebStore plasmaIntegrationExtension)]
        ++ lib.optionals languagetool [(fromWebStore languagetoolExtension)];

      # Mandatory: these cannot be changed in Chrome's settings.
      extraOpts =
        {
          # Add extensions forced from cloud management to the list above
          # instead of one list replacing the other.
          PolicyListMultipleSourceMergeList = ["ExtensionInstallForcelist"];

          # Chrome never touches the system hunspell dictionaries — it ships
          # its own .bdic files and downloads one per language enabled for
          # spell check. Enabling a language under Settings > Languages only
          # adds it to accept_languages; the spellcheck list is separate,
          # which is why Polish text went unchecked. SpellcheckLanguage
          # force-enables both and triggers the pl bdic download.
          SpellcheckEnabled = true;
          SpellcheckLanguage = ["en-GB" "pl"];

          # Passwords live in 1Password; Chrome does not offer to save them.
          PasswordManagerEnabled = false;
          # Nor does it fill in or offer to save addresses and payment cards,
          # on any site; 1Password does that as well. AutofillSettings is the
          # policy for it since Chrome 154 (AutofillAddressEnabled and
          # AutofillCreditCardEnabled are deprecated).
          AutofillSettings = [
            {
              url_pattern = "*";
              blocked_types = ["contact_info" "payments"];
            }
          ];
          # No usage or crash reports to Google, no promotional content.
          MetricsReportingEnabled = false;
          PromotionsEnabled = false;
          # 1 = do not download the on-device generative AI model.
          GenAILocalFoundationalModelSettings = 1;
        }
        # Tablet: Memory Saver on (background tabs are discarded to free
        # RAM) at its most aggressive level (0 moderate, 1 balanced,
        # 2 maximum).
        // lib.optionalAttrs tablet {
          HighEfficiencyModeEnabled = true;
          MemorySaverModeSavings = 2;
        }
        // lib.optionalAttrs languagetool {
          "3rdparty".extensions.${languagetoolExtension} = {
            apiServerUrl = "${config.languagetool.url}/v2";
            disablePrivacyConfirmation = true;
          };
        };

      # Recommended: defaults that can still be changed in Chrome.
      #
      # mailto links open a Gmail compose window. graphical.nix makes Chrome
      # the system's mailto handler; this tells Chrome what to do with the
      # link, the same registration Gmail asks for in the address bar. Chrome
      # accepts RegisteredProtocolHandlers as a recommended policy only
      # (never mandatory); the URL is the one Gmail registers itself.
      extraOptsRecommended.RegisteredProtocolHandlers = [
        {
          protocol = "mailto";
          url = "https://mail.google.com/mail/?extsrc=mailto&url=%s";
          default = true;
        }
      ];
    };
  };
}
