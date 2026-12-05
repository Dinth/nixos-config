# VCMI — open-source Heroes of Might and Magic 3 engine. The original
# RoE+AB+SoD data is imported by gog-game-data, the mods are pinned as flake
# inputs, and both are switched on through VCMI's own settings files.
{
  config,
  lib,
  pkgs,
  home-manager,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming.engines;
  primaryUsername = config.primaryUser.name;

  # VCMI mods (mod id -> source), from the vcmi-mod-* flake inputs via
  # gamesOverlay. Linked read-only from the store, so the launcher cannot
  # update them — `nix flake update` does.
  inherit (pkgs) vcmiMods;

  # VCMI mod presets (switchable in the launcher) and the mods each enables.
  # Two presets because the mods do not all combine:
  #  - tears-of-ashan conflicts with wake-of-gods and tides-of-war;
  #  - tears-of-ashan needs hota.heroes3datapatch, which conflicts with
  #    hd-edition (the mod ./hd-edition.sh builds from the Steam HD Edition).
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

  # macOS: VCMI hardcodes ~/Library/Application Support/vcmi, with config/
  # inside it, where vcmi-config would otherwise use the XDG directories.
  macVcmiDir = "$HOME/Library/Application Support/vcmi";
  vcmiEnv = lib.optionalString isDarwin "env VCMI_DATA_DIR=\"${macVcmiDir}\" VCMI_CONFIG_DIR=\"${macVcmiDir}/config\" ";
  applyVcmiConfig = "${vcmiEnv}${lib.getExe vcmiConfig} ${vcmiPresets}";

  # Turns a Steam install of Heroes 3 HD Edition into VCMI's "hd-edition" mod.
  hdEdition = pkgs.writeShellApplication {
    name = "vcmi-hd-edition";
    runtimeInputs = with pkgs; [coreutils jq];
    text = builtins.readFile ./hd-edition.sh;
  };
in {
  options.gaming.engines.vcmi = {
    enable = mkOption {
      type = lib.types.bool;
      default = true;
      description = "VCMI (Heroes of Might and Magic 3) with its pinned mods and presets. Needs `gaming.engines.enable`.";
    };
    language = mkOption {
      type = lib.types.enum ["en" "pl"];
      default = "en";
      description = "Which Heroes 3 Complete installer to feed VCMI.";
    };
  };

  config = mkIf (cfg.enable && cfg.vcmi.enable) (mkMerge [
    {
      # Heroes of Might and Magic 3 Complete (RoE + AB + SoD): VCMI wants the
      # original Data, Maps and Mp3 directories under its user data dir.
      gaming.engines.gogImports.heroes3 = {
        folder = "Heroes of Might and Magic® 3 Complete/windows/${cfg.vcmi.language}";
        installer = "setup_heroes*.exe";
        include = ["Data" "Maps" "Mp3"];
        dest = "vcmi";
        markers = ["Data/h3bitmap.lod"];
      };

      # The HD Edition comes from Steam, not the NAS. vcmi-config runs after
      # it so that a freshly built hd-edition mod is enabled without waiting
      # for a rebuild.
      gaming.engines.extraImportCommands = ''
        ${lib.getExe hdEdition}
        ${applyVcmiConfig}
      '';

      # settings.json and modSettings.json are rewritten by VCMI, so they are
      # patched in place instead of being replaced with store symlinks.
      # After linkGeneration so the Mods/ links below already exist: only
      # installed mods get enabled.
      home-manager.users.${primaryUsername}.home.activation.vcmiConfig = home-manager.lib.hm.dag.entryAfter ["linkGeneration"] ''
        run ${applyVcmiConfig}
      '';
    }
    # macOS: nixpkgs does not build VCMI for Darwin, so it comes from a
    # Homebrew cask, dormant until homebrew.enable is set.
    (lib.optionalAttrs isDarwin {
      homebrew.casks = ["vcmi"];
      home-manager.users.${primaryUsername}.home.file =
        lib.mapAttrs' (id: src: lib.nameValuePair "Library/Application Support/vcmi/Mods/${id}" {source = src;})
        vcmiMods;
    })
    (lib.optionalAttrs (!isDarwin) {
      environment.systemPackages = [pkgs.vcmi];
      # ~/.local/share/vcmi/Mods/<id> -> store.
      home-manager.users.${primaryUsername}.xdg.dataFile =
        lib.mapAttrs' (id: src: lib.nameValuePair "vcmi/Mods/${id}" {source = src;})
        vcmiMods;
    })
  ]);
}
