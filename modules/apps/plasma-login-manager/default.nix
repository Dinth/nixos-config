{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.kde;
in {
  # The display manager on every KDE host: Plasma Login Manager, Plasma's own
  # fork of SDDM. It logs in through the same PAM `login` stack SDDM did, so
  # the KWallet unlock at login is unchanged.
  config = mkIf cfg.enable {
    services.displayManager.plasma-login-manager.enable = true;

    # The greeter's KWin is started with Plasma Keyboard as its input method,
    # which is what gives the tablet something to type the password on with
    # the Type Cover off. Upstream's unit names it as bare `plasma-keyboard`,
    # which KWin then has to find on the PATH of the greeter user's systemd
    # instance. nixpkgs patches the kwin_wayland path in that unit to a store
    # path but leaves this one, so name it in full as well. The rest of the
    # line is upstream's ExecStart (plasma-login-kwin_wayland.service in
    # plasma-login-manager 6.8); compare the two when Plasma is bumped.
    systemd.user.units."plasma-login-kwin_wayland.service" = {
      overrideStrategy = "asDropin";
      text = ''
        [Service]
        ExecStart=
        ExecStart=${lib.getExe' pkgs.kdePackages.kwin "kwin_wayland"} --no-lockscreen --no-global-shortcuts --no-kactivities --inputmethod ${lib.getExe' pkgs.kdePackages.plasma-keyboard "plasma-keyboard"} --locale1
      '';
    };

    # NumLock on at the greeter, which SDDM's autoNumlock used to do. This
    # greeter has no setting for it: its KWin reads kcminputrc like any other
    # (0 = on, 1 = off, 2 = leave alone, the default), and the greeter user
    # has no kcminputrc of its own, so the system-wide one applies. A user's
    # own ~/.config/kcminputrc still wins in their session.
    environment.etc."xdg/kcminputrc".text = ''
      [Keyboard]
      NumLock=0
    '';
  };
}
