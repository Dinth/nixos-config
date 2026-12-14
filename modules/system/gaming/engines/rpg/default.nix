# Fallout, Fallout 2, Arcanum and Gothic 1/2 on their community engines
# (Fallout CE, the fallout2-ce fork, Arcanum CE, OpenGothic). Each runs from a
# game folder that rpg-game-data builds out of the GOG installers, with the
# mods below laid over it. Mods are only those the engines are documented to
# run.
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
  primaryUsername = config.primaryUser.name;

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
        cfg.rpg.gothicLanguage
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
in {
  options.gaming.engines.rpg = {
    enable = mkOption {
      type = lib.types.bool;
      default = config.gaming.enable;
      defaultText = lib.literalExpression "config.gaming.enable";
      description = "Fallout, Fallout 2, Arcanum and Gothic 1/2 on their community engines (Linux only). Needs `gaming.engines.enable`.";
    };
    gothicLanguage = mkOption {
      type = lib.types.enum ["en" "pl"];
      default = "en";
      description = ''
        Which Gothic installers (GOG's windows/<language> folders) to feed
        OpenGothic; falls back to any other language in the library.
      '';
    };
  };

  config = lib.optionalAttrs (!isDarwin) (mkIf (cfg.enable && cfg.rpg.enable) {
    # Fallout, Fallout Et Tu, Fallout 2, Arcanum, Gothic 1/2: launchers for
    # the folders rpg-game-data builds (manual re-run: rpg-game-data).
    environment.systemPackages = [rpgGameData] ++ rpgLaunchers;

    # Like gog-game-data: builds each game folder once, skips games whose
    # installer is not in the library yet, and retries on the next login
    # when the NAS is away. `systemctl --user start rpg-game-data` re-runs
    # it after adding an installer (or UAP2.0.2.exe for Arcanum).
    home-manager.users.${primaryUsername}.systemd.user.services.rpg-game-data = {
      Unit.Description = "Build Fallout, Arcanum and Gothic game folders from the GOG installers";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe rpgGameData;
        TimeoutStartSec = "1h";
        # Login-time background work: stay behind whatever the user starts.
        Nice = 19;
        IOSchedulingClass = "idle";
      };
      Install.WantedBy = ["default.target"];
    };
  });
}
