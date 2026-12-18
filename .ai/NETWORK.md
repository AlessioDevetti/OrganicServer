# Network & Connectivity Guidelines — dual-stack IPv6-first (NixOS)

> Target **NixOS** flake. Normativo read-only (`root:root 0644`), modifiche
> solo umane via PR Gitea (Tier 3). Policy: `network-policy.yml` su `main`,
> validata in CI da `tools/validate_repo.py` e in build-time dalle assertions
> `modules/policy-assertions.nix` (parser `lib/network-policy.nix`).

## 1. Default dual-stack IPv6-first

- `default_stack: dual-stack-ipv6-first`: **IPv6 preferito/routed**, IPv4
  lasciato attivo come fallback di base; nessun NAT IPv4 o port-forwarding
  manuale.
- `edge` è IPv6-first routed (`gateway_mode_ipv6: routed`, nessun NAT66):
  servizi raggiungibili sul proprio `ipv6_address` statico; IPv4 base attivo
  (`enable_ipv4: true`) con subnet placeholder RFC 5737.
- `internal` isolata da Docker (`internal: true`), IPv6 + IPv4 base, nessuna
  esposizione/forward.
- `host_firewalling: none`: nessun filtro/ACL host custom; tutto il filtraggio
  ingress/egress è sul router upstream (rotta statica edge, Pass/Block,
  `AllowedIPs` WireGuard). `networking.firewall.enable = false` e
  `networking.nftables.enable = false`; Docker `ip6tables = true` gestisce le
  proprie regole interne (isolamento reti/forwarding).
- Forwarding IPv6 persistente (`net.ipv6.conf.all.forwarding=1`); RFC 7217
  opzionale per interfacce host (`organic.network.rfc7217Interfaces`,
  `addr_gen_mode=2`).

## 2. Indirizzi, porte, dual-stack

- Indirizzi statici solo `ipv6_address`: `edge` da `::20`, `internal` da `::10`;
  nessun `ipv4_address` statico, nessun `0.0.0.0`, nessun `ports:` IPv4.
- Se eccezionalmente serve un binding IPv6 pubblicato: solo `"[::]:porta:porta"`.
  Eccezioni ingress IPv4 solo tramite `exceptions` approvate in
  `network-policy.yml` (Tier 3), mai per bypass host.
- Subnet/gateway parametrizzati in `organic.network` (placeholder RFC 3849,
  RFC 5737, ULA RFC 4193); nessun valore reale in Git pubblico.
- Bypass host vietati: `network_mode`/`pid`/`ipc`/`uts: host`,
  `privileged: true`, `cap_add` larghi (`ALL`, `SYS_ADMIN`, `NET_ADMIN`,
  `SYS_PTRACE`, `SYS_MODULE`), bind-mount `/`, `/etc`, `/proc`, `/sys`,
  `/boot`, `docker.sock`.

## 3. Verifiche read-only

`playbooks/drift.yml` (legacy in transizione), `tools/validate_repo.py`,
snapshot/report in `$ORGANIC_RUNTIME_DIR`: `sysctl net.ipv6.conf.all.forwarding`,
`ip -6 route`, `ip -4 route`, `ss -6/-4 -tulpn`,
`docker network inspect edge/internal`, `nft list ruleset` (solo regole Docker
interne, nessun filtro host custom). Ogni anomalia va nel report runtime;
mai correzione diretta dall'agente. Dettagli: `docs/nixos.md` e
`docs/network-ipv6-only.md`.
