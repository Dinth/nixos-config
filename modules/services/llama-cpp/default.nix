{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.llamaCpp;
  primaryUsername = config.primaryUser.name;
  primaryHome = config.users.users.${primaryUsername}.home;
  primaryGroup = config.users.users.${primaryUsername}.group;
in {
  options.llamaCpp = {
    enable = mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable the llama.cpp inference server (Vulkan backend, loopback only).";
    };

    port = mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Port llama-server listens on (OpenAI-compatible API + web UI).";
    };

    modelsDir = mkOption {
      type = lib.types.path;
      default = "${primaryHome}/Models";
      defaultText = lib.literalExpression ''"''${primaryHome}/Models"'';
      description = ''
        Directory llama-server scans for GGUF files. Lives in the primary
        user's home so models can be managed like any other file; reaching it
        is what forces the DynamicUser/ProtectHome relaxation below.
      '';
    };

    presetFile = mkOption {
      type = lib.types.path;
      default = "${primaryHome}/Models/models.ini";
      defaultText = lib.literalExpression ''"''${primaryHome}/Models/models.ini"'';
      description = ''
        Per-model settings, as an INI whose section names match the model ids
        the router reports. Deliberately a runtime file next to the weights
        rather than generated from Nix: model choices are not configuration
        this repo should carry. Seeded by tmpfiles with a `[*]` defaults
        section if absent, so the flag is always valid.
      '';
    };

    contextSize = mkOption {
      type = lib.types.ints.unsigned;
      default = 32768;
      description = ''
        Default context window, in tokens, written into the `[*]` section of
        a freshly created preset file. 0 means "whatever the model was
        trained for", which on a modern model can be 128k (or millions, on
        some merges) and will not fit alongside the weights -- hence a cap.
        The KV cache is the cost: quantised to q8_0 below, it is roughly half
        what it would otherwise be.

        Deliberately not passed as -c: command-line flags beat the preset
        file, so a service-wide -c silently overrode every per-model
        ctx-size (Gemmasutra, trained on 8k, ran at 32k). Only seeds the file
        when absent; after that, edit `[*]` in the preset file.
      '';
    };

    agentModels = mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      example = {"Some-Model-Q4_K_M" = "Some Model (local)";};
      description = ''
        Models offered to opencode as a local provider: model id, as the
        router reports it (`curl 127.0.0.1:8080/v1/models`), to the name shown
        in opencode's model picker. Empty leaves the provider out.

        The one place model ids are written down in Nix: opencode has no way
        to discover them, and a model has to be listed to be selectable.
        Which of them exist, and how each is tuned, stays in the preset file.
      '';
    };

    cpuFeatures = mkOption {
      type = lib.types.listOf (lib.types.enum [
        "SSE42"
        "AVX"
        "AVX_VNNI"
        "AVX2"
        "BMI2"
        "FMA"
        "F16C"
        "AVX512"
        "AVX512_VBMI"
        "AVX512_VNNI"
        "AVX512_BF16"
        "AMX_TILE"
        "AMX_INT8"
        "AMX_BF16"
      ]);
      default = [];
      example = ["SSE42" "AVX" "AVX2" "BMI2" "FMA" "F16C"];
      description = ''
        x86 instruction sets compiled into ggml's CPU backend, which runs
        everything not on the GPU -- notably MoE experts kept in RAM with
        n-cpu-moe. Each entry becomes -DGGML_<name>=ON.

        Needed because the nixpkgs build has none: Nix sets SOURCE_DATE_EPOCH,
        ggml then defaults GGML_NATIVE off, and with native off it defaults
        every instruction-set option off too (INS_ENB), so the CPU backend is
        baseline SSE2 -- no AVX/FMA anywhere in libggml-cpu.so.

        Host-specific: listing anything the CPU lacks makes llama-server die
        with SIGILL, so set it per host from /proc/cpuinfo. Empty keeps the
        stock package (which comes from the binary cache); non-empty is a
        local build on every llama.cpp bump.
      '';
    };
  };

  config = mkIf cfg.enable {
    services.llama-cpp = {
      enable = true;
      # Vulkan, not ROCm: this box is a Navi 22 (RX 6750 XT) = gfx1031, which
      # ROCm has never shipped official kernels for -- a ROCm build only works
      # by faking HSA_OVERRIDE_GFX_VERSION=10.3.0 and drags a multi-GB closure
      # along. The Vulkan backend rides the RADV driver amd_gpu.nix already
      # installs and performs comparably on RDNA2.
      #
      # The plain Vulkan variant comes off cache.nixos.org (verified on build
      # 9190); with cpuFeatures set it is always a local shaderc + C++ build.
      package = let
        vulkan = pkgs.llama-cpp.override {vulkanSupport = true;};
      in
        if cfg.cpuFeatures == []
        then vulkan
        else
          vulkan.overrideAttrs (old: {
            cmakeFlags =
              old.cmakeFlags
              ++ map (feature: lib.cmakeBool "GGML_${feature}" true) cfg.cpuFeatures;
          });

      # llama-server's command line, one attribute per flag: the upstream
      # module renders `name = value` as `--name value` and `true` as a bare
      # `--name`. Set everything here directly -- the renamed-option aliases
      # (modelsDir -> settings.models-dir) break evaluation, because `settings`
      # is a plain `attrs` that never resolves the alias's priority wrapper.
      settings = {
        host = "127.0.0.1";
        inherit (cfg) port;

        # Router mode: llama-server lists every GGUF under this directory and
        # loads them on demand, so SillyBunny's model dropdown can switch
        # between them instead of the service being pinned to one file.
        models-dir = toString cfg.modelsDir;

        n-gpu-layers = 999; # offload every layer that fits; llama.cpp clamps to the model
        # No ctx-size here: context is per model, from the preset file (see
        # contextSize), and a CLI flag would override it.
        jinja = true; # honour the model's own chat template
        # Flash attention is a prerequisite for quantising the KV cache, and
        # q8_0 K/V roughly halves it -- the difference between 8k and 32k of
        # context fitting next to the weights on a 12 GB card.
        flash-attn = "on";
        cache-type-k = "q8_0";
        cache-type-v = "q8_0";
        # The card is shared with sd-server, so the router must not hoard it:
        # one model resident at a time (upstream default is 4, which on 12 GB
        # means a second model simply fails to load), and release the GPU after
        # five minutes of silence so image generation can have it.
        models-max = 1;
        sleep-idle-seconds = 300;
        # Per-model overrides (context, n-cpu-moe, samplers) keyed by model
        # id. Passed as a path, not generated from an attrset, so which models
        # exist and how each is tuned stays runtime state in ~/Models.
        models-preset = toString cfg.presetFile;
      };
    };

    systemd.services.llama-cpp = {
      # The upstream unit runs under DynamicUser with ProtectHome=true, which
      # makes /home an empty tmpfs for the service -- a transient UID could not
      # traverse 0700 ~michal anyway. Serving models out of the user's home
      # therefore means running as that user, with /home merely read-only:
      # llama-server only ever reads the GGUFs, and writes stay in its
      # StateDirectory / CacheDirectory.
      #
      # The trade is real: the process can now read everything the user can.
      # It listens on loopback only, which is what keeps that acceptable.
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = primaryUsername;
        Group = primaryGroup;
        ProtectHome = lib.mkForce "read-only";
      };

      environment = {
        # Pin the ICD to RADV so device enumeration can't land on lavapipe,
        # the CPU-software Vulkan driver that also ships in the Mesa ICD dir.
        VK_DRIVER_FILES = "/run/opengl-driver/share/vulkan/icd.d/radeon_icd.x86_64.json";
        # DynamicUser + ProtectHome leaves no writable HOME for Mesa's shader
        # cache; point it at the unit's CacheDirectory instead.
        MESA_SHADER_CACHE_DIR = "/var/cache/llama-cpp/mesa";
      };
    };

    # /dev/dri/renderD128 is mode 0666 under systemd's default udev rules, so
    # the service needs no video/render membership -- only PrivateDevices off,
    # which the upstream module already sets for GPU access.
    systemd.tmpfiles.settings.llama-models = {
      "${cfg.modelsDir}".d = {
        mode = "0755";
        user = primaryUsername;
        group = primaryGroup;
      };
      # `f` creates the preset file only when absent, leaving hand-written
      # entries alone; without it --models-preset points at nothing on a fresh
      # install and llama-server refuses to start. The seeded [*] section is
      # the only place the default context is set, so a fresh file must carry
      # it. Nix "\n" is a real newline; the NixOS module escapes it for tmpfiles.
      "${toString cfg.presetFile}".f = {
        mode = "0644";
        user = primaryUsername;
        group = primaryGroup;
        argument = "[*]\nctx-size = ${toString cfg.contextSize}\nparallel = 1\n";
      };
    };
  };
}
