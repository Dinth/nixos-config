# OpenTTD, plus the JGR patch pack on Linux. nixpkgs bundles the
# OpenGFX/OpenSFX/OpenMSX base sets with both, so no game data is imported.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming.engines;

  # Vanilla OpenTTD and JGRPP both ship bin/openttd and openttd.desktop, so
  # expose JGRPP as `openttd-jgrpp` with its own launcher. Its data dir is
  # compiled in as an absolute store path, so a renamed symlink is enough.
  openttdJgrpp = pkgs.runCommand "openttd-jgrpp-renamed" {} ''
    mkdir -p $out/bin $out/share/applications
    ln -s ${lib.getExe' pkgs.openttd-jgrpp "openttd"} $out/bin/openttd-jgrpp
    sed 's/^Exec=openttd$/Exec=openttd-jgrpp/' \
      ${pkgs.openttd-jgrpp}/share/applications/openttd.desktop \
      > $out/share/applications/openttd-jgrpp.desktop
  '';
in {
  options.gaming.engines.openttd.enable = mkOption {
    type = lib.types.bool;
    default = true;
    description = "OpenTTD, and JGRPP on Linux. Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.openttd.enable) (mkMerge [
    # macOS: a Homebrew cask, dormant until homebrew.enable is set. JGRPP has
    # no cask (vanilla OpenTTD only).
    (lib.optionalAttrs isDarwin {
      homebrew.casks = ["openttd"];
    })
    (lib.optionalAttrs (!isDarwin) {
      environment.systemPackages = [
        pkgs.openttd
        openttdJgrpp
      ];
    })
  ]);
}
