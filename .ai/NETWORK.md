# Network & Connectivity Guidelines — IPv6-only routed, host_firewalling none

> Target **Debian**. Normativo read-only (`root:root 0644`), modifiche solo
> umane (Tier 3). Policy: `network-policy.yml` su `main`, letta sempre dal
> branch base (mai dalla PR) dal validatore Python `tools/validate_repo.py`.

## 1. Management plane

Mai riavviare/svuotare interfaccia management, firewall o VPN in run agente.
SSH/VPN sono Tier 3. L'agente non ha accesso a Docker, sudo o interfacce host.

## 2. Policy, reti Docker e architettura routed

- **Default `ipv6-only` senza NAT**: nessun IPv4/NAT IPv4/NAT66; IPv6
  instradato end-to-end. Reti `edge` (`internal: false`) e `internal`
  (`internal: true`, isolata). Subnet/gateway parametrizzati in
  `inventory/group_vars/all/network.yml` e iniettati nel Compose dal ruolo
  `docker_stack` (`ORGANIC_EDGE_SUBNET`, `ORGANIC_EDGE_GATEWAY`,
  `ORGANIC_INTERNAL_SUBNET`, `ORGANIC_INTERNAL_GATEWAY`).
- **`edge` è ROUTED** (`com.docker.network.bridge.gateway_mode_ipv6: routed`,
  `enable_ipv4: false`, `enable_ip_masquerade: false`): ogni servizio risponde
  direttamente sul proprio `ipv6_address` statico; nessun reverse proxy
  obbligatorio né `ports:` necessario. L'host Docker è router di transito
  (`net.ipv6.conf.all.forwarding=1` persistente via `base_host`).
- **Firewall host gated:** `network-policy.yml` impone
  `edge.host_firewalling: none`. `roles/nftables` verifica la policy e non
  applica alcuna regola finché è `none`; il template `inet` default-drop con
  ICMPv6 è solo opt-in Tier 3 dopo modifica policy. Tutto il filtraggio
  ingress/egress resta sul router upstream (OPNsense/WireGuard: rotta statica
  subnet `edge` verso IPv6 host Docker, regole Pass/Block, `AllowedIPs` con
  subnet `edge`).
- **Dual-stack solo opt-in**: eccezione valida e non scaduta in
  `network-policy.yml` su `main` (`service`, `stack: dual-stack`,
  `scope: egress-only | ingress-and-egress`, `approved_by` umano, `reason`,
  `review_after`). `egress-only` solo uscita IPv4; `ingress-and-egress` solo se
  provato necessario. Preferire NAT64/DNS64.
- **Bypass host vietati** (hard fail, non copribili da eccezione):
  `network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi
  (`ALL`, `SYS_ADMIN`, `NET_ADMIN`, `SYS_PTRACE`, `SYS_MODULE`), bind-mount
  `/`, `/etc`, `/proc`, `/sys`, `/boot`, `docker.sock`.
- `gateway_mode_ipv6: nat` rifiutato; `routed` ammesso.

| Network | Ruolo | Subnet IPv6 placeholder | `internal` | IPv4 |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | servizi esposti via IPv6 routed diretto | `2001:db8:20::/64` | `false` | `enable_ipv4: false` |
| `internal` | backend/database isolati | `2001:db8:30::/64` (o ULA `fd00::/8`) | `true` | `enable_ipv4: false` |

- Docker daemon (`roles/docker_engine`): `ipv6`, `ip6tables`, `ip-forward`
  true, `fixed-cidr-v6` IPv6, nessun pool IPv4, log rotation. Togliere il pool
  IPv4 non basta: verificare live `EnableIPv4=false`/IPAM senza IPv4 e
  `gateway_mode_ipv6=routed`; isolare `docker0` IPv4 se presente (Tier 3).

## 3. Indirizzi e porte

- Indirizzi statici solo `ipv6_address`: `edge` da `::20` in su, `internal` da
  `::10` in su; host ID stabile registrato in `.ai/CONTEXT.md`. `ipv4_address`
  solo con eccezione approvata.
- Su `edge` routed non servono `ports:` né reverse proxy: `expose:` per la
  porta interna. Se eccezionalmente serve `ports:`, solo binding IPv6 esplicito
  `"[::]:porta:porta/tcp"`, mai `0.0.0.0`/IPv4 implicito.
- Backend su `internal` senza `ports:`, solo `expose:`.
- **RFC 7217:** dove Ansible configura interfacce host, abilitare
  `net.ipv6.conf.<iface>.addr_gen_mode=2` tramite
  `organic_rfc7217_interfaces` (default vuoto per non cambiare indirizzi/
  lockout); evitare EUI-64 esposto al MAC.

## 4. DNS, egress, ICMPv6

- Verificare egress IPv6 e DNS AAAA (pre-check `playbooks/agent_run.yml`); se
  fallisce, interrompere proposte e riportare diagnostica.
- Endpoint IPv4-only: preferire NAT64/DNS64 al gateway (Tier 3); fallback
  eccezione `egress-only`. ICMPv6 (ND 133-136, Packet Too Big 2,
  unreachable/time-exceeded/parameter-problem) obbligatorio: non bloccarlo mai
  nel template nftables opt-in.

## 5. Verifiche read-only

`playbooks/drift.yml`, `playbooks/audit_snapshot.yml`, `tools/validate_repo.py`:
`sysctl net.ipv6.conf.all.forwarding`, `ip -6 route`, `ss -6/-4 -tulpn`,
`docker network inspect edge/internal`, `nft list ruleset` (nessun filtro host
custom con policy `none`). Ogni anomalia va nel report runtime/riepilogo; mai
correzione diretta dall'agente.
