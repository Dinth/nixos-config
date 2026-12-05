# OpenMW (Morrowind). Mods come from a Modding-OpenMW.com curated list rather
# than a hand-made one: those lists are maintained and load-order tested as a
# whole for the current OpenMW release, which a hand-picked set of 600 mods
# could never be. umo fetches them (Nexus Mods without Premium: one "Slow
# download" click per file), momw-configurator turns the list into openmw.cfg
# and runs its tools. Morrowind itself is unpacked from the GOG installer by
# gog-game-data (the gogImports entry below).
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
  primaryHome = config.users.users.${primaryUsername}.home;

  # Nexus archives are mirrored on the NAS (both ways, never deleting): a
  # fresh install restores them instead of needing a click per file again
  # (free account) or the API (Premium).
  openmwMirror = "${cfg.gogLibrary}/The Elder Scrolls III Morrowind GOTY Edition/mods";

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
in {
  options.gaming.engines.openmw = {
    enable = mkOption {
      type = lib.types.bool;
      default = config.gaming.enable;
      defaultText = lib.literalExpression "config.gaming.enable";
      description = "OpenMW (Morrowind) with the Modding-OpenMW.com tooling (Linux only). Needs `gaming.engines.enable`.";
    };
    modList = mkOption {
      type = lib.types.str;
      default = "total-overhaul";
      description = ''
        Modding-OpenMW.com mod list `openmw-modlist` installs and configures
        (see `momw-configurator list`). Changing it needs a re-run.
      '';
    };
  };

  config = lib.optionalAttrs (!isDarwin) (mkIf (cfg.enable && cfg.openmw.enable) {
    environment.systemPackages = [
      # OpenMW 0.51 plus the Modding-OpenMW.com tooling; `openmw-modlist`
      # installs and configures the mod list.
      pkgs.openmw
      momwToolsPack
      openmwModlist
    ];

    # The Elder Scrolls III: Morrowind GOTY. Only Data Files (the ESMs and
    # BSAs of all three games) and Morrowind.ini are needed: the MOMW
    # Configurator runs openmw-iniimporter on the ini and points openmw.cfg at
    # Data Files. The library folder name is not known in advance (GOG strips
    # the colon and trademark sign differently per title), so the whole
    # library is searched three levels down, which covers <title>/windows/.
    gaming.engines.gogImports.morrowind = {
      folder = ".";
      depth = 3;
      installer = "setup_the_elder_scrolls_iii_morrowind*.exe";
      include = ["Data Files" "Morrowind.ini"];
      dest = "morrowind";
      markers = ["Data Files/Morrowind.esm"];
    };

    # Once Morrowind is imported, so OpenMW starts without its wizard before
    # the mod list is installed.
    gaming.engines.postImportCommands = ''
      ${lib.getExe openmwVanillaConfig}
    '';

    home-manager.users.${primaryUsername} = {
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
  });
}
