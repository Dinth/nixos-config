{
  config,
  lib,
  pkgs,
  isDarwin,
  machineType ? "",
  ...
}: {
  config = lib.mkMerge [
    # Locale, console and keyboard layout are NixOS-only options; macOS takes
    # them from System Settings (region/keyboard aren't managed here).
    (lib.optionalAttrs (!isDarwin) {
      # Not on macOS: nix-darwin would run `systemsetup -settimezone` on every
      # switch, resetting a travelling laptop to London. macOS sets its time
      # zone from its location instead.
      # The tablet travels, so it follows its location instead:
      # automatic-timezoned asks geoclue where it is and sets the zone through
      # timedated (the module itself sets time.timeZone = null, so no fixed
      # zone may be defined next to it). geoclue locates by sending the
      # Wi-Fi access points in range to its provider, api.beacondb.net by
      # default (services.geoclue2.geoProviderUrl).
      time.timeZone = lib.mkIf (machineType != "tablet") "Europe/London";
      services.automatic-timezoned.enable = machineType == "tablet";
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
