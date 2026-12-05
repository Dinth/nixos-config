# CorsixTH: open-source engine for Theme Hospital. The original game's data
# directories are imported by gog-game-data, and CorsixTH is pointed at them
# through its own config file.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;

  # Under $XDG_DATA_HOME, like the other engines' imported data.
  dataDir = "theme-hospital";

  # CorsixTH asks for the Theme Hospital folder on first start unless its
  # config already names one. Written only while there is no config: the game
  # rewrites the file itself, filling in every setting this leaves out.
  corsixthConfig = pkgs.writeShellApplication {
    name = "corsixth-config";
    runtimeInputs = with pkgs; [coreutils findutils];
    text = ''
      data="''${XDG_DATA_HOME:-$HOME/.local/share}/${dataDir}"
      config="''${XDG_CONFIG_HOME:-$HOME/.config}/CorsixTH/config.txt"
      if [ -e "$config" ]; then exit 0; fi
      # Nothing imported yet (no installer on the NAS, or the NAS is away).
      if [ -z "$(find "$data" -maxdepth 1 -iname DATA 2>/dev/null)" ]; then exit 0; fi
      mkdir -p "$(dirname "$config")"
      printf 'theme_hospital_install = [[%s]]\n' "$data" >"$config"
      echo "corsixth: pointed at $data"
    '';
  };
in {
  options.gaming.engines.corsixth.enable = mkOption {
    type = lib.types.bool;
    default = true;
    description = "CorsixTH (Theme Hospital), Linux only. Needs `gaming.engines.enable`.";
  };

  # Linux only: without the engine the Mac has no use for the data.
  config = mkIf (cfg.enable && cfg.corsixth.enable && !isDarwin) {
    environment.systemPackages = [pkgs.corsix-th];

    # The game's eight data directories, as the DOS original laid them out.
    # The library folder's name is not known here, so the installer is looked
    # for by name four levels down, which covers <title>/windows/<language>/.
    gaming.engines.gogImports.themeHospital = {
      folder = ".";
      depth = 4;
      installer = "setup_theme_hospital*.exe";
      include = ["ANIMS" "DATA" "DATAM" "INTRO" "LEVELS" "QDATA" "QDATAM" "SOUND"];
      dest = dataDir;
      markers = ["DATA" "LEVELS" "QDATA"];
    };

    gaming.engines.postImportCommands = ''
      ${lib.getExe corsixthConfig}
    '';
  };
}
