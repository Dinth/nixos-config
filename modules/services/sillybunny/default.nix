{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption types;
  cfg = config.sillybunny;

  # Global-mode state lives at $XDG_DATA_HOME/<APP_NAME>, and APP_NAME is
  # hardcoded to "SillyBunny" upstream (src/runtime.js), so the StateDirectory
  # name is not ours to pick: XDG_DATA_HOME=%S makes it /var/lib/SillyBunny.
  stateDir = "SillyBunny";
  stateRoot = "/var/lib/${stateDir}";

  # Every config.yaml key can be overridden by an environment variable:
  # getConfigValue() checks SILLYTAVERN_<KEY> before the file, where <KEY> is
  # the dotted path upper-cased with dots turned into underscores
  # (keyToEnv() in src/util.js; the prefix survived the fork). Nested attrs
  # therefore flatten into one variable per leaf. The only keys the server
  # reads as a whole value are lists (whitelist, cors.methods, ...), and for
  # those it JSON-parses the variable, so lists are JSON-encoded. Booleans go
  # through its toBoolean(), which takes "true"/"false".
  envValue = value:
    if builtins.isBool value
    then lib.boolToString value
    else if builtins.isList value
    then builtins.toJSON value
    else toString value;
  flattenSettings = prefix: settings:
    lib.concatMapAttrs (
      key: value: let
        name = "${prefix}_${lib.toUpper key}";
      in
        if builtins.isAttrs value
        then flattenSettings name value
        else {${name} = envValue value;}
    )
    settings;
in {
  options.sillybunny = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = "Enable the SillyBunny LLM frontend (loopback only).";
    };

    port = mkOption {
      type = types.port;
      default = 8000;
      description = ''
        Port the SillyBunny web UI listens on. Upstream's own default is 4444;
        8000 is kept from the SillyTavern service this replaced so existing
        bookmarks and SSH tunnels still land on it.
      '';
    };

    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./package.nix {};
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix {}";
      description = "SillyBunny package to run. Not in nixpkgs; built by ./package.nix.";
    };

    settings = mkOption {
      inherit (pkgs.formats.json {}) type;
      default = {};
      example = lib.literalExpression ''
        {
          performance.lazyLoadCharacters = true;
          thumbnails.format = "webp";
        }
      '';
      description = ''
        Overrides for config.yaml, using its own key names and nesting (see
        default/config.yaml in the package). Applied as SILLYTAVERN_*
        environment variables, which the server reads ahead of the file.

        These end up in the unit file in the world-readable store, so no
        secrets (basicAuthUser.password and the like) belong here.
      '';
    };
  };

  config = mkIf cfg.enable {
    # Extensions are cloned from GitHub and, with this on, git-pulled on every
    # service start: unpinned third-party code arriving unattended. Update
    # them deliberately from the extension manager instead.
    sillybunny.settings.extensions.autoUpdate = lib.mkDefault false;

    # SillyBunny is a SillyTavern fork and nixpkgs has no package or module for
    # it, so both the derivation (./package.nix) and the unit below are ours --
    # this is the nixpkgs services.sillytavern module rewritten around the
    # fork's paths, keeping its hardening set.
    #
    # Everything persistent is under /var/lib/SillyBunny (characters, chats,
    # presets, extensions, the webpack cache), and ProtectHome=true keeps the
    # service out of ~. Nothing backs that directory up, by choice.
    users.users.sillybunny = {
      description = "SillyBunny service user";
      isSystemUser = true;
      group = "sillybunny";
    };
    users.groups.sillybunny = {};

    systemd.services.sillybunny = {
      description = "SillyBunny LLM frontend";
      after = ["network.target"];
      wantedBy = ["multi-user.target"];
      # Required by the in-app extension manager, which clones into the
      # third-party directory bind-mounted below.
      path = [pkgs.gitMinimal];

      environment =
        {
          # envPaths() resolves the data root from XDG_DATA_HOME; %S is the
          # StateDirectory root, so this lands on /var/lib/SillyBunny.
          XDG_DATA_HOME = "%S";
          NODE_NO_WARNINGS = "1";
        }
        // flattenSettings "SILLYTAVERN" cfg.settings;

      serviceConfig = {
        Type = "simple";
        # The web UI is unauthenticated, so it stays on loopback; reaching it
        # from another host means an SSH tunnel, not a firewall hole:
        #   ssh -L ${toString cfg.port}:127.0.0.1:${toString cfg.port} dinth-nixos-desktop
        #
        # browserLaunchEnabled is forced off because the shipped default
        # config.yaml turns it on, and a system service has no session to open
        # a browser in.
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe cfg.package)
          "--port=${toString cfg.port}"
          "--listenAddressIPv4=127.0.0.1"
          "--browserLaunchEnabled=false"
        ];
        User = "sillybunny";
        Group = "sillybunny";
        Restart = "always";
        # The 100 ms default would spend StartLimitBurst (5 in 10 s) in under a
        # second of a crash loop and leave the unit failed for good.
        RestartSec = 5;
        StateDirectory = stateDir;
        # Extensions are installed at runtime into a directory inside the
        # (read-only) store path, so writable state is mounted over it.
        BindPaths = [
          "%S/${stateDir}/extensions:${cfg.package}/lib/node_modules/sillybunny/public/scripts/extensions/third-party"
        ];

        # Security hardening, as in the nixpkgs module.
        CapabilityBoundingSet = [""];
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";

        # Beyond the nixpkgs set. The extension manager clones and runs
        # third-party code under this user, so the sandbox is worth having.
        # Network stays open (outbound API calls, git clones); AF_NETLINK is
        # kept because Node enumerates interfaces through it.
        # MemoryDenyWriteExecute is the one notable omission: V8's JIT needs
        # W+X mappings.
        RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK"];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        RemoveIPC = true;
        ProcSubset = "pid";
        DevicePolicy = "closed";
        # Only root and the service user exist inside the unit; every other
        # UID reads as nobody, so nothing it runs can address other users.
        PrivateUsers = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = ["@system-service" "~@privileged"];
        # Node probes at least one @privileged call during startup; the
        # default SIGSYS kills it outright, EPERM lets it fall back. The call
        # is still denied either way.
        SystemCallErrorNumber = "EPERM";
        # Chats and characters are private; nothing else reads them.
        UMask = "0077";
      };
    };

    # config.yaml is an "L+" symlink into the store, i.e. read-only, and is
    # never edited: overrides go through `settings` above instead.
    #
    # Pointing it at the package's own default/config.yaml keeps config in
    # lockstep with the installed version and, because nothing is then
    # missing, stops addMissingConfigValues() from trying to write the file
    # back on startup (which would die with EROFS).
    systemd.tmpfiles.settings.sillybunny = {
      "${stateRoot}/data".d = {
        mode = "0700";
        user = "sillybunny";
        group = "sillybunny";
      };
      "${stateRoot}/extensions".d = {
        mode = "0700";
        user = "sillybunny";
        group = "sillybunny";
      };
      "${stateRoot}/config.yaml"."L+" = {
        mode = "0600";
        argument = "${cfg.package}/lib/node_modules/sillybunny/default/config.yaml";
        user = "sillybunny";
        group = "sillybunny";
      };
    };
  };
}
