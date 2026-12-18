# Parser minimale e senza dipendenze del sottoinsieme YAML usato da
# network-policy.yml. Serve alle assertions NixOS di build-time.
{ file }:
let
  rawLines = builtins.filter builtins.isString (builtins.split "\n" (builtins.readFile file));
  lines = map (line:
    let
      m = builtins.match "^([^#]*)" line;
    in
      builtins.elemAt m 0
  ) rawLines;

  find = regex:
    builtins.foldl'
      (acc: line:
        if acc != null then acc
        else
          let m = builtins.match regex line;
          in if m == null then null else builtins.elemAt m 0)
      null
      lines;

  top = key: find "^${key}:[ ]*([^ #]+).*$";
  nested = key: find "^  ${key}:[ ]*([^ #]+).*$";
in {
  defaultStack = top "default_stack";
  ipv6First = top "ipv6_first";
  ipv4Fallback = top "ipv4_fallback";
  ipv4Ingress = top "ipv4_ingress";

  edgeGatewayModeIpv6 = nested "gateway_mode_ipv6";
  edgeNat = nested "nat";
  edgeHostFirewalling = nested "host_firewalling";
  edgeIngressFiltering = nested "ingress_filtering";
  edgeEgressFiltering = nested "egress_filtering";
}
