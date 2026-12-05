# tmux: terminal sessions that outlive the window and the SSH connection.
# Start a long job in one (`tmux`), detach with Ctrl-b d, and pick it up
# later, from any machine, with `tmux attach`. Windows and split panes come
# with it. The prefix stays Ctrl-b, which neither mc nor neovim needs.
{
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {
      catppuccin.tmux.enable = true;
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
        '';
      };
    };
  };
}
