{
  config,
  lib,
  pkgs,
  home-manager,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming;
  primaryUsername = config.primaryUser.name;

  # wineWow64Packages.stagingFull with wine-prefix-sync.sh in front of `wine`
  # and every program linked to it: updates a prefix once per Wine build,
  # which Wine itself never does on Nix (store mtimes are all 1). Full, not
  # plain staging: only it has GStreamer, and Wine's Media Foundation video
  # decoders (H.264 etc., used by Unity's VideoPlayer) live in winegstreamer;
  # plain staging's FFmpeg winedmo only demuxes.
  wineSynced = let
    base = pkgs.wineWow64Packages.stagingFull;
    sync = pkgs.writeShellApplication {
      name = "wine-prefix-sync";
      text =
        builtins.replaceStrings
        ["@wine@" "@wineName@" "@find@" "@chmod@" "@mkdir@" "@flock@"]
        [
          "${base}"
          base.name
          (lib.getExe' pkgs.findutils "find")
          (lib.getExe' pkgs.coreutils "chmod")
          (lib.getExe' pkgs.coreutils "mkdir")
          (lib.getExe' pkgs.util-linux "flock")
        ]
        (builtins.readFile ./wine-prefix-sync.sh);
    };
  in
    pkgs.symlinkJoin {
      name = "${base.name}-prefix-sync";
      paths = [base];
      postBuild = ''
        for f in ${base}/bin/*; do
          name=$(basename "$f")
          if [ "$name" = wine ] || [ "$(readlink "$f")" = wine ]; then
            ln -sfn ${lib.getExe sync} "$out/bin/$name"
          fi
        done
      '';
    };

  # Unpacks Diablo/Hellfire and Heroes 3 data from the GOG installers on the
  # NAS into the per-user data dirs DamnationX/DevilutionX and VCMI read, and turns a
  # Steam install of Heroes 3 HD Edition into VCMI's "hd-edition" mod.
  gogGameData = pkgs.writeShellApplication {
    name = "gog-game-data";
    runtimeInputs = with pkgs; [coreutils findutils innoextract jq];
    text =
      builtins.replaceStrings
      ["@gogLibrary@" "@heroes3Language@" "@importMorrowind@"]
      [
        cfg.gogLibrary
        cfg.heroes3Language
        # Morrowind feeds OpenMW, which is only set up on full gaming hosts.
        (
          if cfg.enable && !isDarwin
          then "1"
          else "0"
        )
      ]
      (builtins.readFile ./gog-game-data.sh);
  };

  # macOS: same import, but the NAS is read over SSH (no sshfs without a
  # kernel extension) and both games keep their data in Application Support
  # (DevilutionX via SDL_GetPrefPath, VCMI hardcodes ~/Library/Application
  # Support/vcmi with config/ inside it). Same key + passphrase secret as the
  # desktop's sshfs mount of omv; the passphrase is fed through SSH_ASKPASS.
  macAppSupport = "$HOME/Library/Application Support";
  macVcmiEnv = ''VCMI_DATA_DIR="${macAppSupport}/vcmi" VCMI_CONFIG_DIR="${macAppSupport}/vcmi/config"'';
  gogAskpass = pkgs.writeShellScript "gog-ssh-askpass" ''
    exec ${pkgs.coreutils}/bin/cat ${config.age.secrets.id-ed25519-passphrase.path}
  '';
  gogGameDataMac = pkgs.writeShellScriptBin "gog-game-data" ''
    export XDG_DATA_HOME="${macAppSupport}"
    export GOG_REMOTE=${lib.escapeShellArg cfg.gogRemote.host}
    export GOG_DIR=${lib.escapeShellArg cfg.gogRemote.dir}
    export SSH_ASKPASS=${gogAskpass} SSH_ASKPASS_REQUIRE=force
    export GOG_SSH="/usr/bin/ssh -i ${config.age.secrets.id-ed25519.path} -o IdentitiesOnly=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new"
    ${lib.getExe gogGameData}
    # Enable a freshly imported mod without waiting for a rebuild.
    ${macVcmiEnv} ${lib.getExe vcmiConfig} ${vcmiPresets}
  '';

  # Rebuilds ~/.swos/assets from the season pack plus the GOG PC game (see
  # openswos.nix for the Amiga-only fallback in the store).
  openswosData = pkgs.writeShellApplication {
    name = "openswos-data";
    runtimeInputs = with pkgs; [coreutils findutils gawk innoextract openswos];
    text =
      builtins.replaceStrings
      ["@gogLibrary@" "@seasonPack@" "@seasonAssets@" "@resDir@" "@teams@"]
      [
        cfg.gogLibrary
        "${pkgs.openswos.seasonPack}"
        "${pkgs.openswos.assets}"
        "${pkgs.openswos.unwrapped}/share/openswos"
        cfg.openswosTeams
      ]
      (builtins.readFile ./openswos-data.sh);
  };

  # Vanilla OpenTTD and JGRPP both ship bin/openttd and openttd.desktop, so
  # expose JGRPP as `openttd-jgrpp` with its own launcher. Its data dir is
  # compiled in as an absolute store path, so a renamed symlink is enough.
  openttdJgrpp = pkgs.runCommand "openttd-jgrpp-renamed" {} ''
    mkdir -p $out/bin $out/share/applications
    ln -s ${lib.getExe' pkgs.openttd-jgrpp "openttd"} $out/bin/openttd-jgrpp
    sed 's/^Exec=openttd$/Exec=openttd-jgrpp/' \
      ${pkgs.openttd-jgrpp}/share/applications/openttd.desktop \
      > $out/share/applications/openttd-jgrpp.desktop
  '';

  # DamnationX does not support Hellfire yet (upstream issue #4; its launcher
  # always passes --diablo), so DevilutionX stays for Hellfire saves (*.hsv),
  # exposed only through its own "DevilutionX Hellfire" launcher.
  devilutionxHellfire = pkgs.runCommand "devilutionx-hellfire" {} ''
    mkdir -p $out/bin $out/share/applications
    ln -s ${lib.getExe pkgs.devilutionx} $out/bin/devilutionx
    ln -s ${pkgs.devilutionx}/share/applications/devilutionx-hellfire.desktop $out/share/applications/
    ln -s ${pkgs.devilutionx}/share/icons $out/share/icons
  '';

  # VCMI mods (mod id -> source), from the vcmi-mod-* flake inputs via
  # gamesOverlay. Linked read-only from the store, so the launcher cannot
  # update them — `nix flake update` does.
  inherit (pkgs) vcmiMods;

  # VCMI mod presets (switchable in the launcher) and the mods each enables.
  # Two presets because the mods do not all combine:
  #  - tears-of-ashan conflicts with wake-of-gods and tides-of-war;
  #  - tears-of-ashan needs hota.heroes3datapatch, which conflicts with
  #    hd-edition (the mod gog-game-data builds from the Steam HD Edition).
  # A mod listed here but not installed is skipped by vcmi-config.
  vcmiPresets = pkgs.writeText "vcmi-presets.json" (builtins.toJSON {
    default.mods = ["vcmi-extras" "hota" "wake-of-gods" "tides-of-war" "new-pavilion" "hd-edition"];
    tears-of-ashan = {
      mods = ["vcmi-extras" "hota" "market-of-time" "new-old-spells-plus" "tears-of-ashan" "new-pavilion"];
      # tears-of-ashan hard-depends on hota, so hota stays on; but its menu
      # theme conflicts with hota's, and VCMI resolves that in hota's favour,
      # leaving the preset looking like plain HotA. Swap the menus.
      submods = {
        hota.mainmenu = false;
        tears-of-ashan.toa-ashan-menu = true;
      };
    };
  });

  # Patches VCMI's own (mutable) settings files: updates off, presets set up.
  vcmiConfig = pkgs.writeShellApplication {
    name = "vcmi-config";
    runtimeInputs = with pkgs; [coreutils jq];
    text = builtins.readFile ./vcmi-config.sh;
  };

  primaryHome = config.users.users.${primaryUsername}.home;

  # --- OpenMW (Morrowind) -------------------------------------------------
  # Mods come from a Modding-OpenMW.com curated list rather than a hand-made
  # one: those lists are maintained and load-order tested as a whole for the
  # current OpenMW release, which a hand-picked set of 600 mods could never
  # be. umo fetches them (Nexus Mods without Premium: one "Slow download"
  # click per file), momw-configurator turns the list into openmw.cfg and
  # runs its tools. Morrowind itself is unpacked from the GOG installer by
  # gog-game-data (import_morrowind).
  morrowindDir = "${primaryHome}/.local/share/morrowind";
  openmwModsDir = "${primaryHome}/Games/OpenMWMods";
  momwToolsPack = pkgs.callPackage ./momw-tools-pack.nix {};

  # Given to momw-configurator with --cfg. With every path filled in it skips
  # its interactive setup (command line flags alone do not), and as a store
  # file it cannot drift.
  momwConfiguratorCfg = (pkgs.formats.toml {}).generate "momw-configurator.toml" {
    FilePaths = {
      DeltaPluginExe = lib.getExe' momwToolsPack "delta_plugin";
      GoCoverifyExe = lib.getExe' momwToolsPack "gocoverify";
      LumenaireExe = lib.getExe' momwToolsPack "lumenaire";
      ValidatorExe = lib.getExe' momwToolsPack "openmw-validator";
      IniImporterExe = lib.getExe' pkgs.openmw "openmw-iniimporter";
      NavmeshtoolExe = lib.getExe' pkgs.openmw "openmw-navmeshtool";
      OpenmwExe = lib.getExe' pkgs.openmw "openmw";
      MorrowindDotIniPath = "${morrowindDir}/Morrowind.ini";
      MorrowindDataFiles = "${morrowindDir}/Data Files";
      ModBaseDir = openmwModsDir;
    };
  };

  # Free-account helper: opens many Nexus pages at once instead of umo's one
  # at a time, and as the nxm:// handler downloads each clicked file into
  # ~/Downloads (where umo picks it up) whenever umo itself is not running.
  momwBatch = pkgs.writeShellApplication {
    name = "momw-batch";
    runtimeInputs = with pkgs; [python3 curl xdg-utils xdg-user-dirs libnotify momwToolsPack];
    text = ''
      exec python3 ${./momw-batch.py} "$@"
    '';
  };

  openmwModlist = pkgs.writeShellApplication {
    name = "openmw-modlist";
    runtimeInputs = [momwToolsPack momwBatch pkgs.openmw pkgs.coreutils pkgs.xdg-utils pkgs.rsync];
    text =
      builtins.replaceStrings
      ["@modList@" "@modsDir@" "@morrowindDir@" "@configuratorCfg@" "@mirror@"]
      [cfg.openmw.modList openmwModsDir morrowindDir "${momwConfiguratorCfg}" openmwMirror]
      (builtins.readFile ./openmw-modlist.sh);
  };

  # Vanilla openmw.cfg as soon as Morrowind is imported, so OpenMW starts
  # without its wizard before the mod list is installed (run after
  # gog-game-data, below).
  openmwVanillaConfig = pkgs.writeShellApplication {
    name = "openmw-vanilla-config";
    runtimeInputs = [pkgs.openmw pkgs.coreutils pkgs.gnugrep];
    text =
      builtins.replaceStrings ["@morrowindDir@"] [morrowindDir]
      (builtins.readFile ./openmw-vanilla-config.sh);
  };

  # --- Daggerfall Unity ---------------------------------------------------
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
  openmwMirror = "${cfg.gogLibrary}/The Elder Scrolls III Morrowind GOTY Edition/mods";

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
      rsync -rt --ignore-existing "$mirror"/ "$cache"/
      status=0
      python3 ${./dfu-mods.py} "$@" || status=$?
      rsync -rt --ignore-existing "$cache"/ "$mirror"/ ||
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

  # --- Fallout, Arcanum, Gothic ---------------------------------------------
  # Community engines for the classic RPGs, each run from a game folder that
  # rpg-game-data builds out of the GOG installers, with the mods below laid
  # over it. Mods are only those the engines are documented to run.

  # Fallout 2 Restoration Project (BGforgeNet): restored cut content plus the
  # Unofficial Patch's fixes, NPC Armor, Party Orders. The community
  # fallout2-ce fork lists it as fully supported.
  rpuZip = pkgs.fetchurl {
    url = "https://github.com/BGforgeNet/Fallout2_Restoration_Project/releases/download/v2.4.34/rpu_v2.4.34.zip";
    sha256 = "0pi8f02bfa69pyzbygk3ncvvqqsnby0cyjz7h7kw8lx5034sky5q";
  };
  # Fallout Et Tu (rotators/Fo1in2): Fallout 1 on the Fallout 2 engine, with
  # its interface, fixes and QoL; fully supported by fallout2-ce from 2.0.
  etTuZip = pkgs.fetchurl {
    url = "https://github.com/rotators/Fo1in2/releases/download/v2.0.3911/Fallout1in2.zip";
    sha256 = "1vhqzhmwh03winas7d5yldxfgx0c45cwh883212qk7yvam5x843m";
  };

  # BGforgeNet's 44.1 kHz music (the Restoration Project already carries it
  # for Fallout 2), for Et Tu's Fallout 1 tracks.
  hqMusicZip = pkgs.fetchurl {
    url = "https://github.com/BGforgeNet/Fallout2-HQ-music/releases/download/v8.1/fallout_music_hq_v8.1.zip";
    sha256 = "0v06bpdpy7s24vy1a18pgydqs4cb3gn37zamyqp8r11v2b370sml";
  };
  # Et Tu's optional mini-mods to switch on (its defaults stay on). Left
  # off: InterfaceUpscaled (needs sfall's ExpandWorldMap, which fallout2-ce
  # lacks: it would crash), Robodog, new premades, character randomizer,
  # Fallout 1 barter formula, AI-voiced alternative Junktown endings, and
  # language packs.
  etTuMods = [
    "ShowLootWeight" # carry weight on loot/steal screens
    "fo1_footprints" # footprints in sand
    "fo1_v15_rework" # Vault 15 entrance closer to Fallout 2's
    "fo1_alternative_forcefields" # animated force fields
  ];

  # Arcanum content mods from Nexus (archives in the GOG library's Arcanum
  # mods/ folder), merged over the game after UAP; all data-only.
  # Not here: Companion Train Travel & Social Fixes and the Community Voice
  # Over volumes ship as Windows (Electron) installers that patch the game
  # at install time, and AI-upscaled cinematics (Arcanum CE plays no movies
  # on Linux).
  arcanumExtra = [
    "Arcanum Improved Description 13 *.zip" # item descriptions, keywords
    "Arcanum Crafting Manuals Cover-1-*.zip" # manual icons show their skill
    "Arcanum Player's Guide Book-19-*.7z" # readable player's guide
  ];

  # Arcanum CE's optional mods to turn on. Left off: Combat Rebalance
  # (preview), Encounter Variety (experimental draft), Initiative and
  # Awareness (untested in a game), Simultaneous Turns (changes turn-based
  # combat itself) and Starting Gold (an easy mode). Each is a `mod <id>=`
  # line in ~/.local/share/arcanum-ce/arcanum-ce.cfg, and all but Combat
  # Rebalance can be switched with any save.
  arcanumMods = [
    "called-shots" # aimed attacks panel for Arcanum's own called shots
    "real-time-pacing" # real-time actions take their turn-based time
    "followers" # alignment/level no longer drive followers away
    "better-shops" # schematics and specialist components actually stocked
    "brighter-lanterns"
    "large-sector-cache" # towns stay loaded when you come back
    "aptitude-balance" # technologists fairer against magick
    "praetors-guards" # restored: Dernholm's guards answer the call to arms
  ];

  # Gothic mods, from the archives kept in the GOG library's
  # "Gothic 2 Gold Edition/mods" folder (globs; newest match wins). Chosen by
  # what OpenGothic is reported to run: plain content mods, no Union/DX11.
  # Night of the Raven: Vurt's Gothic II Graphics Overhaul (Nexus 4, the most
  # endorsed Gothic II mod; ships its own world meshes) and its NPC faces.
  gothic2Mods = [
    "Vurt's Gothic II Graphics Overhaul-4-*.7z"
    "Photorealistic NPC Faces-4-*.7z"
  ];
  # L'Hiver Edition 1.3, Mikotsune's Polish translation (themodders.org),
  # the Gothic II overhaul OpenGothic is actively fixed for; with Vurt's G2
  # and CoM Overhaul (Nexus 91), his textures-only variant meant for use with
  # other mods, and its faces.
  lhiverLanguage = "pl";
  lhiverMods = [
    "G2_LH_Edit_v*_PL.zip"
    "Vurt's G2 and CoM Overhaul-91-*.7z"
    "NPC Faces for CoM and G2-91-*.7z"
  ];

  rpgGameData = pkgs.writeShellApplication {
    name = "rpg-game-data";
    runtimeInputs = with pkgs; [coreutils findutils gnugrep gnused gawk bash innoextract unzip p7zip xdg-user-dirs];
    text =
      builtins.replaceStrings
      ["@gogLibrary@" "@gothicLanguage@" "@gothic2Mods@" "@lhiverLanguage@" "@lhiverMods@" "@etTuMods@" "@arcanumExtra@" "@hqMusicZip@" "@rpuZip@" "@etTuZip@" "@arcanumSetup@" "@arcanumMods@"]
      [
        cfg.gogLibrary
        cfg.gothicLanguage
        (lib.escapeShellArgs gothic2Mods)
        lhiverLanguage
        (lib.escapeShellArgs lhiverMods)
        (lib.escapeShellArgs etTuMods)
        (lib.escapeShellArgs arcanumExtra)
        "${hqMusicZip}"
        "${rpuZip}"
        "${etTuZip}"
        "${pkgs.arcanum-ce}/share/arcanum-ce/setup.sh"
        (lib.concatStringsSep " " arcanumMods)
      ]
      (builtins.readFile ./rpg-game-data.sh);
  };

  # A launcher that runs `exec` from game folder `dir` (relative to the XDG
  # data dir), after `prepare`, with a menu entry.
  mkGameLauncher = {
    name,
    desktopName,
    comment,
    dir,
    exec,
    prepare ? "",
    icon ? "applications-games",
  }: let
    script = pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.coreutils];
      text = ''
        game_dir="''${XDG_DATA_HOME:-$HOME/.local/share}/${dir}"
        if [ ! -d "$game_dir" ]; then
          echo "${desktopName}: no game in $game_dir yet; it is built from the GOG" \
            "installer by: systemctl --user start rpg-game-data" >&2
          exit 1
        fi
        cd "$game_dir"
        ${prepare}
        exec ${exec} "$@"
      '';
    };
  in [
    script
    (pkgs.makeDesktopItem {
      inherit name desktopName comment icon;
      exec = name;
      categories = ["Game" "RolePlaying"];
    })
  ];

  # fallout2-ce reads ce.dat from the working directory; linked afresh on
  # every start so it follows the engine's updates.
  linkCeDat = ''ln -sfn ${pkgs.fallout2-ce}/share/fallout2-ce/ce.dat ce.dat'';

  rpgLaunchers = lib.flatten [
    (mkGameLauncher {
      name = "fallout-ce";
      desktopName = "Fallout CE";
      comment = "Fallout, vanilla, on Fallout Community Edition";
      dir = "fallout-ce";
      exec = lib.getExe pkgs.fallout-ce;
    })
    (mkGameLauncher {
      name = "fallout-et-tu";
      desktopName = "Fallout Et Tu";
      comment = "Fallout 1 on the Fallout 2 engine (Fallout 2 CE)";
      dir = "fallout2-ce/Fallout1in2";
      prepare = linkCeDat;
      exec = lib.getExe pkgs.fallout2-ce;
    })
    (mkGameLauncher {
      name = "fallout2";
      desktopName = "Fallout 2";
      comment = "Fallout 2 with the Restoration Project (Fallout 2 CE)";
      dir = "fallout2-ce";
      prepare = linkCeDat;
      exec = lib.getExe pkgs.fallout2-ce;
    })
    (mkGameLauncher {
      name = "arcanum";
      desktopName = "Arcanum";
      comment = "Arcanum: Of Steamworks and Magick Obscura, with UAP (Arcanum CE)";
      dir = "arcanum-ce";
      # Refresh the CE mods' data from the current release (setup.sh copied
      # them once), so updated mods take effect.
      prepare = ''
        rm -rf ce-mods
        cp -r --no-preserve=mode ${pkgs.arcanum-ce}/share/arcanum-ce/ce-mods ce-mods
      '';
      exec = lib.getExe' pkgs.arcanum-ce "arcanum-ce";
    })
    (mkGameLauncher {
      name = "gothic";
      desktopName = "Gothic (OpenGothic)";
      comment = "Gothic on the OpenGothic engine";
      dir = "gothic1";
      exec = ''${lib.getExe' pkgs.opengothic "Gothic2Notr"} -g1 -g "$game_dir"'';
    })
    (mkGameLauncher {
      name = "gothic2";
      desktopName = "Gothic II (OpenGothic)";
      comment = "Gothic II: Night of the Raven on the OpenGothic engine";
      dir = "gothic2";
      exec = ''${lib.getExe' pkgs.opengothic "Gothic2Notr"} -g2 -g "$game_dir"'';
    })
    (mkGameLauncher {
      name = "gothic2-lhiver";
      desktopName = "Gothic II: L'Hiver Edition (OpenGothic)";
      comment = "Gothic II overhauled by L'Hiver Edition (Polish), on OpenGothic";
      dir = "gothic2-lhiver";
      exec = ''${lib.getExe' pkgs.opengothic "Gothic2Notr"} -g2 -g "$game_dir"'';
    })
  ];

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
  options = {
    gaming = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable gaming features.";
      };
      engines.enable = mkOption {
        type = lib.types.bool;
        default = cfg.enable;
        defaultText = lib.literalExpression "config.gaming.enable";
        description = ''
          Game engines (OpenTTD, VCMI, DamnationX/DevilutionX, OpenTyrian, OpenSWOS) and
          the GOG data import that feeds them. Separate from `enable` so light
          hosts (the tablet) get these without Wine/Lutris/scx/gamemode.
        '';
      };
      gogLibrary = mkOption {
        type = lib.types.str;
        default = "/mnt/omv/Data/Games/GOG";
        description = "Directory of GOG offline installers (one folder per game) to import engine data from.";
      };
      gogRemote = {
        host = mkOption {
          type = lib.types.str;
          default = "root@10.10.1.13";
          description = "macOS only: SSH destination holding the GOG library (read with `gogRemote.dir`).";
        };
        dir = mkOption {
          type = lib.types.str;
          default = "/Data/Games/GOG";
          description = "macOS only: path of the GOG library on `gogRemote.host` (the desktop sees it as gogLibrary via sshfs).";
        };
      };
      openswosTeams = mkOption {
        type = lib.types.enum ["season" "96/97"];
        default = "season";
        description = ''
          Teams OpenSWOS plays with the GOG PC game installed: the season pack's
          (25/26) or the PC game's 96/97 ones, which online play is built around.
        '';
      };
      heroes3Language = mkOption {
        type = lib.types.enum ["en" "pl"];
        default = "en";
        description = "Which Heroes 3 Complete installer to feed VCMI.";
      };
      gothicLanguage = mkOption {
        type = lib.types.enum ["en" "pl"];
        default = "en";
        description = ''
          Which Gothic installers (GOG's windows/<language> folders) to feed
          OpenGothic; falls back to any other language in the library.
        '';
      };
      openmw.modList = mkOption {
        type = lib.types.str;
        default = "total-overhaul";
        description = ''
          Modding-OpenMW.com mod list `openmw-modlist` installs and configures
          (see `momw-configurator list`). Changing it needs a re-run.
        '';
      };
    };
  };
  config = mkMerge [
    # macOS: nixpkgs builds none of these games/launchers for Darwin, so they
    # come from Homebrew casks. nix-darwin only acts on homebrew.* once
    # homebrew.enable is set, so these lie dormant until then. JGRPP has no
    # cask (vanilla OpenTTD only), and the GOG data import below is NixOS-only
    # (it reads the NAS mount and writes Linux XDG paths).
    (lib.optionalAttrs isDarwin (mkMerge [
      (mkIf cfg.enable {
        homebrew.casks = ["steam" "heroic"];
      })
      (mkIf cfg.engines.enable {
        homebrew.casks = ["openttd" "vcmi" "devilutionx"];
        environment.systemPackages = [pkgs.innoextract gogGameDataMac];

        home-manager.users.${primaryUsername} = {
          # Import at login; skips games already imported and exits quietly
          # when omv isn't reachable (away from home), so it simply retries.
          # Re-run by hand with `gog-game-data`.
          launchd.agents.gog-game-data = {
            enable = true;
            config = {
              ProgramArguments = [(lib.getExe gogGameDataMac)];
              RunAtLoad = true;
              ProcessType = "Background";
              LowPriorityIO = true;
              StandardOutPath = "${config.users.users.${primaryUsername}.home}/Library/Logs/gog-game-data.log";
              StandardErrorPath = "${config.users.users.${primaryUsername}.home}/Library/Logs/gog-game-data.log";
            };
          };

          home.file =
            lib.mapAttrs' (id: src: lib.nameValuePair "Library/Application Support/vcmi/Mods/${id}" {source = src;})
            vcmiMods;

          home.activation.vcmiConfig = home-manager.lib.hm.dag.entryAfter ["linkGeneration"] ''
            run env ${macVcmiEnv} ${lib.getExe vcmiConfig} ${vcmiPresets}
          '';
        };
      })
    ]))

    (lib.optionalAttrs (!isDarwin) (mkIf cfg.enable {
      boot.kernelModules = ["ntsync"];

      # sched-ext userspace scheduler tuned for interactive/gaming latency:
      # LAVD (Latency-criticality Aware Virtual Deadline) prioritises the
      # wake-up chains games sit on over batch work. Needs CONFIG_SCHED_CLASS_EXT
      # (kernel ≥ 6.12 — gaming hosts run linuxPackages_latest). Reversible at
      # runtime with `systemctl stop scx` (falls back to EEVDF).
      services.scx = {
        enable = true;
        scheduler = "scx_lavd";
      };

      programs.gamemode = {
        enable = true;
        settings = {
          general.renice = 10;
          gpu = {
            apply_gpu_optimisations = "accept-responsibility";
            gpu_device = 0;
            amd_performance_level = "high";
          };
        };
      };

      programs.gamescope = {
        enable = true;
        capSysNice = true;
      };

      # Allow processes in the gamemode group to renice down to -10 (matches
      # general.renice above). Without this, gamemoded logs:
      #   "RLIMIT_NICE is <= 20, unable to use setpriority safely"
      security.pam.loginLimits = [
        {
          domain = "@gamemode";
          item = "nice";
          type = "-";
          value = "-10";
        }
      ];

      environment.systemPackages = with pkgs;
        [
          (lutris.override {
            extraPkgs = pkgs:
              with pkgs; [
                wineSynced
                winetricks
                dxvk
                vkd3d
                vkd3d-proton
                gamescope
                gamemode
                mangohud
                umu-launcher
                cabextract
                p7zip
                samba
                gst_all_1.gstreamer
                gst_all_1.gst-plugins-base
                gst_all_1.gst-plugins-good
                gst_all_1.gst-plugins-bad
                gst_all_1.gst-libav
              ];
          })
          heroic
          protontricks
          protonplus
          winetricks
          umu-launcher
          wineSynced

          # Morrowind: OpenMW 0.51 plus the Modding-OpenMW.com tooling;
          # `openmw-modlist` installs and configures the mod list.
          openmw
          momwToolsPack
          openmwModlist
          # Daggerfall: `daggerfall-unity` runs the game with the mods
          # `dfu-mods sync` has installed.
          daggerfallUnity
          daggerfallUnityDesktop
          dfuMods
          # Fallout, Fallout Et Tu, Fallout 2, Arcanum, Gothic 1/2: launchers
          # for the folders rpg-game-data builds (manual re-run: rpg-game-data).
          rpgGameData
        ]
        ++ rpgLaunchers;

      home-manager.users.${primaryUsername} = {
        # Like gog-game-data: builds each game folder once, skips games whose
        # installer is not in the library yet, and retries on the next login
        # when the NAS is away. `systemctl --user start rpg-game-data` re-runs
        # it after adding an installer (or UAP2.0.2.exe for Arcanum).
        systemd.user.services.rpg-game-data = {
          Unit.Description = "Build Fallout, Arcanum and Gothic game folders from the GOG installers";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe rpgGameData;
            TimeoutStartSec = "1h";
          };
          Install.WantedBy = ["default.target"];
        };

        # Without Nexus Premium, each file comes through the nxm:// link the
        # website's "Slow download" button opens. momw-batch passes it to a
        # running umo, or downloads it itself for `openmw-modlist --batch`.
        # mimeapps.list is owned by home-manager, so umo's own `xdg-mime
        # default` registration cannot stick and the handler is declared here.
        xdg.desktopEntries.umo-nxm = {
          name = "umo NXM/MOMW link handler";
          exec = "${lib.getExe momwBatch} nxm %u";
          noDisplay = true;
          terminal = false;
          mimeType = ["x-scheme-handler/nxm" "x-scheme-handler/momw"];
        };
        xdg.mimeApps.defaultApplications = {
          "x-scheme-handler/nxm" = "umo-nxm.desktop";
          "x-scheme-handler/momw" = "umo-nxm.desktop";
        };
      };
    }))
    (lib.optionalAttrs (!isDarwin) (mkIf cfg.engines.enable {
      environment.systemPackages = with pkgs; [
        # nixpkgs bundles OpenGFX/OpenSFX/OpenMSX base sets with both
        openttd
        openttdJgrpp
        # Open-source engines; game data comes from the GOG installers.
        vcmi # Heroes 3 (RoE+AB+SoD data imported by gog-game-data below)
        # Diablo in DamnationX, Hellfire in DevilutionX; both read the data
        # imported by gog-game-data below and share one save folder (the Mac
        # uses DevilutionX for both)
        (callPackage ./damnationx.nix {})
        devilutionxHellfire
        innoextract # unpack GOG setup_*.exe for the above
        gogGameData # manual re-run: gog-game-data
        opentyrian2000-engaged
        openswos # SWOS 96/97 engine, 25/26 season data built in
        openswosData # manual re-run: openswos-data
        swos-scout # career scouting report (github:Dinth/swos-scout)
      ];

      # Import the GOG data once per user. The script skips games already
      # imported and exits cleanly when the NAS is unreachable, so it just
      # retries on the next login. No RemainAfterExit: `systemctl --user start
      # gog-game-data` re-runs it after dropping a new installer on the NAS.
      home-manager.users.${primaryUsername} = {
        systemd.user.services.gog-game-data = {
          Unit.Description = "Import GOG/Steam game data for DamnationX, VCMI and OpenMW";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe gogGameData;
            ExecStartPost =
              [
                # Enable a freshly imported hd-edition mod without waiting for a rebuild.
                "${lib.getExe vcmiConfig} ${vcmiPresets}"
              ]
              # Morrowind is only imported on full gaming hosts.
              ++ lib.optional cfg.enable (lib.getExe openmwVanillaConfig);
            TimeoutStartSec = "30min";
          };
          Install.WantedBy = ["default.target"];
        };

        # PC extras for OpenSWOS from the GOG installer on the NAS; like
        # gog-game-data, retries on the next login when the NAS is away.
        systemd.user.services.openswos-data = {
          Unit.Description = "Build OpenSWOS game data from the season pack and the GOG PC game";
          Service = {
            Type = "oneshot";
            ExecStart = lib.getExe openswosData;
            TimeoutStartSec = "30min";
          };
          Install.WantedBy = ["default.target"];
        };

        # ~/.local/share/vcmi/Mods/<id> -> store.
        xdg.dataFile =
          lib.mapAttrs' (id: src: lib.nameValuePair "vcmi/Mods/${id}" {source = src;})
          vcmiMods;

        # settings.json and modSettings.json are rewritten by VCMI, so they are
        # patched in place instead of being replaced with store symlinks.
        # After linkGeneration so the Mods/ links above already exist: only
        # installed mods get enabled.
        home.activation.vcmiConfig = home-manager.lib.hm.dag.entryAfter ["linkGeneration"] ''
          run ${lib.getExe vcmiConfig} ${vcmiPresets}
        '';
      };
    }))
  ];
}
