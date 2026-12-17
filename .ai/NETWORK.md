# Network & Connectivity Guidelines — IPv6-only routed edge, dual-stack opt-in

> Target **Debian** (`nftables`/`iptables-nft`, `systemd`). Normativo read-only (`root:root 0644`), modifiche solo umane via PR/CODEOWNERS.
> Policy: `network-policy.yml` su `main`, letta sempre dal branch base (mai dalla proposta) con parser strutturato (`python3`+PyYAML o `yq`; fallback AWK con warning). Policy assente su base = fail-hard; `--allow-missing-base-policy` solo bootstrap esplicito.

## 1. Management plane
Mai riavviare/ricaricare/svuotare interfaccia management, firewall o VPN in run agente. SSH/VPN sono Tier 3.

## 2. Policy, reti Docker e architettura routed

- **Default `ipv6-only` senza NAT**: nessun IPv4/NAT IPv4/NAT66; IPv6 instradato nativamente end-to-end. Reti create da `stacks/_network/compose.yml`, `external: true`: `edge` (`internal: false`) e `internal` (`internal: true`, isolata: backend/database senza egress né esposizione).
- **`edge` è ROUTED** (`com.docker.network.bridge.gateway_mode_ipv6: routed`, `enable_ipv4: false`, `enable_ip_masquerade: false`): ogni servizio è raggiungibile **direttamente** al proprio `ipv6_address` statico; **nessun reverse proxy obbligatorio** e nessun mapping `ports:` necessario. **Nessun firewall/ACL o DOCKER-USER host-side** (`host_firewalling: none`): TUTTO il filtraggio in ingresso e in uscita è delegato al firewall del router upstream (es. OPNsense: rotta statica per la subnet edge verso l'IPv6 dell'host Docker, regole Pass/Block gestite dall'operatore; `AllowedIPs` WireGuard includono la subnet edge). L'host Docker è solo router di transito (`net.ipv6.conf.all.forwarding=1` persistente su Debian) e non blocca il traffico consentito dal router.
- **Dual-stack solo opt-in**: servizio con eccezione valida e non scaduta in `network-policy.yml` su `main` (`service`, `stack: dual-stack`, `scope: egress-only | ingress-and-egress`, `approved_by` umano, `reason`, `review_after`). `egress-only` solo uscita verso endpoint IPv4-only (preferire NAT64/DNS64); `ingress-and-egress` solo se provato necessario.
- IPv4 richiesto senza eccezione: non aggiungere binding/subnet/`ipv4_address`/`enable_ipv4: true`/NAT; fermati e proponi IPv6, NAT64/DNS64 o richiesta `egress-only`.
- **Bypass host vietati** (hard fail, non copribili da eccezione rete): `network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi (`ALL`, `SYS_ADMIN`, `NET_ADMIN`, `SYS_PTRACE`, `SYS_MODULE`), bind-mount `/`, `/etc`, `/proc`, `/sys`, `/boot`, `docker.sock`. Casi legittimi = approvazione umana su file protetto.
- `gateway_mode_ipv6: routed` è ammesso; `gateway_mode_ipv6: nat` (NAT66) è rifiutato dai check.

| Network | Ruolo | Subnet IPv6 placeholder | `internal` | IPv4 |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | servizi esposti via IPv6 routed diretto (no proxy obbligatorio, nessun firewall host; filtraggio solo sul router) | `2001:db8:20::/64` (prefisso provider reale) | `false` | `enable_ipv4: false` |
| `internal` | backend/database isolati | `2001:db8:30::/64` (ULA RFC 4193 reale) | `true` | `enable_ipv4: false` |

- Il daemon (`/etc/docker/daemon.json`) è Tier 3 (`config/docker/daemon.json.example`: `ipv6`, `ip6tables`, `ip-forward` true, nessun pool IPv4); togliere il pool IPv4 non basta: verificare live `EnableIPv4=false`/IPAM senza IPv4, gateway mode routed su `edge` e isolare `docker0` IPv4 se presente.

## 3. Indirizzi e porte

- Indirizzi statici solo `ipv6_address` (no DHCP/SLAAC): `edge` da `::20` in su, `internal` da `::10` in su; host ID stabile, registrato in `.ai/CONTEXT.md`. `ipv4_address` solo con eccezione approvata.
- Su `edge` routed non servono `ports:` né reverse proxy: il servizio risponde sul proprio IPv6 statico (porta interna in `expose:`). Se un caso eccezionale richiede `ports:`, solo binding IPv6 esplicito `"[::]:porta:porta/tcp"`, mai `0.0.0.0`/binding IPv4 impliciti.
- Backend su `internal` senza `ports:`, solo `expose:` e indirizzo IPv6.
- Verifiche read-only: `ss -6 -tulpn` (e `ss -4 -tulpn` per audit residui), `ip -6 a`, `ip -6 r`, `sysctl net.ipv6.conf.all.forwarding`, `docker network inspect edge/internal`, `getent ahostsv6 <fqdn>`.

## 4. DNS, egress, NAT64/DNS64, ICMPv6

- Verificare egress IPv6 e DNS AAAA; se fallisce in run schedulato, interrompere aggiornamenti/proposte e riportare il diagnostico nel report runtime.
- Endpoint IPv4-only: preferire **NAT64/DNS64** al gateway (Tier 3 operatore); fallback eccezione `egress-only` approvata. ICMPv6 (ND 133-136, Packet Too Big 2, unreachable/time-exceeded/parameter-problem) obbligatorio: mai bloccarlo tutto.

## 5. Firewall: NESSUN filtro host, solo router upstream (Tier 3)

- **Host Debian senza firewall/ACL custom:** non applicare nftables, `table inet organic_docker`, regole `DOCKER-USER` o default-drop host. `config/nftables/organic-docker.nft.example` è volutamente vuoto/non applicabile. Docker mantiene le proprie regole interne (`iptables-nft`/`ip6tables-nft`) per l'isolamento delle reti, in particolare `internal` (`internal: true`).
- **Router upstream è l'unico firewall:** ingress ed egress per `edge` sono interamente decisi dalle regole del router (OPNsense/WireGuard/LAN): rotta statica per la subnet edge verso l'IPv6 dell'host Docker, Pass/Block secondo policy operatore, `AllowedIPs` WireGuard con subnet edge, nessun NAT66. L'host non filtra: qualunque flusso consentito dal router viene inoltrato.
- Verificare read-only: `sysctl net.ipv6.conf.all.forwarding` (`1`), `ip -6 route`, `docker network inspect edge/internal` (`gateway_mode_ipv6=routed`, `internal=true`), assenza di regole host custom in `nft list ruleset`; dettagli `docs/network-ipv6-only.md`.
- Ogni modifica firewall/router/rete (OPNsense, WireGuard, sysctl forwarding) è Tier 3: l'agente può solo leggere e riportare anomalie in report runtime/riepilogo.
