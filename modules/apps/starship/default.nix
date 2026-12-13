{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;

  # 1. Standard config - flat colored segments (no Powerline arrows for Konsole compatibility)
  # Laid over the catppuccin-powerline preset (programs.starship.presets
  # below), which Home Manager merges at build time; reading the preset with
  # builtins.readFile from the starship store path was an
  # import-from-derivation, i.e. a build during evaluation.
  normalSettings = {
      # Preset ships all four palettes (catppuccin_{latte,frappe,macchiato,mocha});
      # follow the system-wide theme.flavor.
      palette = lib.mkForce "catppuccin_${config.theme.flavor}";

      # Add NixOS symbol (missing from preset)
      os.symbols.NixOS = "";

      # Flat format without Powerline arrows (fixes cursor position issues in Konsole)
      #
      # $git_state shows a rebase/merge/bisect in progress, $jobs the number of
      # background jobs, $status the exit code of a failed command.
      format = lib.mkForce "$os$username$hostname$directory$git_branch$git_state$git_status$c$rust$golang$nodejs$php$java$kotlin$haskell$python$conda$nix_shell$time $cmd_duration$jobs$status$line_break$character";

      status = {
        disabled = false;
        format = "[$symbol$status]($style) ";
        symbol = "✘ ";
      };

      # The same prompt is on every host, so over SSH (ssh_only is starship's
      # default) the user segment grows an "on <host>" to tell r230 from the
      # desktop. Styled like the preset's username so the two read as one
      # segment; local prompts are unchanged.
      hostname = {
        format = "[on $hostname ]($style)";
        style = "bg:red fg:crust";
      };

      # Style nix-shell indicator to match the theme
      nix_shell = {
        disabled = false;
        format = "[[ $symbol$state ](fg:crust bg:sapphire)]($style)";
        symbol = " ";
        style = "bg:sapphire";
        impure_msg = "";
        pure_msg = "pure";
      };
  };

  # 2. MC Config: Structured, Informative, Monochrome
  mcSettings = {
    add_newline = false;
    # Layout: [user@host:dir] (git) duration char
    format = "$username$hostname$directory$git_branch$git_status$cmd_duration$character";
    right_format = "";

    # Ensure monochrome
    palette = "plain";
    palettes.plain = {};

    # [user@
    username = {
      show_always = true;
      style_user = "";
      style_root = "";
      # FIX: Escape the first [ with \\ so Starship sees it as literal
      format = "\\[[$user]($style)@";
    };

    # host:
    hostname = {
      ssh_only = false;
      style = "";
      format = "[$hostname]($style):";
    };

    # dir]
    directory = {
      truncation_length = 3;
      truncate_to_repo = false;
      style = "";
      # FIX: Escape the last ] with \\
      format = "[$path]($style)\\] ";
    };

    # (git:branch)
    git_branch = {
      symbol = "git:";
      style = "";
      # Optional: Escape parens just to be safe, though not strictly required
      format = "\\([$symbol$branch]($style)\\) ";
    };

    # ... rest remains the same
    git_status = {
      ahead = ">";
      behind = "<";
      diverged = "<>";
      modified = "*";
      untracked = "?";
      stashed = "$";
      deleted = "x";
      renamed = "r";
      style = "";
      format = "([$all_status$ahead_behind]($style) )";
    };

    cmd_duration = {
      min_time = 2000;
      style = "";
      format = "took [$duration]($style) ";
    };

    character = {
      success_symbol = "[>](bold)";
      error_symbol = "[x](bold)";
      format = "$symbol ";
    };
  };

  tomlFormat = pkgs.formats.toml {};
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {config, ...}: {
      programs.starship = {
        enable = true;
        presets = ["catppuccin-powerline"];
        settings = normalSettings;
      };

      # Generate the MC-specific config file
      xdg.configFile."starship-mc.toml".source =
        tomlFormat.generate "starship-mc.toml" mcSettings;

      # Switch config based on MC_SID environment variable
      programs.zsh.initContent = lib.mkOrder 500 ''
        if [[ -n "$MC_SID" ]]; then
          export STARSHIP_CONFIG="${config.xdg.configHome}/starship-mc.toml"
        else
          unset STARSHIP_CONFIG
        fi
      '';
    };
  };
}
