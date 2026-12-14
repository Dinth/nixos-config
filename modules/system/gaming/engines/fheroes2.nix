# fheroes2: open-source engine for Heroes of Might and Magic II. The data, maps
# and music come from the GOG installer; the cutscene videos (ANIM) only exist
# inside the CD image the installer also carries (homm2.gog), so a
# post-import step pulls them out the way upstream's
# script/homm2/extract_homm2_resources.sh does, then drops the image.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;

  # $XDG_DATA_HOME/fheroes2 is one of the folders fheroes2 reads its data
  # from; it finds DATA/HEROES2.AGG and the rest whatever their case.
  dataDir = "fheroes2";

  # homm2.gog is a raw CD image (2352-byte sectors): keep each sector's 2048
  # data bytes (mode 1 at 16, mode 2 form 1 at 24) to get an ISO, then take
  # HEROES2/ANIM out of it. Runs only while the image is still there.
  fheroes2Anim = pkgs.writeShellApplication {
    name = "fheroes2-anim";
    runtimeInputs = with pkgs; [coreutils findutils libarchive python3];
    text = ''
      data="''${XDG_DATA_HOME:-$HOME/.local/share}/${dataDir}"
      image="$(find "$data" -maxdepth 1 -iname homm2.gog -print -quit 2>/dev/null || true)"
      if [ -z "$image" ]; then exit 0; fi
      tmp="$(mktemp -d "$data/.anim.XXXXXX")"
      trap 'rm -rf "$tmp"' EXIT
      python3 -I - "$image" "$tmp/homm2.iso" <<'PY'
      import sys
      with open(sys.argv[1], "rb") as raw, open(sys.argv[2], "wb") as iso:
          while buf := raw.read(2352):
              iso.write(buf[24:2072] if buf[15] == 2 else buf[16:2064])
      PY
      mkdir -p "$data/anim"
      bsdtar -x -f "$tmp/homm2.iso" -C "$data/anim" --include 'HEROES2/ANIM/*' --strip-components 2
      rm -f "$image"
      echo "fheroes2: cutscenes extracted to $data/anim"
    '';
  };
in {
  options.gaming.engines.fheroes2.enable = mkOption {
    type = lib.types.bool;
    default = true;
    description = "fheroes2 (Heroes of Might and Magic II), Linux only. Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.fheroes2.enable && !isDarwin) {
    environment.systemPackages = [pkgs.fheroes2];

    # The English installer: the library also holds a Polish one, which a
    # wider search would pick (its name sorts last).
    gaming.engines.gogImports.fheroes2 = {
      folder = "Heroes of Might and Magic® 2 Gold/windows/en";
      installer = "setup_heroes_of_might_and_magic_2_gold*.exe";
      include = ["DATA" "MAPS" "MUSIC" "homm2.gog"];
      dest = dataDir;
      markers = ["DATA/HEROES2.AGG" "MAPS"];
    };

    gaming.engines.postImportCommands = ''
      ${lib.getExe fheroes2Anim}
    '';
  };
}
