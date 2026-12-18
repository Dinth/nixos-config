{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf getExe getExe';
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
  # Captured from the system config here because `config` is shadowed by the
  # home-manager.users lambda below (where it refers to the HM config, which
  # has no theme.flavor). vivid is not a catppuccin/nix module, so its theme
  # name has to be interpolated explicitly.
  themeFlavor = config.theme.flavor;
  # What Esc Esc puts in front of a command: doas on the NixOS hosts (sudo is
  # switched off in modules/system/security.nix), sudo on macOS.
  elevate =
    if isDarwin
    then "sudo"
    else "doas";
in {
  config = mkIf cfg.enable {
    programs.zsh =
      {
        enable = true;
        # /etc/zshrc would otherwise run its own uncached compinit before
        # ~/.zshrc gets a say; the Home Manager completionInit below owns it.
        # enableCompletion stays on, so completion functions are still linked.
        enableGlobalCompInit = false;
      }
      # NixOS-only options (nix-darwin does not declare them).
      // lib.optionalAttrs (!isDarwin) {
        # /etc/zshrc runs `eval "$(dircolors -b)"` by default, which replaces
        # the vivid LS_COLORS that Home Manager exported a moment earlier with
        # the stock 8-colour set, in every interactive shell.
        enableLsColors = false;
        # The default sets up the "suse" prompt, which starship then replaces.
        promptInit = "";
      };

    home-manager.users.${primaryUsername} = {config, ...}: {
      # On PATH as well as sourced below: the functions it defines call it.
      home.packages = [pkgs.nix-your-shell];
      # Catppuccin file-type colours for ls, eza, fd and the completion list.
      # vivid writes them to a store file when the system is built, and the
      # session reads that file: Home Manager puts the value in double quotes,
      # so the $(...) runs when the session variables are loaded. Reading the
      # file during evaluation instead (builtins.readFile) meant every
      # evaluation first had to build vivid's output, on a builder for the
      # target platform.
      home.sessionVariables.LS_COLORS = let
        lsColors = pkgs.runCommand "ls-colors-catppuccin-${themeFlavor}" {} ''
          ${getExe pkgs.vivid} generate catppuccin-${themeFlavor} > $out
        '';
      in "$(${getExe' pkgs.coreutils "cat"} ${lsColors})";
      programs.zsh = {
        enable = true;
        # Keep zsh dotfiles in $HOME (legacy behaviour). The default flips to
        # $XDG_CONFIG_HOME/zsh once home.stateVersion >= "26.05".
        dotDir = config.home.homeDirectory;
        enableCompletion = true;
        autosuggestion.enable = true;
        syntaxHighlighting.enable = true;

        # Tab completion in an fzf picker instead of zsh's own menu: type to
        # filter the candidates, with a preview for directories. Home Manager
        # sources plugins after completionInit (fzf-tab needs compinit done)
        # and before syntax highlighting, which has to wrap widgets last.
        plugins = [
          {
            name = "fzf-tab";
            src = "${pkgs.zsh-fzf-tab}/share/fzf-tab";
          }
          # An opening quote or bracket also inserts the closing one, with the
          # cursor between them; typing the closing one steps over it, and
          # Backspace inside an empty pair removes both. It takes Ctrl+H for
          # that as well, which the bindkey in initContent (sourced later)
          # takes back for deleting a word.
          {
            name = "zsh-autopair";
            src = "${pkgs.zsh-autopair}/share/zsh/zsh-autopair";
            file = "autopair.zsh";
          }
        ];

        history = {
          size = 100000;
          save = 100000;
          path = "${config.xdg.dataHome}/zsh/history";
          extended = true;
          ignoreDups = true;
          # Up/Down and the other history searches show a command once, however
          # many times it is in the history.
          findNoDups = true;
          ignoreSpace = true;
        };

        # Shell aliases live in modules/system/cli.nix
        # (environment.shellAliases), so they apply to every interactive
        # shell, not just zsh.

        # The one compinit per shell. It used to live in initContent, but HM's
        # default completionInit (a bare `compinit`) and NixOS's /etc/zshrc
        # each ran an uncached pass first, so this cached one ran third and
        # saved nothing: ~0.5 s per uncached pass against ~10 ms with -C.
        # Replacing completionInit rather than blanking it keeps compinit in
        # HM's early slot, before the zoxide/fzf/direnv integrations, which
        # only register their completions (compdef) once compinit has run.
        completionInit = ''
          # Enable completion caching
          zstyle ':completion:*' use-cache on
          zstyle ':completion:*' cache-path "${config.xdg.cacheHome}/zsh/completions"

          # Color completions using LS_COLORS
          zstyle ':completion:*' list-colors ''${(s.:.)LS_COLORS}

          # Enhanced completion styling. fzf-tab draws the list, so zsh's own
          # menu is off (it would grab the first Tab), and the group headings
          # carry no colour escapes: fzf-tab only understands plain text there.
          zstyle ':completion:*' menu no
          zstyle ':completion:*' group-name '''
          zstyle ':completion:*:descriptions' format '[%d]'
          zstyle ':completion:*:warnings' format '%F{red}-- no matches found --%f'
          zstyle ':completion:*:default' list-prompt '%S%M matches%s'

          # Case-insensitive path completion
          zstyle ':completion:*' matcher-list 'm:{[:lower:][:upper:]}={[:upper:][:lower:]}' 'r:|=*' 'l:|=* r:|=*'

          # Partial completion suggestions
          zstyle ':completion:*' list-suffixes true
          zstyle ':completion:*' expand prefix suffix

          # fzf-tab: take colours, height and key bindings from FZF_DEFAULT_OPTS
          # (the catppuccin palette lives there), switch between groups with
          # < and >, and list a directory before cd-ing into it.
          zstyle ':fzf-tab:*' use-fzf-default-opts yes
          zstyle ':fzf-tab:*' switch-group '<' '>'
          zstyle ':fzf-tab:complete:(cd|z):*' fzf-preview '${getExe pkgs.eza} -1 --color=always --icons=always --group-directories-first $realpath'
          # File arguments of the everyday file commands: a directory is
          # listed, a file is shown by bat. Limited to "argument-*" so that
          # completing an option (ls -<Tab>) does not open an empty preview.
          zstyle ':fzf-tab:complete:(bat|cat|less|nvim|vim|vi|mcedit|ls|eza|cp|mv|rm|ln|chmod|chown|diff|difft):argument-*' fzf-preview '[[ -d $realpath ]] && ${getExe pkgs.eza} -1 --color=always --icons=always --group-directories-first $realpath || ${getExe pkgs.bat} --color=always --style=numbers --line-range=:200 $realpath 2>/dev/null'

          ${lib.optionalString (!isDarwin) ''
            # systemctl <verb> <Tab>: the unit's status next to the list.
            zstyle ':fzf-tab:complete:systemctl-*:*' fzf-preview 'SYSTEMD_COLORS=1 systemctl status -- $word'
            # kill <Tab> / ps <Tab>: the full command line of the process, which
            # the list itself cuts off.
            zstyle ':fzf-tab:complete:(kill|ps):argument-rest' fzf-preview '[[ $group == "[process ID]" ]] && ps --pid=$word -o cmd --no-headers -w -w'
            zstyle ':fzf-tab:complete:(kill|ps):argument-rest' fzf-flags --preview-window=down:3:wrap
          ''}

          autoload -Uz compinit

          _zcompdump="${config.xdg.cacheHome}/zsh/completions/.zcompdump"
          [[ -d ''${_zcompdump:h} ]] || mkdir -p ''${_zcompdump:h}
          # Full, audited compinit when the dump is missing or older than a day;
          # otherwise trust it (-C skips compaudit and the fpath rescan). The
          # mh+24 glob qualifier does the age test in-shell, on Linux and macOS
          # alike, without forking stat/date on every new shell.
          _zcompdump_stale=( $_zcompdump(N.mh+24) )
          if [[ ! -f $_zcompdump ]] || (( $#_zcompdump_stale )); then
            compinit -d "$_zcompdump"
            # compinit only rewrites the dump when the set of completion files
            # changed, so an unchanged dump kept its old timestamp and every
            # shell after the first day took this slow path. Mark it checked.
            touch "$_zcompdump"
          else
            compinit -C -d "$_zcompdump"
          fi
          # zsh's -nt is false when the second file does not exist, so the
          # compiled copy was never made the first time.
          if [[ ! -f $_zcompdump.zwc || $_zcompdump -nt $_zcompdump.zwc ]]; then
            zcompile "$_zcompdump" 2>/dev/null
          fi
          unset _zcompdump _zcompdump_stale
        '';

        initContent = ''
          # No INC_APPEND_HISTORY: Home Manager already sets SHARE_HISTORY
          # (history.share defaults to true), and zsh documents the two as
          # mutually exclusive.
          setopt EXTENDED_HISTORY HIST_SAVE_NO_DUPS CORRECT HIST_REDUCE_BLANKS HIST_VERIFY INTERACTIVE_COMMENTS

          autoload -Uz add-zsh-hook

          # Editing keys the default keymap lacks. Ctrl+Left/Right move by
          # word, Ctrl+Backspace/Delete delete one, Up/Down walk only the
          # history lines that start with what is already typed, and Ctrl+X
          # Ctrl+E opens the current line in $EDITOR.
          bindkey '^[[1;5D' backward-word
          bindkey '^[[1;5C' forward-word
          bindkey '^H' backward-kill-word
          bindkey '^[[3;5~' kill-word
          autoload -Uz up-line-or-beginning-search down-line-or-beginning-search edit-command-line
          zle -N up-line-or-beginning-search
          zle -N down-line-or-beginning-search
          zle -N edit-command-line
          bindkey '^[[A' up-line-or-beginning-search
          bindkey '^[OA' up-line-or-beginning-search
          bindkey '^[[B' down-line-or-beginning-search
          bindkey '^[OB' down-line-or-beginning-search
          bindkey '^X^E' edit-command-line

          # URLs: a ? & or = typed or pasted as part of a URL is backslash-
          # quoted on the way in, so `curl https://host/x?a=1&b=2` works
          # without quotes. The two paste hooks are the known fix for slow
          # pastes with autosuggestions: while a paste is being inserted they
          # put the plain quoting function in place of the wrapped one.
          autoload -Uz url-quote-magic bracketed-paste-magic
          zle -N self-insert url-quote-magic
          zle -N bracketed-paste bracketed-paste-magic
          function _paste_init() {
            _paste_old_self_insert=''${''${(s.:.)widgets[self-insert]}[2,3]}
            zle -N self-insert url-quote-magic
          }
          function _paste_finish() {
            zle -N self-insert $_paste_old_self_insert
          }
          zstyle ':bracketed-paste-magic' paste-init _paste_init
          zstyle ':bracketed-paste-magic' paste-finish _paste_finish

          # A word ends at a slash: Ctrl+Backspace, Ctrl+Delete and Ctrl+Left/
          # Right work on one path component, not the whole path. (zsh counts
          # every character listed in WORDCHARS as part of a word.)
          WORDCHARS=''${WORDCHARS//\//}

          # Esc Esc: put ${elevate} in front of the command being typed, or of
          # the previous one when the line is empty; a second time takes it
          # off again. Bound in all three keymaps, so it works whichever one
          # the prompt is in.
          function _elevate_command_line() {
            [[ -z $BUFFER ]] && zle up-history
            local cursor=$CURSOR
            if [[ $BUFFER == "${elevate} "* ]]; then
              BUFFER=''${BUFFER#"${elevate} "}
              CURSOR=$(( cursor > ${toString (builtins.stringLength elevate + 1)} ? cursor - ${toString (builtins.stringLength elevate + 1)} : 0 ))
            else
              BUFFER="${elevate} $BUFFER"
              CURSOR=$(( cursor + ${toString (builtins.stringLength elevate + 1)} ))
            fi
          }
          zle -N _elevate_command_line
          bindkey -M emacs '\e\e' _elevate_command_line
          bindkey -M viins '\e\e' _elevate_command_line
          bindkey -M vicmd '\e\e' _elevate_command_line

          setopt AUTO_PUSHD PUSHD_SILENT PUSHD_TO_HOME PUSHD_IGNORE_DUPS PUSHD_MINUS

          function lscontent() {
            local target="''${@:-.}"
            [[ ! -d "$target" ]] && { echo "lscontent: not a directory: $target" >&2; return 1; }

            ${getExe pkgs.tree} -I "node_modules|.git" "$target"
            echo ""
            echo "--- FILE CONTENTS ---"
            echo ""
            # The file name is passed to sh as an argument ($1), never pasted
            # into the script text, so quotes in a name cannot break out of it.
            ${getExe pkgs.findutils} "$target" -type f \
              -not -path '*/.git/*' \
              -not -path '*/node_modules/*' \
              -not -path '*/flake.lock' \
              -exec sh -c 'printf "%s\n" "--- FILE: $1 ---"; ${getExe pkgs.bat} --plain -- "$1" 2>/dev/null || cat -- "$1"' sh {} \;
          }


          ${lib.optionalString (lib.hasAttr "zoxide" pkgs) ''
            # cd → z, but only for fuzzy queries. Anything that looks
            # like a path (contains /, starts with ., or is `-` / empty)
            # goes through builtin cd so typos surface as real errors
            # instead of silently teleporting somewhere via zoxide
            # fuzzy-match (e.g. `cd /etc/typo` shouldn't drop you in
            # the Trash because of a partial substring hit).
            function cd() {
              [[ -n "$MC_SID" ]] && { builtin cd "$@"; return; }
              if [[ $# -eq 0 || "$1" == "-" || "$1" == */* || "$1" == "." || "$1" == ".." ]]; then
                builtin cd "$@"
              else
                z "$@"
              fi
            }
            # Pick a zoxide directory and go there; any words given narrow the
            # list first. `zoxide query --interactive` runs fzf itself and
            # prints the pick, so nothing is piped into a second fzf.
            function cdi() {
              local dir
              dir=$(zoxide query --interactive -- "$@") && builtin cd -- "$dir"
            }
            function cdq() {
              zoxide query --list -- "$@"
            }
            # Ctrl+Z: the same picker from the prompt. A widget does not
            # redraw the prompt by itself, so without reset-prompt it would
            # keep showing the old directory (also after cancelling, when
            # fzf has drawn over it).
            function _cdi_widget() {
              cdi
              zle reset-prompt
            }
            zle -N _cdi_widget
            bindkey '^Z' _cdi_widget
          ''}

          # A one-time nudge towards the modern tool when a classic one is
          # typed. A preexec hook rather than wrapper functions: preexec only
          # runs for a command line typed at the prompt, so nothing is printed
          # in pipes, subshells, scripts or command substitutions, the tip
          # cannot end up in captured output, and grep, find and the rest
          # stay the real commands. Once per command per shell.
          typeset -gA _modern_hints=(
            grep     "rg|smart defaults, respects .gitignore"
            find     "fd|intuitive syntax (e.g. 'fd .py src/')"
            diff     "difft|structural diff that reads code"
            dig      "doggo|cleaner table output"
            nslookup "doggo|cleaner table output"
            man      "tldr|quick example-based docs"
            htop     "btop|modern TUI with GPU + sensors"
            unzip    "unar|also handles rar / 7z / tar / etc."
            du       "dust|sizes as a tree with bars"
          )
          typeset -gA _modern_hinted
          _modern_hint_preexec() {
            local cmd=''${1%%[[:space:]]*}
            local hint=''${_modern_hints[$cmd]}
            [[ -n $hint && -z ''${_modern_hinted[$cmd]} ]] || return 0
            _modern_hinted[$cmd]=1
            print -P "%F{8}▶ tip: '%F{cyan}''${hint%%|*}%F{8}' is available — ''${hint#*|}%f"
          }
          add-zsh-hook preexec _modern_hint_preexec

          # Keep zsh inside `nix develop`, `nix shell` and `nix-shell`, which
          # otherwise drop into bash. Defines `nix` and `nix-shell` functions
          # that pass this shell along.
          source <(${getExe' pkgs.nix-your-shell "nix-your-shell"} zsh)

          ${lib.optionalString (!isDarwin) ''
            # macOS-style pbcopy for Linux: copies its files, or stdin, byte
            # for byte. Not defined on macOS, where it would shadow the real
            # /usr/bin/pbcopy (and wl-clipboard doesn't even evaluate there).
            #
            # In a Wayland session it hands the data to wl-copy. Anywhere else
            # (the server, an SSH session) there is no clipboard to reach
            # locally, so it sends an OSC 52 escape and the terminal the user
            # is sitting at takes the copy; inside tmux that needs
            # `set -g set-clipboard on`.
            function pbcopy() {
              if [[ -n $WAYLAND_DISPLAY ]]; then
                cat -- "$@" | ${getExe' pkgs.wl-clipboard "wl-copy"}
              elif [[ -w /dev/tty ]]; then
                printf '\e]52;c;%s\a' "$(cat -- "$@" | ${getExe' pkgs.coreutils "base64"} -w0)" > /dev/tty
              else
                echo "pbcopy: no Wayland session and no terminal to copy through" >&2
                return 1
              fi
            }
          ''}
        '';
      };

      catppuccin.zsh-syntax-highlighting = {
        enable = true;
        # flavor inherits the global catppuccin.flavor (set from theme.flavor).
      };
    };
  };
}
