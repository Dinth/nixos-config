{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.kde;
  primaryUsername = config.primaryUser.name;

  catppuccin_konsole = pkgs.fetchFromGitHub {
    owner = "catppuccin";
    repo = "konsole";
    rev = "3b64040e3f4ae5afb2347e7be8a38bc3cd8c73a8";
    hash = "sha256-d5+ygDrNl2qBxZ5Cn4U7d836+ZHz77m6/yxTIANd9BU=";
  };

  # The Default profile follows the system-wide theme.flavor. The SSH and
  # OpenCode profiles deliberately use different flavors as a visual cue for
  # which context you're in, so they stay pinned below.
  defaultColorScheme =
    {
      latte = "catppuccinLatte";
      frappe = "catppuccinFrappe";
      macchiato = "catppuccinMacchiato";
      mocha = "catppuccinMocha";
    }.${
      config.theme.flavor
    };

  # All three profiles share the same font.
  baseFont = {
    name = "FiraCode Nerd Font Med";
    size = 11;
  };

  # Shared profile settings. The per-profile blocks below deep-merge their
  # own overrides onto this via lib.recursiveUpdate, so only the deltas
  # (tab titles, dimensions, bell/scrollback, link handling …) live in each
  # profile instead of the full block being copy-pasted three times.
  baseProfileExtraConfig = {
    Appearance = {
      LineSpacing = 0;
      BoldIntense = true;
      # Draw box and line characters from the font instead of Konsole's own
      # strokes. "Chararacters" is how Konsole itself spells the key; the
      # correct spelling is not read.
      UseFontLineChararacters = true;
      AntiAliasFonts = true;
    };
    "Cursor Options" = {
      CursorShape = 0;
    };
    General = {
      DimWhenInactive = false;
      InvertSelectionColors = true;
      # Both act only on the OSC 133 prompt markers that the zsh snippet at
      # the bottom of this file sends; Konsole does not add them itself.
      SemanticInputClick = true;
      SemanticUpDown = true;
      TerminalCenter = true;
      TerminalColumns = 160;
      TerminalRows = 40;
      Environment = "TERM=xterm-256color,COLORTERM=truecolor";
      LocalTabTitleFormat = "%d : %n";
      RemoteTabTitleFormat = "%h : %u";
      StartInCurrentSessionDir = true;
      ShowTerminalSizeHint = true;
      # How long a tab must be quiet before "Monitor for Silence" reports
      # it. Monitoring itself is switched on per tab from the View menu;
      # a profile cannot turn it on.
      SilenceSeconds = 20;
    };
    "Interaction Options" = {
      AllowEscapedLinks = false;
      UnderlineLinksEnabled = true;
      AutoCopySelectedText = false;
      CopyTextAsHTML = false;
      OpenLinksByDirectClickEnabled = false;
      TextEditorCmd = 0;
      TrimLeadingSpacesInSelectedText = true;
      TrimTrailingSpacesInSelectedText = true;
      UnderlineFilesEnabled = true;
      WordCharacters = ":@-./_~?&=%+#";
      TripleClickMode = 0;
      MiddleClickPasteMode = 0;
    };
    Scrolling = {
      HistoryMode = 1;
      HistorySize = 40000;
      ScrollBarPosition = 2;
      ScrollFullPage = false;
      ReflowLines = true;
      HighlightScrolledLines = true;
    };
    "Terminal Features" = {
      BellMode = 1;
      BlinkingCursorEnabled = true;
      FlowControlEnabled = false;
      UrlHintsModifiers = 67108864;
      BidiRenderingEnabled = true;
      BidiTableDirOverride = true;
      LineNumbers = 0;
    };
  };

  mkProfileExtraConfig = overrides: lib.recursiveUpdate baseProfileExtraConfig overrides;
in {
  config = mkIf cfg.enable {
    # Not customColorSchemes: plasma-manager c551f068 (#564) routes those
    # values through builtins.isPath, which is false for store-path strings
    # like "${drv}/file", so fetched scheme files no longer evaluate. Install
    # the files where konsole looks for them, same as the option used to.
    home-manager.users.${primaryUsername} = {
      xdg.dataFile = {
        "konsole/catppuccinLatte.colorscheme".source = "${catppuccin_konsole}/themes/catppuccin-latte.colorscheme";
        "konsole/catppuccinFrappe.colorscheme".source = "${catppuccin_konsole}/themes/catppuccin-frappe.colorscheme";
        "konsole/catppuccinMacchiato.colorscheme".source = "${catppuccin_konsole}/themes/catppuccin-macchiato.colorscheme";
        "konsole/catppuccinMocha.colorscheme".source = "${catppuccin_konsole}/themes/catppuccin-mocha.colorscheme";
      };

      programs.konsole = {
        enable = true;
        defaultProfile = "Default";
        extraConfig = {
          KonsoleWindow = {
            RememberWindowSize = false;
          };
          # The tab bar is set once for Konsole as a whole (konsolerc), not
          # per profile; Konsole does not read these keys from a profile.
          # TabBarVisibility is left to Konsole's default (shown when there
          # is more than one tab).
          TabBar = {
            TabBarPosition = "Top";
            CloseTabOnMiddleMouseButton = true;
            NewTabBehavior = "PutNewTabAtTheEnd";
            ExpandTabWidth = false;
          };
        };
        profiles.Default = {
          name = "Default";
          command = "${pkgs.zsh}/bin/zsh";
          colorScheme = defaultColorScheme;
          font = baseFont;
          extraConfig = baseProfileExtraConfig;
        };
        profiles.SSH = {
          name = "SSH - ${config.homeNetwork.hosts.omv}";
          command = "${pkgs.openssh}/bin/ssh -o ServerAliveInterval=60 -o ServerAliveCountMax=3 root@${config.homeNetwork.hosts.omv}";
          colorScheme = "catppuccinFrappe";
          font = baseFont;
          extraConfig = mkProfileExtraConfig {
            General = {
              RemoteTabTitleFormat = "[SSH] %h : %u";
              StartInCurrentSessionDir = false;
            };
          };
        };
        profiles.OpenCode = {
          name = "OpenCode";
          command = "${pkgs.opencode}/bin/opencode";
          colorScheme = "catppuccinMacchiato";
          font = baseFont;
          extraConfig = mkProfileExtraConfig {
            General = {
              TerminalColumns = 180;
              TerminalRows = 50;
              Environment = "TERM=xterm-256color,COLORTERM=truecolor,SHELL=${pkgs.zsh}/bin/zsh";
              LocalTabTitleFormat = "[OpenCode] %d";
              RemoteTabTitleFormat = "[OpenCode] %h";
              ShowTerminalSizeHint = false;
            };
            "Interaction Options" = {
              AllowEscapedLinks = true;
              CopyTextAsHTML = true;
              TripleClickMode = 1;
            };
            Scrolling = {
              HistorySize = 100000;
            };
            # 3 = no bell (0 would be the system beep).
            "Terminal Features" = {
              BellMode = 3;
            };
          };
        };
      };

      # Prompt markers (OSC 133) for Konsole's semantic integration: A where
      # the prompt starts, B where typing starts, C where a command's output
      # starts, D with the exit status when it ends. SemanticInputClick and
      # SemanticUpDown above do nothing without them, and Konsole ships a
      # setup for bash only.
      #
      # mkAfter puts this behind starship's init, which assigns PROMPT once
      # and never again, so the wrapping below stays in place. A and B sit
      # inside the prompt in %{ %} (zero width for zsh), so they are sent
      # again whenever the prompt is redrawn. The first attempt (e48bb5d,
      # dropped in 542068f) printed A from precmd and never sent B.
      #
      # Left out on purpose: the L (fresh line) marker from Konsole's bash
      # snippet, which would hide zsh's own "%" mark for output that ends
      # without a newline. Skipped inside mc, which reads the prompt itself.
      programs.zsh.initContent = lib.mkAfter ''
        if [[ -n "$KONSOLE_VERSION" && -z "$MC_SID" && "$PROMPT" != *"133;A"* ]]; then
          PROMPT=$'%{\e]133;A\a%}'"$PROMPT"$'%{\e]133;B\a%}'
          PROMPT2=$'%{\e]133;A\a%}'"$PROMPT2"$'%{\e]133;B\a%}'

          _konsole_mark_precmd() {
            local last_status=$?
            if [[ -n "$_konsole_cmd_ran" ]]; then
              print -n "\e]133;D;$last_status\a"
              unset _konsole_cmd_ran
            fi
          }
          _konsole_mark_preexec() {
            print -n "\e]133;C\a"
            _konsole_cmd_ran=1
          }
          autoload -Uz add-zsh-hook
          add-zsh-hook precmd _konsole_mark_precmd
          add-zsh-hook preexec _konsole_mark_preexec
        fi
      '';
    };
  };
}
