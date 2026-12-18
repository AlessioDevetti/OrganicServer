# Modalità A (default): deploy da CI runner su merge main.
# Modalità B (opt-in, Tier 3): system.autoUpgrade pull diretto dal repo main;
# salta il runner CI/CD e notifica l'esito via organic-report@/organic-report.
{ config, lib, pkgs, ... }:
let
  cfg = config.organic.deploy;
in {
  options.organic.deploy = {
    mode = lib.mkOption {
      type = lib.types.enum [ "ci" "auto-upgrade" ];
      default = "ci";
      description = "Modalità di applicazione: CI runner (default) o pull autoUpgrade (opt-in Tier 3).";
    };
    autoUpgrade = {
      flakeRef = lib.mkOption {
        type = lib.types.str;
        default = "git+https://git.example.com/owner/organic-server?ref=main";
        description = "Flake URI del repo IaC da cui il target fa pull.";
      };
      dates = lib.mkOption {
        type = lib.types.str;
        default = "*:0/30";
        description = "OnCalendar del timer system.autoUpgrade.";
      };
      randomizedDelaySec = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "Jitter del timer autoUpgrade.";
      };
    };
  };

  config = lib.mkIf (cfg.mode == "auto-upgrade") {
    system.autoUpgrade = {
      enable = true;
      flake = cfg.autoUpgrade.flakeRef;
      operation = "switch";
      allowReboot = false;
      dates = cfg.autoUpgrade.dates;
      randomizedDelaySec = cfg.autoUpgrade.randomizedDelaySec;
      persistent = false;
    };

    # Report non bloccante sia su successo sia su fallimento.
    systemd.services.nixos-upgrade = lib.mkIf config.organic.report.enable {
      unitConfig.OnFailure = "organic-report@failure.service";
      postStart = lib.mkAfter ''
        ${pkgs.systemd}/bin/systemctl --no-block start organic-report.service || true
      '';
    };
  };
}
