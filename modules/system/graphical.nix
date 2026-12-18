{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption mkDefault mkBefore;
  cfg = config.graphical;
  primaryUsername = config.primaryUser.name;
  primaryEmail = config.primaryUser.email;
  # Installed on every graphical host. nix-darwin puts these in
  # /Library/Fonts/Nix Fonts; NixOS feeds them to fontconfig below.
  fontPackages = with pkgs; [
    noto-fonts
    noto-fonts-color-emoji
    noto-fonts-cjk-sans
    noto-fonts-cjk-serif
    noto-fonts-lgc-plus
    corefonts
    vista-fonts
    nerd-fonts.fira-code
    ubuntu-classic
  ];
in {
  options = {
    graphical = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable graphical environment.";
      };
    };
  };
  config = mkIf cfg.enable (lib.mkMerge [
    {
      environment.systemPackages = [pkgs.mpv];
      fonts.packages = fontPackages;
    }

    # Linux desktop stack: fontconfig, portals, polkit, XCompose. macOS has
    # its own equivalents for all of it.
    #
    # No services.xserver.enable: the greeter and the session are both
    # Wayland (modules/apps/sddm; Plasma has had no X11 session since 6.8),
    # and X clients run under XWayland, which the plasma6 module enables on
    # its own. The option only added the standalone X server, xterm and the
    # X11 client tools. The keyboard layout in services.xserver.xkb
    # (locale.nix) does not depend on it.
    (lib.optionalAttrs (!isDarwin) {
      environment.sessionVariables.NIXOS_OZONE_WL = "1";
      environment.systemPackages = with pkgs; [
        vlc
        libvlc
        libva
        libva-utils
        # mesa / vulkan-validation-layers dropped: GPU drivers belong in
        # hardware.graphics.extraPackages (set per-host), not systemPackages,
        # and the validation layers are a heavyweight dev-only closure that no
        # app loads unless it explicitly requests Vulkan validation.
        vulkan-tools
        vulkan-loader
        wl-clipboard
        libvdpau-va-gl
        shared-mime-info
      ];
      fonts.fontconfig = {
        enable = mkDefault true;
        antialias = mkDefault true;
        subpixel.rgba = mkDefault "rgb";
        subpixel.lcdfilter = mkDefault "default";
        hinting = {
          enable = mkDefault true;
          style = mkDefault "full";
          # Let well-hinted fonts (corefonts, vista-fonts, Ubuntu) use their native
          # bytecode hinting; forcing the autohinter degraded rendering after the
          # freetype 2.13->2.14 bump in the 26.05 upgrade.
          autohint = mkDefault false;
        };
        allowBitmaps = mkDefault false;
        # Avoid pixelated embedded bitmaps in fonts like Calibri/Cambria at small sizes.
        useEmbeddedBitmaps = mkDefault false;
        # Pin generic-family resolution: otherwise `monospace` resolves to
        # Hack instead of the Fira Code we install, and emoji/CJK have no
        # fallback in the chain.
        #
        # mkBefore, not mkDefault: the plasma6 module defines monospace,
        # sansSerif and serif itself (Hack and plain Noto) at normal priority,
        # which discards a mkDefault outright. mkBefore merges with its lists
        # and sorts these names ahead of them. It defines no emoji list, so
        # that one can stay a default.
        #
        # The CJK fallback is the JP cut: Han characters are unified in
        # Unicode, so the font decides whether 直, 骨 or 海 come out in their
        # Japanese or Chinese shapes, and Japanese is what gets typed here
        # (input-method.nix). Text tagged lang=zh still gets the SC/TC cuts,
        # which noto-fonts-cjk-* ships in the same collection.
        defaultFonts = {
          sansSerif = mkBefore ["Noto Sans" "Noto Sans CJK JP" "Noto Color Emoji"];
          serif = mkBefore ["Noto Serif" "Noto Serif CJK JP" "Noto Color Emoji"];
          monospace = mkBefore ["FiraCode Nerd Font Mono" "Noto Sans Mono CJK JP" "Noto Color Emoji"];
          emoji = mkDefault ["Noto Color Emoji"];
        };
      };
      orcaslicer.enable = mkDefault true;
      # speech-dispatcher (the TTS daemon Plasma enables for Orca / read-aloud)
      # is unused here, and its service build drags in espeak-ng plus 645 MiB of
      # mbrola voices. Apps that link libspeechd keep the voiceless library
      # build, so this only drops the daemon and the voice stack. Orca, the
      # screen reader Plasma turns on, hard-enables speechd, so it goes too.
      services.orca.enable = false;
      services.speechd.enable = false;
      security.rtkit.enable = mkDefault true;
      services.colord.enable = mkDefault true;
      security.polkit.enable = mkDefault true;
      xdg.portal = {
        enable = true;
      };
      xdg.mime.enable = true;
      # Run downloaded AppImages directly (binfmt hands them to appimage-run
      # transparently). Dolphin already thumbnails them (appimagethumbnail in
      # kde.nix); this makes them executable too.
      programs.appimage = {
        enable = true;
        binfmt = true;
      };
      home-manager.users.${primaryUsername} = {
        xdg = {
          enable = true;
          mimeApps.enable = true;
          # Let Home Manager forcefully own mimeapps.list: replace it with the
          # managed (immutable, read-only) store symlink instead of trying to
          # back the existing file up. Without this, activation aborts whenever a
          # stale ~/.config/mimeapps.list.backup already exists ("backup would be
          # clobbered"), which recurs every time the file drifts from HM's copy.
          configFile."mimeapps.list".force = true;
          # Because the file is read-only, "set as default" in an app or in
          # System Settings cannot stick, so every default has to be declared.
          # The browser lives here (Chrome is installed with graphical.enable);
          # viewers for PDF, images, video, audio and folders are in kde.nix.
          # mailto goes to the browser as well: mail is Gmail on the web, and
          # KMail (installed with KDE PIM on the desktop) would otherwise
          # take the links. Chrome hands them to Gmail once mail.google.com is
          # allowed as its email handler (chrome://settings/handlers), which is
          # part of the Chrome profile, not of this config.
          mimeApps.defaultApplications = lib.genAttrs [
            "x-scheme-handler/http"
            "x-scheme-handler/https"
            "x-scheme-handler/mailto"
            "text/html"
            "application/xhtml+xml"
          ] (_: "google-chrome.desktop");
        };
        home.file.".XCompose".text = ''
          include "%L"  # Loads default sequences first

          # --- EMOTICONS / KAOMOJI ---
          <Multi_key> <s> <h> : "¯\\_(ツ)_/¯"
          <Multi_key> <t> <f> : "(╯°□°)╯︵ ┻━┻"
          <Multi_key> <t> <p> : "┬─┬ノ( º _ ºノ)"
          <Multi_key> <v> <v> : "٩(◕‿◕)۶"
          <Multi_key> <b> <h> : "(づ｡◕‿‿◕｡)づ"
          <Multi_key> <h> <m> : "(─_─ )ゞ"

          # --- THE LENNY COLLECTION ---
          <Multi_key> <l> <n> : "( ͡° ͜ʖ ͡°)"
          <Multi_key> <l> <3> : "( ͡°( ͡° ͜ʖ( ͡° ͜ʖ ͡°)ʖ ͡°) ͡°)"
          <Multi_key> <l> <s> : "( ͡° ʖ̯ ͡°)"
          <Multi_key> <p> <p> : "(｡◕‿‿◕｡)"
          <Multi_key> <c> <r> : "(╥﹏╥)"
          <Multi_key> <d> <e> : "(⌐ ͡■ ͜ʖ ͡■)"
          <Multi_key> <e> <l> : "( ͡€ ͜ʖ ͡€)"
          <Multi_key> <f> <p> : "(－‸ლ)"

          # --- STATUS & ARROWS ---
          <Multi_key> <o> <k> : "✓"
          <Multi_key> <n> <o> : "✗"
          <Multi_key> <minus> <minus> <greater> : "→"
          <Multi_key> <less> <minus> <minus> : "←"
          <Multi_key> <equal> <equal> <greater> : "⇒"
          <Multi_key> <less> <equal> <equal> : "⇐"
          <Multi_key> <bar> <asciicircum> : "↑"
          <Multi_key> <bar> <v> : "↓"

          # --- GREEK LETTERS ---
          <Multi_key> <g> <a> : "α"
          <Multi_key> <g> <b> : "β"
          <Multi_key> <g> <d> : "Δ"
          <Multi_key> <g> <p> : "π"
          <Multi_key> <g> <o> : "Ω"
          <Multi_key> <g> <m> : "μ"

          # --- MATH & SYMBOLS ---
          <Multi_key> <p> <m> : "±"
          <Multi_key> <i> <semicolon> : "∞"
          <Multi_key> <n> <e> : "≠"
          <Multi_key> <asciitilde> <equal> : "≈"
          <Multi_key> <s> <q> : "√"
          <Multi_key> <period> <period> <period> : "…"
          <Multi_key> <o> <o> : "°"

          # --- CURRENCY ---
          <Multi_key> <l> <minus> : "£"
          <Multi_key> <e> <equal> : "€"

          # --- TEXT EXPANSION ---
          <Multi_key> <m> <a> <i> <l> : "${primaryEmail}"
        '';
      };
    })
  ]);
}
