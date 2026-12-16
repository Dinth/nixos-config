{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.steam;
  primaryUsername = config.primaryUser.name;
in {
  options.steam = {
    enable = mkOption {
      type = lib.types.bool;
      default = config.gaming.enable;
      description = "Enable Steam and related gaming tools.";
    };
  };
  config = mkIf cfg.enable {
    hardware.steam-hardware.enable = true;

    programs.steam = {
      enable = true;
      gamescopeSession.enable = true;
      extraCompatPackages = [pkgs.proton-ge-bin];
      protontricks.enable = true;
      # Steam Input sends its keyboard and mouse emulation through X11's
      # XTEST, which a Wayland session ignores. extest preloads a shim that
      # sends the same events through uinput instead, so controller layouts
      # that map to keys work on the Plasma desktop (gamescope does not need it).
      extest.enable = true;
    };
    programs.gamemode.enable = true;
    # Mesa's on-disk shader cache (~/.cache/mesa_shader_cache) is shared by
    # every Vulkan/GL game and defaults to 1 GB. Once full, it evicts compiled
    # shaders that games then rebuild mid-play (stutter in PoE2 at 1.1 GB).
    environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "20G";
    environment.systemPackages = with pkgs; [
      mangohud
      goverlay
    ];
    systemd.settings.Manager.DefaultLimitNOFILE = 1048576;
    home-manager.users.${primaryUsername} = {config, ...}: {
      xdg.userDirs.extraConfig.XDG_GAME_DIR = "${config.home.homeDirectory}/Games";
      xdg.mimeApps = {
        defaultApplications."x-scheme-handler/steam" = "steam.desktop";
        associations.added."x-scheme-handler/steam" = "steam.desktop";
      };
    };
  };
}
