# Segreti con sops-nix: chiave age fuori repo, file cifrato fuori repo
# (default /etc/organic-server/sops/secrets.yaml). sops.templates genera i
# file .env per gli stack e l'ambiente del report; nessun segreto in Nix/Git.
{ config, lib, ... }:
let
  cfg = config.organic.secrets;
  enabledStacks = lib.filterAttrs (_: s: s.enable) config.organic.stacks;
  stackSecretNames = lib.unique (
    lib.concatMap (s: lib.attrValues s.envSecrets) (lib.attrValues enabledStacks)
  );
  allSecrets = lib.unique (stackSecretNames ++ [ "gitea_report_token" ]);

  stackTemplates = lib.mapAttrs' (name: stack:
    lib.nameValuePair "${name}.env" {
      owner = "root";
      group = "root";
      mode = "0600";
      content =
        lib.concatStringsSep "\n"
          (lib.mapAttrsToList
            (envName: secretName: "${envName}=${config.sops.placeholder.${secretName}}")
            stack.envSecrets)
        + "\n";
    }) (lib.filterAttrs (_: s: s.enable && s.envSecrets != { }) enabledStacks);
in {
  options.organic.secrets = {
    enable = lib.mkEnableOption "sops-nix per segreti e template .env degli stack";
    sopsFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/organic-server/sops/secrets.yaml";
      description = "Percorso del file sops cifrato (fuori repo, chiave age fuori repo).";
    };
    ageKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sops-nix/key.txt";
      description = "Percorso della chiave age privata sul target (mai in Git).";
    };
  };

  config = lib.mkMerge [
    {
      assertions = lib.mapAttrsToList (name: stack: {
        assertion = stack.envSecrets == { } || cfg.enable;
        message = "organic.stacks.${name}: envSecrets richiede organic.secrets.enable=true";
      }) config.organic.stacks;
    }
    (lib.mkIf cfg.enable {
      sops = {
        defaultSopsFile = cfg.sopsFile;
        age.keyFile = cfg.ageKeyFile;
        secrets = lib.genAttrs allSecrets (_: { });
        templates = stackTemplates // {
          "organic-report.env" = {
            content = ''
              ORGANIC_GITEA_TOKEN=${config.sops.placeholder.gitea_report_token}
            '';
            owner = "root";
            group = "root";
            mode = "0600";
          };
        };
      };
    })
  ];
}
