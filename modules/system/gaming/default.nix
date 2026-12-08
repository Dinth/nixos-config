{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkMerge mkOption;
  cfg = config.gaming;

  # wineWow64Packages.stagingFull with wine-prefix-sync.sh in front of `wine`
  # and every program linked to it: updates a prefix once per Wine build,
  # which Wine itself never does on Nix (store mtimes are all 1). Full, not
  # plain staging: only it has GStreamer, and Wine's Media Foundation video
  # decoders (H.264 etc., used by Unity's VideoPlayer) live in winegstreamer;
  # plain staging's FFmpeg winedmo only demuxes.
  wineSynced = let
    base = pkgs.wineWow64Packages.stagingFull;
    sync = pkgs.writeShellApplication {
      name = "wine-prefix-sync";
      text =
        builtins.replaceStrings
        ["@wine@" "@wineName@" "@find@" "@chmod@" "@mkdir@" "@flock@"]
        [
          "${base}"
          base.name
          (lib.getExe' pkgs.findutils "find")
          (lib.getExe' pkgs.coreutils "chmod")
          (lib.getExe' pkgs.coreutils "mkdir")
          (lib.getExe' pkgs.util-linux "flock")
        ]
        (builtins.readFile ./wine-prefix-sync.sh);
    };
  in
    pkgs.symlinkJoin {
      name = "${base.name}-prefix-sync";
      paths = [base];
      postBuild = ''
        for f in ${base}/bin/*; do
          name=$(basename "$f")
          if [ "$name" = wine ] || [ "$(readlink "$f")" = wine ]; then
            ln -sfn ${lib.getExe sync} "$out/bin/$name"
          fi
        done
      '';
    };
in {
  # The native game engines and the GOG data import that feeds them live in
  # ./engines, one module per engine, behind `gaming.engines.enable`.
  imports = [./engines];

  options.gaming.enable = mkOption {
    type = lib.types.bool;
    default = false;
    description = "Enable gaming features.";
  };

  config = mkMerge [
    # macOS: nixpkgs builds neither launcher for Darwin, so they come from
    # Homebrew casks (homebrew.enable is set in modules/system/darwin.nix).
    (lib.optionalAttrs isDarwin (mkIf cfg.enable {
      homebrew.casks = ["steam" "heroic"];
    }))
    (lib.optionalAttrs (!isDarwin) (mkIf cfg.enable {
      boot.kernelModules = ["ntsync"];

      # sched-ext userspace scheduler tuned for interactive/gaming latency:
      # LAVD (Latency-criticality Aware Virtual Deadline) prioritises the
      # wake-up chains games sit on over batch work. Needs CONFIG_SCHED_CLASS_EXT
      # (kernel ≥ 6.12 — gaming hosts run linuxPackages_latest). scx_loader
      # starts it at boot; `scxctl switch --sched bpfland` swaps schedulers
      # live and `scxctl stop` falls back to EEVDF, all without a rebuild.
      services.scx-loader = {
        enable = true;
        config.default_sched = "scx_lavd";
      };

      programs.gamemode = {
        enable = true;
        settings = {
          general.renice = 10;
          gpu = {
            apply_gpu_optimisations = "accept-responsibility";
            gpu_device = 0;
            amd_performance_level = "high";
          };
        };
      };

      programs.gamescope = {
        enable = true;
        capSysNice = true;
      };

      # Allow processes in the gamemode group to renice down to -10 (matches
      # general.renice above). Without this, gamemoded logs:
      #   "RLIMIT_NICE is <= 20, unable to use setpriority safely"
      security.pam.loginLimits = [
        {
          domain = "@gamemode";
          item = "nice";
          type = "-";
          value = "-10";
        }
      ];

      environment.systemPackages = with pkgs; [
        (lutris.override {
          extraPkgs = pkgs:
            with pkgs; [
              wineSynced
              winetricks
              dxvk
              vkd3d
              vkd3d-proton
              gamescope
              gamemode
              mangohud
              umu-launcher
              cabextract
              p7zip
              samba
              gst_all_1.gstreamer
              gst_all_1.gst-plugins-base
              gst_all_1.gst-plugins-good
              gst_all_1.gst-plugins-bad
              gst_all_1.gst-libav
            ];
        })
        heroic
        protontricks
        protonplus
        winetricks
        umu-launcher
        wineSynced
      ];
    }))
  ];
}
