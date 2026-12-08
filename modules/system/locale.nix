{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: {
  config = lib.mkMerge [
    # Locale, console and keyboard layout are NixOS-only options; macOS takes
    # them from System Settings (region/keyboard aren't managed here).
    (lib.optionalAttrs (!isDarwin) {
      # Not on macOS: nix-darwin would run `systemsetup -settimezone` on every
      # switch, resetting a travelling laptop to London. macOS sets its time
      # zone from its location instead.
      time.timeZone = "Europe/London";
      i18n.defaultLocale = "en_GB.UTF-8";
      i18n.extraLocaleSettings = {
        LC_ADDRESS = "en_GB.UTF-8";
        LC_IDENTIFICATION = "en_GB.UTF-8";
        LC_MEASUREMENT = "en_GB.UTF-8";
        LC_MONETARY = "en_GB.UTF-8";
        LC_NAME = "en_GB.UTF-8";
        LC_NUMERIC = "en_GB.UTF-8";
        LC_PAPER = "en_GB.UTF-8";
        LC_TELEPHONE = "en_GB.UTF-8";
        LC_TIME = "en_GB.UTF-8";
      };
      console = {
        earlySetup = true;
        font = "ter-v18n";
        packages = [pkgs.terminus_font];
        useXkbConfig = true;
      };
      # Base layout for TTY (inherited via console.useXkbConfig)
      # Graphical options are managed in kde.nix via plasma-manager
      services.xserver.xkb = {
        layout = "pl";
        variant = "legacy";
      };
      # aspell is kept only because weechat's spell plugin is built against it
      # (see modules/apps/weechat). Everything graphical now goes through the
      # hunspell/nuspell stack in modules/system/dictionaries.nix.
      environment.systemPackages = with pkgs; [
        # en-computers and en-science left nixpkgs in 26.11 (upstream gone).
        aspellDicts.en
        aspellDicts.pl
        aspell
      ];
    })
  ];
}
