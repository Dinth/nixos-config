{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.discord;
  primaryUsername = config.primaryUser.name;
in {
  options.discord = {
    enable = mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install the Discord desktop client for the primary user.";
    };
  };

  config = mkIf cfg.enable {
    # Discord 1.0.171 replaced its JS module updater: it no longer looks for
    # modules in ~/.config/discord/<version>/modules (where the nixpkgs wrapper
    # still stages them), so with updates disabled it finds none and dies on
    # start with "Cannot find module 'discord_desktop_core'". The new updater
    # reads `localModulesRoot` (and `disableUpdater`) from
    # resources/build_info.json instead. nixpkgs master fixed this in 6199c76f81
    # (2026-12-02), but the fix is not on nixos-26.11, where 1.0.171 landed on
    # 2026-11-29. This applies the same build_info.json patch to the unwrapped
    # package inside the FHS wrapper. It does nothing once nixpkgs ships the
    # fix, because the patch checks for the key first. Delete this overlay then.
    nixpkgs.overlays = [
      (final: prev: {
        discord = prev.discord.override {
          unwrappedDiscord = prev.discord.unwrappedDiscord.overrideAttrs (old: {
            nativeBuildInputs = (old.nativeBuildInputs or []) ++ [final.jq];
            postInstall =
              (old.postInstall or "")
              + ''
                for app in $out/opt/*/; do
                  info="$app/resources/build_info.json"
                  if ! jq -e 'has("localModulesRoot")' "$info" >/dev/null; then
                    jq --arg root "''${app}modules" \
                      '. + { disableUpdater: true, localModulesRoot: $root }' \
                      "$info" > build_info.json
                    install -m444 build_info.json "$info"
                  fi
                done
              '';
          });
        };
      })
    ];

    home-manager.users.${primaryUsername}.home.packages = [pkgs.discord];
  };
}
