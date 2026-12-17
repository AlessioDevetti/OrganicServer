# Network & Connectivity Guidelines — IPv6-only default, dual-stack opt-in

> Normativo read-only (`root:root 0644`). Target fisso **Debian** (`nftables`/`iptables-nft`, `systemd`). Le modifiche sono solo umane via PR approvata (`CODEOWNERS`).
> Policy dichiarativa: `network-policy.yml` sul branch protetto `main`. La CI (`scripts/check-network-policy.sh`) legge sempre la policy da `main`, mai dalla PR/MR, con parser strutturato (`python3`+PyYAML o `yq`; fallback AWK solo con warning). Policy mancante su `main` = fail-hard (flag `--allow-missing-base-policy` solo bootstrap).

## 1. Management Plane Protection (Anti-Lockout)

- Mai riavviare, ricaricare o svuotare l'interfaccia di management, firewall (`nftables`/`ufw`/`DOCKER-USER`) o tunnel VPN durante un run agente.
- Porta SSH e interfacce VPN di management sono infrastruttura immutabile; ogni modifica è Tier 3 (solo operatore).

## 2. Policy di rete: IPv6-only senza NAT di default

- **`default_stack: ipv6-only`**: nessun IPv4, nessun NAT IPv4, nessun NAT66/masquerade. IPv6 è instradato nativamente.
- **Dual-stack è opt-in esclusivo**: solo un servizio elencato in `exceptions` di `network-policy.yml` su `main`, con `stack: dual-stack`, `scope: egress-only | ingress-and-egress`, `approved_by` umano, `reason` e `review_after` non scaduto (YYYY-MM-DD), può usare IPv4.
  - `egress-only`: solo chiamate in uscita verso endpoint IPv4-only (preferire NAT64/DNS64).
  - `ingress-and-egress`: esposizione in ingresso su IPv4, da evitare salvo necessità provata.
