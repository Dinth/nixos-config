{
  config,
  lib,
  pkgs,
  options,
  ...
}:
# NixVirt declarative VM management
#
# WARNING: When domains are defined here, NixVirt operates in fully declarative mode.
# Any libvirt domain NOT declared in Nix will be DELETED on rebuild
# (disk images are preserved, but VM definitions are removed).
let
  inherit (lib) mkIf elem optionalAttrs;
  hostname = config.networking.hostName;

  # All VMs run on desktop only
  runOnHosts = ["dinth-nixos-desktop"];

  # Check if NixVirt module is loaded
  hasNixVirt = options ? virtualisation && options.virtualisation ? libvirt;

  # win10.xml and win11.xml are templates: their @...@ placeholders are the
  # devices that differ before and after a guest has the virtio drivers.
  #
  # Both guests were installed on a SATA disk with an emulated e1000e NIC and
  # QXL video. Windows cannot boot from virtio storage it has no driver for,
  # so moving them over takes two rebuilds:
  #   1. As it is by default: the old devices, plus the virtio-win driver CD
  #      and an empty virtio-scsi controller. Boot the guest, run
  #      virtio-win-guest-tools.exe from the CD, shut it down. The controller
  #      is there so that Windows binds the storage driver to real hardware
  #      rather than only staging it.
  #   2. Add the guest to virtualisation.virtioWindowsGuests: the disk moves
  #      onto the virtio-scsi controller, NIC and video become virtio, and the
  #      driver CD is detached, so its ISO leaves the system closure.
  # A guest that stops at INACCESSIBLE_BOOT_DEVICE after step 2 was switched
  # before its storage driver was active: take it out of the list again and
  # it is back on SATA with nothing lost. Running
  # `bcdedit /set {current} safeboot minimal` in the guest before step 2 (and
  # `bcdedit /deletevalue {current} safeboot` after the first boot) forces
  # Windows to load the driver if it will not on its own.
  #
  # NixVirt redefines a domain whose XML changed and may restart one that is
  # running, so shut the guests down before a rebuild that changes these.
  windowsDomain = name: let
    devices =
      if elem name config.virtualisation.virtioWindowsGuests
      then {
        "@diskBus@" = "scsi";
        "@nicModel@" = "virtio";
        "@videoModel@" = "<model type='virtio' heads='1' primary='yes'/>";
        "@driverCd@" = "";
      }
      else {
        "@diskBus@" = "sata";
        "@nicModel@" = "e1000e";
        "@videoModel@" = "<model type='qxl' ram='65536' vram='65536' vgamem='16384' heads='1' primary='yes'/>";
        "@driverCd@" = ''
          <disk type='file' device='cdrom'>
            <driver name='qemu' type='raw'/>
            <source file='${pkgs.virtio-win.src}'/>
            <target dev='sdc' bus='sata'/>
            <readonly/>
            <address type='drive' controller='0' bus='0' target='0' unit='2'/>
          </disk>
        '';
      };
  in
    pkgs.writeText "${name}.xml" (builtins.replaceStrings (lib.attrNames devices) (lib.attrValues devices) (builtins.readFile ./${name}.xml));
in {
  config = optionalAttrs hasNixVirt (mkIf (config.virtualisation.enable && elem hostname runOnHosts) {
    virtualisation.libvirt.connections."qemu:///system" = {
      networks = [
        {
          definition = ./default-network.xml;
          active = true;
        }
      ];
      domains = [
        {definition = windowsDomain "win11";}
        {definition = windowsDomain "win10";}
        {definition = ./macos.xml;}
        {definition = ./linuxmint.xml;}
        {definition = ./kali.xml;}
      ];
    };
  });
}
