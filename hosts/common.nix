{
  config,
  pkgs,
  lib,
  machineType ? "desktop",
  ...
}: let
  inherit (lib) mkDefault mkIf;
in {
  # Server remote deployment settings (no TTY available)
  security.doas.extraRules = mkIf (machineType == "server") (lib.mkForce [
    {
      users = [config.primaryUser.name];
      noPass = true;
      keepEnv = true;
      # keepEnv also kept HOME (and XDG_*_HOME), so `doas nix …` /
      # `doas nixos-rebuild` ran as root but wrote root-owned files into
      # ~/.cache/nix, breaking the user's own nix with "attempt to write a
      # readonly database". Give root its own home and cache dirs.
      setEnv = ["HOME=/root" "-XDG_CACHE_HOME" "-XDG_CONFIG_HOME" "-XDG_DATA_HOME" "-XDG_STATE_HOME"];
    }
  ]);
  # nix.settings.trusted-users is set globally in modules/system/nix.nix to
  # ["root" "@wheel"]; the primary user is in wheel on every host, so a
  # server-specific override here would be redundant (lists merge anyway).

  # Cap systemd-boot generations on the ESP. The rolling-latest workflow
  # (`nh os switch -u` every rebuild) drops a fresh kernel+initrd into the
  # small vfat /boot each time, and GC only prunes generations after 30d — a
  # busy fortnight can fill the ESP and fail a switch mid-write. No-op on the
  # GRUB server (r230). mkDefault so a host can override.
  boot.loader.systemd-boot.configurationLimit = mkDefault 15;

  # Kernel: stable for servers, latest for desktops/tablets
  boot.kernelPackages = mkDefault (
    if machineType == "server"
    then pkgs.linuxPackages
    else pkgs.linuxPackages_latest
  );
  # nixpkgs builds DAMON_STAT=y on every kernel from 6.17 (common-config.nix),
  # and the kernel enables it by default, so a kdamond kernel thread samples
  # memory-access patterns from boot (~9% of a core observed on the desktop)
  # for telemetry nothing here consumes. Applies to all hosts: the servers'
  # default kernel is 6.18, which has it too.
  boot.kernelParams = ["damon_stat.enabled=0"];
  # boot.tmp is fully configured in modules/system/security.nix (with tmpfsSize).
  # Firmware updates need real hardware; the server is a Proxmox guest
  # (hosts/r230-nixos imports profiles/qemu-guest.nix) with none to flash.
  services.fwupd.enable = machineType != "server";
  # Userspace OOM-prevention daemon — workstations only. Its value is keeping
  # an interactive session responsive during swap thrash, which doesn't apply
  # to the headless r230 (zram swap only); there, per-container mem_limit plus the
  # kernel cgroup OOM killer handle memory pressure more surgically than
  # nohang's host-wide process-size heuristic would.
  services.nohang = {
    enable = machineType != "server";
    configPath = "desktop";
  };
  # One userspace OOM killer per host. systemd-oomd is on by default and Plasma
  # opts every app scope into it (ManagedOOMMemoryPressure), so with nohang
  # also running, two daemons acted on the same memory pressure with different
  # policies — oomd killing whole app scopes on PSI, nohang picking processes
  # by its badness heuristic — and could both fire on one event. Where nohang
  # runs it is the chosen policy; the server, without nohang, keeps oomd.
  systemd.oomd.enable = mkDefault (!config.services.nohang.enable);

  # Base home-manager config for root (required when modules apply HM config to root)
  home-manager.users.root.home = {
    stateVersion = "25.05";
    username = "root";
    homeDirectory = "/root";
  };
}
