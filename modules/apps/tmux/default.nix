# tmux: terminal sessions that outlive the window and the SSH connection.
# Start a long job in one (`tmux`), detach with Ctrl-b d, and pick it up
# later, from any machine, with `tmux attach`. Windows and split panes come
# with it. The prefix stays Ctrl-b, which neither mc nor neovim needs.
#
# On the server an interactive SSH login goes straight into the "main"
# session (see the zsh snippet at the bottom), and sessions are saved every
# 15 minutes and restored when tmux next starts, so they also outlive a
# reboot.
{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {
      catppuccin.tmux = {
        enable = true;
        # The host on the right of the status line, so a tmux on the server
        # inside a tmux on the desktop can be told apart. Set before the theme
        # loads (the #{E:...} parts are expanded when the line is drawn), and
        # before continuum, which appends its save hook to status-right.
        extraConfig = ''
          set -g status-right-length 100
          set -g status-right "#{E:@catppuccin_status_host}#{E:@catppuccin_status_session}"
        '';
      };
      programs.tmux = {
        enable = true;
        terminal = "tmux-256color";
        mouse = true;
        historyLimit = 50000;
        # The default 500 ms wait after Escape makes neovim and mc feel stuck.
        escapeTime = 10;
        baseIndex = 1;
        clock24 = true;
        focusEvents = true;
        # resurrect saves and restores windows, panes, their directories and
        # a short list of programs (nvim, less, man, ...); continuum runs
        # the save every 15 minutes and the restore when the tmux server
        # starts. mkAfter because continuum does its saving from a hook it
        # appends to status-right when it loads, so it has to load after the
        # catppuccin theme, which sets the status line.
        plugins = lib.mkAfter (with pkgs.tmuxPlugins; [
          # prefix Tab: pick any path, URL or word visible in the pane with
          # fzf and insert or copy it.
          extrakto
          {
            plugin = resurrect;
            # nvim from Home Manager runs as a store path with --cmd/-u
            # arguments, so resurrect's default "nvim" entry does not match it,
            # and restoring that exact command would point at a store path
            # that may have been collected. ~ matches nvim anywhere in the
            # command line; ->nvim restores it as plain `nvim`.
            # Pane contents: what was on screen in each pane, scrollback
            # included, is saved too and put back on restore, so a restored
            # session shows where things were left instead of empty prompts.
            extraConfig = ''
              set -g @resurrect-processes '"~nvim->nvim"'
              set -g @resurrect-capture-pane-contents 'on'
            '';
          }
          {
            plugin = continuum;
            extraConfig = ''
              set -g @continuum-restore 'on'
              set -g @continuum-save-interval '15'
            '';
          }
        ]);
        extraConfig = ''
          # True colour through to the outer terminal.
          set -ag terminal-overrides ",*:RGB"
          # Closing a window renumbers the ones after it.
          set -g renumber-windows on
          # Text copied inside tmux reaches the local clipboard, also from a
          # session on another machine (OSC 52).
          set -g set-clipboard on
          # New windows and panes open in the current pane's directory.
          bind c new-window -c "#{pane_current_path}"
          bind '"' split-window -v -c "#{pane_current_path}"
          bind % split-window -h -c "#{pane_current_path}"
          # prefix g: lazygit for the current pane's repository in a popup
          # over the window; quitting lazygit closes it.
          bind g display-popup -E -w 90% -h 90% -d "#{pane_current_path}" ${lib.getExe pkgs.lazygit}
          # vi keys in copy mode (prefix [): v starts a selection, Ctrl-v
          # switches it to a rectangle, y copies and leaves. Set here rather
          # than with keyMode = "vi", which would also put the tmux command
          # prompt on vi keys.
          setw -g mode-keys vi
          bind -T copy-mode-vi v send-keys -X begin-selection
          bind -T copy-mode-vi C-v send-keys -X rectangle-toggle
          bind -T copy-mode-vi y send-keys -X copy-selection-and-cancel
          # Pass modified keys such as Shift+Enter through to programs that
          # ask for them; without this Claude Code inside tmux sees a plain
          # Enter and submits instead of starting a new line. Takes effect
          # after detaching and attaching again.
          set -s extended-keys on
          set -as terminal-features 'xterm*:extkeys'
        '';
      };

      # Server only: an interactive SSH login attaches to the "main" session,
      # creating it if needed, so work survives a dropped connection without
      # having to remember to start tmux. Detaching (Ctrl-b d) or closing the
      # last window ends the SSH connection; if tmux fails to start, the
      # plain shell stays. `ssh host command`, scp and rsync never read
      # .zshrc and are not affected. To get a plain shell once:
      # `ssh -t host bash`; to switch this off for good on a host:
      # `touch ~/.no-tmux`.
      programs.zsh.initContent = mkIf (machineType == "server") (lib.mkBefore ''
        if [[ -n "$SSH_CONNECTION" && -z "$TMUX" && -z "$MC_SID" && -t 0 && "$TERM" != dumb && ! -e "$HOME/.no-tmux" ]]; then
          ${lib.getExe pkgs.tmux} new-session -A -s main && exit
        fi
      '');
    };
  };
}
