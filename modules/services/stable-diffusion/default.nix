{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.stableDiffusion;
  primaryUsername = config.primaryUser.name;
  primaryHome = config.users.users.${primaryUsername}.home;
  primaryGroup = config.users.users.${primaryUsername}.group;

  # nixos-26.05 froze stable-diffusion-cpp at master-625 (May 2026). Newer
  # model families need much later releases: Anima runs 5-7x faster on this
  # card at master-1147, and MOSS-Image is not supported at all before
  # 2026-10-16. Pinned here until the release branch catches up; nixpkgs
  # master already tracks upstream (NixOS/nixpkgs#593893).
  pinnedSdCpp = let
    rev = "master-1147-3b0426f";
  in
    pkgs.stable-diffusion-cpp-vulkan.overrideAttrs (_: {
      version = rev;
      src = pkgs.fetchFromGitHub {
        owner = "leejet";
        repo = "stable-diffusion.cpp";
        inherit rev;
        hash = "sha256-LTeB0mn8hGkldMOmlRZiULPtBt9IPWt/oOFZBzMftrY=";
        fetchSubmodules = true;
      };
    });

  # sd-server loads exactly one model, chosen at startup, so switching means
  # recording a name and restarting rather than any API call. A plain symlink
  # cannot describe multi-file models (Anima: diffusion model + LLM text
  # encoder + VAE), hence a file holding the checkpoint's name.
  activeFile = "${cfg.checkpointsDir}/active";

  isSingleFile = value: !builtins.isAttrs value;

  # sd-server arguments for one declared checkpoint.
  modelArgs = value:
    if isSingleFile value
    then ["-m" (toString value)]
    else
      ["--diffusion-model" (toString value.diffusionModel)]
      ++ lib.optionals (value.llm != null) ["--llm" (toString value.llm)]
      ++ lib.optionals (value.vae != null) ["--vae" (toString value.vae)]
      ++ value.extraFlags;

  # The file sd-switch checks before switching: the whole checkpoint, or its
  # diffusion model.
  primaryFile = value:
    toString (
      if isSingleFile value
      then value
      else value.diffusionModel
    );

  commonArgs =
    [
      "--listen-ip"
      "127.0.0.1"
      "--listen-port"
      (toString cfg.port)
      # Both cut VRAM, which matters because llama-server is usually holding
      # most of the card already. "off,diffusion=on" is what the deprecated
      # --diffusion-fa meant: flash attention for the diffusion model only.
      "--flash-attn"
      "off,diffusion=on"
      "--vae-tiling"
    ]
    ++ cfg.extraFlags;

  # Starts sd-server for whichever checkpoint the active file names.
  sdLaunch = pkgs.writeShellApplication {
    name = "sd-server-launch";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      name="$(cat ${lib.escapeShellArg activeFile})"
      case "$name" in
      ${lib.concatStrings (lib.mapAttrsToList (name: value: ''
          ${lib.escapeShellArg name})
            exec ${lib.escapeShellArgs ([(lib.getExe' cfg.package "sd-server")] ++ commonArgs ++ modelArgs value)}
            ;;
        '')
        cfg.checkpoints)}
        *)
          echo "sd-server-launch: ${activeFile} names unknown checkpoint '$name'" >&2
          exit 1
          ;;
      esac
    '';
  };

  # `sd-switch <name>` records the name and restarts; with no argument it
  # lists what is declared and marks the live one. Only a declared checkpoint
  # can ever be selected.
  sdSwitch = pkgs.writeShellApplication {
    name = "sd-switch";
    runtimeInputs = [pkgs.systemd pkgs.coreutils];
    text = ''
      declare -A checkpoints=(
        ${lib.concatStringsSep "\n        " (
        lib.mapAttrsToList (name: value: ''[${lib.escapeShellArg name}]=${lib.escapeShellArg (primaryFile value)}'') cfg.checkpoints
      )}
      )

      # No argument: show what is declared and which one is live.
      if [ $# -eq 0 ]; then
        current="$(cat ${lib.escapeShellArg activeFile} 2>/dev/null || echo none)"
        for name in "''${!checkpoints[@]}"; do
          marker=" "
          [ "$name" = "$current" ] && marker="*"
          printf '%s %s -> %s\n' "$marker" "$name" "''${checkpoints[$name]}"
        done
        exit 0
      fi

      target="''${checkpoints[$1]:-}"
      if [ -z "$target" ]; then
        echo "sd-switch: unknown checkpoint '$1'; run with no arguments to list" >&2
        exit 1
      fi
      if [ ! -e "$target" ]; then
        echo "sd-switch: '$1' is declared but $target is missing -- download it first" >&2
        exit 1
      fi

      printf '%s' "$1" > ${lib.escapeShellArg activeFile}
      systemctl restart sd-server.service
      echo "sd-switch: now serving $1 ($target)"
    '';
  };
in {
  options.stableDiffusion = {
    enable = mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable the stable-diffusion.cpp image server (Vulkan backend, loopback only).";
    };

    port = mkOption {
      type = lib.types.port;
      default = 1234;
      description = ''
        Port sd-server listens on. 1234 is both sd-server's own default and
        the one SillyBunny's stable-diffusion.cpp source expects, so leaving
        it alone means neither side needs configuring.
      '';
    };

    package = mkOption {
      type = lib.types.package;
      default = pinnedSdCpp;
      defaultText = lib.literalMD "nixpkgs' `stable-diffusion-cpp-vulkan` pinned to a newer upstream release";
      description = "stable-diffusion.cpp build providing sd-server (must have a Vulkan backend).";
    };

    checkpointsDir = mkOption {
      type = lib.types.path;
      default = "${primaryHome}/Models/sd";
      defaultText = lib.literalExpression ''"''${primaryHome}/Models/sd"'';
      description = "Directory holding the checkpoints and the `active` file naming the live one.";
    };

    checkpoints = mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.path (lib.types.submodule {
        options = {
          diffusionModel = mkOption {
            type = lib.types.path;
            description = "Standalone diffusion model (`--diffusion-model`).";
          };
          llm = mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "LLM text encoder (`--llm`), e.g. Qwen3 for Anima.";
          };
          vae = mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "Standalone VAE (`--vae`).";
          };
          extraFlags = mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            example = ["--flow-shift" "3"];
            description = "Flags only this model needs.";
          };
        };
      }));
      default = {};
      example = lib.literalExpression ''
        {
          anime = "/home/michal/Models/sd/wai.safetensors";
          anima = {
            diffusionModel = "/home/michal/Models/sd/anima/waiANIMA_v10Base10.safetensors";
            llm = "/home/michal/Models/sd/anima/qwen_3_06b_base.safetensors";
            vae = "/home/michal/Models/sd/anima/qwen_image_vae.safetensors";
            extraFlags = ["--flow-shift" "3"];
          };
        }
      '';
      description = ''
        Models selectable with `sd-switch`: a single-file checkpoint (SDXL and
        the like, loaded with `-m`), or the parts of a split model. Declaring
        one here does not download it -- the entry simply becomes a name the
        switch accepts.
      '';
    };

    defaultCheckpoint = mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Which of `checkpoints` the active file is seeded with. Seeded only
        when the file does not exist, so a runtime `sd-switch` survives
        rebuilds instead of being reverted by the next activation.
      '';
    };

    extraFlags = mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["--offload-to-cpu"];
      description = "Extra flags for sd-server, e.g. --offload-to-cpu when the LLM already owns the VRAM.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.defaultCheckpoint == null || cfg.checkpoints ? ${cfg.defaultCheckpoint};
        message = "stableDiffusion.defaultCheckpoint '${toString cfg.defaultCheckpoint}' is not a key of stableDiffusion.checkpoints.";
      }
    ];

    environment.systemPackages = [sdSwitch];

    systemd.services.sd-server = {
      description = "stable-diffusion.cpp image server";
      after = ["network.target"];
      wantedBy = ["multi-user.target"];

      # Skip cleanly rather than fail when no checkpoint has been chosen yet.
      unitConfig.ConditionPathExists = activeFile;

      environment = {
        # Same reasoning as llama-cpp: pin RADV so enumeration cannot pick
        # lavapipe, and give Mesa a writable shader cache.
        VK_DRIVER_FILES = "/run/opengl-driver/share/vulkan/icd.d/radeon_icd.x86_64.json";
        MESA_SHADER_CACHE_DIR = "/var/cache/sd-server/mesa";
      };

      serviceConfig = {
        Type = "simple";
        ExecStart = lib.getExe sdLaunch;

        # Runs as the primary user for the same reason llama-cpp does: the
        # checkpoints live in ~/Models, which a DynamicUser cannot reach.
        User = primaryUsername;
        Group = primaryGroup;
        Restart = "on-failure";
        RestartSec = 10;
        StateDirectory = "sd-server";
        CacheDirectory = "sd-server";
        WorkingDirectory = "/var/lib/sd-server";

        # GPU access needs devices visible; everything else stays shut.
        PrivateDevices = false;
        CapabilityBoundingSet = [""];
        NoNewPrivileges = true;
        ProtectHome = "read-only";
        ProtectSystem = "strict";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RemoveIPC = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = ["@system-service" "~@privileged"];
      };
    };

    # `f` rather than `f+`: seed the active file once, then leave runtime
    # sd-switch choices alone. f+ would silently revert the active checkpoint
    # on every rebuild.
    systemd.tmpfiles.settings.sd-models =
      {
        "${cfg.checkpointsDir}".d = {
          mode = "0755";
          user = primaryUsername;
          group = primaryGroup;
        };
      }
      // lib.optionalAttrs (cfg.defaultCheckpoint != null) {
        "${activeFile}".f = {
          mode = "0644";
          user = primaryUsername;
          group = primaryGroup;
          argument = cfg.defaultCheckpoint;
        };
      };

    # sd-switch restarts the unit, so let the primary user manage these two
    # units without a password prompt. Scoped to exactly the GPU services --
    # the whole point is swapping which of them holds the card.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            subject.user == "${primaryUsername}") {
          var unit = action.lookup("unit");
          if (unit == "sd-server.service" || unit == "llama-cpp.service") {
            return polkit.Result.YES;
          }
        }
      });
    '';
  };
}
