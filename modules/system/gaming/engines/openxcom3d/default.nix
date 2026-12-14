# OpenXcom3D: OpenXcom Extended with a first-person 3D battlescape (F8 on the
# map switches into the selected soldier's eyes). Needs the original games:
# UFO Defense and/or Terror From The Deep, in the profile's UFO/ and TFTD/.
#
# Not imported yet: the two X-COM installers are not in the GOG library on the
# NAS. Once they are, a gogImports entry per game here fills
# ~/.local/share/openxcom3d/{UFO,TFTD} (read the installers' contents first).
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;

  openxcom3d = pkgs.callPackage ./package.nix {};

  # What upstream's play.sh does for an installed game: the profile in the XDG
  # places (saves, mods and the game data in $XDG_DATA_HOME/openxcom3d, the
  # options in $XDG_CONFIG_HOME/openxcom3d, the log in $XDG_STATE_HOME), the
  # OpenXcom3D mod refreshed on every start, starting options the first time.
  launcher = pkgs.writeShellApplication {
    name = "openxcom3d";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      # An XDG variable counts only as an absolute path, as the game reads it.
      xdg() { case "$1" in /*) echo "$1" ;; *) echo "$HOME/$2" ;; esac; }
      profile="$(xdg "''${XDG_DATA_HOME:-}" .local/share)/openxcom3d"
      config="$(xdg "''${XDG_CONFIG_HOME:-}" .config)/openxcom3d"
      logs="$(xdg "''${XDG_STATE_HOME:-}" .local/state)/openxcom3d"
      (umask 077 && mkdir -p "$profile/mods" "$config" "$logs")

      # Copied over the folder, so anything added to it stays.
      mkdir -p "$profile/mods/OpenXcom3D"
      cp -R --no-preserve=mode ${openxcom3d}/share/openxcom3d/mods/OpenXcom3D/. "$profile/mods/OpenXcom3D/"

      if [ ! -e "$profile/UFO" ] && [ ! -e "$profile/TFTD" ]; then
        msg="OpenXcom3D needs the original game's data: a UFO or TFTD folder (the one with
      GEODATA, GEOGRAPH, MAPS and UFOGRAPH in it) in $profile."
        echo "$msg" >&2
        if [ ! -t 1 ]; then kdialog --title OpenXcom3D --error "$msg" 2>/dev/null || true; fi
        exit 1
      fi

      # UFO if it is there, else TFTD; the game rewrites the file from then on.
      if [ ! -f "$config/options.cfg" ]; then
        ufo=false tftd=false
        if [ -e "$profile/UFO" ]; then ufo=true; else tftd=true; fi
        cat >"$config/options.cfg" <<OPTIONS
      mods:
        - active: $ufo
          id: xcom1
        - active: $tftd
          id: xcom2
        - active: true
          id: OpenXcom3D
      options:
        displayWidth: 1280
        displayHeight: 800
        fullscreen: false
        keepAspectRatio: true
        battlescapeScale: 4
        geoscapeScale: 4
        FPS: 60
      OPTIONS
      fi

      export OPENXCOM3D_LOG_FOLDER="$logs/"
      exec ${lib.getExe openxcom3d} -data ${openxcom3d}/share/openxcom/ -user "$profile/" -cfg "$config/" "$@"
    '';
  };

  desktopItem = pkgs.makeDesktopItem {
    name = "openxcom3d";
    desktopName = "OpenXcom3D";
    comment = "X-COM with a first-person 3D battlescape";
    exec = "openxcom3d";
    icon = "${openxcom3d}/share/icons/hicolor/128x128/apps/openxcom.png";
    categories = ["Game" "StrategyGame"];
  };
in {
  options.gaming.engines.openxcom3d.enable = mkOption {
    type = lib.types.bool;
    # The 3D view wants a real GPU: full gaming hosts only.
    default = config.gaming.enable;
    defaultText = lib.literalExpression "config.gaming.enable";
    description = "OpenXcom3D (X-COM with a first-person battlescape), Linux only. Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.openxcom3d.enable && !isDarwin) {
    environment.systemPackages = [launcher desktopItem];
  };
}
