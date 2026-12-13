{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf getExe;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
  # Directories no search wants to descend into. They live in fd's and
  # ripgrep's own config (below), so a plain `fd` or `rg` typed at the prompt
  # or run by an agent skips them as well, not only the fzf pickers. ripgrep
  # gets the subset that is never source: dist/ and build/ can be real
  # project directories, and `rg` on its own already honours .gitignore.
  neverSearched = [".git" "node_modules" "__pycache__" ".venv"];
  buildOutputs = ["dist" "build" ".next" ".nuxt"];
  # .env stays fzf-only: the pickers preview files, and that is where a
  # secrets file should not pop up; `fd .env` on purpose should still work.
  fdSearch = "${getExe pkgs.fd} --hidden -E .env";
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {config, ...}: {
      # Config only; both binaries come from cli.nix.
      programs.fd = {
        enable = true;
        package = null;
        ignores = map (d: "${d}/") (neverSearched ++ buildOutputs);
      };
      programs.ripgrep = {
        enable = true;
        package = null;
        arguments = map (d: "--glob=!${d}/") neverSearched;
      };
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
