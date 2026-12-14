{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}: let
  # Settings shared by both Nix implementations: upstream Nix on NixOS
  # (nix.settings) and Determinate Nix on macOS (determinateNix.customSettings,
  # rendered to /etc/nix/nix.custom.conf, which Determinate's nix.conf includes).
  sharedSettings = {
    # Rolling-latest workflow pulls large closures every rebuild; the default
    # 64 MiB download buffer overflows and logs "download buffer is full".
    # 256 MiB keeps the substituter fed without stalling on decompression.
    download-buffer-size = 268435456;
  };
  extraSubstituters = ["https://nix-community.cachix.org"];
  # Public key for nix-community.cachix.org. Without it, Nix silently
  # refuses every path that cache signs and falls back to cache.nixos.org
  # or a local rebuild — so the substituter line was dead weight until this
  # was added. cache.nixos.org's own key is a built-in default.
  extraTrustedPublicKeys = [
    "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
  ];
  # How long old generations are kept by the weekly GC on both platforms.
  gcOlderThan = "30d";
in
  lib.mkMerge [
    {
      nixpkgs = {
        config = {
          allowUnfree = true;
          # heroic and signal-desktop pin pnpm 10.29.2 to match their lockfiles and
          # use it only as a build-time tool to fetch node deps (sandboxed, never
          # shipped at runtime). A recent nixpkgs bump flagged that pnpm version as
          # insecure, which blocks evaluation; permitting it is the upstream-advised
          # fix. Revisit when those packages bump their pinned pnpm.
          permittedInsecurePackages = [
            "pnpm-10.29.2"
          ];
        };
      };

      environment.systemPackages = [pkgs.nix-diff];

      # Command-not-found that actually works: shell hook into the
      # nix-index database. The nix-index-database flake input ships a
      # prebuilt db so we don't have to run `nix-index` locally.
      programs.nix-index.enable = true;
      # `, cmd` runs a program that is not installed, straight from nixpkgs,
      # finding its package in the same prebuilt database.
      programs.nix-index-database.comma.enable = true;
    }

    (lib.optionalAttrs (!isDarwin) {
      nix.settings =
        sharedSettings
        // {
          experimental-features = ["nix-command" "flakes"];
          trusted-users = ["root" "@wheel"];
          substituters = ["https://cache.nixos.org"] ++ extraSubstituters;
          trusted-public-keys = extraTrustedPublicKeys;
        };
      nix.optimise.automatic = true;
      # /nix/var/log/nix/drvs only ever grows: by 2026-12 it held 41k logs
      # (183 MB), 37k of them older than a month. Same window as the GC, so a
      # log goes roughly when its generation does (by mtime, via
      # systemd-tmpfiles-clean; reading a log does not keep it).
      nix.buildLogRetention = gcOlderThan;
      nix.daemonCPUSchedPolicy = "idle";
      nix.daemonIOSchedClass = "idle";
      programs.nh = {
        enable = true;
        # Exported as NH_FLAKE, so `nh os switch` (and the alias below) finds
        # the checkout from any directory.
        flake = config.primaryUser.repoPath;
        # The weekly garbage collection, in place of nix.gc (the two must not
        # both be on). Unlike `nix-collect-garbage --delete-older-than`, it
        # always keeps the last five generations however old they are, and it
        # also clears stale `result` and direnv roots.
        clean = {
          enable = true;
          dates = "weekly";
          extraArgs = "--keep 5 --keep-since ${gcOlderThan}";
        };
      };
      # Same word as on the Mac (hosts/michal-macbook-pro); nh picks the
      # configuration named after this host.
      environment.shellAliases.rebuild = "nh os switch";
      # Shadows NixOS's built-in channel-based programs.command-not-found.
      programs.command-not-found.enable = false;
    })

    # Determinate Nix owns the daemon on macOS: its nix-darwin module forces
    # `nix.enable = false`, so every nix.* option here would be an error.
    # Flakes and nix-command are on by default.
    (lib.optionalAttrs isDarwin {
      determinateNix.customSettings =
        sharedSettings
        // {
          # @admin is macOS's equivalent of @wheel.
          trusted-users = ["root" "@admin"];
          # extra-* appends, so Determinate's default caches stay in front.
          extra-substituters = extraSubstituters;
          extra-trusted-public-keys = extraTrustedPublicKeys;
        };
      # No programs.nh module in nix-darwin; `nh darwin switch` just needs
      # the binary (point it at the flake with NH_FLAKE or an argument).
      environment.systemPackages = [pkgs.nh];

      # The counterpart of the Linux side's weekly clean. determinate-nixd's
      # own GC only removes paths nothing refers to, and every old system
      # generation still refers to its whole closure, so without this they
      # pile up forever. Runs Determinate's own Nix (no version skew against its
      # store); launchd catches up on a missed Sunday when the Mac wakes.
      launchd.daemons.nix-gc = {
        command = "/nix/var/nix/profiles/default/bin/nix-collect-garbage --delete-older-than ${gcOlderThan}";
        serviceConfig = {
          StartCalendarInterval = [
            {
              Weekday = 0;
              Hour = 3;
              Minute = 15;
            }
          ];
          LowPriorityIO = true;
          ProcessType = "Background";
          StandardOutPath = "/var/log/nix-gc.log";
          StandardErrorPath = "/var/log/nix-gc.log";
        };
      };

      # The root job above only expires the profiles under
      # /nix/var/nix/profiles (the system). Home Manager's generations are
      # links in the user's own ~/.local/state/nix/profiles, which root's
      # nix-collect-garbage never touches, so each one would keep its closure
      # alive for good. This agent removes the old links (it only runs find
      # and rm, so it needs no Nix on launchd's PATH); the weekly job above
      # then frees what they held. On Linux `nh clean all` covers both.
      home-manager.users.${config.primaryUser.name}.services.home-manager.autoExpire = {
        enable = true;
        frequency = "weekly";
        timestamp = "-${lib.removeSuffix "d" gcOlderThan} days";
      };

      # nixpkgs.flake.setFlakeRegistry's counterpart (NixOS sets it by
      # default; nix-darwin needs nix.enable): pin `nixpkgs` in the system
      # registry to the nixpkgs this system was built from, so `nix shell
      # nixpkgs#foo` and `nix run nixpkgs#foo` reuse its store paths instead
      # of fetching nixpkgs-unstable every time. Written by hand rather than
      # through determinateNix.registry, which also points flake-registry at
      # this file and so drops the global registry (nix-darwin/..., etc.).
      environment.etc."nix/registry.json".text = builtins.toJSON {
        version = 2;
        flakes = [
          {
            exact = true;
            from = {
              type = "indirect";
              id = "nixpkgs";
            };
            to = {
              type = "path";
              path = config.nixpkgs.flake.source;
            };
          }
        ];
      };
    })
  ]
