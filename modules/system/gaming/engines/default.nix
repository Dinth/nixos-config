# Open-source engines for games whose data comes from the originals. Each
# engine has its own module next to this one (packages, launchers, settings
# and a `gaming.engines.<name>.enable` toggle); this one holds what they
# share: the master toggle and the import of game data from the GOG offline
# installers on the NAS.
#
# Adding an engine: a new module here, listed in `imports` below, that
# installs the package and, if the engine needs the original game's files,
# declares them in `gaming.engines.gogImports.<name>` (see ./diablo for one).
# Data that needs more than unpacking keeps its own script: ./vcmi and
# ./openmw add steps through `postImportCommands`, ./openswos and ./rpg have
# their own services.
#
# The lighter engines default to on wherever `gaming.engines.enable` is (the
# tablet included); ./openmw, ./daggerfall and ./rpg default to
# `gaming.enable`, so only full gaming hosts get them.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming.engines;
  primaryUsername = config.primaryUser.name;

  # One entry of gaming.engines.gogImports.
  gogImportType = lib.types.submodule {
    options = {
      folder = mkOption {
        type = lib.types.str;
        example = "Diablo + Hellfire/windows";
        description = "Directory holding the installer, relative to `gogLibrary`.";
      };
      depth = mkOption {
        type = lib.types.ints.positive;
        default = 1;
        description = ''
          How many levels below `folder` to look for the installer. More than
          1 is for a game whose library folder name is not known in advance:
          `folder = "."` with `depth = 3` finds `<title>/windows/<installer>`.
        '';
      };
      installer = mkOption {
        type = lib.types.str;
        example = "setup_diablo*.exe";
        description = "Glob for the installer's file name; the newest match is used.";
      };
      include = mkOption {
        type = lib.types.nonEmptyListOf lib.types.str;
        example = ["DIABDAT.MPQ" "hellfire/hellfire.mpq"];
        description = ''
          Files and directories to take from the installer. Each one lands
          directly in `dest` under its own name (`hellfire/hellfire.mpq`
          becomes `<dest>/hellfire.mpq`); a directory the engine has already
          created there is merged into.
        '';
      };
      dest = mkOption {
        type = lib.types.str;
        example = "diasurgical/devilution";
        description = "The engine's data directory, relative to `$XDG_DATA_HOME`.";
      };
      markers = mkOption {
        type = lib.types.nonEmptyListOf lib.types.str;
        example = ["DIABDAT.MPQ"];
        description = ''
          Paths under `dest` that show the data is in place: the import is
          skipped once all of them exist. The file name is matched
          case-insensitively.
        '';
      };
      lowercase = mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Lower-case every name taken from the installer, for an engine that
          only finds its files spelled that way (Arx Libertatis).
        '';
      };
      seed = mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = ''
          Files to write after a fresh import (path under `dest` -> contents)
          unless they already exist. For settings the game owns afterwards.
        '';
      };
    };
  };

  # Unpacks what the engine modules declare in gogImports from the GOG
  # installers on the NAS into the per-user data dirs the engines read.
  gogManifest = pkgs.writeText "gog-imports.json" (builtins.toJSON cfg.gogImports);
  gogImport = pkgs.writeShellApplication {
    name = "gog-import";
    runtimeInputs = with pkgs; [coreutils findutils innoextract jq];
    text =
      builtins.replaceStrings
      ["@gogLibrary@" "@manifest@"]
      [cfg.gogLibrary "${gogManifest}"]
      (builtins.readFile ./gog-game-data.sh);
  };

  # macOS: the NAS is read over SSH (no sshfs without a kernel extension) and
  # the games keep their data in Application Support (DevilutionX via
  # SDL_GetPrefPath, VCMI hardcodes it). Same key + passphrase secret as the
  # desktop's sshfs mount of omv; the passphrase is fed through SSH_ASKPASS.
  gogAskpass = pkgs.writeShellScript "gog-ssh-askpass" ''
    exec ${pkgs.coreutils}/bin/cat ${config.age.secrets.id-ed25519-passphrase.path}
  '';
  importEnv = lib.optionalString isDarwin ''
    export XDG_DATA_HOME="$HOME/Library/Application Support"
    export GOG_REMOTE=${lib.escapeShellArg cfg.gogRemote.host}
    export GOG_DIR=${lib.escapeShellArg cfg.gogRemote.dir}
    export SSH_ASKPASS=${gogAskpass} SSH_ASKPASS_REQUIRE=force
    export GOG_SSH="/usr/bin/ssh -i ${config.age.secrets.id-ed25519.path} -o IdentitiesOnly=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new"
  '';

  # What the login job and the `gog-game-data` command run: the GOG imports,
  # then the engines' own steps. gog-import also succeeds when the NAS is
  # away, so those steps still run then. Every step runs even when an earlier
  # one failed (each engine's step is independent of the others); a failure
  # is logged and makes the whole run exit non-zero at the end.
  postImportSteps = lib.filter (l: builtins.match "[[:space:]]*" l == null) (lib.splitString "\n" cfg.postImportCommands);
  gogGameData = pkgs.writeShellScriptBin "gog-game-data" ''
    set -euo pipefail
    ${importEnv}
    status=0
    ${lib.getExe gogImport} || { echo "gog-game-data: GOG import failed" >&2; status=1; }
    ${lib.concatMapStrings (step: ''
        ${step} || { echo ${lib.escapeShellArg "gog-game-data: step failed: ${step}"} >&2; status=1; }
      '')
      postImportSteps}
    exit "$status"
  '';
