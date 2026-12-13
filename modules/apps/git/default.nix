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
      programs = {
        git = {
          enable = true;
          settings.user.name = "Michal Gawronski-Kot";
          settings.user.email = "michal@gawronskikot.com";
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
            # Conflict markers also show the common ancestor, which is usually
            # what tells the two sides apart.
            merge.conflictStyle = "zdiff3";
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

            # difftastic as the external diff driver — `git diff`, `git show` and
            # `git log -p` render structural, syntax-aware diffs. difft
            # auto-detects git's GIT_EXTERNAL_DIFF 7-arg calling convention. Pass
            # `--no-ext-diff` to any git command that needs a raw/parseable patch.
            diff.external = "${lib.getExe pkgs.difftastic}";
          };
        };

        # GitHub CLI. SSH protocol matches the pushInsteadOf rewrites above; log in
        # once per host with `gh auth login` (token lives in ~/.config/gh/hosts.yml).
        gh = {
          enable = true;
          settings.git_protocol = "ssh";
        };

        # Terminal UI for git: stage single hunks, reorder and squash commits.
        lazygit.enable = true;
      };
    };
  };
}
