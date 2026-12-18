# tealdeer (`tldr`): a handful of worked examples for a command, in place of
# its whole man page.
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
    home-manager.users.${primaryUsername}.programs.tealdeer = {
      enable = true;
      # tealdeer ships without the pages and does not fetch them by itself,
      # so `tldr <command>` failed until `tldr --update` had been run by
      # hand on that host. With auto_update it downloads them on first use
      # and again once they are 30 days old (auto_update_interval_hours).
      settings.updates.auto_update = true;
      # No background timer on top of that (services.tldr-update).
      enableAutoUpdates = false;
    };
  };
}