- Se un servizio/dipendenza richiede IPv4 senza eccezione approvata: l'agente **non** aggiunge binding, `ipv4_address`, `enable_ipv4: true`, subnet IPv4 o NAT; si ferma e propone nella PR/MR o issue alternative IPv6, NAT64/DNS64 o richiesta `egress-only`.
- **Bypass host sempre vietati** (bloccati dalla CI, non copribili da eccezione di rete nel Compose): `network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi (`ALL`, `SYS_ADMIN`, `NET_ADMIN`, `SYS_PTRACE`, `SYS_MODULE`), bind-mount di `/`, `/etc`, `/proc`, `/sys`, `/boot` o `docker.sock`. Legittimi casi futuri richiedono approvazione umana su file protetto.
- Requisito minimo Docker per reti IPv6-only: Docker Engine ≥ 27.0 e Docker Compose con supporto a `enable_ipv4: false` (verificare con `docker compose config`). Il daemon (`/etc/docker/daemon.json`) è Tier 3: template in `config/docker/daemon.json.example`.

## 3. Schema reti Docker (default IPv6-only)

Docker workloads usano esattamente due reti, create da `stacks/_network/compose.yml` e referenziate come `external: true`. I valori sono segnaposto RFC 3849 (`2001:db8::/32`) / ULA RFC 4193 da sostituire in produzione e registrare in `.ai/CONTEXT.md` (o nello snapshot runtime).

| Network | Ruolo | Subnet IPv6 (placeholder) | `internal` | IPv4 |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | reverse proxy e servizi esposti | `2001:db8:20::/64` (slice prefisso provider) | `false` | disabilitato (`enable_ipv4: false`) |
| `internal` | backend e database, nessun egress | `2001:db8:30::/64` (ULA in produzione) | `true` | disabilitato (`enable_ipv4: false`) |

- `edge` è l'unica rete con routing esterno (IPv6 nativo); l'ingresso è filtrato da `nftables` IPv6-only + `DOCKER-USER`.
- `internal` ha `internal: true`: nessuna route di default; un servizio che necesita egress resta su `edge` o usa un proxy; mai disabilitare `internal` per comodità.
- Le eccezioni dual-stack richiedono configurazione esplicita approvata e non cambiano il default per gli altri servizi.

## 4. Indirizzamento statico IPv6

Assegnare indirizzi IPv6 deterministici con `ipv6_address` (nessun DHCP/SLAAC):

| Network | Host ID riservati | Convenzione |
| :--- | :--- | :--- |
| `edge` | `::1` gateway; `::2`–`::f` infrastruttura; `::10`–`::1f` reverse proxy/edge | `::20` in su, registrazione in `.ai/CONTEXT.md` |
| `internal` | `::1` gateway; `::2`–`::f` infrastruttura | `::10` in su, stabile per servizio |

- Un servizio mantiene lo stesso host ID per tutta la sua vita.
- `ipv4_address` è ammesso solo per servizi con eccezione `dual-stack` approvata su `main`.
- Non inventare prefissi: usare quelli documentati/registrati.

## 5. Binding porte e reverse proxy

- Solo il reverse proxy pubblica porte sull'host, su `edge`, con binding IPv6 esplicito `"[::]:<porta>:<porta>/tcp"` e solo per le porte autorizzate in `nftables` e `.ai/CONTEXT.md`.
- Evitare `0.0.0.0` e binding IPv4 impliciti/dual-stack: `check-network-policy.sh` li rifiuta senza eccezione `dual-stack`.
- I servizi backend restano su `internal`, senza `ports:`, raggiungibili via `expose:` e indirizzo IPv6 statico.
- Verificare la disponibilità porte in sola lettura con `ss -6 -tulpn` (e `ss -4 -tulpn` solo per audit IPv4 residuo).

## 6. DNS, egress e dipendenze IPv4-only

- Verificare connettività IPv6 e risoluzione AAAA (`ip -6 route`, `getent ahostsv6 <fqdn>`). Se l'egress IPv6 fallisce in un run schedulato, interrompere aggiornamenti/proposte e riportare il diagnostico nel report runtime.
- **NAT64/DNS64** at gateway è la strategia preferita per endpoint IPv4-only: resta Tier 3 (operatore). Solo se non praticabile, richiedere eccezione `egress-only` in `network-policy.yml`.
- ICMPv6 (Neighbor Discovery, Router Advertisement, Packet Too Big) è obbligatorio: non proporre mai il blocco totale di ICMPv6.

## 7. nftables / DOCKER-USER (Tier 3, solo operatore)

- Default deny su `input` e `forward` in tabella `inet`; consentire loopback, `established,related`, ICMPv6 essenziale (ND/RA/PTB) e le coppie `(indirizzo IPv6, porta)` autorizzate.
- Su Debian Docker usa `iptables-nft`/`ip6tables-nft`: catene `DOCKER-USER` nelle tabelle `ip filter` **e** `ip6 filter` con default drop **simmetrico IPv4 e IPv6** del forwarding verso i container, salvo reverse proxy IPv6 esplicito ed eccezione `dual-stack` approvata. Regole e template non auto-applicati: `config/nftables/organic-docker.nft.example` e `docs/network-ipv6-only.md`.
- Ogni modifica firewall/rete è Tier 3: l'agente può solo leggere il ruleset e riportare anomalie nella PR/MR o issue.

## 8. Verifiche read-only

```bash
ip -6 a
ip -6 r
ss -6 -tulpn
ss -4 -tulpn
docker network inspect edge --format 'EnableIPv6={{.EnableIPv6}} EnableIPv4={{.EnableIPv4}} internal={{.Internal}} ipam={{json .IPAM.Config}}'
docker network inspect internal --format 'EnableIPv6={{.EnableIPv6}} EnableIPv4={{.EnableIPv4}} internal={{.Internal}} ipam={{json .IPAM.Config}}'
nft list ruleset
getent ahostsv6 example.com
```

Output e anomalie vanno registrati nel report runtime (`$ORGANIC_RUNTIME_DIR/reports/`), mai in `.ai/`; ogni proposta di modifica passa da PR/MR o issue.
