# Docker Engine dual-stack: IPv6 preferito, IPv4 lasciato attivo come fallback
# di base (nessun pool IPv4 rimosso forzatamente, nessun NAT/port-forwarding
# manuale). ip6tables=true abilita le regole interne Docker per l'isolamento
# delle reti (es. internal); networking.firewall.enable=false evita filtri host.
{ config, lib, pkgs, ... }:
{
  virtualisation.docker = {
    enable = true;
    enableOnBoot = true;
    # Pruning gestito in modo sicuro da modules/disk-small.nix (mai volumi).
    autoPrune.enable = false;
    daemon.settings = {
      ipv6 = true;
      ip6tables = true;
      iptables = true;
      "ip-forward" = true;
      "fixed-cidr-v6" = config.organic.network.dockerFixedCidrV6;
      experimental = false;
      "log-driver" = "json-file";
      "log-opts" = {
        max-size = "10m";
        max-file = "3";
      };
      "live-restore" = true;
      "no-new-privileges" = true;
    };
  };

  environment.systemPackages = [ pkgs.docker-compose ];
}
