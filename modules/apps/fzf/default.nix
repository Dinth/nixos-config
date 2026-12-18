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
      # flavor inherits the global catppuccin.flavor (set from theme.flavor).
      # The port has no accent since catppuccin/nix 26.11 (it now ships the
      # upstream FZF_DEFAULT_OPTS_FILE, which has none).
      catppuccin.fzf.enable = true;
      programs.fzf = {
        enable = true;
        enableZshIntegration = true;
        # On by default through home.shell, though no host runs nushell.
        enableNushellIntegration = false;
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
        fileWidget.command = "${fdSearch} --type f";
        fileWidget.options = [
          "--height 70%"
          "--preview '${getExe pkgs.bat} --color=always --style=numbers --line-range=:300 {}'"
        ];
        # Alt+C (cd into a directory): directories only, previewed as a
        # two-level tree.
        changeDirWidget.command = "${fdSearch} --type d";
        changeDirWidget.options = [
          "--height 70%"
          "--preview '${getExe pkgs.eza} --tree --level=2 --color=always --icons=always --group-directories-first {} | head -200'"
        ];
      };
      # fzf-git: inside a repository, Ctrl+G and a second key pick git objects
      # with fzf (previewed) and put them on the command line. Ctrl+G B
      # branches, H commit hashes, T tags, F changed files, S stashes,
      # R remotes, L reflog, W worktrees, E any ref; Ctrl+G ? lists them.
      programs.zsh.initContent = ''
        source ${pkgs.fzf-git-sh}/share/fzf-git-sh/fzf-git.sh
      '';
    };
  };
}
