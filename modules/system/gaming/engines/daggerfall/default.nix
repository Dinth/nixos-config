# Daggerfall Unity with a curated mod list: `daggerfall-unity` runs the game
# with the mods `dfu-mods sync` has installed. Daggerfall is freeware, so its
# data is fetched here rather than imported from the GOG library.
#
# Linux only, and by default only on full gaming hosts (gaming.enable).
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.gaming.engines;

  # Daggerfall is freeware, but Bethesda's own download (DFInstall.zip) is the
  # raw CD, whose ARENA2 lacks the ARCH3D.BSA and DAGGER.SND its DOS installer
  # generates. This is the installed, patched game data (arena2 with all 17
  # intro videos) that UESP's Daggerfall Unity install guide links to.
  daggerfallData = pkgs.stdenvNoCC.mkDerivation {
    pname = "daggerfall-data";
    version = "1.07.213";
    src = pkgs.fetchurl {
      name = "daggerfall-game-files.zip";
      url = "https://drive.usercontent.google.com/download?id=0B0i8ZocaUWLGWHc1WlF3dHNUNTQ&export=download&confirm=t";
      hash = "sha256-i+Z6Trt27WhJaPSdKcu+V7DBDcRVTREdZDVqI1W+UIM=";
    };
    nativeBuildInputs = [pkgs.unzip];
    # Only arena2; the archive's empty SAVE0-5 are for the DOS game.
    unpackPhase = "unzip -q $src 'arena2/*'";
    installPhase = "mkdir $out && mv arena2 $out/";
    meta.license = lib.licenses.unfree;
  };

  # The mod list. Base: the "Beginner's Starter Set" collection, curated by
  # the Lysandus' Tomb Discord (Daggerfall Unity's main community) and kept
  # compatible as a set; pinned to a revision so it only changes on purpose.
  # Despite the name it is the community's standard modern setup: bug fixes,
  # QoL, Vanilla Enhanced + Daggerfall Expanded Textures, World of
  # Daggerfall, the big quest packs. dfu-mods swaps each Windows file it pins
  # for the Linux build, and files that have since been superseded for the
  # current release.
  dfuModList = {
    game = "daggerfallunity";
    gameId = 2927;
    collection = {
      slug = "0jto6j";
      revision = 10;
    };
    # Of the collection's optional mods, all but Remove Spiders (arachnophobia)
    # and True Ohmes-Raht Faces (taste).
    optional = [
      16 # Roleplay and Realism: horse/cart, bandaging, encumbrance, ...
      100 # Unofficial Block Location and Model fixes
      975 # Piece of Chalk: mark dungeon walls
      509 # Elves and Beastfolk (resources), used by Regional NPCs
      666 # Redguards of Hammerfell (resources), used by Regional NPCs
      668 # Regional NPCs: race-appropriate NPCs per region
    ];
    exclude = [];
    # Additions, mostly mods that the three largest recently maintained
    # collections (DaRKerfall, Tuxfall, Cegmeister's Iliac Overhaul) all agree
    # on, the rest their Nexus requirements; dfu-mods warns when a listed
    # mod's requirement is missing.
    extra = [
      {modId = 122;} # Travel Options: travel in real time, follow Basic Roads
      {modId = 390;} # Wilderness Overhaul: forests, fields, deserts
      {modId = 333;} # Fixed Desert Architecture
      {modId = 33;} # Windmills of Daggerfall
      {modId = 372;} # Daggerfall Enemy Expansion: dozens of new enemies
      {modId = 364;} # Villager Reactions (needs Enemy Expansion)
      {modId = 41;} # Harvestable Crops
      {modId = 882;} # DET Harvestable Crops (needs DET + Harvestable Crops)
      {modId = 566;} # Beautiful Villages of Daggerfall
      {modId = 720;} # Beautiful Cities of Daggerfall
      # Beautiful Cities needs only Rosy's Resources from this one.
      {
        modId = 1053;
        file = "rosy's resources";
      }
      {modId = 561;} # Bards and Balladeers: bards guild
      {modId = 732;} # Guilds Overhauled: Thieves
      {modId = 491;} # Locations Overhauled: Privateer's Hold
      {modId = 584;} # Village of Fishguard
      {modId = 106;} # Repair Tools
      {modId = 300;} # The Penwick Papers: lore books
      {modId = 906;} # Tome of Battle: weapon techniques
      {modId = 1060;} # Tome of Battle Addendum
      {modId = 139;} # Better Ambience: footsteps, weather, dungeon reverb
      {modId = 325;} # Bloodfall: combat blood effects
      # --- Additions from the most-endorsed DFU mods (2026-11-28) ---
      # Visual remaster: DREAM (HD textures, sprites, audio) and its
      # compatibility patches, so the mods above get its style too.
      {modId = 5;} # DREAM
      {modId = 911;} # DREAM - Mod Compatibility Patch (required by DREAM)
      {modId = 409;} # Daggerfall Expanded Textures - DREAM patch
      {modId = 444;} # Daggerfall Enemy Expansion - DREAM patch
      {modId = 664;} # DREAM - SKY (on top of Dynamic Skies)
      {modId = 9;} # Handpainted model replacements
      {modId = 20;} # Real Grass
      {modId = 128;} # Distant Terrain
      # Quality of life. Left out: Transparent Windows (breaks with Beautiful
      # Villages), Hotkey Bar and Dungeon Loot (no Linux build of the
      # current version).
      {modId = 915;} # Main Quest Definitive Edition: no main quest timers and more
      {modId = 43;} # Taverns Redone
      {modId = 233;} # Enchanted Compass: minimap
      {modId = 25;} # Convenient Clock
      {
        modId = 21; # DREAM - Convenient Clock compatibility
        looseTo = "Textures/Img";
      }
      {modId = 286;} # Darker Dungeons: douse and take light sources
      {modId = 222;} # Bestiary
      # More content.
      {modId = 520;} # Warm Ashes: wilderness events, encounters, critters
      {modId = 235;} # Skill Books
      {modId = 24;} # Daggerfall Skyshards
      {
        modId = 137; # Temples and Templar Orders Quest Pack
        looseTo = "QuestPacks";
      }
      {modId = 515;} # Betony Restored: the demo's 25 locations
      # Survival.
      {modId = 49;} # Climates and Calories
    ];
  };

  # Nexus archives are mirrored on the NAS (both ways, never deleting): a
  # fresh install restores them instead of needing a click per file again
  # (free account) or the API (Premium).
  dfuMirror = "${builtins.dirOf cfg.gogLibrary}/Daggerfall Unity/mods";

  dfuMods = pkgs.writeShellApplication {
    name = "dfu-mods";
    runtimeInputs = with pkgs; [python3 _7zz-rar xdg-utils xdg-user-dirs rsync];
    text = ''
      export DFU_MODS_CONFIG=${pkgs.writeText "dfu-mods.json" (builtins.toJSON dfuModList)}
      mirror=${lib.escapeShellArg dfuMirror}
      cache="''${XDG_CACHE_HOME:-$HOME/.cache}/dfu-mods/archives"
      if [ "''${1:-sync}" != sync ] || [ ! -d "$mirror" ]; then
        exec python3 ${./dfu-mods.py} "$@"
      fi
      mkdir -p "$cache"
      # Both directions are best effort: a NAS hiccup costs only re-downloads,
      # and an unfinished .part is never copied either way.
      rsync -rt --ignore-existing --exclude='*.part' "$mirror"/ "$cache"/ ||
        echo "dfu-mods: could not restore archives from $mirror" >&2
      status=0
      python3 ${./dfu-mods.py} "$@" || status=$?
      rsync -rt --ignore-existing --exclude='*.part' "$cache"/ "$mirror"/ ||
        echo "dfu-mods: could not copy new archives to $mirror" >&2
      exit "$status"
    '';
  };

  daggerfallUnity = pkgs.writeShellApplication {
    name = "daggerfall-unity";
    runtimeInputs = with pkgs; [coreutils findutils gnugrep gnused dfuMods];
    text =
      builtins.replaceStrings
      ["@engine@" "@data@"]
      ["${pkgs.daggerfall-unity}" "${daggerfallData}"]
      (builtins.readFile ./daggerfall-unity.sh);
  };

  # nixpkgs' own launcher would bypass the mods, so it is not installed.
  daggerfallUnityDesktop = pkgs.makeDesktopItem {
    name = "daggerfall-unity";
    desktopName = "Daggerfall Unity";
    comment = "The Elder Scrolls II: Daggerfall, with the curated mod list";
    exec = "daggerfall-unity";
    icon = "${pkgs.daggerfall-unity}/share/icons/hicolor/128x128/apps/daggerfall-unity.png";
    categories = ["Game"];
  };
in {
  options.gaming.engines.daggerfall.enable = mkOption {
    type = lib.types.bool;
    default = config.gaming.enable;
    defaultText = lib.literalExpression "config.gaming.enable";
    description = "Daggerfall Unity with its curated mod list (Linux only). Needs `gaming.engines.enable`.";
  };

  config = mkIf (cfg.enable && cfg.daggerfall.enable && !isDarwin) {
    environment.systemPackages = [
      daggerfallUnity
      daggerfallUnityDesktop
      dfuMods
    ];
  };
}
