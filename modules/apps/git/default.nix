{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
in {
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername} = {
      catppuccin.lazygit.enable = true;
      catppuccin.delta.enable = true;
      programs = {
        git = {
          enable = true;
          settings.user.name = "Michal Gawronski-Kot";
          settings.user.email = "michal@gawronskikot.com";
          # Ignored in every repository (~/.config/git/ignore): what direnv,
          # nix build, Finder and editors leave behind. `result` only at the
          # top of a repository, where nix puts it, so a real directory of
          # that name deeper down is still seen.
          ignores = [
            ".direnv/"
            "/result"
            "/result-*"
            ".DS_Store"
            "*.swp"
            "*~"
            # The two lines Claude Code keeps in this file. It wrote them as a
            # regular file in place of the link, which the next Home Manager
            # activation then had to move out of the way; with them here it
            # has nothing to add.
            "**/.claude/settings.local.json"
            "**/.claude/.cc-writes/"
          ];
          settings = {
            # Pushes to an https remote go over SSH (the key, not a token);
            # fetches stay on https. Rewriting fetches too (insteadOf) made
            # every public clone and every `github:` flake input of the form
            # git+https need the SSH key, and so a YubiKey touch.
            url = {
              "ssh://git@github.com" = {
                pushInsteadOf = "https://github.com";
              };
              "ssh://git@bitbucket.org" = {
                pushInsteadOf = "https://bitbucket.org";
              };
              "ssh://git@gitlab.com" = {
                pushInsteadOf = "https://gitlab.com";
              };
            };

            # New repos start on main (matches the repo convention).
            init.defaultBranch = "main";
            # `git pull` rebases instead of creating merge bubbles.
            pull.rebase = true;
            # `git push` on a fresh branch sets its upstream automatically —
            # no more `--set-upstream origin <branch>`.
            push.autoSetupRemote = true;
            # Prune local refs for branches deleted on the remote.
            fetch.prune = true;
            # Remember how conflicts were resolved and replay them on the next
            # rebase/merge that hits the same conflict.
            rerere.enabled = true;
            # merge.conflictStyle is "diff3", set by the mergiraf integration
            # below: conflict markers also show the common ancestor, which is
            # usually what tells the two sides apart. Not zdiff3, which moves
            # the lines both sides share out of the conflict; mergiraf rebuilds
            # the three versions from the markers and cannot parse them then.
            # Rebase with uncommitted changes (stash, rebase, unstash), and act
            # on fixup!/squash! commits without being told --autosquash.
            rebase.autoStash = true;
            rebase.autoSquash = true;
            # Branch lists start with the most recently committed-to.
            branch.sort = "-committerdate";
            # The commit message editor also shows the diff being committed.
            commit.verbose = true;
            # Commit signing is deliberately not set up here: with one of the
            # touch-to-use keys every commit would wait for a touch, the ones
            # agents make included.

            # Distinct colour for moved (vs added/removed) lines so refactors read
            # clearly.
            diff.colorMoved = "default";

            # Diffs stay git's own text, so `git diff > x.patch` is a real
            # patch and `git show` / `git log -p` / `git add -p` all look the
            # same; delta (below) colours them on the terminal only.
            # difftastic was diff.external, which applied to `git diff` alone
            # (show and log need --ext-diff) and also wrote its own layout
            # into redirected output. It is now the difftool: `git dft`.
            diff.algorithm = "histogram";
            diff.tool = "difftastic";
            difftool.prompt = false;
            difftool.difftastic.cmd = ''${lib.getExe pkgs.difftastic} "$LOCAL" "$REMOTE"'';
            pager.difftool = true;
            alias.dft = "difftool";

            # Polish and Japanese file names shown as they are, not as
            # octal escapes.
            core.quotePath = false;
            # Rebasing a branch also moves the branches stacked on it.
            rebase.updateRefs = true;
            # `git push` also pushes annotated tags that point at pushed commits.
            push.followTags = true;
            # Check objects received on fetch for corruption.
            fetch.fsckObjects = true;
            # The check also rejects three harmless oddities that old commits
            # in long-lived repositories carry (written by early git versions
            # and other tools), and with them the whole clone or fetch.
            fetch.fsck = {
              zeroPaddedFilemode = "ignore";
              badTimezone = "ignore";
              missingSpaceBeforeDate = "ignore";
            };
            # `git stauts`: ask whether `status` was meant and run it on y.
            help.autocorrect = "prompt";
            # Branch and tag lists in columns when they outgrow the screen.
            column.ui = "auto";
            # v1.10 after v1.9 in `git tag`.
            tag.sort = "version:refname";
          };
        };

        # Pager for git's diffs on the terminal: syntax highlighting and line
        # numbers; output to a file or a pipe is left alone.
        delta = {
          enable = true;
          enableGitIntegration = true;
          options = {
            navigate = true;
            line-numbers = true;
          };
        };

        # Merge driver that understands syntax: when git's line-based merge
        # conflicts, mergiraf merges the two sides as code (both add an
        # import, a function was moved and edited) and only leaves markers
        # where the change really clashes. Used by merge, rebase, cherry-pick
        # and revert; `mergiraf=0 git rebase ...` turns it off for one command.
        mergiraf = {
          enable = true;
          enableGitIntegration = true;
        };

        # GitHub CLI. SSH protocol matches the pushInsteadOf rewrites above; log in
        # once per host with `gh auth login` (token lives in ~/.config/gh/hosts.yml).
        gh = {
          enable = true;
          settings.git_protocol = "ssh";
        };

        # Terminal UI for git: stage single hunks, reorder and squash commits.
        lazygit = {
          enable = true;
          settings = {
            # File type icons in the file lists (Nerd Fonts v3 glyphs).
            gui.nerdFontsVersion = "3";
            # Diff renderers lazygit cycles through with `|`: delta first, then
            # difftastic for a structural view.
            git.diffRenderers = [
              {command = "delta --{{colorScheme}} --paging=never";}
              {
                type = "extDiff";
                command = "${lib.getExe pkgs.difftastic} --color=always --background={{colorScheme}} --context={{diffContext}}";
              }
            ];
          };
        };
      };
    };
  };
}
