{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.wazuh;

  # The daemons the fork's module defines (a unit and a wrapper for each).
  wazuhDaemons = [
    "wazuh-agentd"
    "wazuh-execd"
    "wazuh-logcollector"
    "wazuh-modulesd"
    "wazuh-syscheckd"
  ];

  # Replacement for the fork's broken agent-auth ExecStart: upstream chains
  # `agent-auth … && touch /var/ossec/.agent-registered` directly in
  # ExecStart, but systemd runs no shell there — the `&& touch …` is passed
  # to agent-auth as ignored extra argv, the marker guarding
  # ConditionPathExists is never created, and every later activation re-runs
  # enrolment, which the manager rejects with "Duplicate agent name". Treat a
  # populated client.keys (the real enrolment state) as already-registered
  # and create the marker properly.
  #
  # The enrolment password is only needed for this one call, so the copy the
  # unit's ExecStartPre drops into authd.pass is deleted again on the way out,
  # whether enrolment worked or not.
  enrolScript = pkgs.writeShellScript "wazuh-agent-enrol" ''
    set -euo pipefail
    trap 'rm -f /var/ossec/etc/authd.pass' EXIT
    if [ ! -s /var/ossec/etc/client.keys ]; then
      ${config.services.wazuh-agent.package}/bin/agent-auth \
        -m ${cfg.managerHost} -p ${toString cfg.registrationPort}
    fi
    touch /var/ossec/.agent-registered
  '';
in {
  options.wazuh = {
    enable = mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Enable the Wazuh agent and enrol it against the homelab manager.

        The agent itself is not in nixpkgs — the package and the underlying
        `services.wazuh-agent.*` options come from the `wazuh-agent` flake
        input (community fork), wired in at the flake level. This module is a
        thin homelab toggle that pins the manager and keeps host configs to a
        single `wazuh.enable = true;`. The agent is built once against the
        pinned `wazuh-nixpkgs` toolchain (see flake.nix) and never rebuilds
        on nixpkgs bumps.
      '';
    };

    managerHost = mkOption {
      type = lib.types.str;
      default = "edr.wickhay.uk";
      description = "IP/hostname of the Wazuh manager (reporting on managerPort, enrolment on registrationPort).";
    };

    managerPort = mkOption {
      type = lib.types.port;
      default = 9514;
      description = "Port the manager listens on for agent reporting traffic.";
    };

    registrationPort = mkOption {
      type = lib.types.port;
      default = 9515;
      description = "Port the manager listens on for agent enrolment (agent-auth).";
    };
  };

  config = mkIf cfg.enable {
    # Enrolment password for agent-auth. The upstream `agentAuthPassword`
    # option bakes the password into a world-readable /nix/store script, so we
    # keep it out of the store: decrypt via ragenix and drop it into
    # authd.pass at runtime (see the ExecStartPre below). Owned by the wazuh
    # user the upstream module creates so agent-auth can read it.
    age.secrets.wazuh-enrolment = {
      file = ../../../secrets/wazuh-enrolment.age;
      owner = "wazuh";
      group = "wazuh";
      mode = "0400";
    };

    services.wazuh-agent = {
      enable = true;
      # Reporting on managerPort, enrolment (agent-auth) on registrationPort.
      # registration.host must be set explicitly: when left null the upstream
      # module falls back to manager.host *and* manager.port, which would send
      # enrolment to the reporting port. Same server, separate ports.
      manager.host = cfg.managerHost;
      manager.port = cfg.managerPort;
      registration.host = cfg.managerHost;
      registration.port = cfg.registrationPort;
      # The fork starts from Wazuh's stock (Debian-shaped) agent config, whose
      # file-integrity list is /etc, /usr/bin, /usr/sbin, /bin, /sbin and
      # /boot: on NixOS those are absent or full of symlinks into the store,
      # so it sees almost nothing change. Add the places where a change means
      # something here:
      #   - /nix/var/nix/profiles: every new system or user generation.
      #   - /etc/ssh/authorized_keys.d: who may log in. The entries are links
      #     into the store, hence follow_symbolic_link.
      #   - /var/lib/komodo (Periphery hosts): the deployed stacks.
      # /root/.ssh is left out: the daemons run as the wazuh user, which
      # cannot read it.
      extraConfig = ''
        <ossec_config>
          <syscheck>
            <directories check_all="yes" realtime="yes" follow_symbolic_link="yes">/etc/ssh/authorized_keys.d</directories>
            <directories check_all="yes" realtime="yes">/nix/var/nix/profiles</directories>
            ${lib.optionalString (config.komodo-periphery.enable or false) ''<directories check_all="yes">/var/lib/komodo</directories>''}
          </syscheck>
        </ossec_config>
      '';
    };

    # The fork installs its five daemons as setuid+setgid wrappers owned by
    # wazuh, with the default mode, which lets every local user execute them:
    # any account could start a daemon as wazuh with a config file of its own
    # choosing (-c). Only the units run them, and those already run as wazuh,
    # so drop the "other" execute bit.
    # Hosts enrolled before the enrol script cleaned up after itself still
    # have the password lying in authd.pass, and the enrolment unit never runs
    # again there (its marker file exists). Remove the leftover.
    systemd.tmpfiles.rules = ["r /var/ossec/etc/authd.pass"];

    security.wrappers = lib.genAttrs wazuhDaemons (_: {permissions = "u+rx,g+x";});

    systemd.services =
      {
        # Install the enrolment password into authd.pass before agent-auth
        # runs. agent-auth reads /var/ossec/etc/authd.pass automatically; runs
        # as the wazuh user, which owns both the secret and the ossec etc dir.
        wazuh-agent-auth.serviceConfig = {
          ExecStartPre = [
            "${lib.getExe' pkgs.coreutils "install"} -m 0640 ${config.age.secrets.wazuh-enrolment.path} /var/ossec/etc/authd.pass"
          ];
          ExecStart = lib.mkForce "${enrolScript}";
        };
      }
      # The fork's daemon units ship no Restart policy, so a crashed daemon
      # stays dead until the next reboot. Restart them automatically; the
      # start-limit guard stops a genuinely broken daemon from flapping
      # forever.
      // lib.genAttrs wazuhDaemons (_: {
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = "30s";
        };
        unitConfig = {
          StartLimitIntervalSec = "10min";
          StartLimitBurst = 5;
        };
      });
  };
}
