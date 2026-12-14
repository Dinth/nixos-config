set -euo pipefail

# Build the game folders the classic-RPG engines run from, out of the GOG
# offline installers on the NAS, with their mod lists laid over them:
#
#   Fallout        -> ~/.local/share/fallout-ce   (Fallout CE, vanilla)
#   Fallout 2      -> ~/.local/share/fallout2-ce  (+ Restoration Project)
#   Fallout Et Tu  -> ~/.local/share/fallout2-ce/Fallout1in2 (Fallout 1 on
#                     the Fallout 2 engine; needs both games)
#   Arcanum        -> ~/.local/share/arcanum-ce   (+ UAP 2.0.2, High
#                     Resolution Patch, Arcanum CE's mods)
#   Gothic, Gothic 2 Gold -> ~/.local/share/gothic{1,2} (OpenGothic; Gothic
#                     II with Vurt's Graphics Overhaul)
#   L'Hiver Edition -> ~/.local/share/gothic2-lhiver (Gothic II overhaul,
#                     with Vurt's texture-only G2 and CoM Overhaul)
#
# Every game is skipped once its folder is complete, and when its installer
# is not in the library yet, so this is safe to run on every login; saves
# live inside these folders and are never touched. Delete a folder to have it
# rebuilt (move its saves out first).

GOG_DIR="${GOG_DIR:-@gogLibrary@}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
GOTHIC_LANGUAGE="@gothicLanguage@"
# Mod archive globs (see add_gothic_mods), filled in by Nix.
gothic2_mods=(@gothic2Mods@)
lhiver_mods=(@lhiverMods@)
et_tu_mods=(@etTuMods@)
arcanum_extra=(@arcanumExtra@)
tmp=""

# Remove the extraction scratch directory on any exit.
cleanup() {
  if [ -n "$tmp" ]; then rm -rf "$tmp"; fi
  tmp=""
}
trap cleanup EXIT

# Print the newest file under library subdirectory $1 matching glob $2,
# looking $3 levels deep (default 2); nothing if there is none.
find_installer() {
  # `|| true`: an unreadable folder must not end the import under pipefail.
  find "$GOG_DIR/$1" -maxdepth "${3:-2}" -type f -iname "$2" 2>/dev/null | sort -V | tail -n1 || true
}

# Mod archives in the library's */mods/ folders, newest version last. Listed
# once, before the per-game steps start, instead of one walk of the whole
# NAS library for every mod glob on every login.
mod_files=()
# Print the newest archive in mod_files whose name matches glob $1, or
# nothing.
find_mod() {
  local f best=""
  for f in "${mod_files[@]}"; do
    # shellcheck disable=SC2254 # $1 is a glob on purpose
    case "${f##*/}" in $1) best="$f" ;; esac
  done
  printf '%s' "$best"
}

# Fresh scratch directory next to the destinations (same filesystem, so the
# final moves are renames), left in $tmp.
new_tmp() {
  mkdir -p "$DATA_HOME"
  tmp="$(mktemp -d "$DATA_HOME/.rpg-import.XXXXXX")"
}

# Unpack a whole GOG installer ($1) into $tmp/game, in lower case when $2 is
# "lower" (Fallout: the Restoration Project's installer refuses mixed case
# on a case-sensitive filesystem), and print the folder holding file $3.
unpack_game() {
  local args=(--gog --silent --progress=0 --exclude-temp --output-dir "$tmp/game")
  if [ "${2:-}" = lower ]; then args+=(--lowercase); fi
  innoextract "${args[@]}" "$1" >&2
  local marker
  marker="$(find "$tmp/game" -maxdepth 3 -iname "$3" -type f | head -n1)"
  if [ -z "$marker" ]; then
    echo "no $3 inside $1" >&2
    return 1
  fi
  dirname "$marker"
}

# Move the contents of game root $1 into new folder $2, dropping GOG's
# installer machinery.
move_game() {
  rm -rf "$1/__redist" "$1/__support" "$1/commonappdata" "$1/tmp"
  mkdir -p "$(dirname "$2")"
  mv "$1" "$2"
}

# Fallout -> Fallout CE. Also the source of Et Tu's Fallout 1 assets.
import_fallout1() {
  local dest="$DATA_HOME/fallout-ce"
  if [ -e "$dest/master.dat" ]; then
    echo "fallout: data already present, skipping"
    return 0
  fi
  local installer
  installer="$(find_installer "Fallout Classic" 'setup_fallout_*.exe')"
  if [ -z "$installer" ]; then
    echo "fallout: no installer under $GOG_DIR, skipping"
    return 0
  fi
  echo "fallout: extracting $installer"
  new_tmp
  local root
  root="$(unpack_game "$installer" lower master.dat)"
  move_game "$root" "$dest"
  cleanup
  echo "fallout: installed to $dest"
}

