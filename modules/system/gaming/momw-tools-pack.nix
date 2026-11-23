# MOMW Tools Pack: everything the Modding-OpenMW.com automatic install guide
# runs (umo, momw-configurator, tes3cmd, Delta Plugin, GoCoverify, Lumenaire,
# Merged Lands, OpenMW-Validator) as upstream's own prebuilt bundle.
#
# The tools find each other by looking beside their own (symlink-resolved)
# executable, umo its bundled RAR-capable 7zmo included, so the pack keeps its
# upstream layout under share/; bin/ only holds links (and a umo wrapper).
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  appimage-run,
  coreutils,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "momw-tools-pack";
  version = "1.59";

  src = fetchurl {
    url = "https://gitlab.com/api/v4/projects/modding-openmw%2Fmomw-tools-pack/packages/generic/momw-tools-pack/${finalAttrs.version}/momw-tools-pack-linux.tar.gz";
    hash = "sha256-Y/nEp/ht7EFJoEjcgXDDEUkeTZkDuRbzZMIYTeb5hRs=";
  };
  sourceRoot = ".";

  nativeBuildInputs = [autoPatchelfHook makeWrapper];
  # libgcc_s for Merged Lands and Wraithguard; the rest are static or need
  # only glibc.
  buildInputs = [stdenv.cc.cc.lib];

  # umo is a type 2 AppImage: its squashfs payload is appended to the ELF
  # runtime, so stripping would cut it off.
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    pack=$out/share/momw-tools-pack
    mkdir -p $pack $out/bin
    cp -r . $pack
    # arm64 builds, and Wraithguard Toolkit's GUI (webkitgtk; unused by
    # the install guide) plus its AppImage twin.
    rm -rf $pack/*-linux-arm64 $pack/tes3cmd-linux-arm64 \
      $pack/wraithguard-toolkit $pack/wraithguard-toolkit-x86_64.AppImage \
      $pack/env-vars

    # tes3cmd's launchers hardcode /usr/bin tools.
    substituteInPlace $pack/tes3cmd $pack/tes3cmd-linux-amd64/tes3cmd \
      --replace-quiet /usr/bin/readlink ${coreutils}/bin/readlink \
      --replace-quiet /usr/bin/uname ${coreutils}/bin/uname

    # Run umo through appimage-run explicitly rather than relying on the
    # AppImage binfmt handler. appimage-run exports APPIMAGE=$pack/umo, which
    # umo resolves to find 7zmo next to it.
    makeWrapper ${appimage-run}/bin/appimage-run $out/bin/umo --add-flags $pack/umo
    ln -s $pack/momw-configurator-linux-amd64 $out/bin/momw-configurator
    ln -s $pack/tes3cmd $out/bin/tes3cmd
    ln -s $pack/delta_plugin $out/bin/delta_plugin
    ln -s $pack/gocoverify-linux-amd64 $out/bin/gocoverify
    ln -s $pack/lumenaire-linux-amd64 $out/bin/lumenaire
    ln -s $pack/merged_lands-linux-amd64 $out/bin/merged_lands
    ln -s $pack/openmw-validator-linux-amd64 $out/bin/openmw-validator
    ln -s $pack/wraithguard $out/bin/wraithguard

    runHook postInstall
  '';

  meta = {
    description = "Tools to install and configure Modding-OpenMW.com mod lists";
    homepage = "https://modding-openmw.gitlab.io/momw-tools-pack/";
    # GPL/MIT tools plus 7-Zip with its unRAR restriction.
    license = lib.licenses.unfreeRedistributable;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    platforms = ["x86_64-linux"];
    mainProgram = "umo";
  };
})
