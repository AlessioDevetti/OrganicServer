# Assertions build-time: network-policy.yml resta la fonte normativa.
{ config, lib, ... }:
let
  policy = import ../lib/network-policy.nix { file = ../network-policy.yml; };
in {
  assertions = [
    {
      assertion = policy.defaultStack == "dual-stack-ipv6-first";
      message = "network-policy.yml: default_stack deve essere 'dual-stack-ipv6-first'";
    }
    {
      assertion = policy.ipv6First == "true";
      message = "network-policy.yml: ipv6_first deve essere true";
    }
    {
      assertion = policy.ipv4Fallback == "true";
      message = "network-policy.yml: ipv4_fallback deve essere true";
    }
    {
      assertion = policy.edgeGatewayModeIpv6 == "routed";
      message = "network-policy.yml: edge.gateway_mode_ipv6 deve essere routed";
    }
    {
      assertion = policy.edgeNat == "none";
      message = "network-policy.yml: edge.nat deve essere none (nessun NAT66 manuale)";
    }
    {
      assertion = policy.edgeHostFirewalling == "none";
      message = "network-policy.yml: edge.host_firewalling deve essere none";
    }
    {
      assertion = policy.edgeIngressFiltering == "upstream-router"
        && policy.edgeEgressFiltering == "upstream-router";
      message = "network-policy.yml: filtraggio edge deve restare sul router upstream";
    }
    {
      assertion = policy.edgeIpv4Ingress == "forbidden";
      message = "network-policy.yml: edge.ipv4_ingress deve essere forbidden";
    }
    {
      assertion = policy.internalIsolated == "true";
      message = "network-policy.yml: internal.isolated deve essere true";
    }
    {
      assertion = config.networking.firewall.enable == false;
      message = "NixOS: networking.firewall.enable deve essere false con host_firewalling=none";
    }
    {
      assertion = config.organic.network.ipv6Forwarding == true;
      message = "NixOS: il forwarding IPv6 deve essere attivo per edge routed";
    }
    {
      assertion = config.virtualisation.docker.daemon.settings.ip6tables == true;
      message = "NixOS: Docker ip6tables deve essere true";
    }
    {
      assertion = config.virtualisation.docker.daemon.settings.ipv6 == true;
      message = "NixOS: Docker ipv6 deve essere true";
    }
  ];
}
