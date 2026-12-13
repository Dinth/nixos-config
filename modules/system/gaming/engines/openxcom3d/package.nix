# OpenXcom3D: a first-person 3D battlescape for OpenXcom Extended. Upstream
# ships it as a patch (plus the OpenXcom3D mod it adds) over one pinned OXCE
# commit, which its install.py names; this builds that pair the way nixpkgs'
# openxcom builds plain OpenXcom.
#
# Updating: take the new release tag's commit in b0realis/OpenXcom3D, read
# BASE_COMMIT from install.py there, and bump `rev`, `src.rev` and both hashes.
{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchurl,
  cmake,
  pkg-config,
  git,
  libGL,
  libGLU,
  SDL2,
  SDL_compat,
  SDL_gfx,
  SDL_image,
  SDL_mixer,
  zlib,
}: let
  # The v1.18 tag.
  rev = "768c19a2fa5d6cb935187b46ad6ad3ca70ec8a27";
in
  stdenv.mkDerivation {
    pname = "openxcom3d";
    version = "1.18";

    # OpenXcom Extended 8.7.1 (v2026-09-19), BASE_COMMIT in install.py at `rev`.
    src = fetchFromGitHub {
      owner = "MeridianOXC";
      repo = "OpenXcom";
      rev = "f0134ef8065799c7723953d64b565f7832bfd782";
      hash = "sha256-oTeorjuv4a4bDpPkD8KaAnBIUraWOboDg8PqnJvgdqM=";
    };

    openxcom3dPatch = fetchurl {
      url = "https://raw.githubusercontent.com/b0realis/OpenXcom3D/${rev}/openxcom3d.patch";
      hash = "sha256-ziwT7G+5S1ff9rmmEK+kUpYVKK6MCGO215rFtPct8Eg=";
    };

    # `git apply`, not the patch phase: the patch carries binary files (icons,
    # the mod's images). The two Visual Studio project files are left out:
    # GitHub's archive has them with other line endings than the git checkout
    # the patch was made against, and nothing on Linux reads them. git is
    # called by path, not put on PATH, so CMake's version lookup doesn't run.
    postPatch = ''
      ${lib.getExe git} apply --exclude='src/OpenXcom.2010.vcxproj*' "$openxcom3dPatch"
    '';

    nativeBuildInputs = [
      cmake
      pkg-config
    ];

    buildInputs = [
      libGL
      libGLU
      SDL_compat
      SDL_gfx
      SDL_image
      SDL_mixer
      zlib
    ];

    cmakeFlags = [
      "-DDEV_BUILD=OFF"
      "-DBUILD_PACKAGE=OFF"
    ];

    # The mod that switches the first-person view on (the launcher copies it
    # into the profile on every start). The build's own menu entry starts the
    # bare binary without the profile set up; the module installs its own.
    postInstall = ''
      mkdir -p $out/share/openxcom3d/mods
      cp -r ../mod/OpenXcom3D $out/share/openxcom3d/mods/
      rm -f $out/share/applications/openxcom.desktop
    '';

    # The GPU renderer opens libEGL.so.1 and the controller code libSDL2 by
    # name at run time, so neither is linked: add them to the search path
    # after fixup has shrunk it.
    postFixup = ''
      patchelf --add-rpath ${lib.makeLibraryPath [libGL SDL2]} $out/bin/openxcom
    '';

    meta = {
      description = "First-person 3D battlescape for OpenXcom Extended (UFO: Enemy Unknown, X-COM: Terror From The Deep)";
      homepage = "https://github.com/b0realis/OpenXcom3D";
      license = lib.licenses.gpl3Plus;
      platforms = lib.platforms.linux;
      mainProgram = "openxcom";
    };
  }
