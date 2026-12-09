{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf;
  cfg = config.graphical;
  primaryUsername = config.primaryUser.name;
in {
  config = mkIf cfg.enable {
    # nextcloud-client 35.0.3 fails to compile against Qt 6.12.1 (QFileInfo
    # used through a forward declaration). nixpkgs backported the upstream fix
    # to release-26.11 on 2026-12-06 (8cc393f), after the nixos-26.11 channel
    # we are pinned to. Same patch, applied only while nixpkgs lacks it: once
    # the channel catches up this overlay is a no-op and can be deleted.
    nixpkgs.overlays = [
      (_: prev: {
        nextcloud-client = prev.nextcloud-client.overrideAttrs (old: let
          name = "nextcloud-qt6.12.1-support.patch";
          patches = old.patches or [];
        in
          lib.optionalAttrs (!lib.any (p: (p.name or "") == name) patches) {
            patches =
              patches
              ++ [
                (pkgs.fetchpatch2 {
                  inherit name;
                  url = "https://github.com/nextcloud/desktop/commit/92686eb1eb2a2ae93170808338141e3d5823b13e.diff?full_index=1";
                  hash = "sha256-jYsh5+1kuWnPPVi0B1kOnjEGIAdiod1/shb8nFb4SB0=";
                })
              ];
          });
      })
    ];

    home-manager.users.${primaryUsername} = {
      services.nextcloud-client = {
        enable = true;
        startInBackground = true;
      };
      # Delay startup to avoid race condition with Qt shared memory
      systemd.user.services.nextcloud-client.Service.ExecStartPre = "${pkgs.coreutils}/bin/sleep 3";
    };
  };
}
