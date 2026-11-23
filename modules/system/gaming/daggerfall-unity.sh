set -euo pipefail

# Start Daggerfall Unity with the curated mods.
#
# Daggerfall Unity only loads mods (and loose replacement assets) from
# StreamingAssets inside its own install, which in the Nix store is
# read-only. So every start rebuilds a per-user copy of the install made of
# symlinks into the store, lets `dfu-mods deploy` link the staged mods into
# it, and runs that. Rebuilding from scratch each time is cheap (a few hundred
# links) and means removed mods and engine updates never leave anything stale.
# Install or update the mods themselves with `dfu-mods sync`.

ENGINE="@engine@"
DAGGER="@data@"
ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/daggerfall-unity"
GAME="$ROOT/game"
SETTINGS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/unity3d/Daggerfall Workshop/Daggerfall Unity"
SETTINGS="$SETTINGS_DIR/settings.ini"

# Recreate $GAME from the store install plus the staged mods.
rebuild_game() {
  local next="$GAME.new"
  rm -rf "$next"
  mkdir -p "$next"
  # Real directories, symlinked files; make the directories writable so mods
  # can be linked in.
  cp -rs "$ENGINE/." "$next/"
  find "$next" -type d -exec chmod u+w {} +
  # Unity finds DaggerfallUnity_Data next to the resolved executable, so the
  # (small) player binary has to be a real file here, not a link.
  rm "$next/DaggerfallUnity.x86_64"
  cp "$ENGINE/DaggerfallUnity.x86_64" "$next/"
  chmod u+w "$next/DaggerfallUnity.x86_64"
  dfu-mods deploy "$next"
  rm -rf "$GAME"
  mv "$next" "$GAME"
}

# Point Daggerfall Unity at the freeware game data (the folder holding
# ARENA2), skipping its setup wizard. The game merges its defaults into an
# existing settings.ini, so a file with just this key is enough to start
# from. A path set by hand elsewhere (outside the store) is left alone.
point_at_game_data() {
  mkdir -p "$SETTINGS_DIR"
  if [ ! -e "$SETTINGS" ]; then
    printf '[Daggerfall]\nMyDaggerfallPath = %s\n' "$DAGGER" >"$SETTINGS"
    return 0
  fi
  local current
  current="$(sed -n 's/^MyDaggerfallPath *= *//p' "$SETTINGS" | head -n1)"
  if [ -z "$current" ] || [[ "$current" == /nix/store/* ]]; then
    if grep -q '^MyDaggerfallPath' "$SETTINGS"; then
      sed -i "s|^MyDaggerfallPath *=.*|MyDaggerfallPath = $DAGGER|" "$SETTINGS"
    else
      sed -i "s|^\[Daggerfall\]|&\nMyDaggerfallPath = $DAGGER|" "$SETTINGS"
    fi
  fi
}

mkdir -p "$ROOT"
rebuild_game
point_at_game_data
exec "$GAME/DaggerfallUnity.x86_64" "$@"
