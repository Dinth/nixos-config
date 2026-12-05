set -euo pipefail

# Give OpenMW a working vanilla setup (Morrowind + Tribunal + Bloodmoon) as
# soon as gog-game-data has imported Morrowind, so the game runs without its
# first-run wizard before (or without) a mod list. This is what the wizard
# itself does: point data= at Data Files and import Morrowind.ini.
#
# Leaves any openmw.cfg that already has a data= path alone, which covers the
# wizard's own result and the full config momw-configurator writes for the
# mod list (openmw-modlist).

MW_DIR="@morrowindDir@"
CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/openmw"
CFG="$CFG_DIR/openmw.cfg"

if [ ! -e "$MW_DIR/Data Files/Morrowind.esm" ]; then
  echo "openmw: no Morrowind data in $MW_DIR yet, skipping"
  exit 0
fi
if [ -e "$CFG" ] && grep -q '^data=' "$CFG"; then
  echo "openmw: $CFG already configured, leaving it alone"
  exit 0
fi

mkdir -p "$CFG_DIR"
tmp="$(mktemp "$CFG_DIR/.openmw.cfg.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
printf 'data="%s"\n' "$MW_DIR/Data Files" >"$tmp"
# -g adds the ini's game files as content= (it needs the data= line above to
# find them); archives and fallback values are imported by default.
openmw-iniimporter -g -i "$MW_DIR/Morrowind.ini" -c "$tmp" >/dev/null
mv "$tmp" "$CFG"
trap - EXIT
echo "openmw: wrote a vanilla $CFG"
