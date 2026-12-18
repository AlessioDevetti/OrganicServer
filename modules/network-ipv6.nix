# Rete dual-stack IPv6-first: IPv6 preferito/routed, IPv4 mantenuto come
# fallback di base senza NAT IPv4/port-forwarding manuali. Nessun filtro host:
# il filtraggio edge resta sul router upstream (host_firewalling: none).
{ config, lib, ... }:
let
  cfg = config.organic.network;
in {
  options.organic.network = {
    edgeSubnet = lib.mkOption {
      type = lib.types.str;
      default = "2001:db8:20::/64";
      description = "Subnet IPv6 placeholder per la rete edge (RFC 3849).";
    };
    edgeGateway = lib.mkOption {
      type = lib.types.str;
      default = "2001:db8:20::1";
      description = "Gateway IPv6 placeholder per la rete edge.";
    };
    edgeIpv4Subnet = lib.mkOption {
      type = lib.types.str;
      default = "192.0.2.0/24";
      description = "Subnet IPv4 placeholder (RFC 5737) per fallback dual-stack edge.";
    };
    edgeIpv4Gateway = lib.mkOption {
      type = lib.types.str;
      default = "192.0.2.1";
      description = "Gateway IPv4 placeholder per fallback edge.";
    };
    internalSubnet = lib.mkOption {
      type = lib.types.str;
      default = "2001:db8:30::/64";
      description = "Subnet IPv6 placeholder per internal (o ULA RFC 4193).";
    };
    internalGateway = lib.mkOption {
      type = lib.types.str;
      default = "2001:db8:30::1";
      description = "Gateway IPv6 placeholder per internal.";
    };
    internalIpv4Subnet = lib.mkOption {
      type = lib.types.str;
      default = "198.51.100.0/24";
      description = "Subnet IPv4 placeholder (RFC 5737) per fallback dual-stack internal.";
    };
    internalIpv4Gateway = lib.mkOption {
      type = lib.types.str;
      default = "198.51.100.1";
      description = "Gateway IPv4 placeholder per internal.";
    };
    dockerFixedCidrV6 = lib.mkOption {
      type = lib.types.str;
      default = "2001:db8:10::/64";
      description = "fixed-cidr-v6 per il bridge Docker di default.";
    };
    ipv6Forwarding = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Abilita net.ipv6.conf.all.forwarding (host router di transito edge).";
    };
    rfc7217Interfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = [ "eth0" ];
      description = "Interfacce host su cui impostare addr_gen_mode=2 (RFC 7217).";
    };
  };

  config = {
    # Preferenze di rete: nessun firewall/ACL host custom; Docker gestisce le
    # proprie catene iptables-nft/ip6tables-nft per l'isolamento internal.
    networking.firewall.enable = false;
    networking.nftables.enable = false;

    boot.kernel.sysctl = lib.mkMerge [
      (lib.mkIf cfg.ipv6Forwarding {
        "net.ipv6.conf.all.forwarding" = 1;
        "net.ipv6.conf.default.forwarding" = 1;
      })
      (lib.listToAttrs (map (iface: {
        name = "net.ipv6.conf.${iface}.addr_gen_mode";
        value = 2;
      }) cfg.rfc7217Interfaces))
    ];
  };
}
