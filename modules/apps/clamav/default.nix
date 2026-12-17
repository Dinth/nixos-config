{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.clamav;

  # Scale the scan thread pools to the host. The default (16/12) suits the
  # multi-core desktop; the 2-core/4-thread Surface Go would just thrash, so
  # the tablet gets a leaner pool. Server has clamav.enable = false anyway.
  maxThreads =
    if machineType == "tablet"
    then 4
    else 16;
  onAccessMaxThreads =
    if machineType == "tablet"
    then 2
    else 12;

  # One line per detection, whichever scanner made it. A session service
  # watches this file and turns each new line into a desktop notification;
  # going through a file is what gets the news from the clamav user (and
  # from root, for the scheduled scan) into the desktop session without
  # either of them needing access to the session bus.
  detectionLog = "/var/log/clamav/detections.log";

  # clamd runs this for every detection (on-access and clamdscan alike), as
  # the clamav user, with the signature and the file name in the environment.
  # With fd passing the "file name" can be a descriptor rather than a path;
  # the path is then in `journalctl -u clamav-clamonacc`.
  virusEvent = pkgs.writeShellScript "clamav-virus-event" ''
    printf '%s  %s  %s\n' \
      "$(${lib.getExe' pkgs.coreutils "date"} '+%F %T')" \
      "''${CLAM_VIRUSEVENT_VIRUSNAME:-unknown signature}" \
      "''${CLAM_VIRUSEVENT_FILENAME:-unknown file}" >> ${detectionLog}
  '';

  # The scheduled clamscan has no clamd behind it, so no VirusEvent. Its exit
  # status says the same thing: 1 means infected files were found.
  recordScanResult = pkgs.writeShellScript "clamscan-record-result" ''
    if [ "''${EXIT_STATUS:-0}" = 1 ]; then
      printf '%s  %s\n' \
        "$(${lib.getExe' pkgs.coreutils "date"} '+%F %T')" \
        "scheduled scan found infected files (journalctl -u clamscan)" >> ${detectionLog}
    fi
  '';

  resleepAfterScan = pkgs.writeShellScript "clamscan-resleep" ''
    set -euo pipefail
    # Back to sleep only if we were woken with the lid closed.
    if grep -qs closed /proc/acpi/button/lid/*/state; then
      ${lib.getExe' pkgs.systemd "systemctl"} --no-block suspend-then-hibernate
    fi
  '';

  notifyDetection = pkgs.writeShellScript "clamav-detection-notify" ''
    line=$(${lib.getExe' pkgs.coreutils "tail"} -n 1 ${detectionLog})
    [ -n "$line" ] || exit 0
    ${lib.getExe' pkgs.libnotify "notify-send"} \
      --urgency=critical \
      --app-name=ClamAV \
      --icon=dialog-warning \
      "ClamAV found malware" \
      "$line
    All detections: ${detectionLog}"
  '';
in {
  options = {
    clamav = {
      enable = mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable ClamAV antivirus services";
      };
      resident.enable = mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Keep clamd running with the signature DB resident (~1 GB RAM). Required
          for on-access scanning. When false, a scheduled standalone clamscan
          (scheduledScan) runs instead and the memory is only used while it scans.
        '';
      };
      scheduledScan = {
        enable = mkOption {
          type = lib.types.bool;
          default = !cfg.resident.enable;
          defaultText = lib.literalExpression "!config.clamav.resident.enable";
          description = "Run a periodic standalone clamscan (no clamd needed).";
        };
        onCalendar = mkOption {
          type = lib.types.str;
          default = "*-*-* 03:00:00";
          description = "When to run the scheduled scan (systemd.time(7)).";
        };
        wakeSystem = mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Wake the machine from suspend for the scan, and suspend it again
            afterwards if the lid is still closed.
          '';
        };
      };
      accessScanning = {
        enable = mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable on-access file scanning";
        };
        homeDirectories = mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "Downloads"
          ];
          description = "Directories to scan on access, relative to the home directory of each user";
        };
        directories = mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "/run/media"
            "/tmp"
          ];
          description = "Additional directories to scan on access. Must be absolute paths.";
        };
      };
    };
  };
  config = mkIf cfg.enable (
    let
      allNormalUsers = lib.attrsets.filterAttrs (_: u: u.isNormalUser) config.users.users;
      allACScanHomeDirs =
        builtins.concatMap (
          dir: lib.attrsets.mapAttrsToList (_: u: u.home + "/" + dir) allNormalUsers
        )
        cfg.accessScanning.homeDirectories;
    in
      mkMerge [
        # ── Base on-demand stack ─────────────────────────────────────
        # clamd + freshclam + fangfrisch signature feeds + the scheduled
        # scanner. Runs whenever clamav.enable is set.
        {
          services.clamav = {
            daemon = {
              enable = cfg.resident.enable;
              settings = {
                LogFile = "/var/log/clamav/clamav.log";
                DatabaseDirectory = "/var/lib/clamav";
                ExtendedDetectionInfo = "yes";
                MaxFileSize = "250M";
                MaxScanSize = "4000M";
                MaxScanTime = "60000";
                MaxRecursion = 3;
                MaxFiles = 5000;
                StreamMaxLength = "100M";
                BytecodeTimeout = "60000";
                User = "clamav";
                ScanPE = true;
                ScanELF = true;
                ScanMail = true;
                ScanArchive = true;
                ScanHTML = true;
                ScanOLE2 = true;
                ScanPDF = true;
                ScanSWF = true;
                MaxThreads = maxThreads;
                MaxQueue = 200;
                CrossFilesystems = false;
                VirusEvent = "${virusEvent}";
              };
            };
            updater = {
              enable = true;
              settings = {
                UpdateLogFile = "/var/log/clamav/freshclam.log";
                DatabaseDirectory = "/var/lib/clamav";
                CompressLocalDatabase = false;
              };
              interval = "daily";
              frequency = 1;
            };
            fangfrisch = {
              enable = true;
              interval = "daily";
              settings = {
                DEFAULT.db_url = "sqlite:////var/lib/clamav/fangfrisch_db.sqlite";
                DEFAULT.local_directory = "/var/lib/clamav";
                DEFAULT.log_level = "INFO";
                urlhaus.enabled = "yes";
                urlhaus.max_size = "2MB";
                sanesecurity.enabled = "yes";
              };
            };
            scanner = {
              scanDirectories = [
                "/home"
                "/tmp"
                "/run/media"
                "/run/user"
              ];
              interval = "*-*-* 09:00:00";
            };
          };
          systemd.services.clamav-fangfrisch-init = {
            after = ["network-online.target"];
            wants = ["network-online.target"];
          };
          systemd.services.clamav-fangfrisch = {
            after = ["network-online.target"];
            wants = ["network-online.target"];
          };
          systemd.tmpfiles.rules = [
            "d /var/log/clamav 0755 clamav clamav - -"
            # World-readable so the session service below can read it.
            "f ${detectionLog} 0644 clamav clamav - -"
          ];
        }

        # ── Keep clamd's socket across a clamd restart ───────────────
        # nixpkgs puts the systemd socket (clamav-daemon.socket) at
        # /run/clamav/clamd.ctl, inside clamav-daemon.service's own
        # RuntimeDirectory. systemd deletes a RuntimeDirectory when its
        # service stops, so any restart of clamd on its own (a rebuild that
        # changes clamd.conf or the clamav package) unlinks the socket file
        # while the socket unit keeps listening on the orphaned inode.
        # Nothing can connect to clamd by path after that, clamonacc's start
        # times out and every following switch fails with status 4.
        # The socket unit outlives the service, so the directory must too.
        (mkIf cfg.resident.enable {
          systemd.services.clamav-daemon.serviceConfig.RuntimeDirectoryPreserve = "yes";
        })

        # ── Desktop notification for a detection ─────────────────────
        # Without this a hit only shows in the journal and as a file moved
        # to quarantine. The path unit fires when a line is appended to
        # detectionLog; the notification is critical, so Plasma keeps it on
        # screen until dismissed (also for a hit found while away).
        (mkIf config.graphical.enable {
          systemd.user.paths.clamav-detection-notify = {
            description = "Watch the ClamAV detection log";
            wantedBy = ["graphical-session.target"];
            partOf = ["graphical-session.target"];
            pathConfig.PathModified = detectionLog;
          };
          systemd.user.services.clamav-detection-notify = {
            description = "Desktop notification for a ClamAV detection";
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${notifyDetection}";
            };
          };
        })

        # ── On-access scanning (fanotify) ────────────────────────────
        # The clamonacc daemon and its OnAccess* clamd settings only exist
        # when accessScanning.enable is set. This is the heavy path — it
        # holds the signature DB resident and scans on every open.
        (mkIf cfg.accessScanning.enable {
          assertions = [
            {
              assertion = cfg.resident.enable;
              message = "clamav.accessScanning needs clamav.resident.enable (clamonacc talks to clamd).";
            }
          ];
          clamav.accessScanning.directories = allACScanHomeDirs;
          services.clamav.daemon.settings = {
            OnAccessIncludePath = cfg.accessScanning.directories;
            OnAccessPrevention = false;
            OnAccessExtraScanning = false;
            OnAccessExcludeUname = "clamav";
            # clamonacc runs as root (fanotify needs CAP_SYS_ADMIN), so its own
            # reads of a watched file re-trigger the event that caused them and
            # the same file gets rescanned forever. ExcludeUname only covers
            # clamd's uid, not clamonacc's. Note this is the *RootUID* knob --
            # OnAccessExcludeUID with a value of 0 disables exclusions entirely
            # rather than excluding root.
            OnAccessExcludeRootUID = true;
            OnAccessMaxFileSize = "100M";
            OnAccessMaxThreads = onAccessMaxThreads;
          };
          systemd.services."clamav-clamonacc" = {
            description = "ClamAV On-Access Scanner";
            documentation = ["man:clamonacc(8)" "man:clamd.conf(5)" "https://docs.clamav.net/"];
            requires = ["clamav-daemon.service"];
            after = ["clamav-daemon.service"];
            wantedBy = ["multi-user.target"];
            serviceConfig = {
              Type = "simple";
              # Root required for fanotify (CAP_SYS_ADMIN), but capabilities are restricted
              User = "root";
              ExecStartPre = ''${lib.getExe pkgs.bash} -c "while [ ! -S /run/clamav/clamd.ctl ]; do sleep 1; done"'';
              ExecStart = ''${lib.getExe' pkgs.clamav "clamonacc"} -F -c /etc/clamav/clamd.conf --move /var/lib/quarantine --fdpass --allmatch'';
              StandardOutput = "journal";
              StandardError = "journal";
              ExecReload = ''${lib.getExe' pkgs.coreutils "kill"} -USR2 $MAINPID'';
              # Capability restrictions - only what fanotify needs
              CapabilityBoundingSet = "CAP_SYS_ADMIN CAP_DAC_READ_SEARCH";
              AmbientCapabilities = "CAP_SYS_ADMIN CAP_DAC_READ_SEARCH";
              # Hardening (relaxed - scanner needs broad filesystem read access)
              PrivateTmp = true;
              PrivateDevices = true;
              PrivateNetwork = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectControlGroups = true;
              NoNewPrivileges = true;
              RestrictSUIDSGID = true;
              LockPersonality = true;
              RestrictRealtime = true;
            };
          };
          systemd.tmpfiles.rules = [
            "d /var/lib/quarantine 0755 root root - -"
          ];
        })

        # ── Scheduled standalone scan ────────────────────────────────
        # For hosts without a resident clamd (the tablet): clamscan loads the
        # signature DB itself, so the ~1 GB is only held while scanning. The
        # timer can wake the machine from suspend; an inhibitor keeps the
        # closed lid from re-suspending it mid-scan, and if the lid is still
        # closed afterwards the machine goes back to sleep.
        (mkIf cfg.scheduledScan.enable {
          systemd.services.clamscan = {
            description = "Scheduled ClamAV scan (standalone clamscan)";
            documentation = ["man:clamscan(1)"];
            # Refresh signatures first; a failed update (no network yet)
            # must not block the scan, hence wants rather than requires.
            wants = ["network-online.target" "clamav-freshclam.service"];
            after = ["network-online.target" "clamav-freshclam.service"];
            serviceConfig = {
              Type = "oneshot";
              Nice = 19;
              IOSchedulingClass = "idle";
              # Exit 1 = infection found: leave the unit failed so it shows up.
              ExecStart = lib.concatStringsSep " " ([
                  (lib.getExe' pkgs.systemd "systemd-inhibit")
                  "--what=sleep:idle:handle-lid-switch"
                  "--who=clamscan"
                  "--why=Scheduled_virus_scan"
                  "--mode=block"
                  (lib.getExe' pkgs.clamav "clamscan")
                  "--database=/var/lib/clamav"
                  "--recursive"
                  "--infected"
                  "--allmatch"
                  "--cross-fs=no"
                  "--max-filesize=250M"
                  "--max-scansize=4000M"
                  "--max-recursion=3"
                  "--max-files=5000"
                ]
                ++ config.services.clamav.scanner.scanDirectories);
              # Record a hit first, then (if woken for the scan) go back to sleep.
              ExecStopPost =
                ["${recordScanResult}"]
                ++ lib.optional cfg.scheduledScan.wakeSystem "${resleepAfterScan}";
            };
          };
          systemd.timers.clamscan = {
            description = "Timer for the scheduled ClamAV scan";
            wantedBy = ["timers.target"];
            timerConfig = {
              OnCalendar = cfg.scheduledScan.onCalendar;
              Persistent = true;
              WakeSystem = cfg.scheduledScan.wakeSystem;
            };
          };
        })
      ]
  );
}
