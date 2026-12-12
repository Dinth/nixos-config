{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf getExe;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
  # One exclude list for every fd-backed fzf source below.
  fdSearch = "${getExe pkgs.fd} --hidden -E .git -E node_modules -E __pycache__ -E .venv -E .env -E dist -E build -E .next -E .nuxt";
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {config, ...}: {
      catppuccin.fzf = {
        enable = true;
        # flavor inherits the global catppuccin.flavor (set from theme.flavor).
        accent = "mauve";
      };
      programs.fzf = {
        enable = true;
        enableZshIntegration = true;
        defaultCommand = "${fdSearch} --type f";
        defaultOptions = [
          "--height 40%"
          "--border"
          "--multi"
          "--bind=ctrl-a:select-all,ctrl-d:deselect-all"
        ];
        # Ctrl+T (insert a file path): same file list as plain fzf instead of
        # fzf's own walker, with the file shown by bat. Taller than the 40%
        # default so the preview has room. No "$" in these strings: they end
        # up double-quoted in the session variables file.
        fileWidgetCommand = "${fdSearch} --type f";
        fileWidgetOptions = [
          "--height 70%"
          "--preview '${getExe pkgs.bat} --color=always --style=numbers --line-range=:300 {}'"
        ];
        # Alt+C (cd into a directory): directories only, previewed as a
        # two-level tree.
        changeDirWidgetCommand = "${fdSearch} --type d";
        changeDirWidgetOptions = [
          "--height 70%"
          "--preview '${getExe pkgs.eza} --tree --level=2 --color=always --icons=always --group-directories-first {} | head -200'"
        ];
      };
    };
  };
}
