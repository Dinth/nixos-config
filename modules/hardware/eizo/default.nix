{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.eizo;
  primaryUsername = config.primaryUser.name;

  # The profile as installed in the user's home (see xdg.dataFile below).
  installedProfile = "${config.users.users.${primaryUsername}.home}/.local/share/icc/${baseNameOf (toString cfg.iccProfile)}";

  # KWin keeps one colour profile per output, so the Eizo has to be found
  # first. Its connector is not fixed (it moves with the cable), but the
  # monitor says who it is in its EDID: bytes 8-9 are the manufacturer id,
  # and 0x15c3 is "ENC", Eizo. The DRM connector directory is named
  # card<N>-<connector>, and <connector> is the name KWin gives the output.
  assignIccProfile = pkgs.writeShellScript "eizo-icc-profile" ''
    set -euo pipefail
    found=0
    for edid in /sys/class/drm/card*-*/edid; do
      # sysfs reports every edid as size 0, so test -s would skip them all;
      # a disconnected port has no bytes, so od fails and the port is skipped.
      vendor=$(${lib.getExe' pkgs.coreutils "od"} -An -tx1 -j8 -N2 "$edid" 2>/dev/null | ${lib.getExe' pkgs.coreutils "tr"} -d ' \n') || continue
      [ "$vendor" = 15c3 ] || continue
      connector=''${edid%/edid}
      connector=''${connector##*/}
      connector=''${connector#card*-}
      echo "eizo: assigning ${installedProfile} to $connector"
      ${lib.getExe' pkgs.kdePackages.libkscreen "kscreen-doctor"} "output.$connector.iccprofile.${installedProfile}"
      found=1
    done
    if [ "$found" -eq 0 ]; then
      echo "eizo: no connected output reports an Eizo EDID; nothing assigned" >&2
    fi
  '';
in {
  options = {
    eizo = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable support for Eizo screen (DDC)";
      };
      iccProfile = mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to ICC profile file for the Eizo monitor";
      };
    };
  };
  config = mkIf cfg.enable {
    boot.kernelModules = ["i2c-dev"];
    environment.systemPackages = with pkgs; [
      ddcutil
      ddccontrol
    ];
    hardware.i2c.enable = true;

    # Add primary user to i2c group for DDC control
    users.users.${primaryUsername}.extraGroups = ["i2c"];

    home-manager.users.${primaryUsername} = {
      # Install the ICC profile at a stable path in the home directory
      # (~/.local/share/icc is also where colord scans).
      xdg.dataFile = mkIf (cfg.iccProfile != null) {
        "icc/${baseNameOf (toString cfg.iccProfile)}".source = cfg.iccProfile;
      };

      # Installing it is not enough on Wayland: KWin does not consult colord,
      # it applies whatever profile is assigned to the output in its own
      # configuration (System Settings > Display > Color Profile).
      # This makes that assignment at every login, so it survives a new
      # connector, a reinstall or a reset kwinoutputconfig.json. Retried a few
      # times because the session target can be up before KWin answers.
      systemd.user.services.eizo-icc-profile = mkIf (cfg.iccProfile != null) {
        Unit = {
          Description = "Assign the Eizo ICC profile to its KWin output";
          After = ["graphical-session.target"];
          PartOf = ["graphical-session.target"];
          StartLimitIntervalSec = 120;
          StartLimitBurst = 5;
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${assignIccProfile}";
          Restart = "on-failure";
          RestartSec = 10;
        };
        Install.WantedBy = ["graphical-session.target"];
      };

      # Disable PowerDevil DDC brightness control (glitchy i2c on this monitor)
      xdg.configFile."systemd/user/plasma-powerdevil.service.d/override.conf".text = ''
        [Service]
        Environment=POWERDEVIL_NO_DDCUTIL=1
      '';
    };
  };
}
