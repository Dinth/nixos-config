# OpenSWOS — Sensible World of Soccer 96/97 engine with the 25/26 season data
# built in (./package.nix). The PC extras (DOS graphics, sounds, commentary)
# come from the GOG game on the NAS through the openswos-data service.
# Linux only: nothing here is built for Darwin.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;
  primaryUsername = config.primaryUser.name;

  # Rebuilds ~/.swos/assets from the season pack plus the GOG PC game (see
  # ./package.nix for the Amiga-only fallback in the store).
  openswosData = pkgs.writeShellApplication {
    name = "openswos-data";
    runtimeInputs = with pkgs; [coreutils findutils gawk innoextract openswos];
    text =
      builtins.replaceStrings
      ["@gogLibrary@" "@seasonPack@" "@seasonAssets@" "@resDir@" "@teams@"]
      [
        cfg.gogLibrary
        "${pkgs.openswos.seasonPack}"
        "${pkgs.openswos.assets}"
        "${pkgs.openswos.unwrapped}/share/openswos"
        cfg.openswos.teams
      ]
      (builtins.readFile ./openswos-data.sh);
  };
in {
  options.gaming.engines.openswos = {
    enable = mkOption {
      type = lib.types.bool;
      default = true;
      description = "OpenSWOS and the swos-scout report (Linux only). Needs `gaming.engines.enable`.";
    };
    teams = mkOption {
      type = lib.types.enum ["season" "96/97"];
      default = "season";
      description = ''
        Teams OpenSWOS plays with the GOG PC game installed: the season pack's
        (25/26) or the PC game's 96/97 ones, which online play is built around.
      '';
    };
  };

  config = lib.optionalAttrs (!isDarwin) (mkIf (cfg.enable && cfg.openswos.enable) {
    environment.systemPackages = [
      pkgs.openswos # SWOS 96/97 engine, 25/26 season data built in
      openswosData # manual re-run: openswos-data
      pkgs.swos-scout # career scouting report (github:Dinth/swos-scout)
    ];

    # PC extras for OpenSWOS from the GOG installer on the NAS; like
    # gog-game-data, retries on the next login when the NAS is away.
    home-manager.users.${primaryUsername}.systemd.user.services.openswos-data = {
      Unit.Description = "Build OpenSWOS game data from the season pack and the GOG PC game";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe openswosData;
        TimeoutStartSec = "30min";
        # Login-time background work: stay behind whatever the user starts.
        Nice = 19;
        IOSchedulingClass = "idle";
      };
      Install.WantedBy = ["default.target"];
    };
  });
}
