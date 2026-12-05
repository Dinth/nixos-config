# OpenMW 0.51. The Modding-OpenMW.com mod lists (installed by umo and
# momw-configurator, see default.nix) require 0.51, and nixpkgs is still on
# 0.50. Once nixpkgs catches up, its own package is used unchanged.
{
  lib,
  openmw,
  fetchFromGitLab,
  icu,
  sqlite,
}:
if lib.versionAtLeast openmw.version "0.51.0"
then openmw
else
  openmw.overrideAttrs (old: {
    version = "0.51.0";
    src = fetchFromGitLab {
      owner = "OpenMW";
      repo = "openmw";
      tag = "openmw-0.51.0";
      hash = "sha256-D+2nEQRkAjmDvRoas9bYPmdygQYT3MAv46n73OonE0o=";
    };
    # 0.51 makes system ICU and SQLite (navmesh cache) hard requirements;
    # list them rather than rely on them leaking in through Qt.
    buildInputs = old.buildInputs ++ [icu sqlite];
  })
