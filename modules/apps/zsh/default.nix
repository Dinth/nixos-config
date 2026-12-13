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
      home.sessionVariables.LS_COLORS = lib.removeSuffix "\n" (builtins.readFile (
        pkgs.runCommand "generate-ls-colors" {} ''
          ${getExe pkgs.vivid} generate catppuccin-${themeFlavor} > $out
        ''
      ));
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
        ];

        history = {
          size = 100000;
          save = 100000;
          path = "${config.xdg.dataHome}/zsh/history";
          extended = true;
          ignoreDups = true;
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

          # Reduce max errors to speed up completion
          zstyle ':completion:*' max-errors 1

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
          zstyle ':completion:*' list-suffixes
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
          setopt EXTENDED_HISTORY HIST_SAVE_NO_DUPS INC_APPEND_HISTORY CORRECT HIST_REDUCE_BLANKS HIST_VERIFY INTERACTIVE_COMMENTS

          autoload -Uz add-zsh-hook

          setopt AUTO_PUSHD PUSHD_SILENT PUSHD_TO_HOME PUSHD_IGNORE_DUPS PUSHD_MINUS

          function lscontent() {
            local target="''${@:-.}"
            [[ ! -d "$target" ]] && { echo "lscontent: not a directory: $target" >&2; return 1; }

            ${getExe pkgs.tree} -I "node_modules|.git" "$target"
            echo ""
            echo "--- FILE CONTENTS ---"
            echo ""
            ${getExe pkgs.findutils} "$target" -type f \
              -not -path '*/.git/*' \
              -not -path '*/node_modules/*' \
              -not -path '*/flake.lock' \
              -exec sh -c "echo '--- FILE: {} ---'; ${getExe pkgs.bat} --plain '{}' 2>/dev/null || cat '{}'" sh \;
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
            # macOS-style pbcopy for Linux. Not defined on macOS, where it
            # would shadow the real /usr/bin/pbcopy (and wl-clipboard doesn't
            # even evaluate there).
            #
            # The old lib.hasAttr guards around these branches were tautological
            # (they test whether the attr exists in nixpkgs, which is always
            # true, not whether the tool is installed) — selection is a runtime
            # concern, decided by the checks below. Store-path references keep
            # all three tools in the closure, same as before.
            function pbcopy() {
              local content
              content="$(${getExe pkgs.bat} --plain "$@" 2>/dev/null || cat "$@")"

              if command -v ${getExe' pkgs.wl-clipboard "wl-copy"} &>/dev/null; then
                echo -n "$content" | ${getExe' pkgs.wl-clipboard "wl-copy"}
                return $?
              fi

              if ${getExe pkgs.xclip} -version &>/dev/null 2>&1; then
                echo -n "$content" | ${getExe pkgs.xclip} -selection clipboard
                return $?
              fi

              if ${getExe pkgs.xsel} --version &>/dev/null 2>&1; then
                echo -n "$content" | ${getExe pkgs.xsel} -ib
                return $?
              fi

              echo "pbcopy: No clipboard utility found (wl-clipboard, xclip, or xsel)" >&2
              return 1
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
