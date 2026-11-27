# Arcanum CE, zsogg's fork (zsogg/arcanum-ce.combat) of alexbatalov's
# arcanum-ce, which has no releases of its own. The fork adds bug fixes, a
# safe save format and 13 optional mods (all off unless arcanum-ce.cfg turns
# them on), and its setup lays the Unofficial Arcanum Patch 2.0.2 and its High
# Resolution Patch over the GOG game exactly as UAP's installer would.
#
# The fork commits each release's tarball to its repository, so `src` (a
# non-flake input tracking main) carries the newest one; this unpacks it. The
# binary is the release's own: SDL3 is linked in statically and dlopens the
# display and audio libraries at run time; autoPatchelf reads those from its
# dlopen notes and puts them on the RUNPATH.
{
  lib,
  stdenvNoCC,
  src,
  autoPatchelfHook,
  libx11,
  libxext,
  libxfixes,
  libxcursor,
  libxi,
  libxrandr,
  libxscrnsaver,
  libxtst,
  libxkbcommon,
  wayland,
  libdecor,
  libGL,
  vulkan-loader,
  alsa-lib,
  libpulseaudio,
  pipewire,
}:
stdenvNoCC.mkDerivation {
  pname = "arcanum-ce";
  version = "0-unstable-${lib.substring 0 8 (src.lastModifiedDate or "19700101")}";
  inherit src;

  nativeBuildInputs = [autoPatchelfHook];
  buildInputs = [
    libx11
    libxext
    libxfixes
    libxcursor
    libxi
    libxrandr
    libxscrnsaver
    libxtst
    libxkbcommon
    wayland
    libdecor
    libGL
    vulkan-loader
    alsa-lib
    libpulseaudio
    pipewire
  ];

  # Optional SDL backends nothing here uses (Steam input, GLES 1).
  autoPatchelfIgnoreMissingDeps = ["libsteam_api.so" "libGLES_CM.so.1"];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    tarballs=(arcanum-ce-*-linux-x64.tar.gz)
    if [ "''${#tarballs[@]}" -ne 1 ] || [ ! -e "''${tarballs[0]}" ]; then
      echo "expected exactly one Linux release tarball, found: ''${tarballs[*]}" >&2
      exit 1
    fi
    mkdir -p $out/share
    tar -xzf "''${tarballs[0]}" -C $out/share
    mv $out/share/arcanum-ce-*-linux-x64 $out/share/arcanum-ce
    mkdir -p $out/bin
    ln -s $out/share/arcanum-ce/arcanum-ce $out/bin/arcanum-ce
    runHook postInstall
  '';

  meta = {
    description = "Arcanum: Of Steamworks and Magick Obscura for modern systems (zsogg's fork of arcanum-ce)";
    homepage = "https://github.com/zsogg/arcanum-ce.combat";
    license = lib.licenses.sustainableUse;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    platforms = ["x86_64-linux"];
  };
}
