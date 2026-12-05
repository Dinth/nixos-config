# OpenTyrian2000 Engaged. Tyrian 2000 is freeware, so its data is part of the
# package (./package.nix) and nothing is imported.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;
in {
  options.gaming.engines.opentyrian.enable = mkOption {
    type = lib.types.bool;
    default = true;
    description = "OpenTyrian2000 Engaged (Linux only). Needs `gaming.engines.enable`.";
  };

  # Linux only: the package does not build for Darwin and there is no cask.
  config = mkIf (cfg.enable && cfg.opentyrian.enable && !isDarwin) {
    environment.systemPackages = [pkgs.opentyrian2000-engaged];
  };
}
