set -euo pipefail

# Install or update a Modding-OpenMW.com mod list end to end, following the
# site's automatic install guide: umo downloads and extracts every mod, then
# momw-configurator writes openmw.cfg and settings.cfg with the list's load
# order and runs the merging/groundcover/lighting tools and navmeshtool.
#
# Usage: openmw-modlist [LIST]       install LIST (default: @modList@)
#        openmw-modlist --batch [N]  open the next N (25) Nexus pages to click
#        openmw-modlist --status     how many Nexus files are still missing
#        openmw-modlist --reopen     (while an install runs) reopen its page
#
# Without Nexus Premium every Nexus file needs a "Slow download" click. umo
# asks for them one page at a time; --batch (momw-batch) opens many at once
# and downloads each clicked file into ~/Downloads, where the next install
# picks it up. Run --batch until it reports nothing left, then install.
#
# Re-running is safe: umo skips mods that are already current. Updating mods
# mid-playthrough can break saves (see the guide's warning); to update a
# single mod use `umo install --sync --skip-momw --subset <Mod> <list>`.

DEFAULT_LIST="@modList@"
MODS_DIR="@modsDir@"
MW_DIR="@morrowindDir@"
MIRROR="@mirror@"
UMO_CFG="${XDG_CONFIG_HOME:-$HOME/.config}/umomwd/config.json"
OPENMW_CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/openmw"

# umo waits, with no timeout, for the nxm:// link of each Nexus page it has
# opened, so a page closed before "Slow download" was clicked stalls the whole
# run. A link it is not waiting for makes it open its pending pages again;
# this sends one the same way the browser does.
reopen_pages() {
  umo 'nxm://morrowind/mods/0/files/0?key=0&expires=0&user_id=0'
  echo "Asked the running umo to reopen its pending Nexus pages."
}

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
  mkdir -p "$MODS_DIR"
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

# Full install: download whatever is still missing, then configure OpenMW.
install_list() {
  local list="$1"
  require_morrowind
  mkdir -p "$MODS_DIR" "$OPENMW_CFG_DIR"
  setup_umo

  cat <<EOF
==> Installing $list. Files already in ~/Downloads (from --batch) are taken
    from there. For the rest, umo opens one Nexus page at a time: click
    "Slow download" on each. If it stalls with no Nexus page open, run
    'openmw-modlist --reopen' in another terminal, or Ctrl-C and use
    'openmw-modlist --batch' instead.
    Ignore umo's "protocol handler is not setup properly" warning: the
    handler is set up by NixOS under a name umo does not check for.
EOF
  # The download cache is mirrored on the NAS: restore it first (a fresh
  # install then needs no Nexus clicks), and copy new downloads back.
  local cache="${XDG_CACHE_HOME:-$HOME/.cache}/umomwd/archive-cache"
  # Both directions are best effort, and the copy-back runs even when the
  # install fails, so what was downloaded before the failure is kept.
  if [ -d "$MIRROR" ]; then
    mkdir -p "$cache"
    rsync -rt --ignore-existing --exclude='*.part' "$MIRROR"/ "$cache"/ ||
      echo "warning: could not restore downloads from $MIRROR" >&2
  fi
  local umo_status=0
  umo install --sync "$list" || umo_status=$?
  if [ -d "$MIRROR" ]; then
    rsync -rt --ignore-existing --exclude='*.part' "$cache"/ "$MIRROR"/ ||
      echo "warning: could not copy new downloads to $MIRROR" >&2
  fi
  if [ "$umo_status" -ne 0 ]; then
    echo "error: umo install failed (exit $umo_status)" >&2
    return "$umo_status"
  fi
  # umo has copied the --batch downloads into its cache by now.
  momw-batch cleanup "$list" || echo "warning: could not tidy ~/Downloads" >&2

  echo "==> Writing openmw.cfg/settings.cfg and running the list's tools"
  # The configurator creates momw-customizations.toml beside its --cfg file
  # (even with --customization-files), so it runs from a writable copy of the
  # store config; the customizations file stays there for your own tweaks.
  local cfg_dir="${XDG_CONFIG_HOME:-$HOME/.config}/openmw-modlist"
  mkdir -p "$cfg_dir"
  install -m 0644 "@configuratorCfg@" "$cfg_dir/momw-configurator.toml"
  momw-configurator --cfg "$cfg_dir/momw-configurator.toml" config --verbose \
    --run-navmeshtool --run-validator "$list"

  echo "==> Done. Start the game with openmw (or openmw-launcher)."
}

case "${1:-}" in
  --reopen)
    reopen_pages
    ;;
  --batch)
    setup_umo
    cat <<EOF
==> Click "Slow download" in each tab (Ctrl+W once the countdown is done;
    the download carries on in the background). Run this again for the next
    pages; when it says nothing is left, run: openmw-modlist
EOF
    momw-batch open "$DEFAULT_LIST" "${2:-25}"
    ;;
  --status)
    momw-batch status "$DEFAULT_LIST"
    ;;
  -*)
    echo "usage: openmw-modlist [LIST] | --batch [N] | --status | --reopen" >&2
    exit 2
    ;;
  *)
    install_list "${1:-$DEFAULT_LIST}"
    ;;
esac
