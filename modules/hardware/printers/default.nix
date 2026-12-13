{
  config,
  pkgs,
  lib,
  ...
}: let
  inherit (lib) mkIf;
  inherit (lib) mkOption;
  cfg = config.printers;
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
    hardware = {
      printers = {
        ensurePrinters = [
          {
            name = "Canon_MF270_Series";
            location = "Wickhay";
            # No query string: lpadmin -m everywhere fetches IPP attributes from this
            # URI verbatim, so backend options like ?contimeout= make the resource
            # path 404 and PPD creation fails with "No IPP attributes".
            # /ipp/print is the path the printer advertises in printer-uri-supported.
            deviceUri = "ipp://10.10.10.40/ipp/print";
            model = "everywhere";
            ppdOptions = {
              PageSize = "A4";
              Duplex = "DuplexNoTumble";
            };
          }
        ];
        ensureDefaultPrinter = "Canon_MF270_Series";
      };
      sane = {
        enable = true;
        extraBackends = [pkgs.sane-airscan];
      };
    };

    # Retry ensure-printers if the printer is asleep/offline at boot.
    # NB: do NOT add SuccessExitStatus = [0 1] here - lpadmin exits 1 on real
    # config errors too, so it both hides them and stops Restart=on-failure
    # from ever firing.
    systemd.services.ensure-printers = {
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = "30s";
      };
      unitConfig = {
        # Give up after a few retries during boot (StartLimit* must be in [Unit], not [Service])
        StartLimitBurst = 3;
        StartLimitIntervalSec = 180;
      };
      # Run after network is online
      after = ["network-online.target" "cups.service"];
      wants = ["network-online.target"];
    };
  };
}
