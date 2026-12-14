{lib, ...}: {
  options.homeNetwork = {
    hosts = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      description = ''
        Addresses of the home servers, so moving one is a one-line change.
      '';
      default = {
        omv = "10.10.1.13"; # r720-omv: NAS, most Docker stacks, Loki, Prometheus
        r230 = "10.10.1.12"; # r230-nixos
        haos = "10.10.1.11"; # Home Assistant OS
        proxmox = "10.10.1.16"; # r230-proxmox
        wazuh = "10.10.1.18";
        qnap = "10.10.1.19"; # QNAP NAS behind the LinuxMint VM disk
      };
    };

    workstationSubnets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      description = ''
        Subnets the primary user's own machines connect from — the trusted
        sources for interactive access (SSH ban exemptions, RDP). Deliberately
        not the whole 10.10.0.0/16: that also covers IoT (10.10.25.0/24) and
        CCTV (10.10.30.0/24), the devices most likely to be compromised.
        One list, so a workstation moving subnets is a one-line change rather
        than a hunt for every allowlist that hard-coded the old one.
      '';
      default = [
        "10.10.10.0/24" # workstations / mobile devices / DHCP pool
        "10.40.0.0/24" # dinth-nixos-desktop (10.40.0.10), routed via pfSense
      ];
    };
  };
}
