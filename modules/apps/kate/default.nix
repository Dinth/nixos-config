{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.kde;
  primaryUsername = config.primaryUser.name;
  # The editor colour theme follows theme.flavor, as Konsole's default profile
  # does. KSyntaxHighlighting ships all four Catppuccin themes; these are the
  # names in their metadata.
  colorTheme =
    {
      latte = "Catppuccin Latte";
      frappe = "Catppuccin Frappé";
      macchiato = "Catppuccin Macchiato";
      mocha = "Catppuccin Mocha";
    }.${
      config.theme.flavor
    };
  customLSPServers = {
    nix = {
      command = ["${pkgs.nil}/bin/nil"];
      url = "https://github.com/oxalica/nil";
      highlightingModeRegex = "^Nix$";
      rootIndicationFileNames = ["flake.nix" "flake.lock" "default.nix"];
      settings = {
        nil = {
          # alejandra (stdin via "-"), not nixfmt — matches the flake's
          # `nix fmt` / checks.format gate so Kate-formatted files pass CI.
          formatting = {command = ["${lib.getExe pkgs.alejandra}" "-q" "-"];};
        };
      };
    };
    yaml = {
      command = ["${pkgs.yaml-language-server}/bin/yaml-language-server" "--stdio"];
      url = "https://github.com/redhat-developer/yaml-language-server";
      highlightingModeRegex = "^YAML$";
    };
    bash = {
      command = ["${pkgs.bash-language-server}/bin/bash-language-server" "start"];
      url = "https://github.com/bash-lsp/bash-language-server";
      highlightingModeRegex = "^Bash$";
    };
    python = {
      command = ["${pkgs.python3.withPackages (ps: [ps.python-lsp-server ps.python-lsp-ruff])}/bin/pylsp" "--check-parent-process"];
      url = "https://github.com/python-lsp/python-lsp-server";
      highlightingModeRegex = "^Python$";
      settings = {
        pylsp = {
          plugins = {
            ruff = {enabled = true;};
            pycodestyle = {enabled = false;};
          };
        };
      };
    };
    xml = {
      command = ["${pkgs.lemminx}/bin/lemminx"];
      url = "https://github.com/redhat-developer/vscode-xml";
      highlightingModeRegex = "^XML$";
    };
    json = {
      command = ["${pkgs.vscode-json-languageserver}/bin/vscode-json-languageserver" "--stdio"];
      url = "https://github.com/microsoft/vscode";
      highlightingModeRegex = "^JSON$";
    };
    php = {
      command = ["${pkgs.intelephense}/bin/intelephense" "--stdio"];
      url = "https://intelephense.com/";
      # Kate's PHP mode is called "PHP (HTML)"; there is none named "PHP".
      highlightingModeRegex = "^PHP \\(HTML\\)$";
    };
  };
  # Grammar checking for prose against the omv LanguageTool server
  # (modules/apps/languagetool).
  #
  # Kate tells a server what language a document is in by sending the name of
  # the entry that matched it, and LTeX only checks languages it knows
  # (markdown, latex, restructuredtext, ...). So the server is defined once as
  # `ltex`, which matches no file itself, and each prose mode gets an entry
  # named after LTeX's language id that points at it with `use`. One entry
  # called `ltex` matching all three made Kate announce every document as
  # "ltex", which LTeX skips.
  #
  # `markdown` and `latex` are also the names of Kate's bundled entries for
  # marksman and texlab (neither installed here); these take their place.
  # `restructuredtext` sorts ahead of the bundled `rst`, and Kate takes the
  # first entry whose mode matches.
  ltexLSPServer = lib.optionalAttrs (config.languagetool.enable or false) {
    ltex = {
      command = ["${pkgs.ltex-ls-plus}/bin/ltex-ls-plus"];
      url = "https://github.com/ltex-plus/ltex-ls-plus";
      highlightingModeRegex = "^ltex$";
      settings.ltex = {
        language = "en-GB";
        languageToolHttpServerUri = "${config.languagetool.url}/";
      };
    };
    markdown = {
      use = "ltex";
      highlightingModeRegex = "^Markdown$";
    };
    latex = {
      use = "ltex";
      highlightingModeRegex = "^LaTeX$";
    };
    restructuredtext = {
      use = "ltex";
      highlightingModeRegex = "^reStructuredText$";
    };
  };
  # Every server Kate is given. Both the server list and the list of command
  # lines Kate may start without asking are built from this, so a server
  # added above cannot end up in one and not the other.
  allLSPServers = customLSPServers // ltexLSPServer;
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {
      home.packages = with pkgs; [
        nil
        yaml-language-server
        bash-language-server
        (
          python3.withPackages (
            ps: [
              ps.python-lsp-server
              ps.python-lsp-ruff
            ]
          )
        )
        vscode-json-languageserver
        intelephense
        lemminx
        nix-doc
        alejandra
        statix
        nix-diff
        nix-tree
        manix
        deadnix
      ];
      programs.kate = {
        enable = true;
        editor = {
          font = {
            family = "FiraCode Nerd Font Med";
            pointSize = 10;
          };
          indent = {
            replaceWithSpaces = true;
            width = 2;
          };
          tabWidth = 2;
          # Also switches automatic theme selection off, which would
          # otherwise pick a theme to match the window palette (Breeze Dark
          # here) and ignore the named one.
          theme.name = colorTheme;
        };
        lsp = {
          customServers = allLSPServers;
        };
      };
      xdg = {
        dataFile = {
          "mime/packages/x-plist.xml".text = ''
            <?xml version="1.0" encoding="UTF-8"?>
            <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
              <mime-type type="application/x-plist">
                <comment>Apple Property List</comment>
                <sub-class-of type="text/xml"/>
                <glob pattern="*.plist"/>
              </mime-type>
            </mime-info>
          '';
          "mime/packages/x-applescript.xml".text = ''
            <?xml version="1.0" encoding="UTF-8"?>
            <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
              <mime-type type="text/x-applescript">
                <comment>AppleScript Source</comment>
                <glob pattern="*.applescript"/>
              </mime-type>
            </mime-info>
          '';
        };
        mimeApps = {
          enable = true;
          defaultApplications = {
            "x-scheme-handler/applescript" = "org.kde.kate.desktop";
            "application/x-plist" = "org.kde.kate.desktop";
            "text/x-applescript" = "org.kde.kate.desktop";
            "text/x-nix" = "org.kde.kate.desktop";
            "application/x-nix" = "org.kde.kate.desktop";
            "text/plain" = "org.kde.kate.desktop";
            "text/x-shellscript" = "org.kde.kate.desktop";
            "text/x-yaml" = "org.kde.kate.desktop";
          };
        };
      };

      # The rest of katerc. Font, tab width, indentation, bracket handling,
      # input mode and the colour theme are written by programs.kate above
      # and are not repeated here.
      programs.plasma.configFile."katerc" = {
        "ColoredBrackets" = {
          "color1" = "#1275ef";
          "color2" = "#f83c1f";
          "color3" = "#9dba1e";
          "color4" = "#e219e2";
          "color5" = "#37d21c";
        };
        "General" = {
          "Allow Tab Scrolling" = true;
          "Auto Hide Tabs" = false;
          "Close After Last" = false;
          "Close documents with window" = true;
          "Cycle To First Tab" = true;
          "Days Meta Infos" = 30;
          "Diagnostics Limit" = 12000;
          "Diff Show Style" = 0;
          "Elide Tab Text" = false;
          "Enable Context ToolView" = false;
          "Expand Tabs" = false;
          "Icon size for left and right sidebar buttons" = 32;
          "Modified Notification" = false;
          "Mouse back button action" = 0;
          "Mouse forward button action" = 0;
          "Open New Tab To The Right Of Current" = false;
          "Output History Limit" = 100;
          "Output With Date" = false;
          "Recent File List Entry Count" = 10;
          "Restore Window Configuration" = true;
          "SDI Mode" = false;
          "Save Meta Infos" = true;
          "Show Full Path in Title" = false;
          "Show Menu Bar" = true;
          "Show Status Bar" = true;
          "Show Symbol In Navigation Bar" = true;
          "Show Tab Bar" = true;
          "Show Tabs Close Button" = true;
          "Show Url Nav Bar" = true;
          "Show output view for message type" = 1;
          "Show text for left and right sidebar" = false;
          "Show welcome view for new window" = true;
          "Startup Session" = "manual";
          "Stash new unsaved files" = true;
          "Stash unsaved file changes" = false;
          "Sync section size with tab positions" = false;
          "Tab Double Click New Document" = true;
          "Tab Middle Click Close Document" = true;
          "Tabbar Tab Limit" = 0;
        };
        "Kate Plugins" = {
          "kateprojectplugin" = true;
          "kategitblameplugin" = true;
          "lspclientplugin" = true;
          "katekonsoleplugin" = true;
          "formatplugin" = true;
          # Colours matching brackets; uses the ColoredBrackets palette above.
          "rainbowparens" = true;
        };
        "KTextEditor Document" = {
          "Allow End of Line Detection" = true;
          "Auto Reload If State Is In Version Control" = true;
          "Auto Save" = false;
          "Auto Save Interval" = 0;
          "Auto Save On Focus Out" = false;
          "BOM" = false;
          "Backup Local" = false;
          "Backup Prefix" = "";
          "Backup Remote" = false;
          "Backup Suffix" = "~";
          "Camel Cursor" = true;
          "Encoding" = "UTF-8";
          "End of Line" = 0;
          "Indent On Backspace" = true;
          "Indent On Tab" = true;
          "Indent On Text Paste" = true;
          "Indentation Mode" = "normal";
          "Line Length Limit" = 10000;
          "Newline at End of File" = true;
          "On-The-Fly Spellcheck" = false;
          "Overwrite Mode" = false;
          "PageUp/PageDown Moves Cursor" = false;
          "Remove Spaces" = 1;
          "Show Spaces" = 2;
          "Show Tabs" = true;
          "Smart Home" = true;
          "Swap Directory" = "";
          "Swap File Mode" = 1;
          "Swap Sync Interval" = 15;
          "Trailing Marker Size" = 1;
          "Use Editor Config" = true;
          "Word Wrap" = false;
          "Word Wrap Column" = 80;
        };
        "KTextEditor Renderer" = {
          "Line Height Multiplier" = 1;
          "Show Whole Bracket Expression" = false;
          "Text Font Features" = "";
          "Word Wrap Marker" = false;
        };
        "KTextEditor View" = {
          "Allow Mark Menu" = true;
          "Auto Center Lines" = 0;
          "Auto Completion" = true;
          "Auto Completion Preselect First Entry" = true;
          "Backspace Remove Composed Characters" = false;
          "Bookmark Menu Sorting" = 0;
          "Cycle Through Bookmarks" = true;
          "Default Mark Type" = 1;
          "Dynamic Word Wrap" = true;
          "Dynamic Word Wrap Align Indent" = 80;
          "Dynamic Word Wrap At Static Marker" = false;
          "Dynamic Word Wrap Indicators" = 1;
          "Dynamic Wrap not at word boundaries" = false;
          "Enable Accessibility" = true;
          "Enable Tab completion" = false;
          "Enter To Insert Completion" = true;
          "Fold First Line" = false;
          "Folding Bar" = true;
          "Folding Preview" = true;
          "Icon Bar" = false;
          "Keyword Completion" = true;
          "Line Modification" = true;
          "Line Numbers" = true;
          "Max Clipboard History Entries" = 20;
          "Maximum Search History Size" = 100;
          "Mouse Paste At Cursor Position" = false;
          "Multiple Cursor Modifier" = 134217728;
          "Persistent Selection" = false;
          "Scroll Bar Marks" = false;
          "Scroll Bar Mini Map All" = true;
          "Scroll Bar Mini Map Width" = 60;
          "Scroll Bar MiniMap" = true;
          "Scroll Bar Preview" = true;
          "Scroll Past End" = false;
          "Search/Replace Flags" = 140;
          "Show Line Ending Type in Statusbar" = false;
          "Show Documentation With Completion" = true;
          "Show File Encoding" = true;
          "Show Folding Icons On Hover Only" = true;
          "Show Line Count" = false;
          "Show Scrollbars" = 0;
          "Show Statusbar Dictionary" = true;
          "Show Statusbar Highlighting Mode" = true;
          "Show Statusbar Input Mode" = true;
          "Show Statusbar Line Column" = true;
          "Show Statusbar Tab Settings" = true;
          "Show Word Count" = false;
          "Smart Copy Cut" = true;
          "Statusbar Line Column Compact Mode" = true;
          "Text Drag And Drop" = true;
          "User Sets Of Chars To Enclose Selection" = "";
          "Vi Input Mode Steal Keys" = false;
          "Vi Relative Line Numbers" = false;
          "Word Completion" = true;
          "Word Completion Minimal Word Length" = 3;
          "Word Completion Remove Tail" = true;
        };
        # The built-in terminal panel (katekonsoleplugin). Its group is called
        # "Konsole" but lives in katerc; Konsole itself does not read it.
        "Konsole" = {
          "RemoveExtension" = false;
          "RunPrefix" = "";
          "SetEditor" = false;
          "KonsoleEscKeyBehaviour" = true;
          "KonsoleEscKeyExceptions" = "vi,vim,nvim,git";
        };
        "filetree" = {
          "editShade" = "31,81,106";
          "listMode" = false;
          "middleClickToClose" = false;
          "shadingEnabled" = true;
          "showCloseButton" = false;
          "showFullPathOnRoots" = false;
          "showToolbar" = true;
          "sortRole" = 0;
          "viewShade" = "81,49,95";
        };
        "lspclient" = {
          # Entries that only point at another one (`use`) have no command.
          "AllowedServerCommandLines" = lib.strings.concatStringsSep "," (
            map (s: lib.strings.concatStringsSep " " s.command)
            (lib.filter (s: s ? command) (lib.attrValues allLSPServers))
          );
          "AutoHover" = true;
          "AutoImport" = true;
          "BlockedServerCommandLines" = "";
          "CompletionDocumentation" = true;
          "CompletionParens" = true;
          "Diagnostics" = true;
          "FormatOnSave" = true;
          "HighlightGoto" = true;
          "IncrementalSync" = true;
          "InlayHints" = true;
          "Messages" = true;
          "ReferencesDeclaration" = true;
          "SemanticHighlighting" = true;
          "ServerConfiguration" = "${config.users.users.${primaryUsername}.home}/.config/kate/lspclient/settings.json";
          "ShowCompletions" = true;
          "SignatureHelp" = true;
          "SymbolDetails" = true;
          "SymbolExpand" = true;
          "SymbolSort" = true;
          "SymbolTree" = true;
          "TypeFormatting" = true;
        };
      };
    };
  };
}
