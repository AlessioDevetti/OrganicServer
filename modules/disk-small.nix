# Ottimizzazione per dischi piccoli (~20 GB): generazioni limitate, GC Nix,
# journald limitato e prune Docker sicuro (immagini/build cache, MAI volumi).
{ config, lib, pkgs, ... }:
let
  cfg = config.organic.disk;
in {
  options.organic.disk = {
    configurationLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Numero massimo di generazioni bootloader conservate.";
    };
    gcDates = lib.mkOption {
      type = lib.types.str;
      default = "daily";
      description = "Frequenza nix.gc (systemd OnCalendar).";
    };
    gcOlderThan = lib.mkOption {
      type = lib.types.str;
      default = "3d";
      description = "Soglia --delete-older-than per nix.gc.";
    };
    journalMaxUse = lib.mkOption {
      type = lib.types.str;
      default = "200M";
      description = "Limite SystemMaxUse per systemd-journald.";
    };
    dockerPruneDates = lib.mkOption {
      type = lib.types.str;
      default = "weekly";
      description = "Frequenza prune sicuro immagini/build cache Docker.";
    };
    dockerPruneRandomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "1h";
      description = "Jitter del timer prune Docker.";
    };
  };

  config = {
    boot.loader.systemd-boot.configurationLimit = cfg.configurationLimit;
    boot.loader.grub.configurationLimit = cfg.configurationLimit;

    nix.gc = {
      automatic = true;
      dates = cfg.gcDates;
      options = "--delete-older-than ${cfg.gcOlderThan}";
    };
    nix.settings.auto-optimise-store = true;

    services.journald.extraConfig = "SystemMaxUse=${cfg.journalMaxUse}\n";

    # Prune sicuro: solo immagini non usate e build cache; nessun volume,
    # nessun container e nessun dato persistente vengono rimossi.
    systemd.services.organic-docker-prune = {
      description = "OrganicServer safe Docker image/build-cache prune (never volumes)";
      after = [ "docker.service" ];
      requires = [ "docker.service" ];
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "10min";
        Nice = 10;
        IOSchedulingClass = "idle";
      };
      script = ''
        set -eu
        ${pkgs.docker}/bin/docker image prune -af --filter 'until=168h'
        ${pkgs.docker}/bin/docker builder prune -af --filter 'until=168h'
      '';
    };

    systemd.timers.organic-docker-prune = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.dockerPruneDates;
        Persistent = true;
        RandomizedDelaySec = cfg.dockerPruneRandomizedDelaySec;
      };
    };
  };
}
