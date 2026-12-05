{
  config,
  options,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption optionalAttrs;
  cfg = config.virtualisation;
  primaryUsername = config.primaryUser.name;
  # Same guard as ./vms — hosts without nixvirt.nixosModules.default in
  # their flake module list don't declare options.virtualisation.libvirt,
  # so referencing it (even inside `mkIf false`) breaks evaluation.
  hasNixVirt = options ? virtualisation && options.virtualisation ? libvirt;
in {
  imports = [
    ./vms
  ];

  options = {
    virtualisation = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable virtualisation.";
      };
      virtioWindowsGuests = mkOption {
        type = lib.types.listOf (lib.types.enum ["win10" "win11"]);
        default = [];
        example = ["win11"];
        description = ''
          Windows guests that have the virtio drivers installed and so run on
          a virtio-scsi disk, a virtio NIC and virtio video instead of SATA,
          e1000e and QXL. Add a guest only after running
          virtio-win-guest-tools.exe inside it; see ./vms/default.nix for the
          two steps and how to back out.
        '';
      };
    };
  };

  # Linux only (modules/system/default.nix does not import this on macOS):
  # libvirt/QEMU/virt-manager.
  config = mkIf cfg.enable {
    users.groups.libvirtd.members = [primaryUsername];
    programs.virt-manager.enable = true;
    virtualisation =
      {
        libvirtd = {
          enable = true;
          qemu = {
            swtpm.enable = true;
            # Upstream QEMU never passes VIRGL_RENDERER_USE_VIDEO nor a
            # get_drm_fd callback, so virglrenderer's VA-API path (built
            # with -Dvideo=true in nixpkgs) stays off and guests on
            # virtio-gpu + accel3d get no hardware video decode/encode.
            # The patch enables both; guests then use Mesa's
            # virtio_gpu_drv_video.so (mesa-va-drivers on Debian/Ubuntu).
            # Scoped to libvirt so nothing else rebuilds QEMU.
            package = pkgs.qemu.overrideAttrs (old: {
              patches = (old.patches or []) ++ [./qemu-virgl-video.patch];
            });
          };
          hooks.qemu."qemu-hook-pf" = ./qemu-hook-pf.sh;
          # writeShellScript guarantees a 0555 store path. Referencing the
          # raw ./nas-power-hook.sh dropped the executable bit in the store,
          # so libvirt silently skipped the hook in qemu.d (it ignores
          # non-executable files) — the hook never ran.
          hooks.qemu."nas-power" =
            pkgs.writeShellScript "nas-power-hook"
            (builtins.readFile ./nas-power-hook.sh);
        };
        spiceUSBRedirection.enable = true;
      }
      # NixVirt declarative domain management; gated so hosts without
      # nixvirt imported still evaluate (the surface-go doesn't run VMs).
      // optionalAttrs hasNixVirt {
        libvirt.enable = true;
      };

    # libvirtd-config is the oneshot that (re)links qemu hooks into
    # /var/lib/libvirt/hooks/qemu.d on each run. Upstream leaves it a plain
    # Type=oneshot, so after it fires once it goes inactive/dead and
    # switch-to-configuration never restarts it — meaning a changed nas-power
    # hook builds into the closure but the on-disk symlink stays frozen at
    # whatever it was when the service last ran (e.g. a stale, buggy hook
    # surviving many rebuilds). RemainAfterExit makes it "active (exited)" so
    # switch restarts it whenever its definition changes, relinking the hook.
    systemd.services.libvirtd-config.serviceConfig.RemainAfterExit = true;

    home-manager.users.${primaryUsername}.dconf.settings = {
      "org/virt-manager/virt-manager/connections" = {
        autoconnect = ["qemu:///system"];
        uris = ["qemu:///system"];
      };
    };
    # libguestfs dropped: unused (no guestfish/guestmount/virt-* in shell
    # history), and it pulled a second, unpatched ~1 GiB QEMU into the
    # closure next to the virgl-patched one libvirt runs. If it comes back,
    # build it against that one:
    #   libguestfs.override { qemu = config.virtualisation.libvirtd.qemu.package; }
    environment.systemPackages = with pkgs; [
      wakeonlan
    ];

    # Networking configuration for libvirt
    networking = {
      firewall.allowedTCPPorts = [8095];
      firewall.allowedUDPPorts = [8095];
      firewall.trustedInterfaces = ["virbr0"];
      #        firewall.extraCommands = ''
      #          # PREROUTING: Redirect incoming traffic to the VM
      #          iptables -t nat -A PREROUTING -i enp5s0 -p tcp --dport 8095 -j DNAT --to-destination 192.168.122.132:8095
      #          iptables -t nat -A PREROUTING -i enp5s0 -p udp --dport 8095 -j DNAT --to-destination 192.168.122.132:8095
      #
      #          # POSTROUTING: Masquerade outgoing traffic from the VM network
      #          iptables -t nat -A POSTROUTING -s 192.168.122.0/24 -o enp5s0 -j MASQUERADE
      #          iptables -t nat -A POSTROUTING -d 192.168.122.132 -p tcp --dport 8095 -j SNAT --to-source 10.10.10.10
      #          iptables -t nat -A POSTROUTING -d 192.168.132 -p udp --dport 8095 -j SNAT --to-source 10.10.10.10
      #        '';
      #         nat = {
      #           enable = true;
      #           internalInterfaces = [ "virbr0" ];
      #           externalInterface = "enp5s0";
      #          forwardPorts = [ {
      #            sourcePort = 8095;        # Port on the host
      #            proto = "tcp";            # Protocol (tcp/udp)
      #            destination = "192.168.122.132:8095"; # VM IP and port
      #          } {
      #            sourcePort = 8095;        # Port on the host
      #            proto = "udp";            # Protocol (tcp/udp)
      #            destination = "192.168.122.132:8095"; # VM IP and port
      #          } ];
      #         };
    };

    # NOT USING VIRTUALBOX ON LINUX ANYMORE, LEAVING THE CODE FOR OTHERS
    #       systemd.user.services.virtualbox-suspend-inhibitor = {
    #         description = "Suspend Inhibitor for VirtualBox";
    #         after = [ "graphical-session.target" ];
    #         wantedBy = [ "graphical-session.target" ];
    #         serviceConfig = {
    #           ExecStart = ''
    #             ${lib.getExe pkgs.bash} -c " \
    #               while true; do \
    #                 # Wait until a VM is running \
    #                 while ! ${lib.getExe' pkgs.virtualbox "VBoxManage"} list runningvms | ${lib.getExe pkgs.gnugrep} -q '.'; do \
    #                   sleep 30; \
    #                 done; \
    #                 \
    #                 echo 'VM detected. Acquiring suspend lock.'; \
    #                 \
    #                 # Inhibit suspend while VMs are active. The lock is held for the duration of this command. \
    #                 ${lib.getExe' pkgs.systemd "systemd-inhibit"} --what=sleep --who='VirtualBox' --why='A Virtual Machine is running' \
    #                 ${lib.getExe pkgs.bash} -c 'while ${lib.getExe' pkgs.virtualbox "VBoxManage"} list runningvms | ${lib.getExe pkgs.gnugrep} -q \".\"; do sleep 30; done'; \
    #                 \
    #                 echo 'Last VM shut down. Releasing suspend lock.'; \
    #               done \
    #             "
    #           '';
    #           Restart = "always";
    #           RestartSec = "10";
    #         };
    #       };
  };
}
