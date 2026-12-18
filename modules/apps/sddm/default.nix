{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.kde;
  tablet = machineType == "tablet";
in {
  # The display manager: SDDM on the desktop, Plasma Login Manager on the
  # tablet.
  config = mkIf cfg.enable (lib.mkMerge [
    (mkIf (!tablet) {
      # The plasma6 module already makes this a Wayland greeter run by KWin
      # (wayland.compositor = "kwin"); wayland.enable is repeated here so the
      # choice does not hang on that default. General.DisplayServer follows
      # from it.
      services.displayManager.sddm = {
        enable = true;
        wayland.enable = true;
        autoNumlock = true;
      };
    })

    # Tablet: Plasma Login Manager, for its on-screen keyboard. The NixOS SDDM
    # module starts the greeter's KWin without an input method, so with the
    # Type Cover off there was nothing to type the password on. This greeter
    # starts KWin with Plasma Keyboard. It logs in through the same PAM
    # `login` stack, so the KWallet unlock at login is unchanged.
    #
    # It has no numlock setting and no greeter environment to pass a scale
    # factor in (the two things SDDM is given above and used to be given
    # here); KWin picks the greeter's scale for the panel itself.
    (mkIf tablet {
      services.displayManager.plasma-login-manager.enable = true;

      # Upstream's unit names the keyboard as bare `plasma-keyboard`, which
      # KWin then has to find on the PATH of the greeter user's systemd
      # instance. nixpkgs patches the kwin_wayland path in that unit to a
      # store path but leaves this one, so name it in full as well. The rest
      # of the line is upstream's ExecStart (plasma-login-kwin_wayland.service
      # in plasma-login-manager 6.8); compare the two when Plasma is bumped.
      systemd.user.units."plasma-login-kwin_wayland.service" = {
        overrideStrategy = "asDropin";
        text = ''
          [Service]
          ExecStart=
          ExecStart=${lib.getExe' pkgs.kdePackages.kwin "kwin_wayland"} --no-lockscreen --no-global-shortcuts --no-kactivities --inputmethod ${lib.getExe' pkgs.kdePackages.plasma-keyboard "plasma-keyboard"} --locale1
        '';
      };
    })
  ]);
}