# Fallout 2 -> Fallout 2 CE with the Restoration Project, installed by RPU's
# own rpu-install.sh (it moves the vanilla patch000.dat and loose data aside
# into backup/rpu, which RPU replaces).
import_fallout2() {
  local dest="$DATA_HOME/fallout2-ce"
  if [ -e "$dest/mods/rpu.dat" ]; then
    echo "fallout2: data and Restoration Project already present, skipping"
    return 0
  fi
  if [ -e "$dest/master.dat" ]; then
    echo "fallout2: $dest exists without the Restoration Project; move it away to rebuild" >&2
    return 0
  fi
  local installer
  installer="$(find_installer "Fallout 2 Classic" 'setup_fallout2_*.exe')"
  if [ -z "$installer" ]; then
    echo "fallout2: no installer under $GOG_DIR, skipping"
    return 0
  fi
  echo "fallout2: extracting $installer"
  new_tmp
  local root
  root="$(unpack_game "$installer" lower master.dat)"
  echo "fallout2: installing the Restoration Project"
  unzip -q -o "@rpuZip@" -d "$root"
  chmod -R u+w "$root"
  bash "$root/rpu-install.sh"
  move_game "$root" "$dest"
  cleanup
  echo "fallout2: installed to $dest"
}

# Fallout Et Tu: unpacked into the Fallout 2 folder (it reads ../master.dat
# and ../critter.dat), plus the Fallout 1 assets its undat.sh extracts.
import_et_tu() {
  local f2="$DATA_HOME/fallout2-ce" f1="$DATA_HOME/fallout-ce"
  local dest="$f2/Fallout1in2"
  if [ -e "$dest/.undat-done" ]; then
    echo "et-tu: already present, skipping"
    return 0
  fi
  if [ ! -e "$f2/master.dat" ] || [ ! -e "$f1/master.dat" ]; then
    echo "et-tu: needs both Fallout and Fallout 2 imported first, skipping"
    return 0
  fi
  echo "et-tu: unpacking Fallout Et Tu"
  rm -rf "$dest"
  unzip -q -o "@etTuZip@" -d "$f2"
  chmod -R u+w "$dest"
  bash "$dest/undat.sh" "$f1/master.dat"
  touch "$dest/.undat-done"
  echo "et-tu: installed to $dest"
}

