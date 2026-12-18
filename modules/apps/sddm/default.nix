{
  config,
  lib,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.kde;
in {
  config = mkIf cfg.enable {
    # The plasma6 module already makes this a Wayland greeter run by KWin
    # (wayland.compositor = "kwin"); wayland.enable is repeated here so the
    # choice does not hang on that default. General.DisplayServer follows from
    # it.
    services.displayManager.sddm = {
      enable = true;
      wayland.enable = true;
      autoNumlock = true;
      # Tablet: scale the greeter for the small, dense screen. With KWin as
      # compositor the SDDM module sets GreeterEnvironment to the layer-shell
      # integration the greeter needs to cover the screen; a value given here
      # replaces that one, so it has to be carried along (the list is
      # comma-separated).
      settings = lib.optionalAttrs (machineType == "tablet") {
        General.GreeterEnvironment = "QT_WAYLAND_SHELL_INTEGRATION=layer-shell,QT_SCREEN_SCALE_FACTORS=1.5";
      };
    };
  };
}
