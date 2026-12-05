set -euo pipefail

# Front for `wine` and every program linked to it (wineboot, winecfg,
# regedit, msiexec, ...). Brings the Wine prefix up to date with the Wine
# build in use, once per build, then hands over to the real Wine.
#
# Wine refreshes a prefix itself only when wine.inf's mtime differs from the
# number in <prefix>/.update-timestamp. Every Nix store file has mtime 1, so
# after an upgrade an old prefix keeps the previous build's DLLs for good
# (Wine 11.8: advapi32 forwards to a cryptbase.dll the prefix lacked, and
# every Unity game aborted). The store path of the build that last updated
# the prefix is recorded in <prefix>/.nix-wine-build instead.

real_wine=@wine@/bin/wine
prefix=${WINEPREFIX:-$HOME/.wine}
stamp=$prefix/.nix-wine-build

# Print the Wine store path recorded in the prefix (nothing if none).
recorded_build() {
  if [[ -r $stamp ]]; then
    printf '%s' "$(<"$stamp")"
  fi
}

# Update the prefix for this Wine build: wineboot -u (which also creates a
# missing prefix), then the per-build settings below, then the stamp.
# Every child closes the lock fd: wineboot spawns the long-lived wineserver,
# which would otherwise inherit the lock and keep it held.
sync_prefix() {
  echo "wine: updating prefix $prefix for @wineName@" >&2
  # wineboot copies some files (the .nls tables) from the store as 0444, and
  # the next update then fails to overwrite them ("copy error 5").
  local dir
  for dir in "$prefix/drive_c/windows/system32" "$prefix/drive_c/windows/syswow64"; do
    if [[ -d $dir ]]; then
      @find@ "$dir" -maxdepth 1 -type f ! -perm -u=w -exec @chmod@ u+w {} + {lock}>&-
    fi
  done
  WINEDEBUG=-all "$real_wine" wineboot -u {lock}>&-
  # Without winegstreamer (GStreamer support off in this build), Media
  # Foundation's MP4/ASF byte-stream handlers still try the GStreamer one
  # first and fail, so videos (Unity's VideoPlayer) never play. The switch
  # sends them to the FFmpeg-based winedmo instead.
  # A build with winegstreamer handles the whole pipeline itself, so the
  # switch (left by an earlier build) is removed again.
  if [[ ! -e @wine@/lib/wine/x86_64-windows/winegstreamer.dll ]]; then
    WINEDEBUG=-all "$real_wine" reg add 'HKCU\Software\Wine\MediaFoundation' \
      /v DisableGstByteStreamHandler /t REG_DWORD /d 1 /f >/dev/null {lock}>&-
  else
    WINEDEBUG=-all "$real_wine" reg delete 'HKCU\Software\Wine\MediaFoundation' \
      /v DisableGstByteStreamHandler /f >/dev/null 2>&1 {lock}>&- || true
  fi
  printf '%s\n' "@wine@" >"$stamp"
}

if [[ "$(recorded_build)" != "@wine@" ]]; then
  @mkdir@ -p "$prefix"
  exec {lock}>"$prefix/.nix-wine-build.lock"
  @flock@ "$lock"
  # Another wine may have finished the update while this one waited.
  if [[ "$(recorded_build)" != "@wine@" ]]; then
    sync_prefix
  fi
  exec {lock}>&-
fi

# Run the same-named program of the real build (wine, winecfg, winepath, ...):
# Wine picks the program from argv[0], and where bin/wine is itself a
# makeWrapper script (stagingFull, for the GStreamer plugin path) an argv[0]
# set with `exec -a` is lost, so exec'ing bin/wine would always run plain wine.
exec "@wine@/bin/${0##*/}" "$@"
