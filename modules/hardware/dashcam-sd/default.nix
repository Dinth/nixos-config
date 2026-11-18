{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.dashcam-sd;
  primaryUsername = config.primaryUser.name;
  primaryUid = config.users.users.${primaryUsername}.uid;

  # udisks2 mounts removable media under here, naming the mountpoint after the
  # volume label (e.g. CAM) or, when the dashcam reformats the card and drops
  # the label, after the FS UUID (e.g. 18D8-8389). So we must NOT hardcode the
  # label-based path — we watch the media root and detect the card by its
  # distinctive directory structure instead.
  mediaRoot = "/run/media/${primaryUsername}";

  backupScript = pkgs.writeShellScript "dashcam-backup" ''
    set -euo pipefail

    MEDIA_ROOT="${mediaRoot}"
    TARGET="/home/${primaryUsername}/Documents/Dashcam/"

    mkdir -p "$TARGET"

    export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${toString primaryUid}/bus"
    notify() {
      ${pkgs.libnotify}/bin/notify-send -a "Dashcam Backup" "$1" "$2"
    }

    shopt -s nullglob

    # udisks2 creates the mountpoint directory (which is what fires the path
    # unit) a moment before the filesystem is mounted on it, and the mount
    # itself raises no further event on the media root. Scanning straight away
    # saw an empty directory, concluded "no dashcam card" and exited, so the
    # card was never backed up. Wait (bounded) until every entry under the
    # media root is a real mountpoint before scanning.
    for _ in $(${pkgs.coreutils}/bin/seq 1 30); do
      pending=0
      for dir in "$MEDIA_ROOT"/*/; do
        ${pkgs.util-linux}/bin/mountpoint -q "$dir" || pending=1
      done
      [ "$pending" -eq 0 ] && break
      sleep 1
    done

    # Scan every mounted removable volume for the dashcam's locked-clip folder.
    # Matching on structure (DCIM/Movie/RO) makes this independent of the volume
    # label, which the camera loses/changes on each reformat.
    found=0
    total_new=0
    total_failed=0
    failed_names=""
    for card in "$MEDIA_ROOT"/*/; do
      src="''${card}DCIM/Movie/RO/"
      [ -d "$src" ] || continue
      found=1

      count_before=$(find "$TARGET" -type f 2>/dev/null | wc -l)

      # Copy newest clips first. The card carries the odd unreadable clip —
      # typically a recording truncated when the car was switched off mid-write.
      # A single I/O error used to abort rsync before it reached the recent
      # footage, silently dropping the clips that matter most while older ones
      # were already saved. Feeding an explicit newest-first file list secures
      # recent footage first, and per-file transfers stop one unreadable clip
      # from killing the whole batch.
      while IFS= read -r -d "" clip; do
        name=$(${pkgs.coreutils}/bin/basename "$clip")
        if ${lib.getExe pkgs.rsync} -a --ignore-existing "$clip" "$TARGET"; then
          :
        else
          total_failed=$((total_failed + 1))
          failed_names="''${failed_names}''${name}\n"
        fi
      done < <(${pkgs.findutils}/bin/find "$src" -maxdepth 1 -type f -printf '%T@\t%p\0' \
        | ${pkgs.coreutils}/bin/sort -z -rn \
        | ${pkgs.gnused}/bin/sed -z 's/^[^\t]*\t//')

      count_after=$(find "$TARGET" -type f | wc -l)
      total_new=$((total_new + count_after - count_before))
    done

    # No dashcam card present (path unit also fires for other removable media).
    [ "$found" -eq 1 ] || exit 0

    if [ "$total_failed" -gt 0 ]; then
      notify "Backup: $total_failed unreadable" \
        "$total_new new synced; $total_failed clip(s) unreadable (likely truncated mid-write):\n''${failed_names}"
    elif [ "$total_new" -gt 0 ]; then
      notify "Backup Complete" "$total_new new files synced to ~/Documents/Dashcam"
    else
      notify "Backup Complete" "No new files to sync"
    fi
  '';

  # Parking-mode footage is a ~2 fps time-lapse from a camera that does not
  # move, so "someone left something behind" is a scene change that never
  # reverts. flytip_watch.py finds those and writes an evidence bundle per hit;
  # see its docstring for the method.
  flytipPython = pkgs.python3.withPackages (p: [p.numpy p.opencv4]);
  flytipTriageArgs = lib.optionals (cfg.flytipWatch.triageModel != null) [
    "--vlm-url"
    "http://127.0.0.1:${toString config.llamaCpp.port}/v1"
    "--vlm-model"
    cfg.flytipWatch.triageModel
  ];
  flytipOut = "/home/${primaryUsername}/Documents/Dashcam/flytipping";

  flytipScript = pkgs.writeShellScript "dashcam-flytip" ''
    set -euo pipefail

    MEDIA_ROOT="${mediaRoot}"
    OUT="${flytipOut}"
    STATE="''${STATE_DIRECTORY:-$HOME/.local/state/dashcam-flytip}"
    mkdir -p "$OUT" "$STATE"

    export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${toString primaryUid}/bus"
    notify() {
      ${pkgs.libnotify}/bin/notify-send -a "Dashcam fly-tipping watch" "$@"
    }

    shopt -s nullglob
    for card in "$MEDIA_ROOT"/*/; do
      # The A129 writes parking clips to DCIM/Parking. Locked parking clips
      # in DCIM/Movie/RO are deliberately not scanned: those are kept by the
      # backup anyway and were locked for a reason of their own.
      src="''${card}DCIM/Parking"

      # Reads straight off the card (a night is several GB; only the hits are
      # copied). Pulling the card mid-scan fails the run without touching the
      # state file, so those clips are picked up again on the next insert.
      if ! ${flytipPython}/bin/python3 ${./flytip_watch.py} "$src" \
        --out "$OUT" --state "$STATE/scanned.json" \
        --ffmpeg ${lib.getExe pkgs.ffmpeg-headless} \
        ${lib.escapeShellArgs (flytipTriageArgs ++ cfg.flytipWatch.extraArgs)}; then
        notify -u critical "Parking scan failed" \
          "Card removed too early? Re-insert it to finish the scan."
        exit 1
      fi

      clips=$(${lib.getExe pkgs.jq} '.clips' "$OUT/last-run.json")
      hits=$(${lib.getExe pkgs.jq} '[.events[] | select(.suspicious)] | length' "$OUT/last-run.json")
      if [ "$hits" -gt 0 ]; then
        notify -u critical "$hits possible fly-tip(s) to review" \
          "Something appeared or vanished and stayed that way in $clips parking clip(s).\nOpen $OUT/index.html"
      elif [ "$clips" -gt 0 ]; then
        notify "Parking footage scanned" "$clips clip(s), nothing left behind."
      fi
    done
  '';
in {
  options = {
    dashcam-sd = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable automatic dashcam SD card backup";
      };

      flytipWatch = {
        enable = mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            After each card backup, scan the parking-mode clips on the card
            for objects that were left in view and stayed there (fly-tipping),
            and save before/after stills plus the original clip of each hit
            under ~/Documents/Dashcam/flytipping.
          '';
        };

        triageModel = mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Qwen3.5-9B-Q6_K";
          description = ''
            Vision model id on this machine's llama-server (llamaCpp module)
            that looks at each hit and separates dumped objects from lights,
            shadows and vehicles; only the former raise a notification. Must
            have an mmproj configured in the llama-server preset file. null
            skips triage and reports every hit.

            Stays on this machine on purpose: the stills show the street and
            its residents. On four days of real parking footage (202 clips,
            rain, day and night) Qwen3.5-9B cleared 19 of the 20 hits left
            after the position/churn filters, and kept 12 of 15 pasted-in
            test objects (missed: dark bags in dark rear shots, one
            mattress), ~4 s each; gemma4:12b called most light changes
            dumped objects. Loading it
            evicts whatever model llama-server had resident (--models-max 1).
          '';
        };

        extraArgs = mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          example = ["--min-persist" "300"];
          description = "Extra flytip_watch.py arguments (thresholds; see --help).";
        };
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.flytipWatch.triageModel == null || (config.llamaCpp.enable or false);
        message = "dashcam-sd.flytipWatch.triageModel needs llamaCpp.enable (triage runs on the local llama-server).";
      }
    ];

    # Watch the media root rather than a label-specific path; udisks2 mounts
    # don't create system-level .mount units, so a systemd.path watching for
    # new entries under the media root is the reliable trigger. PathModified
    # fires whenever a volume is mounted/unmounted here, even when other
    # removable drives are already present.
    systemd.paths.dashcam-backup = {
      description = "Watch for dashcam SD card mount";
      wantedBy = ["multi-user.target"];
      pathConfig = {
        PathModified = mediaRoot;
        Unit = "dashcam-backup.service";
      };
    };

    systemd.services.dashcam-backup = {
      description = "Backup dashcam footage from SD card";

      serviceConfig = {
        Type = "oneshot";
        User = primaryUsername;
        ExecStart = backupScript;
        # Large card syncs are background work — keep them off the critical path
        # so the desktop stays responsive while footage copies.
        IOSchedulingClass = "idle";
        Nice = 19;
      };
      # Chained rather than given its own path unit: the backup already waits
      # for the card to be mounted, and the two should not fight over the SD
      # reader.
      onSuccess = lib.optionals cfg.flytipWatch.enable ["dashcam-flytip.service"];
    };

    systemd.services.dashcam-flytip = mkIf cfg.flytipWatch.enable {
      description = "Scan dashcam parking footage for fly-tipping";

      serviceConfig = {
        Type = "oneshot";
        User = primaryUsername;
        ExecStart = flytipScript;
        StateDirectory = "dashcam-flytip";
        # Decoding a night of footage takes a few minutes of all cores; keep
        # it strictly behind whatever the desktop is doing.
        IOSchedulingClass = "idle";
        Nice = 19;
        CPUWeight = 20;
      };
    };
  };
}
