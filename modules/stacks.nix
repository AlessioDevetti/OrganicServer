# Stack Docker Compose in stacks/ orchestrati da unit systemd NixOS.
# Present/absent: enable=false (o rimozione dall'attrset) ferma la unit e
# ExecStop esegue `down --remove-orphans` senza mai toccare i volumi.
{ config, lib, pkgs, ... }:
let
  composeBin = lib.getExe pkgs.docker-compose;
  repoRoot = ../.;
  stackDir = name: repoRoot + "/stacks/${name}";
  composeFile = name: stackDir name + "/compose.yml";

  commonEnv = {
    ORGANIC_EDGE_SUBNET = config.organic.network.edgeSubnet;
    ORGANIC_EDGE_GATEWAY = config.organic.network.edgeGateway;
    ORGANIC_EDGE_IPV4_SUBNET = config.organic.network.edgeIpv4Subnet;
    ORGANIC_EDGE_IPV4_GATEWAY = config.organic.network.edgeIpv4Gateway;
    ORGANIC_INTERNAL_SUBNET = config.organic.network.internalSubnet;
    ORGANIC_INTERNAL_GATEWAY = config.organic.network.internalGateway;
    ORGANIC_INTERNAL_IPV4_SUBNET = config.organic.network.internalIpv4Subnet;
    ORGANIC_INTERNAL_IPV4_GATEWAY = config.organic.network.internalIpv4Gateway;
  };
in {
  options.organic.stacks = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule ({ name, ... }: {
      options = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "State present (true) o absent (false) dello stack.";
        };
        envSecrets = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = { EXAMPLE_TOKEN = "example_token"; };
          description = "Mappa variabile_env -> nome segreto sops-nix.";
        };
      };
    }));
    default = {
      whoami = { enable = true; };
    };
    description = "Stack Compose dichiarativi gestiti nel target.";
  };

  config = {
    systemd.services.organic-network = {
      description = "OrganicServer reti Docker condivise dual-stack IPv6-first";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "docker.service" "network-online.target" ];
      requires = [ "docker.service" ];
      environment = commonEnv;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        WorkingDirectory = "${stackDir "_network"}";
        ExecStart = "${composeBin} -f ${composeFile "_network"} up -d --remove-orphans";
        ExecStop = "${composeBin} -f ${composeFile "_network"} down --remove-orphans";
        TimeoutStartSec = 90;
      };
    };

    systemd.services = lib.mapAttrs' (name: stack:
      let
        usesSecrets = stack.envSecrets != { } && config.organic.secrets.enable;
        envFile = if usesSecrets then config.sops.templates."${name}.env".path else null;
      in
      lib.nameValuePair "organic-stack-${name}" {
        description = "OrganicServer stack ${name} (Docker Compose v2)";
        wantedBy = lib.optional stack.enable "multi-user.target";
        wants = [ "network-online.target" ];
        after = [ "docker.service" "organic-network.service" "network-online.target" ];
        requires = [ "docker.service" "organic-network.service" ]
          ++ lib.optional usesSecrets "sops-nix.service";
        environment = commonEnv // lib.optionalAttrs (envFile != null) {
          ORGANIC_STACK_ENV_FILE = envFile;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          WorkingDirectory = "${stackDir name}";
          ExecStart = "${composeBin} -f ${composeFile name} up -d --remove-orphans";
          ExecReload = "${composeBin} -f ${composeFile name} up -d --remove-orphans";
          ExecStop = "${composeBin} -f ${composeFile name} down --remove-orphans";
          TimeoutStartSec = 180;
          # Mai flag di rimozione volumi: i volumi persistenti restano intatti.
        };
      }) config.organic.stacks;
  };
}
