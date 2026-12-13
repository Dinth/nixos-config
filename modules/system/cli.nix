{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit
    (lib)
    mkIf
    mkOption
    mkDefault
    getExe
    ;
  cfg = config.cli;
  # GPU-aware resource monitor: the ROCm build on hosts with an AMD GPU,
  # plain btop elsewhere. Shared by the system package and the `top` alias
  # so they resolve to the same binary (the btop HM module picks the same).
  # (amd_gpu is a hardware module, not imported on macOS — hence `or`.)
  btopPackage =
    if config.amd_gpu.enable or false
    then pkgs.btop-rocm
    else pkgs.btop;
  ezaBase = "${getExe pkgs.eza} --icons=auto --classify --group-directories-first";
  ezaLong = "${ezaBase} -l --header --mounts --smart-group";
in {
  options = {
    cli = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable full CLI features.";
      };
    };
  };
  config = mkIf cfg.enable (lib.mkMerge [
    {
      environment.systemPackages = with pkgs;
        [
          # -- Modern Core Tools --
          bat # Modern replacement for 'cat' with syntax highlighting and git integration
          eza # Modern replacement for 'ls' with icons, git status, and tree view
          fd # Modern replacement for 'find' - faster and more user-friendly syntax
          ripgrep # Modern replacement for 'grep' - extremely fast recursive search
          fzf # Command-line fuzzy finder - essential for history search and file navigation
          jq # Lightweight and flexible command-line JSON processor
          jless # Scroll through big JSON in the terminal, folding sections open and shut
          gron # Flatten JSON to one line per value, so plain grep can search it
          jnv # Build a jq query interactively, seeing the result as you type

          # -- System Monitoring --
          btopPackage # Resource monitor (CPU, Mem, Net) with specific support for AMD GPUs
          iftop # Display bandwidth usage on a network interface

          # -- Network Utilities --
          wget # Classic tool for retrieving files using HTTP, HTTPS, and FTP
          curl # Tool for transferring data with URLs (essential for API testing)
          git # Distributed version control system
          net-snmp # Suite of applications for the SNMP protocol (monitoring network devices)
          wakeonlan # Sends 'magic packets' to wake up compatible devices on the network
          nmap # Network discovery and security auditing tool
          dig # DNS lookup utility (part of bind-tools)
          doggo # A modern, user-friendly command-line DNS client (dig replacement)
          trippy # Network diagnostic tool (combines traceroute and ping in a TUI)
          openssl # TLS/crypto toolkit (s_client, x509 inspection, key/cert generation)
          mosquitto # mosquitto_sub / mosquitto_pub for MQTT debugging (the broker in the same package is not enabled)
          mqttui # Live view of the MQTT broker: every topic and message as it arrives
          iperf3 # Real network speed between two machines (iperf3 -c r230-nixos; the server runs there)
          testssl # Audit a site's HTTPS: certificate, protocols, weak ciphers (testssl.sh <host>)
          smartmontools # Disk health by hand: smartctl -a /dev/nvme0n1

          # -- General Utilities --
          difftastic # Structural diff tool that compares code logic, not just text lines
          vivid # Generator for LS_COLORS with support for multiple themes
          tealdeer # Fast implementation of tldr - simplified, community-driven man pages
          tabiew # Terminal-based CSV and TSV viewer
          xxd # Hex dump utility (creates hex dump or restores from one)
          yq-go # jq for YAML, installed as 'yq' (the name the agents' allow-list already has)
          dust # Modern replacement for 'du' - sizes as a tree with bars
          gdu # Interactive disk usage browser: walk a disk and delete what fills it
          sqlite.bin

          # -- Archiving --
          zip # Packager for .zip files
          unzip # Extractor for .zip files
          unar # Multi-format unarchiver (handles zip, rar, 7z, tar, etc.)
          _7zz # Command line version of 7-Zip

          # -- Development --
          python3 # Python interpreter
          nurl # Print the fetcher + hash for a source: nurl https://github.com/owner/repo v1.2
          hyperfine # Time commands properly: repeated runs, mean and spread, comparisons
        ]
        # Linux-only (procfs/sysfs/ACPI/PCI/USB); macOS has its own equivalents
        # (and ships the BSD nc that netcat-openbsd is a port of).
        ++ lib.optionals (!isDarwin) [
          netcat-openbsd # Networking utility (TCP/UDP reader/writer). OpenBSD version has better features than GNU.
          iotop # Top-like interface for monitoring disk I/O usage by process
          hwinfo # Detailed hardware identification tool
          inxi # Full featured CLI system information tool (great for support formatting)
          stress-ng # Tool to stress test CPU, memory, I/O, and disk
          psmisc # A set of small useful utilities: fuser, killall, pstree, peekfd
          acpi # Shows battery status and other ACPI information
          pciutils # Utilities for inspecting PCI devices (provides 'lspci')
          usbutils # Utilities for inspecting USB devices (provides 'lsusb')
          tcpdump # Packet capture on the command line (run with sudo)
          termshark # Terminal UI over tshark: Wireshark-style inspection, also over SSH
          ethtool # Network card details: driver in use (ethtool -i), link speed, offloads
          whois # Who owns a domain or IP address (macOS has its own)
        ];
      # Single source of truth — zsh.nix used to redeclare cat/ls/tree with
      # different flags, so the effective alias depended on which file was
      # evaluated last. Consolidated here.
      #
      # The eza family lives here too. Home Manager's eza zsh integration used
      # to define ls/ll/la/lla/lt in ~/.zshrc, which is sourced after
      # /etc/zshrc, so its plain `ls=eza` silently replaced the long listing
      # below (modules/apps/eza turns that integration off). Its extraOptions
      # only ever reached the shell through those aliases, so they are folded
      # in: --classify on every listing, header/mounts/smart-group on long ones.
      environment.shellAliases = {
        # ls is a function (interactiveShellInit below), not an alias.
        ll = "${ezaLong} --git";
        la = "${ezaBase} -a";
        lla = "${ezaLong} --git -a";
        lt = "${ezaBase} --tree";
        tree = "${getExe pkgs.eza} --tree --all --ignore-glob=.git"; # Tree view using eza, include hidden, skip the git database
        cat = "${getExe pkgs.bat}"; # Use bat for reading files
        top = "${getExe btopPackage}"; # Use btop for top (GPU-aware on AMD hosts)
        # grep/find/diff/... tips come from a preexec hook in
        # modules/apps/zsh/default.nix; the commands themselves are not wrapped.
      };
      # ls: the long eza listing on a terminal, the real ls everywhere else.
      # As an alias it was long in pipes too, so `ls | wc -l` counted the
      # header line and agents parsing `ls` got eza's long format; the real
      # ls also understands every ls flag (-t, -S, -1, ...), which eza does
      # not all share. POSIX syntax, so bash and zsh both take it.
      environment.interactiveShellInit = ''
        ls() {
          if [ -t 1 ]; then
            ${ezaLong} --git "$@"
          else
            command ls "$@"
          fi
        }
      '';
      # Man pages through bat (syntax-coloured). col -bx strips the overstrike
      # formatting man produces; MANROFFOPT=-c keeps groff from emitting
      # SGR escapes bat would print literally.
      environment.variables = {
        MANPAGER = "sh -c 'col -bx | ${getExe pkgs.bat} -l man -p'";
        MANROFFOPT = "-c";
      };
    }

    (lib.optionalAttrs (!isDarwin) {
      environment.shellAliases.ip = "${lib.getExe' pkgs.iproute2 "ip"} --color=auto"; # Colorize IP output
      programs.usbtop.enable = mkDefault true;
      # Capability wrappers in /run/wrappers/bin, so these run without doas
      # (and without a YubiKey touch each time). trippy and iftop get
      # cap_net_raw, iotop cap_net_admin; tcpdump is limited to the pcap group.
      programs = {
        trippy.enable = true;
        iftop.enable = true;
        iotop.enable = true;
        tcpdump.enable = true;
      };
      users.groups.pcap.members = [config.primaryUser.name];
      # macOS gets Home Manager's ssh-agent instead (modules/apps/ssh).
      programs.ssh.startAgent = mkDefault true;
    })
  ]);
}