# Et Tu extras, each once: switch on the optional mini-mods in $ET_TU_MODS
# (they ship commented out in mods/mods_order.txt), and BGforgeNet's 44 kHz
# music in place of Fallout 1's 22 kHz tracks.
et_tu_extras() {
  local dest="$DATA_HOME/fallout2-ce/Fallout1in2" mod order
  if [ ! -e "$dest/.undat-done" ]; then return 0; fi
  order="$dest/mods/mods_order.txt"
  for mod in "${et_tu_mods[@]}"; do
    if grep -qx "$mod" <(tr -d '\r' <"$order"); then continue; fi
    echo "et-tu: enabling $mod"
    sed -i "s/^;$mod\r\?\$/$mod/" "$order"
    if ! grep -qx "$mod" <(tr -d '\r' <"$order"); then echo "$mod" >>"$order"; fi
  done
  if [ ! -e "$dest/.hq-music-done" ]; then
    echo "et-tu: installing the HQ music"
    local music="$dest/data/sound/music" file lower
    mkdir -p "$music"
    unzip -q -o "@hqMusicZip@" -d "$music"
    # Fallout 1's own tracks come out of master.dat in upper case; drop each
    # one the HQ pack replaces, so only one spelling is left.
    for file in "$music"/*; do
      lower="$(basename "$file" | tr '[:upper:]' '[:lower:]')"
      if [ "$(basename "$file")" != "$lower" ] && [ -e "$music/$lower" ]; then rm -f "$file"; fi
    done
    touch "$dest/.hq-music-done"
  fi
}

# Arcanum mods (archive globs in $ARCANUM_EXTRA, kept in the GOG library's
# Arcanum mods/ folder, as Nexus files cannot be re-fetched without Premium),
# merged over the game folder once each. Each archive holds data/ and/or
# modules/, at its top or inside one folder. Afterwards the cached map state
# (the extensionless files in modules/Arcanum/maps) is cleared, as the mods'
# instructions say, so the edited map objects are read again.
arcanum_extras() {
  local dest="$DATA_HOME/arcanum-ce" glob archive marker root sub changed=0
  if [ ! -e "$dest/arcanum-ce.cfg" ]; then return 0; fi
  for glob in "${arcanum_extra[@]}"; do
    archive="$(find_mod "$glob")"
    if [ -z "$archive" ]; then
      echo "arcanum: mod $glob not in a mods/ folder of $GOG_DIR, skipping it" >&2
      continue
    fi
    marker="$dest/.mod-$(basename "$archive")"
    if [ -e "$marker" ]; then continue; fi
    echo "arcanum: adding $(basename "$archive")"
    new_tmp
    7z x -y -bd -o"$tmp/x" "$archive" >/dev/null
    root="$(find "$tmp/x" -maxdepth 2 -type d \( -name modules -o -name data \) | head -n1)"
    if [ -z "$root" ]; then
      echo "arcanum: no data/ or modules/ in $archive" >&2
      cleanup
      return 1
    fi
    root="$(dirname "$root")"
    for sub in data modules; do
      if [ -d "$root/$sub" ]; then cp -r --no-preserve=mode "$root/$sub" "$dest"/; fi
    done
    cleanup
    touch "$marker"
    changed=1
  done
  if [ "$changed" = 1 ]; then
    find "$dest/modules/Arcanum/maps" -maxdepth 1 -type f ! -name '*.*' -delete
  fi
}

# Arcanum -> Arcanum CE, through the release's own setup.sh: it unpacks the
# GOG installer and UAP2.0.2.exe, checks both against the hashes the release
# was tested with, lays down UAP and the High Resolution Patch, and writes
# arcanum-ce.cfg with the chosen mods on. UAP is not on GOG: download
# UAP2.0.2.exe from terra-arcanum.com into the game's library folder.
import_arcanum() {
  local dest="$DATA_HOME/arcanum-ce"
  if [ -e "$dest/arcanum-ce.cfg" ]; then
    echo "arcanum: already present, skipping"
    return 0
  fi
  local installer uap
  installer="$(find_installer "Arcanum Of Steamworks and Magick Obscura" 'setup_arcanum*.exe')"
  if [ -z "$installer" ]; then
    echo "arcanum: no installer under $GOG_DIR, skipping"
    return 0
  fi
  uap="$(find_installer "Arcanum Of Steamworks and Magick Obscura" 'UAP2.0.2.exe' 3)"
  if [ -z "$uap" ]; then
    uap="$(find "$(xdg-user-dir DOWNLOAD 2>/dev/null || echo "$HOME/Downloads")" -maxdepth 1 -iname 'UAP2.0.2.exe' 2>/dev/null | head -n1)"
  fi
  if [ -z "$uap" ]; then
    echo "arcanum: UAP2.0.2.exe not found (download it from terra-arcanum.com into" \
      "\"$GOG_DIR/Arcanum Of Steamworks and Magick Obscura\" or ~/Downloads), skipping"
    return 0
  fi
  echo "arcanum: installing from $installer and $uap"
  rm -rf "$dest"
  local mods=() id
  for id in @arcanumMods@; do mods+=(--mod "$id"); done
  bash "@arcanumSetup@" --gog "$installer" --uap "$uap" --dir "$dest" \
    --no-desktop --yes "${mods[@]}"
  echo "arcanum: installed to $dest"
}

# Every GOG installer of Gothic $1 (1 or 2) in the library, oldest first. The
# library folder names are not known in advance, so match on the installers.
gothic_installers() {
  if [ "$1" = 2 ]; then
    find "$GOG_DIR" -mindepth 2 -maxdepth 4 -type f -iname 'setup_gothic_2*.exe' 2>/dev/null
  else
    find "$GOG_DIR" -mindepth 2 -maxdepth 4 -type f -iname 'setup_gothic*.exe' \
      ! -iname 'setup_gothic_2*' ! -iname 'setup_gothic_3*' 2>/dev/null
  fi | sort -V
}

# Gothic 1 or 2 ($2) -> OpenGothic game folder $DATA_HOME/$1, from the GOG
# installer in language $3 (GOG's windows/en, windows/pl folders; the Polish
# one is the famous dub), else any language. OpenGothic reads the installed
# folder (Data/*.vdf, _work/Data, system/) and writes its saves into it.
install_gothic() {
  local name="$1" game="$2" language="$3" dest="$DATA_HOME/$1" installer
  if [ -e "$dest/system/.import-done" ]; then
    echo "$name: game already present"
    return 0
  fi
  installer="$(gothic_installers "$game" | grep "/$language/" | tail -n1 || true)"
  if [ -z "$installer" ]; then installer="$(gothic_installers "$game" | tail -n1 || true)"; fi
  if [ -z "$installer" ]; then
    echo "$name: no installer under $GOG_DIR, skipping"
    return 1
  fi
  echo "$name: extracting $installer"
  new_tmp
  local root
  root="$(unpack_game "$installer" keep "Gothic*.exe")"
  # The exe sits in system/; the game folder is the one above it.
  root="$(dirname "$root")"
  move_game "$root" "$dest"
  touch "$dest/system/.import-done"
  cleanup
  echo "$name: installed to $dest"
}

# Lay mod archives (globs $2...) over game folder $DATA_HOME/$1, each once.
# They are looked for in a mods/ folder of the GOG library (kept there because
# Nexus files cannot be re-downloaded without Premium). A .7z holds .vdf
# volumes for Data/; a .zip holds a "Gothic II" folder to merge over the game.
add_gothic_mods() {
  local name="$1" dest="$DATA_HOME/$1" glob archive marker
  shift
  for glob in "$@"; do
    archive="$(find_mod "$glob")"
    if [ -z "$archive" ]; then
      echo "$name: mod $glob not in a mods/ folder of $GOG_DIR, skipping it" >&2
      continue
    fi
    marker="$dest/system/.mod-$(basename "$archive")"
    if [ -e "$marker" ]; then continue; fi
    echo "$name: adding $(basename "$archive")"
    case "$archive" in
      *.7z) 7z e -y -bd -o"$dest/Data" "$archive" '*.vdf' -r >/dev/null ;;
      *.zip)
        new_tmp
        unzip -q "$archive" -d "$tmp"
        local top
        top="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n1)"
        cp -a "$top"/. "$dest"/
        cleanup
        ;;
      *)
        echo "$name: unknown archive type: $archive" >&2
        return 1
        ;;
    esac
    touch "$marker"
  done
}

# Gothic 1: plain game.
import_gothic1() {
  install_gothic gothic1 1 "$GOTHIC_LANGUAGE" || return 0
}

# Gothic II: Night of the Raven with its graphics mods.
import_gothic2() {
  install_gothic gothic2 2 "$GOTHIC_LANGUAGE" || return 0
  add_gothic_mods gothic2 "${gothic2_mods[@]}"
}

# Gothic II with L'Hiver Edition: its own folder (the mod replaces the game's
# scripts and worlds through Data/*.vdf, so it cannot share one with plain
# Night of the Raven), built from the installer in the mod's language.
import_gothic2_lhiver() {
  install_gothic gothic2-lhiver 2 "@lhiverLanguage@" || return 0
  add_gothic_mods gothic2-lhiver "${lhiver_mods[@]}"
}

if [ ! -d "$GOG_DIR" ]; then
  echo "GOG library $GOG_DIR not reachable; will retry on next start"
  exit 0
fi

mapfile -t mod_files < <(find "$GOG_DIR" -mindepth 3 -maxdepth 3 -path '*/mods/*' -type f 2>/dev/null | sort -V)

status=0

# Each import runs in its own background subshell, so a failing game does not
# stop the rest (errexit is off inside a subshell that `if` or `||` tests,
# but not in one that is waited for). This waits for it and records failure.
wait_step() {
  if ! wait "$!"; then
    echo "$1: import failed (see above)" >&2
    status=1
  fi
}

(trap cleanup EXIT && import_fallout1) &
wait_step fallout
(trap cleanup EXIT && import_fallout2) &
wait_step fallout2
(trap cleanup EXIT && import_et_tu) &
wait_step et-tu
(trap cleanup EXIT && et_tu_extras) &
wait_step et-tu-extras
(trap cleanup EXIT && import_arcanum) &
wait_step arcanum
(trap cleanup EXIT && arcanum_extras) &
wait_step arcanum-mods
(trap cleanup EXIT && import_gothic1) &
wait_step gothic1
(trap cleanup EXIT && import_gothic2) &
wait_step gothic2
(trap cleanup EXIT && import_gothic2_lhiver) &
wait_step gothic2-lhiver
exit "$status"
