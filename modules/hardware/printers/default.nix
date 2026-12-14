{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  inherit (lib) mkOption;
  cfg = config.printers;

  printer = {
    name = "Canon_MF270_Series";
    location = "Wickhay";
    # No query string: lpadmin -m everywhere fetches IPP attributes from this
    # URI verbatim, so backend options like ?contimeout= make the resource
    # path 404 and PPD creation fails with "No IPP attributes".
    # /ipp/print is the path the printer advertises in printer-uri-supported.
    deviceUri = "ipp://10.10.10.40/ipp/print";
    ppdOptions = {
      PageSize = "A4";
      Duplex = "DuplexNoTumble";
    };
  };
in {
  options = {
    printers = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable printers and scanners access.";
      };
    };
  };
  config = mkIf cfg.enable {
    services = {
      printing = {
        enable = true;
        # IPv4-only — IPv6 is disabled per-interface via sysctl, so binding [::1]:631 fails
        listenAddresses = ["127.0.0.1:631"];
        drivers = with pkgs; [
          canon-cups-ufr2
          cups-filters
        ];
        # The one printer is declared statically below, so nothing needs to
        # be discovered: no cups-browsed (on by default wherever Avahi runs;
        # it adds queues for whatever printers a network announces), and no
        # advertising of this host's own queues.
        browsing = false;
        browsed.enable = false;
        extraConf = ''
          DefaultPaperSize A4
        '';
        cups-pdf.enable = false;
      };
      # No avahi.publish: it announced this host and its services by mDNS on
      # every network it joined, which a print client has no use for. Avahi
      # itself stays on (modules/system/networking.nix) for resolving .local
      # names and for sane-airscan's scanner discovery.
    };
    hardware.sane = {
      enable = true;
      extraBackends = [pkgs.sane-airscan];
    };

    # Our own queue setup instead of hardware.printers.ensurePrinters. Since
    # NixOS 26.11 that option runs lpadmin as cups.service's ExecStartPost, and
    # `-m everywhere` has to reach the printer to build the PPD -- so a printer
    # asleep at boot would fail cups.service itself, not just leave the queue
    # missing. Run apart from CUPS, a sleeping printer only delays this unit.
    #
    # RemainAfterExit keeps it active once done, so switch-to-configuration
    # re-runs it when the printer definition changes instead of skipping a
    # dead oneshot.
    systemd.services.ensure-printers = {
      description = "Ensure the ${printer.name} queue exists";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target" "cups.service"];
      wants = ["network-online.target"];
      path = [config.services.printing.package];
      script = ''
        lpadmin -p ${lib.escapeShellArg printer.name} \
          -v ${lib.escapeShellArg printer.deviceUri} \
          -m everywhere \
          -L ${lib.escapeShellArg printer.location} \
          ${lib.escapeShellArgs (lib.concatLists (lib.mapAttrsToList (name: value: ["-o" "${name}=${value}"]) printer.ppdOptions))} \
          -E
        lpadmin -d ${lib.escapeShellArg printer.name}
      '';
      # Retry while the printer is asleep/offline at boot.
      # NB: do NOT add SuccessExitStatus = [0 1] here - lpadmin exits 1 on real
      # config errors too, so it both hides them and stops Restart=on-failure
      # from ever firing.
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "30s";
      };
      unitConfig = {
        # Give up after a few retries during boot (StartLimit* must be in [Unit], not [Service])
        StartLimitBurst = 3;
        StartLimitIntervalSec = 180;
      };
    };
  };
}
