{
  config,
  lib,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.ntfs;
in {
  options = {
    ntfs = {
      enable = mkOption {
        type = lib.types.bool;
        # Every graphical host sees Windows disks and USB drives; the headless
        # r230 has no removable media, so it stays out of the closure.
        default = config.graphical.enable;
        description = "Enable NTFS read/write support (ntfs-3g driver + ntfsprogs tools).";
      };
    };
  };
  config = mkIf cfg.enable {
    # ntfs-3g by name, not `supportedFilesystems.ntfs`: since 26.11, `ntfs`
    # on a kernel >= 7.1 means the new in-kernel ntfs driver plus
    # ntfsprogs-plus instead. That split the hosts (desktop on 7.x got the
    # new stack, the Surface on 6.18 kept ntfs-3g), and the desktop ended up
    # with both tool sets mixed in its PATH. Naming ntfs-3g keeps one stack
    # everywhere until every host runs >= 7.1.
    #
    # This puts pkgs.ntfs3g in system.fsPackages (and so on PATH): the
    # mount.ntfs helper that `mount`, fstab and udisks2 (Dolphin's
    # removable-media mounting) dispatch to for fsType "ntfs", plus ntfsprogs
    # -- ntfsfix (clears the dirty flag Windows leaves after
    # fast-startup/hibernate, which makes ntfs-3g refuse a read-write mount),
    # mkntfs, ntfsresize, ntfsclone, ntfslabel, ntfsinfo.
    boot.supportedFilesystems.ntfs-3g = true;
  };
}
