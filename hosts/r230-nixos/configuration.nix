{
  config,
  lib,
  pkgs,
  catppuccin,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
    ../common.nix
    ../../secrets/deployment.nix
  ];
  networking.hostName = "r230-nixos";
  # Use systemd-networkd instead of dhcpcd — dhcpcd 25.11 namespace sandboxing
  # fails on this Proxmox QEMU guest (ExecStartPre exits 226/NAMESPACE)
  networking.useNetworkd = true;
  systemd.network.networks."10-ens18" = {
    matchConfig.Name = "ens18";
    networkConfig.DHCP = "ipv4";
  };

  # Disable systemd-resolved DNS stub listener so AdGuard Home can bind port 53
  services.resolved.settings.Resolve.DNSStubListener = "no";

  # Terminfo for every terminal nixpkgs knows, so SSH sessions from Konsole,
  # kitty, foot, alacritty, ... get working keys and colours here.
  environment.enableAllTerminfo = true;

  # Talks to the Dell iDRACs over the network (this is a VM, so there is no
  # local IPMI device): ipmitool -I lanplus -H <idrac address> -U <user> sensor
  environment.systemPackages = [pkgs.ipmitool];

  # iperf3 server, so any workstation can measure its real link speed to the
  # server: iperf3 -c r230-nixos (-R for the other direction, -u for UDP).
  # Reachable from the workstation subnets only, TCP and UDP on 5201.
  services.iperf3.enable = true;
  networking.firewall = let
    port = toString config.services.iperf3.port;
    subnets = config.homeNetwork.workstationSubnets;
  in {
    extraCommands =
      lib.concatMapStrings (net: ''
        iptables -A nixos-fw -s ${net} -p tcp --dport ${port} -j nixos-fw-accept
        iptables -A nixos-fw -s ${net} -p udp --dport ${port} -j nixos-fw-accept
      '')
      subnets;
    extraStopCommands =
      lib.concatMapStrings (net: ''
        iptables -D nixos-fw -s ${net} -p tcp --dport ${port} -j nixos-fw-accept || true
        iptables -D nixos-fw -s ${net} -p udp --dport ${port} -j nixos-fw-accept || true
      '')
      subnets;
    extraInputRules =
      lib.concatMapStrings (net: ''
        ip saddr ${net} meta l4proto { tcp, udp } th dport ${port} accept
      '')
      subnets;
  };

  # TRIM for thin-provisioned Proxmox disks
  services.fstrim.enable = true;

  # Reset the VM if it hangs: systemd pings a watchdog device every few
  # seconds, and the device resets the machine when the pings stop. Needs the
  # virtual device on the Proxmox side (it does nothing without one):
  #   qm set <vmid> -watchdog model=i6300esb,action=reset
  # The guest driver (i6300esb) loads by itself once the device exists.
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "10min";
  };

  # Serial console, so `qm terminal <vmid>` gives a login when the network or
  # sshd is down. Needs `qm set <vmid> -serial0 socket` on the Proxmox side.
  # tty0 is listed last so the VGA console (noVNC) stays the primary one;
  # systemd starts a getty on ttyS0 by itself because it is a kernel console.
  boot.kernelParams = ["console=ttyS0,115200" "console=tty0"];

  # Compressed swap in RAM. The VM has no swap device, so without this the
  # first thing that happens under memory pressure is an OOM kill. Kept small:
  # containers with a mem_limit may now swap up to that limit into it before
  # the cgroup OOM killer steps in.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 25;
  };

  # AdGuard Home's QUIC (DoQ / HTTP/3) upstreams ask for large UDP socket
  # buffers; quic-go logs "failed to sufficiently increase receive buffer
  # size" and runs with the 208 KiB default otherwise. These two are not
  # namespaced, so the host value is what the container gets.
  boot.kernel.sysctl = {
    "net.core.rmem_max" = 7500000;
    "net.core.wmem_max" = 7500000;
  };

  system.stateVersion = "25.05";
  users.users.${config.primaryUser.name} = {
    isNormalUser = true;
    shell = pkgs.zsh;
    description = config.primaryUser.fullName;
    # Headless server: only the wheel group is needed. `docker` is added
    # automatically by modules/system/docker.nix. NetworkManager isn't used
    # (this host runs systemd-networkd), so its group is dropped too.
    extraGroups = ["wheel"];
    openssh.authorizedKeys.keys = config.primaryUser.publicKeys;
  };
  home-manager.users.${config.primaryUser.name} = {
    imports = [catppuccin.homeModules.catppuccin];
    home = {
      stateVersion = "25.05";
      username = config.primaryUser.name;
      homeDirectory = "/home/${config.primaryUser.name}";
      packages = with pkgs; [
      ];
    };
  };
  cli.enable = true;
  # Headless Proxmox docker VM — the paths ClamAV scans (Downloads,
  # /run/media) don't meaningfully exist here, so the resident ~1.2 GB
  # signature DB and fanotify scanner are pure overhead. The Wazuh agent
  # below watches logs and file integrity (it does not block anything).
  clamav.enable = false;
  # Docker TCP socket is closed — Home Assistant queries via a
  # tecnativa docker-socket-proxy container instead, which exposes a
  # filtered, read-mostly view of the daemon over its own port.
  docker.enable = true;
  komodo-periphery = {
    enable = true;
    corePublicKeys = ["MCowBQYDK2VuAyEAfIXxIx7Ls5qTL3fODOxzXc0b+7AA0h0KQA5Dj0YDmXk="];
    # Only Komodo Core on omv may reach the agent — it deploys arbitrary
    # stacks with docker-socket access, so don't expose it LAN-wide.
    allowFrom = [config.homeNetwork.hosts.omv];
  };
  # node_exporter + systemd_exporter for Prometheus on omv. smartctl
  # left off — r230 is a Proxmox VM, no real disks to read SMART from.
  prometheus-exporters = {
    enable = true;
    scrapeAllowFrom = [config.homeNetwork.hosts.omv];
    # Per-container metrics, closing the gap against omv (which has had
    # cAdvisor all along). Scraped on 9338 by the `cadvisor` job.
    cadvisor.enable = true;
  };
  # Ship journald → omv Loki via Grafana Alloy.
  alloy.enable = true;
  # Wazuh agent → manager at edr.wickhay.uk.
  wazuh.enable = true;
}
