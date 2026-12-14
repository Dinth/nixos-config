# Arx Libertatis: open-source engine for Arx Fatalis. It reads the game's .pak
# files and the 1.21+ patch's loose files from $XDG_DATA_HOME/arx, with
# lower-case names (as upstream's arx-install-data writes them); the GOG
# installer spells them SFX.pak, Graph/..., misc/Arx.ttf.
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
  options.gaming.engines.arx.enable = mkOption {
    type = lib.types.bool;
    default = config.gaming.enable;
    defaultText = lib.literalExpression "config.gaming.enable";
    description = "Arx Libertatis (Arx Fatalis), Linux only. Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.arx.enable && !isDarwin) {
    environment.systemPackages = [pkgs.arx-libertatis];

    # The files arx-install-data requires from the GOG 1.22 installer:
    # data/data2/loc/sfx/speech.pak, misc/ (arx.ttf, logo.bmp) and graph/
    # (the textures and interface images the patches replaced).
    gaming.engines.gogImports.arx = {
      folder = "Arx Fatalis/windows";
      installer = "setup_arx_fatalis*.exe";
      include = ["data.pak" "data2.pak" "loc.pak" "SFX.pak" "speech.pak" "Graph" "misc"];
      dest = "arx";
      lowercase = true;
      markers = ["data.pak" "speech.pak" "misc/arx.ttf"];
    };
  };
}
