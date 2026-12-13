# UZDoom (GZDoom's successor) and a "Doom II (Voxel)" launcher that starts
# it with Voxel Doom II (Cheello's voxel monsters, items and props, Nash's
# ZScript, parallax textures) plus UZDoom's own dynamic lights and
# brightmaps. Plain `uzdoom` stays unmodded.
#
# The IWAD is not imported: drop doom2.wad (GOG "DOOM + DOOM II": base/) into
# ~/.local/share/games/doom, which UZDoom, DSDA-Doom and Woof! all search.
# Steam copies are found by UZDoom itself.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;

  # Voxel Doom II 2.4. The original is only on ModDB, which sits behind a
  # browser check; this is Ermac's GitHub copy of the same release (GPL-3.0),
  # made to load in older engines (LZDoom) too and fixed for WadSmoosh IWADs.
  # The combined voxels + parallax pk3: never load it with the split ones.
  voxelDoom = pkgs.fetchurl {
    url = "https://github.com/iAmErmac/Voxel-Doom-VR/releases/download/v2.4/Voxel-Parallax-Doom_lzd_v2.4.pk3";
    hash = "sha256-YAfTybBF5UfH2WMWBAWj+TnnZQ1BuF7owQmH/3Vf1oM=";
  };
  uzdoomData = "${pkgs.uzdoom}/share/games/uzdoom";

  # Lights and brightmaps first so Voxel Doom's own definitions win.
  launcher = pkgs.writeShellApplication {
    name = "voxel-doom2";
    runtimeInputs = [pkgs.findutils];
    text = ''
      # UZDoom matches -iwad case-sensitively; GOG and Steam spell it both
      # ways, so look for it here and hand over the path. Not found: let
      # UZDoom search (Steam libraries included) and report it.
      data="''${XDG_DATA_HOME:-$HOME/.local/share}"
      iwad="$(find "$data/games/doom" "$data/games/uzdoom" -maxdepth 1 -iname doom2.wad -print -quit 2>/dev/null || true)"
      exec ${lib.getExe pkgs.uzdoom} -iwad "''${iwad:-doom2.wad}" \
        -file ${uzdoomData}/lights.pk3 ${uzdoomData}/brightmaps.pk3 ${voxelDoom} \
        "$@"
    '';
  };

  desktopItem = pkgs.makeDesktopItem {
    name = "voxel-doom2";
    desktopName = "Doom II (Voxel)";
    comment = "Doom II in UZDoom with Voxel Doom II, dynamic lights and brightmaps";
    exec = "voxel-doom2";
    icon = "${pkgs.uzdoom}/share/icons/hicolor/scalable/apps/org.zdoom.UZDoom.svg";
    categories = ["Game" "ActionGame"];
  };
in {
  options.gaming.engines.uzdoom.enable = mkOption {
    type = lib.types.bool;
    # Voxels and dynamic lights want a real GPU: full gaming hosts only.
    default = config.gaming.enable;
    defaultText = lib.literalExpression "config.gaming.enable";
    description = "UZDoom with a Voxel Doom II launcher, Linux only. Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.uzdoom.enable && !isDarwin) {
    environment.systemPackages = [pkgs.uzdoom launcher desktopItem];
  };
}