in {
  imports = [
    ./arx-libertatis.nix
    ./corsixth.nix
    ./daggerfall
    ./diablo
    ./fheroes2.nix
    ./openmw
    ./openswos
    ./opentyrian
    ./openttd.nix
    ./openxcom3d
    ./rpg
    ./uzdoom.nix
    ./vcmi
  ];

  options.gaming.engines = {
    enable = mkOption {
      type = lib.types.bool;
      default = config.gaming.enable;
      defaultText = lib.literalExpression "config.gaming.enable";
      description = ''
        Game engines (OpenTTD, VCMI, DamnationX/DevilutionX, OpenTyrian, OpenSWOS, CorsixTH,
        fheroes2) and
        the GOG data import that feeds them. Separate from `gaming.enable` so light
        hosts (the tablet) get these without Wine/Lutris/scx/gamemode. Each
        engine also has its own `gaming.engines.<name>.enable`: on by default
        for those, and following `gaming.enable` for the heavier ones (OpenMW,
        Daggerfall Unity, the Fallout/Arcanum/Gothic engines, Arx Libertatis,
        OpenXcom3D, UZDoom).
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
        default = "root@${config.homeNetwork.hosts.omv}";
        defaultText = "root@<homeNetwork.hosts.omv>";
        description = "macOS only: SSH destination holding the GOG library (read with `gogRemote.dir`).";
      };
      dir = mkOption {
        type = lib.types.str;
        default = "/Data/Games/GOG";
        description = "macOS only: path of the GOG library on `gogRemote.host` (the desktop sees it as gogLibrary via sshfs).";
      };
    };
    gogImports = mkOption {
      type = lib.types.attrsOf gogImportType;
      default = {};
      description = ''
        Game data `gog-game-data` unpacks from the GOG offline installers
        under `gogLibrary`, keyed by the name used in its log lines. Each
        engine module declares its own.
      '';
    };
    postImportCommands = mkOption {
      type = lib.types.lines;
      default = "";
      internal = true;
      description = ''
        Shell commands `gog-game-data` runs after the GOG imports, also when
        the NAS was away. For engine modules that set a game up once its data
        is there, or bring data in from somewhere other than the NAS.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      environment.systemPackages = [
        pkgs.innoextract # unpack a GOG setup_*.exe by hand
        gogGameData # manual re-run: gog-game-data
      ];
    }
    (lib.optionalAttrs isDarwin {
      # Import at login; skips games already imported and exits quietly
      # when omv isn't reachable (away from home), so it simply retries.
      # Re-run by hand with `gog-game-data`.
      home-manager.users.${primaryUsername}.launchd.agents.gog-game-data = {
        enable = true;
        config = {
          ProgramArguments = [(lib.getExe gogGameData)];
          RunAtLoad = true;
          ProcessType = "Background";
          LowPriorityIO = true;
          StandardOutPath = "${config.users.users.${primaryUsername}.home}/Library/Logs/gog-game-data.log";
          StandardErrorPath = "${config.users.users.${primaryUsername}.home}/Library/Logs/gog-game-data.log";
        };
      };
    })
    (lib.optionalAttrs (!isDarwin) {
      # Import the game data once per user. The script skips games already
      # imported and exits cleanly when the NAS is unreachable, so it just
      # retries on the next login. No RemainAfterExit: `systemctl --user start
      # gog-game-data` re-runs it after dropping a new installer on the NAS.
      home-manager.users.${primaryUsername}.systemd.user.services.gog-game-data = {
        Unit.Description = "Import GOG/Steam game data for DamnationX, VCMI and OpenMW";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe gogGameData;
          TimeoutStartSec = "30min";
          # Login-time background work: stay behind whatever the user starts.
          Nice = 19;
          IOSchedulingClass = "idle";
        };
        Install.WantedBy = ["default.target"];
      };
    })
  ]);
}
