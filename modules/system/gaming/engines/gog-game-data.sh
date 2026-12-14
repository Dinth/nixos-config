set -euo pipefail

# Import game data for the native engines from the GOG offline installers on
# the NAS. What to import is not written here: each engine's Nix module
# declares it (gaming.engines.gogImports) and the Nix wrapper passes the lot
# in as a JSON manifest, one entry per game:
#
#   "diablo": {
#     "folder": "Diablo + Hellfire/windows",  directory under GOG_DIR
#     "depth": 1,                             levels below it to search
#     "installer": "setup_diablo*.exe",       glob; the newest match is used
#     "include": ["DIABDAT.MPQ", ...],        paths to take from the installer
#     "dest": "diasurgical/devilution",       directory under XDG_DATA_HOME
#     "markers": ["DIABDAT.MPQ", ...],        all present = already imported
#     "seed": {"diablo.ini": "..."}           files to create once, if missing
#   }
#
# Idempotent: an entry whose markers are all in place is skipped, and the NAS
# is only looked at when something is left to import, so this is safe to run
# on every login.
#
# The manifest and GOG_DIR are substituted by the Nix wrapper; override them
# in the environment (GOG_MANIFEST, GOG_DIR) to import something else or from
# somewhere else. Set GOG_REMOTE=host to read GOG_DIR on that host over SSH
# instead of from a local mount (macOS has no sshfs without a kernel
# extension); GOG_SSH is the ssh command line to use for it.

MANIFEST="${GOG_MANIFEST:-@manifest@}"
GOG_DIR="${GOG_DIR:-@gogLibrary@}"
GOG_REMOTE="${GOG_REMOTE:-}"
read -ra gog_ssh <<<"${GOG_SSH:-ssh}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
tmp=""

# Remove the extraction scratch directory on any exit.
cleanup() {
  if [ -n "$tmp" ]; then rm -rf "$tmp"; fi
}
trap cleanup EXIT

# Print value $2 of manifest entry $1. $2 is a jq path such as `.dest`, or
# `.include[]` for one array element per line.
field() {
  jq -r --arg name "$1" ".[\$name]$2" "$MANIFEST"
}

# Print the newest installer matching glob $2 in library subdirectory $1
# (nothing if there is none), looking $3 levels deep (default 1). Globbing
# keeps this working when GOG bumps the build number in the file name.
find_installer() {
  local depth="${3:-1}"
  if [ -n "$GOG_REMOTE" ]; then
    "${gog_ssh[@]}" "$GOG_REMOTE" "find $(printf %q "$GOG_DIR/$1") -maxdepth $depth -type f -name $(printf %q "$2")" 2>/dev/null |
      sort -V | tail -n1 || true
  else
    # `|| true`: a missing or unreadable folder makes find exit non-zero,
    # which pipefail would turn into the end of the whole import.
    find "$GOG_DIR/$1" -maxdepth "$depth" -type f -name "$2" 2>/dev/null | sort -V | tail -n1 || true
  fi
}

# Extract only the paths listed after $1 from installer $1 into a fresh
# scratch directory next to the destination (same filesystem, so the final
# move is a rename) and leave its path in $tmp.
extract() {
  local installer="$1"
  shift
  local includes=()
  local path
  for path in "$@"; do includes+=(--include "$path"); done
  mkdir -p "$DATA_HOME"
  tmp="$(mktemp -d "$DATA_HOME/.gog-import.XXXXXX")"
  if [ -n "$GOG_REMOTE" ]; then
    # Stream the setup .exe plus any setup_*-N.bin parts next to it (larger
    # GOG installers are split) into the scratch dir, then extract from there.
    local dir stem
    dir="$(dirname "$installer")"
    stem="$(basename "$installer" .exe)"
    mkdir -p "$tmp/.download"
    "${gog_ssh[@]}" "$GOG_REMOTE" "cd $(printf %q "$dir") && tar -cf - -- $(printf %q "$stem")*" |
      tar -xf - -C "$tmp/.download"
    installer="$tmp/.download/$stem.exe"
  fi
  innoextract --gog --silent --output-dir "$tmp" "${includes[@]}" "$installer"
}

