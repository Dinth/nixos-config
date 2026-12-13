{
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.cli;
  primaryUsername = config.primaryUser.name;
  htop = {
    enable = true;
    settings = {
      detailed_cpu_time = true;
      hide_kernel_threads = false;
      show_cpu_frequency = true;
      show_cpu_usage = true;
      show_program_path = false;
      show_thread_names = true;
    };
  };
in {
  # Home Manager's per-user module on every platform. NixOS's system-wide
  # /etc/htoprc is only a fallback: htop reads it when ~/.config/htop/htoprc
  # does not exist, and htop writes that file the first time it exits, so the
  # system settings stopped applying after one run (htop's Settings_new). The
  # per-user file is a read-only store link, which htop detects and then
  # leaves alone.
  config = mkIf cfg.enable {
    home-manager.users.${primaryUsername}.programs.htop = htop;
  };
}
