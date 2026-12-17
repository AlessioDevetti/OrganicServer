# Network & Connectivity Guidelines — IPv6-only default, dual-stack opt-in

> Target **Debian** (`nftables`/`iptables-nft`, `systemd`). Normativo read-only (`root:root 0644`), modifiche solo umane via PR/CODEOWNERS.
> Policy: `network-policy.yml` su `main`, letta sempre da `main` (mai dalla PR/MR) con parser strutturato (`python3`+PyYAML o `yq`; fallback AWK con warning). Policy assente su `main` = fail-hard; `--allow-missing-base-policy` solo bootstrap esplicito della prima PR.

## 1. Management plane
Mai riavviare/ricaricare/svuotare interfaccia management, firewall o VPN in run agente. SSH/VPN sono Tier 3.

## 2. Policy e schema reti Docker

- **Default `ipv6-only` senza NAT**: nessun IPv4/NAT IPv4/NAT66, IPv6 nativo. Reti create da `stacks/_network/compose.yml`, `external: true`: `edge` (`internal: false`, solo reverse proxy/servizi esposti) e `internal` (`internal: true`, backend/database senza egress).
- **Dual-stack solo opt-in**: servizio con eccezione valida e non scaduta in `network-policy.yml` su `main` (`service`, `stack: dual-stack`, `scope: egress-only | ingress-and-egress`, `approved_by` umano, `reason`, `review_after`). `egress-only` solo uscita verso endpoint IPv4-only (preferire NAT64/DNS64); `ingress-and-egress` solo se provato necessario.
- IPv4 richiesto senza eccezione: non aggiungere binding/subnet/`ipv4_address`/`enable_ipv4: true`/NAT; fermati e proponi IPv6, NAT64/DNS64 o richiesta `egress-only`.
- **Bypass host vietati** (hard fail, non copribili da eccezione rete): `network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi (`ALL`, `SYS_ADMIN`, `NET_ADMIN`, `SYS_PTRACE`, `SYS_MODULE`), bind-mount `/`, `/etc`, `/proc`, `/sys`, `/boot`, `docker.sock`. Casi legittimi = approvazione umana su file protetto.

| Network | Ruolo | Subnet IPv6 placeholder | `internal` | IPv4 |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | reverse proxy/servizi esposti | `2001:db8:20::/64` (prefisso provider reale) | `false` | `enable_ipv4: false` |
| `internal` | backend/database | `2001:db8:30::/64` (ULA RFC 4193 reale) | `true` | `enable_ipv4: false` |

- Requisito minimo: Docker Engine ≥ 27.0 e Compose con supporto `enable_ipv4: false` su Debian (validare con `docker compose config`). Il daemon (`/etc/docker/daemon.json`) è Tier 3 (`config/docker/daemon.json.example`); togliere il pool IPv4 non basta: verificare live `EnableIPv4=false`/IPAM senza IPv4 su `edge`/`internal` e isolare l'eventuale bridge `docker0` IPv4.

## 3. Indirizzi e porte

- Indirizzi statici solo `ipv6_address` (no DHCP/SLAAC): `edge` da `::20` in su, `internal` da `::10` in su; host ID stabile, registrato in `.ai/CONTEXT.md`/report. `ipv4_address` solo con eccezione approvata.
- Solo il reverse proxy pubblica porte su `edge`, binding IPv6 esplicito `"[::]:porta:porta/tcp"`, per porte autorizzate in `.ai/CONTEXT.md`/firewall. Evitare `0.0.0.0`/binding IPv4 impliciti (`ports:` short syntax): rifiutati senza eccezione.
- Backend su `internal` senza `ports:`, solo `expose:` e indirizzo IPv6.
- Verifiche read-only: `ss -6 -tulpn` (e `ss -4 -tulpn` per audit residui), `ip -6 a`, `ip -6 r`, `getent ahostsv6 <fqdn>`.

## 4. DNS, egress, NAT64/DNS64, ICMPv6

- Verificare egress IPv6 e DNS AAAA; se fallisce in run schedulato, interrompere aggiornamenti/proposte e riportare il diagnostico nel report runtime.
- Endpoint IPv4-only: preferire **NAT64/DNS64** al gateway (Tier 3 operatore); fallback eccezione `egress-only` approvata. ICMPv6 (ND 133-136, Packet Too Big 2, unreachable/time-exceeded/parameter-problem) obbligatorio: mai bloccarlo tutto.

## 5. Firewall (Tier 3, solo operatore)

- Su Debian Docker usa `iptables-nft`/`ip6tables-nft`: regole container nelle catene **`DOCKER-USER` di `ip filter` e `ip6 filter`** con default-drop **simmetrico IPv4/IPv6** (established/related, ICMPv6 essenziale, egress `br-edge`, sole eccezioni ingress esplicite, poi `drop`). Baseline host in `table inet organic_docker` policy drop.
- Template `config/nftables/organic-docker.nft.example`: applicare **solo dopo** `systemctl is-active docker` (le catene `DOCKER-USER` devono esistere; `flush chain` fallisce altrimenti). Verificare con `nft list ruleset`, `iptables-nft -S DOCKER-USER`, `ip6tables-nft -S DOCKER-USER`. Dettagli: `docs/network-ipv6-only.md`.
- Ogni modifica firewall/rete è Tier 3: l'agente può solo leggere e riportare anomalie in report runtime/PR/issue.
