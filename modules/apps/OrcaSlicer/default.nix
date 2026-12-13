{
  config,
  pkgs,
  lib,
  home-manager,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.orcaslicer;
  primaryUsername = config.primaryUser.name;
in {
  options = {
    orcaslicer = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable Orca slicer.";
      };
      userId = mkOption {
        type = lib.types.str;
        default = "3210423684";
        description = ''
          OrcaSlicer stores per-user filament presets under
          config/OrcaSlicer/user/<userId>/. This is the numeric id of the
          logged-in MakerWorld/Bambu account (visible as the folder name in
          ~/.config/OrcaSlicer/user/). The declaratively-managed filament
          profiles are installed under this id, so it must match the account
          Orca is signed in as or the presets won't load.
        '';
      };
      printers = mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            name = mkOption {
              type = lib.types.str;
              description = "Display name shown in Orca's Device tab.";
            };
            ip = mkOption {
              type = lib.types.str;
              description = "LAN IP the slicer connects to (MQTT 8883, FTPS 990, camera 6000).";
            };
          };
        });
        default = {
          "01P00C490900367" = {
            name = "BambuLab-P1S";
            ip = "10.25.0.40"; # IoT VLAN; was 10.10.25.40 before the renumber
          };
        };
        description = ''
          Bambu printers keyed by serial number. SSDP discovery (UDP 2021) is
          broadcast and does not cross pfSense from the workstation VLAN, so
          Orca never learns a changed IP on its own and fails with
          "Connect ... failed! code=-1". Activation pins local_machines.<sn>
          in OrcaSlicer.conf to these values. The access code is left as Orca
          stored it.
        '';
      };
    };
  };
  config = mkIf cfg.enable {
    # f3d: a fast viewer for STL, 3MF, STEP, OBJ and glTF. It also ships
    # freedesktop .thumbnailer files, which Dolphin uses for file types none
    # of its own plugins cover (KIO 6.6 and later). A system package, so
    # those files land under share/thumbnailers in the system profile, where
    # Dolphin looks. The entries themselves are switched on in
    # modules/system/kde.nix, where the preview list is pinned.
    environment.systemPackages = [pkgs.f3d];
    environment.pathsToLink = ["/share/thumbnailers"];
    # No firewall ports: 2021 (Bambu discovery), 1900 (SSDP) and 5353 (mDNS)
    # were opened for printer discovery, which never reaches this VLAN (see
    # the printers option above); the printer is reached by its pinned IP.
    home-manager.users.${primaryUsername} = {
      home.packages = with pkgs; [
        orca-slicer # Slicer for 3d projects
        openscad # Parametric CAD: the model is a script, so it diffs and agents can write it
      ];
      # OrcaSlicer.conf is mutable app state (Orca rewrites it on exit), so it
      # can't be an xdg.configFile; patch just the printer entries in place.
      home.activation.orcaslicerPrinters = home-manager.lib.hm.dag.entryAfter ["writeBoundary"] ''
        conf="$HOME/.config/OrcaSlicer/OrcaSlicer.conf"
        if [ -f "$conf" ]; then
          if ${lib.getExe' pkgs.procps "pgrep"} -u "$USER" -f '/bin/orca-slicer' >/dev/null; then
            echo "orcaslicer: Orca is running; printer IPs not updated (it would overwrite them on exit)" >&2
          else
            tmp="$(mktemp "$conf.XXXXXX")"
            if ${lib.getExe pkgs.jq} --argjson p ${lib.escapeShellArg (builtins.toJSON cfg.printers)} '
                reduce ($p | to_entries[]) as $e (.;
                  .local_machines[$e.key] += {dev_ip: $e.value.ip, dev_name: $e.value.name})
              ' "$conf" >"$tmp"; then
              if cmp -s "$tmp" "$conf"; then rm -f "$tmp"; else run mv "$tmp" "$conf"; fi
            else
              rm -f "$tmp"
              echo "orcaslicer: could not parse $conf; printer IPs not updated" >&2
            fi
          fi
        fi
      '';
      # Orca keeps each kind of user preset in its own directory and only
      # reads filament presets from filament/ and print (process) presets
      # from process/.
      xdg.configFile."OrcaSlicer/user/${cfg.userId}/filament" = {
        source = ./profiles/filament;
        recursive = true;
      };
      xdg.configFile."OrcaSlicer/user/${cfg.userId}/process" = {
        source = ./profiles/process;
        recursive = true;
      };
      xdg.mimeApps = {
        defaultApplications = {
          # 1. 3D Model Formats
          "model/stl" = "OrcaSlicer.desktop";
          "model/3mf" = "OrcaSlicer.desktop";
          "application/vnd.ms-package.3dmanufacturing-3dmodel+xml" = "OrcaSlicer.desktop"; # Official 3MF mime
          "model/step" = "OrcaSlicer.desktop";
          "application/step" = "OrcaSlicer.desktop";
          "model/obj" = "OrcaSlicer.desktop";

          # 2. Machine Code
          "text/x-gcode" = "OrcaSlicer.desktop";

          # 3. URL Schemes
          "x-scheme-handler/orcaslicer" = "OrcaSlicer.desktop";
          "x-scheme-handler/bambustudio" = "OrcaSlicer.desktop"; # MakerWorld
          "x-scheme-handler/prusaslicer" = "OrcaSlicer.desktop"; # Printables
        };
      };
    };
  };
}
