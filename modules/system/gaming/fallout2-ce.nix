# Fallout 2 Community Edition, from the community fork (fallout2-ce/fallout2-ce)
# rather than alexbatalov's original that nixpkgs packages (1.3.0, no longer
# updated). The fork is what runs the big sfall mods: Restoration Project,
# Fallout Et Tu, Sonora. It only publishes a rolling "continious" build, so
# `src` is a non-flake input tracking main (gamesOverlay in flake.nix).
#
# The engine reads its data from the working directory; the launchers in
# default.nix cd into the game folder that rpg-game-data builds. ce.dat (the
# fork's own UI art and scripts, needed by its wider barter/inventory screens)
# is generated from files/ce.dat with the bundled ce-dat-tool.
{
  lib,
  stdenv,
  src,
  cmake,
  SDL2,
  zlib,
}:
stdenv.mkDerivation {
  pname = "fallout2-ce";
  version = "0-unstable-${lib.substring 0 8 (src.lastModifiedDate or "19700101")}";
  inherit src;

  nativeBuildInputs = [cmake];
  buildInputs = [SDL2 zlib];

  # System SDL2/zlib instead of the FetchContent copies (no network in the
  # sandbox); fpattern and stb_vorbis are in-tree.
  cmakeFlags = ["-DFALLOUT_VENDORED=OFF"];
  hardeningDisable = ["format"];

  # cmake/gitver.cmake asks git for the main menu's version line; the source
  # input has no .git, so the build date macro came out empty (a syntax error).
  postPatch = ''
    cat > cmake/gitver.cmake <<'EOF'
    set(AUTHOR "")
    set(BRANCH "main")
    set(HASH "${src.shortRev or "unknown"}")
    set(LATEST_TAG "continuous")
    set(DATE "\"${src.lastModifiedDate or "19700101"}\"")
    set(CI_BUILD 0)
    configure_file(
        ''${CMAKE_CURRENT_SOURCE_DIR}/src/platform/git_version.h.in
        ''${CMAKE_CURRENT_SOURCE_DIR}/src/platform/git_version.h
    )
    EOF
  '';

  buildFlags = ["fallout2-ce" "ce-dat-tool"];

  installPhase = ''
    runHook preInstall
    install -Dm755 fallout2-ce $out/bin/fallout2-ce
    install -Dm755 ce-dat-tool $out/bin/ce-dat-tool
    mkdir -p $out/share/fallout2-ce
    ./ce-dat-tool create $src/files/ce.dat $out/share/fallout2-ce/ce.dat
    runHook postInstall
  '';

  meta = {
    description = "Fallout 2 for modern operating systems (community fork)";
    homepage = "https://github.com/fallout2-ce/fallout2-ce";
    license = lib.licenses.sustainableUse;
    platforms = lib.platforms.linux;
    mainProgram = "fallout2-ce";
  };
}
