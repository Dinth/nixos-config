{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf getExe;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {config, ...}: {
      # flavor inherits the global catppuccin.flavor (set from theme.flavor).
      # The port has no accent since catppuccin/nix 26.11 (it now ships the
      # upstream FZF_DEFAULT_OPTS_FILE, which has none).
      catppuccin.fzf.enable = true;
      programs.fzf = {
        enable = true;
        enableZshIntegration = true;
        # On by default through home.shell, though no host runs nushell; on the
        # Mac (nixpkgs 26.05) it also trips Home Manager 26.11's fzf >= 0.73
        # assertion for the nushell integration.
        enableNushellIntegration = false;
        defaultCommand = "${getExe pkgs.fd} --type f --hidden -E .git -E node_modules -E __pycache__ -E .venv -E .env -E dist -E build -E .next -E .nuxt";
        defaultOptions = [
          "--height 40%"
          "--border"
          "--multi"
          "--bind=ctrl-a:select-all,ctrl-d:deselect-all"
        ];
      };
    };
  };
}
