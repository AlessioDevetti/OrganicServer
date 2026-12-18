# Utenti separati: organic-agent senza Docker/sudo, organic-deploy per il
# runner/operatore. Runtime agente in /var/lib/organic-server/runtime.
{ config, lib, pkgs, ... }:
let
  cfg = config.organic.ssh;
in {
  options.organic.ssh = {
    port = lib.mkOption {
      type = lib.types.port;
      default = 22;
      description = "Porta SSH del target.";
    };
    allowUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "AllowUsers opzionale per sshd (vuoto = nessuna restrizione).";
    };
  };

  config = {
    users.groups.organic-agent = { };
    users.groups.organic-deploy = { };

    users.users.organic-agent = {
      isSystemUser = true;
      group = "organic-agent";
      home = "/var/lib/organic-server";
      createHome = true;
      shell = "/run/current-system/sw/bin/nologin";
    };

    users.users.organic-deploy = {
      isNormalUser = true;
      group = "organic-deploy";
      home = "/var/lib/organic-server/organic-deploy";
      createHome = true;
      shell = pkgs.bash;
      # Nessun gruppo wheel (niente sudo generico): solo Docker + regole sudoers
      # limitate ai comandi di rebuild/rollback NixOS.
      extraGroups = [ "docker" ];
      openssh.authorizedKeys.keys = [ ];
    };

    security.sudo.extraRules = [
      {
        users = [ "organic-deploy" ];
        commands = [
          {
            command = "/run/current-system/sw/bin/nixos-rebuild switch --flake *";
            options = [ "NOPASSWD" ];
          }
          {
            command = "/run/current-system/sw/bin/nixos-rebuild switch --rollback";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];

    services.openssh = {
      enable = true;
      ports = [ cfg.port ];
      settings = {
        PermitRootLogin = "no";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PubkeyAuthentication = true;
        X11Forwarding = false;
        MaxAuthTries = 4;
        ClientAliveInterval = 300;
        ClientAliveCountMax = 2;
      } // lib.optionalAttrs (cfg.allowUsers != [ ]) {
        AllowUsers = cfg.allowUsers;
      };
    };

    systemd.tmpfiles.rules = [
      "d /var/lib/organic-server 0755 root root -"
      "d /var/lib/organic-server/runtime 0700 organic-agent organic-agent -"
      "d /var/lib/organic-server/runtime/snapshots 0700 organic-agent organic-agent -"
      "d /var/lib/organic-server/runtime/reports 0700 organic-agent organic-agent -"
      "d /var/lib/organic-server/runtime/drafts 0700 organic-agent organic-agent -"
      "d /var/lib/organic-server/agent-work 0700 organic-agent organic-agent -"
    ];
  };
}
