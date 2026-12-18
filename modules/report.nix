# Report post-upgrade non bloccante: scrive JSON validato/troncato in runtime
# (UNTRUSTED RUNTIME DATA) e aggiorna lo commit status Gitea con token minimale.
# Timeout stretto; errori di rete/log non bloccano target né agente.
{ config, lib, pkgs, ... }:
let
  cfg = config.organic.report;
  reportScript = ../tools/organic_report.py;

  reportUnit = outcome: {
    description = "OrganicServer non-blocking upgrade report (${outcome})";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment = {
      ORGANIC_GITEA_URL = cfg.giteaUrl;
      ORGANIC_GITEA_REPO = cfg.giteaRepo;
      ORGANIC_REPORT_COMMIT = cfg.repoRevision;
      ORGANIC_REPORT_DIR = cfg.stateDir;
      ORGANIC_REPORT_MAX_LOG_LINES = toString cfg.maxLogLines;
      ORGANIC_REPORT_MAX_LOG_CHARS = toString cfg.maxLogChars;
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${reportScript} ${outcome}";
      TimeoutStartSec = 30;
      TimeoutStopSec = 10;
      KillMode = "mixed";
      Restart = "no";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ReadWritePaths = [ cfg.stateDir ];
      RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
      CapabilityBoundingSet = [ "" ];
      AmbientCapabilities = [ "" ];
      UMask = "0022";
    } // lib.optionalAttrs config.organic.secrets.enable {
      EnvironmentFile = config.sops.templates."organic-report.env".path;
    };
  };
in {
  options.organic.report = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Abilita unit report post-upgrade (non bloccanti).";
    };
    giteaUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://git.example.com";
      description = "URL base Gitea (placeholder RFC 2606 nel template).";
    };
    giteaRepo = lib.mkOption {
      type = lib.types.str;
      default = "owner/organic-server";
      description = "Repo Gitea owner/name per commit status API.";
    };
    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/organic-server/runtime/reports";
      description = "Directory runtime report (dato non fidato).";
    };
    repoRevision = lib.mkOption {
      type = lib.types.str;
      default = "unknown";
      description = "Commit SHA del repo IaC (da flake self.rev).";
    };
    maxLogLines = lib.mkOption {
      type = lib.types.ints.positive;
      default = 80;
      description = "Numero massimo righe di log incluse nel report.";
    };
    maxLogChars = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4000;
      description = "Numero massimo caratteri di log inclusi nel report.";
    };
  };

  config = lib.mkIf cfg.enable {
    # organic-report.service: esito success (trigger da nixos-upgrade postStart).
    systemd.services.organic-report = reportUnit "success";
    # organic-report@.service: %i = success|failure (OnFailure/uso manuale).
    systemd.services."organic-report@" = reportUnit "%i";
  };
}
