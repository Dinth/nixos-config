{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.docker;
  primaryUsername = config.primaryUser.name;
in {
  options = {
    docker = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable Docker daemon.";
      };
    };
  };
  config = mkIf cfg.enable {
    virtualisation.docker = {
      enable = true;
      # Weekly `docker system prune`. Redeploys leave the previous image of
      # every stack behind, and nothing else removes them. Only what has gone
      # unused for a week goes: images, build cache, unused networks and
      # containers that have been stopped that long. Volumes are never
      # touched (that would take --volumes).
      autoPrune = {
        enable = true;
        dates = "weekly";
        flags = ["--all" "--filter" "until=168h"];
      };
      daemon.settings = {
        log-driver = "json-file";
        log-opts = {
          max-size = "10m";
          max-file = "5";
        };
        storage-driver = "overlay2";
      };
    };

    users.users.${primaryUsername}.extraGroups = ["docker"];

    # Terminal UI over the daemon: containers, logs, stats and images.
    environment.systemPackages = [pkgs.lazydocker];
  };
}
