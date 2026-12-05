# Diablo and Hellfire: Diablo in DamnationX, Hellfire in DevilutionX. Both
# read the MPQs gog-game-data imports and share one save folder; the Mac uses
# DevilutionX for both.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming.engines;

  # DamnationX does not support Hellfire yet (upstream issue #4; its launcher
  # always passes --diablo), so DevilutionX stays for Hellfire saves (*.hsv),
  # exposed only through its own "DevilutionX Hellfire" launcher.
  devilutionxHellfire = pkgs.runCommand "devilutionx-hellfire" {} ''
    mkdir -p $out/bin $out/share/applications
    ln -s ${lib.getExe pkgs.devilutionx} $out/bin/devilutionx
    ln -s ${pkgs.devilutionx}/share/applications/devilutionx-hellfire.desktop $out/share/applications/
    ln -s ${pkgs.devilutionx}/share/icons $out/share/icons
  '';
in {
  options.gaming.engines.diablo.enable = mkOption {
    type = lib.types.bool;
    default = true;
    description = "Diablo (DamnationX) and Hellfire (DevilutionX). Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.diablo.enable) (mkMerge [
    # macOS: nixpkgs builds neither for Darwin, so DevilutionX comes from a
    # Homebrew cask, dormant until homebrew.enable is set.
    (lib.optionalAttrs isDarwin {
      homebrew.casks = ["devilutionx"];
    })
    (lib.optionalAttrs (!isDarwin) {
      environment.systemPackages = [
        (pkgs.callPackage ./damnationx.nix {})
        devilutionxHellfire
      ];
    })
  ]);
}