# Succeed when every marker of entry $1 is in place. Only the file name is
# matched case-insensitively: installers differ in how they spell data files
# (H3bitmap.lod, h3bitmap.lod).
imported() {
  local dest marker
  dest="$DATA_HOME/$(field "$1" .dest)"
  while IFS= read -r marker; do
    if [ -z "$(find "$dest/$(dirname "$marker")" -maxdepth 1 -iname "$(basename "$marker")" 2>/dev/null)" ]; then
      return 1
    fi
  done < <(field "$1" '.markers[]')
}

# Move extracted path $1 into directory $2 under its own name. A directory
# the engine has already created there (VCMI makes an empty Maps/) is merged
# into instead of replaced.
install_path() {
  local target
  target="$2/$(basename "$1")"
  if [ -d "$1" ] && [ -d "$target" ]; then
    cp -a "$1/." "$target/"
  else
    mv -f "$1" "$2/"
  fi
}

# Lower-case every name under scratch directory $1, deepest first so a
# directory is renamed after what is in it (the streamed .download stays).
lowercase_tree() {
  local path base lower
  while IFS= read -r -d '' path; do
    base="${path##*/}"
    lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
    if [ "$base" != "$lower" ]; then mv -T "$path" "${path%/*}/$lower"; fi
  done < <(find "$1" -mindepth 1 -depth -not -path "$1/.download*" -print0)
}

# Import manifest entry $1: unpack its paths from the newest matching
# installer and move each one into the engine's data directory.
import_game() {
  local name="$1"
  local folder dest installer
  folder="$(field "$name" .folder)"
  dest="$DATA_HOME/$(field "$name" .dest)"
  installer="$(find_installer "$folder" "$(field "$name" .installer)" "$(field "$name" '.depth // 1')")"
  if [ -z "$installer" ]; then
    echo "$name: no installer under $GOG_DIR/$folder, skipping"
    return 0
  fi
  echo "$name: extracting $installer"

  local includes=()
  local path found
  while IFS= read -r path; do includes+=("$path"); done < <(field "$name" '.include[]')
  extract "$installer" "${includes[@]}"
  if [ "$(field "$name" '.lowercase // false')" = true ]; then lowercase_tree "$tmp"; fi
  mkdir -p "$dest"
  for path in "${includes[@]}"; do
    # innoextract matches --include case-insensitively and keeps the
    # installer's own spelling, so look the path up the same way.
    found="$(find "$tmp" -ipath "$tmp/$path" -print -quit)"
    if [ -z "$found" ]; then
      echo "$name: $path is not in $installer" >&2
      return 1
    fi
    install_path "$found" "$dest"
  done
  cleanup

  # Settings the game owns afterwards: written after a fresh import only,
  # and never over a file that is already there.
  local file
  while IFS= read -r file; do
    if [ ! -e "$dest/$file" ]; then
      mkdir -p "$(dirname "$dest/$file")"
      # shellcheck disable=SC2016 # $name/$file are jq variables, not shell
      jq -j --arg name "$name" --arg file "$file" '.[$name].seed[$file]' "$MANIFEST" >"$dest/$file"
    fi
  done < <(field "$name" '.seed | keys[]')
  echo "$name: installed to $dest"
}

# Sort out what is left to do before going anywhere near the NAS.
pending=()
while IFS= read -r name; do
  if imported "$name"; then
    echo "$name: data already present, skipping"
  else
    pending+=("$name")
  fi
done < <(jq -r 'keys[]' "$MANIFEST")
if [ "${#pending[@]}" -eq 0 ]; then exit 0; fi

if [ -n "$GOG_REMOTE" ]; then
  if ! "${gog_ssh[@]}" "$GOG_REMOTE" "test -d $(printf %q "$GOG_DIR")" 2>/dev/null; then
    echo "GOG library $GOG_REMOTE:$GOG_DIR not reachable; will retry on next start"
    exit 0
  fi
elif [ ! -d "$GOG_DIR" ]; then
  echo "GOG library $GOG_DIR not reachable; will retry on next start"
  exit 0
fi

# Each game in its own subshell, so one that fails (a corrupt installer, a
# path missing from it) does not stop the ones after it. The subshell runs
# in the background and is waited for at once: one that `if` tested directly
# would run with errexit switched off, even if it set -e again itself.
status=0
for name in "${pending[@]}"; do
  (
    trap cleanup EXIT
    import_game "$name"
  ) &
  if ! wait "$!"; then
    echo "$name: import failed (see above)" >&2
    status=1
  fi
done
exit "$status"
