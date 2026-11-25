set -euo pipefail

# Install or update a Modding-OpenMW.com mod list end to end, following the
# site's automatic install guide: umo downloads and extracts every mod, then
# momw-configurator writes openmw.cfg and settings.cfg with the list's load
# order and runs the merging/groundcover/lighting tools and navmeshtool.
#
# Usage: openmw-modlist [LIST]   (default: @modList@)
#        openmw-modlist --reopen (from another terminal, while one runs)
#
# Re-running is safe: umo skips mods that are already current. Updating mods
# mid-playthrough can break saves (see the guide's warning); to update a
# single mod use `umo install --sync --skip-momw --subset <Mod> <list>`.

# umo waits, with no timeout, for the nxm:// link of each Nexus page it has
# opened, so a page closed before "Slow download" was clicked stalls the whole
# run. A link it is not waiting for makes it open its pending pages again;
# this sends one the same way the browser does.
reopen_pages() {
  umo 'nxm://morrowind/mods/0/files/0?key=0&expires=0&user_id=0'
  echo "Asked the running umo to reopen its pending Nexus pages."
}

if [ "${1:-}" = --reopen ]; then
  reopen_pages
  exit 0
fi

LIST="${1:-@modList@}"
MODS_DIR="@modsDir@"
MW_DIR="@morrowindDir@"
UMO_CFG="${XDG_CONFIG_HOME:-$HOME/.config}/umomwd/config.json"
OPENMW_CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/openmw"

# Refuse to start without the game: the configurator needs Morrowind.ini and
# Data Files, and the list is useless without them.
require_morrowind() {
  if [ ! -e "$MW_DIR/Data Files/Morrowind.esm" ]; then
    cat >&2 <<EOF
No Morrowind data in $MW_DIR.
Put the GOG Morrowind GOTY installer (setup_the_elder_scrolls_iii_morrowind*.exe
and its .bin parts) in a folder of the NAS GOG library, then run:
  systemctl --user start gog-game-data
EOF
    exit 1
  fi
}

# First run only: umo links itself to the Nexus account (browser SSO) and
# asks where to keep mod lists and downloads.
setup_umo() {
  if [ -e "$UMO_CFG" ]; then
    return 0
  fi
  cat <<EOF
==> First run: umo will open Nexus Mods in your browser; click "Authorise".
    Then answer its two questions (type the full path: umo does not expand ~,
    and the folder must already exist, which it now does):
      mod lists directory:  $MODS_DIR
      download cache:       press Enter for the default (~/.cache/umomwd)
EOF
  umo setup
  # umo setup also registers its own umo.desktop as the nxm:// handler. The
  # handler is already declared by home-manager (umo-nxm.desktop); two
  # claimants make KDE ask which app to use on every Nexus link, so drop
  # umo's copy and point the defaults back at the declared one.
  rm -f "${XDG_DATA_HOME:-$HOME/.local/share}/applications/umo.desktop"
  xdg-mime default umo-nxm.desktop x-scheme-handler/nxm x-scheme-handler/momw
}

require_morrowind
mkdir -p "$MODS_DIR" "$OPENMW_CFG_DIR"
setup_umo

cat <<EOF
==> Downloading $LIST. Without Nexus Premium, umo opens one Nexus page per
    file: click "Slow download" on each. If it stalls with no Nexus page
    open, run 'openmw-modlist --reopen' in another terminal. Ctrl-C is safe
    too: running openmw-modlist again resumes where it stopped.
    Ignore umo's "protocol handler is not setup properly" warning: the
    handler is set up by NixOS under a name umo does not check for.
EOF
umo install --sync "$LIST"

echo "==> Writing openmw.cfg/settings.cfg and running the list's tools"
momw-configurator --cfg "@configuratorCfg@" config --verbose \
  --run-navmeshtool --run-validator "$LIST"

echo "==> Done. Start the game with openmw (or openmw-launcher)."
