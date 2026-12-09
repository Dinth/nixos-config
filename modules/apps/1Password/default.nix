{
  config,
  pkgs,
  lib,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption mkMerge;
  cfg = config._1password;
  primaryUsername = config.primaryUser.name;

  # Native-messaging host manifest for the browser ↔ desktop-app bridge.
  # 1Password writes this into each browser's *user-profile* dir, but only when
  # the desktop app launches (~/.config/google-chrome/NativeMessagingHosts/).
  # That user-level file is fragile: a Chrome first-run-after-upgrade migration
  # racing the login-time write can wipe it once, and 1Password won't recreate
  # it until its next launch — leaving Chrome with no host to start. Installing
  # it system-wide under /etc (root-owned, in the Nix store) is the canonical
  # packaged location Chrome reads and never touches, so the channel survives
  # regardless of user-profile races. `path` is the setgid wrapper created by
  # programs._1password-gui's security.wrappers entry.
  nmhManifest = builtins.toJSON {
    name = "com.1password.1password";
    description = "1Password BrowserSupport";
    path = "/run/wrappers/bin/1Password-BrowserSupport";
    type = "stdio";
    allowed_origins = [
      "chrome-extension://hjlinigoblmkhjejkmbegnoaljkphmgo/"
      "chrome-extension://bkpbhnjcbehoklfkljkkbbmipaphipgl/"
      "chrome-extension://gejiddohjgogedgjnonbofjigllpkmbf/"
      "chrome-extension://khgocmkkpikpnmmkgmdnfckapcdkgfaf/"
      "chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/"
      "chrome-extension://dppgmdbiimibapkepcbdbmkaabgiofem/"
    ];
  };
in {
  options = {
    _1password = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable 1Password CLI and GUI (GUI requires graphical.enable)";
      };
    };
  };
  config = mkMerge [
    (mkIf cfg.enable {
      programs._1password.enable = true;
    })
    # The GUI on macOS is the normal 1Password.app (installed outside Nix,
    # since it must live in /Applications and self-updates); its browser
    # bridge and autostart are handled by the app itself. The setgid wrapper,
    # polkit owners, /etc manifests and XDG autostart below are NixOS-only.
    (lib.optionalAttrs (!isDarwin) (mkIf (cfg.enable && config.graphical.enable) {
      programs._1password-gui.enable = true;
      programs._1password-gui.polkitPolicyOwners = [primaryUsername];

      # System-wide native-messaging manifests (Chrome + Chromium read these
      # in addition to the per-profile dir; these are immune to the race above).
      environment.etc."opt/chrome/native-messaging-hosts/com.1password.1password.json".text = nmhManifest;
      environment.etc."chromium/native-messaging-hosts/com.1password.1password.json".text = nmhManifest;

      home-manager.users.${primaryUsername} = {
        # 1Password 8.12 (Electron) registers its global shortcuts through the
        # XDG GlobalShortcuts portal. KDE files them in kglobalshortcutsrc
        # under the app id (the com.onepassword.OnePassword scope), and it
        # only shows the "Global Shortcuts Requested" dialog for action ids
        # that are missing there. plasma-manager rewrites that file on every
        # switch (overrideConfig), so whatever you approve in the dialog would
        # be lost. Declaring the ids here means the dialog never appears. The
        # ids are the ones 1Password sends: xdg-desktop-portal-kde logs them as
        # "BindShortcuts ... shortcuts:" in the user journal. If 1Password
        # changes them, the dialog comes back; copy the new ids from there.
        programs.plasma.shortcuts."com.onepassword.OnePassword" = mkIf (config.kde.enable or false) {
          # Quick Access
          "F0F888EECA6B38A4A243835587B1BDBB-Ctrl+Shift+Space" = "Ctrl+Shift+Space";
          # 1Password requests this second action with no key; keep it unbound
          "6D038E779C7E8895C45B4B2CE5546DF1-" = [];
        };

        # Exec by name, not ${pkgs._1password-gui}: programs._1password-gui
        # installs `package.override { polkitPolicyOwners = ...; }`, a
        # different store path, and that override isn't exposed as an option.
        # The interpolated plain package was what autostarted -- a second
        # 512 MiB 1Password in the closure that wasn't the installed one.
        # PATH resolves to the system-path copy the module installed.
        home.file.".config/autostart/1password.desktop".text = ''
          [Desktop Entry]
          Type=Application
          Name=1Password
          Exec=1password --silent
          Icon=1password
          Terminal=false
          StartupNotify=false
        '';
      };
    }))
  ];
}
