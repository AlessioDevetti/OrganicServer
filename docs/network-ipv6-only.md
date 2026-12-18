# Rete dual-stack IPv6-first, edge routed e firewall gated (NixOS)

> Documento operativo Tier 3. Il nome file è storico: la policy corrente è
> `dual-stack-ipv6-first` (`network-policy.yml`), con IPv4 lasciato attivo
> come fallback di base e IPv6 preferito/routed. Nessun NAT IPv4 o
> port-forwarding manuale. Segnaposto RFC: `2001:db8::/32`, `fd00::/8`,
> `192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`, `example.com`.

## 1. Architettura

- `network-policy.yml`: `default_stack: dual-stack-ipv6-first`,
  `ipv6_first: true`, `ipv4_fallback: true`, `ipv4_ingress: forbidden`,
  `edge.gateway_mode_ipv6: routed`, `edge.nat: none`,
  `edge.host_firewalling: none`, `edge.ingress_filtering: upstream-router`,
  `edge.egress_filtering: upstream-router`, `internal.isolated: true`.
- `stacks/_network/compose.yml`: `edge` e `internal` con `enable_ipv6: true`,
  `enable_ipv4: true`; `edge` ha `gateway_mode_ipv6: routed` (nessun NAT66) e
  IPAM IPv6 + IPv4 fallback; `internal` ha `internal: true`.
- I servizi espongono IPv6 statico (`ipv6_address`); nessun `ports:` IPv4,
  nessun `0.0.0.0`, nessun `ipv4_address` statico o NAT/port-forwarding
  manuale. IPv4 resta attivo come fallback di base a livello Docker.
- Forwarding IPv6 persistente: `net.ipv6.conf.all.forwarding=1`
  (`modules/network-ipv6.nix`); RFC 7217 opzionale via
  `organic.network.rfc7217Interfaces` (`addr_gen_mode=2`).
- Il filtraggio ingress/egress resta sul router upstream (OPNsense/WireGuard:
  rotta statica subnet `edge` verso l'IPv6 host Docker, regole Pass/Block,
  `AllowedIPs` con subnet `edge`). Nessun firewall/ACL host custom.

## 2. Interazione Docker `ip6tables`, `gateway_mode_ipv6: routed`, firewall NixOS

`networking.firewall.enable = false` (e `networking.nftables.enable = false`)
disabilita i filtri **NixOS**, non le regole interne di Docker:

- Docker `iptables = true`, `ip6tables = true`, `ip-forward = true`: Docker
  crea e mantiene le proprie catene iptables-nft/ip6tables-nft per bridge,
  isolamento reti (`internal: true`) e forwarding. Non aggiungere regole host
  `DOCKER-USER`/nftables custom: con `host_firewalling: none` il filtraggio è
  delegato al router.
- `gateway_mode_ipv6: routed`: Docker non esegue masquerade/NAT66 sulla rete
  `edge`; il traffico IPv6 viene instradato nativamente usando il forwarding
  dell'host e la rotta/ACL del router. Le regole Docker `ip6tables` si
  applicano anche al traffico forwardato: verificarle con `nft list ruleset` /
  `ip6tables-nft -L` in caso di blocchi inattesi, senza aggiungere filtri host.
- IPv4 fallback: Docker gestisce la base IPv4 di default; non vengono definite
  regole NAT IPv4 o port-forwarding manuali nel repository. Eventuali
  eccezioni ingress IPv4 richiedono PR umana su `network-policy.yml`
  (`exceptions`) e restano escluse dai bypass host.
- `internal: true` resta isolata dalle regole Docker; nessuna rotta/regola del
  router deve puntare a `internal`.

## 3. Verifiche read-only

```bash
sysctl net.ipv6.conf.all.forwarding                 # atteso 1
ip -6 route; ip -4 route
docker network inspect edge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}} opts={{json .Options}}'
docker network inspect internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}}'
ss -6 -tulpn; ss -4 -tulpn
nft list ruleset                                    # solo regole Docker interne, nessun filtro host custom
```

Test end-to-end da client autorizzato: `curl -6 -I
"http://[2001:db8:20::20]:8080/"`; `internal` non raggiungibile via routing.
Dettagli NixOS, disco piccolo, sops e report: `docs/nixos.md`.
