# Rete IPv6-only, firewall e dipendenze IPv4-only (target Debian)

> Documento operativo per l'operatore umano (Tier 3). Target fisso **Debian** (`nftables`, Docker con `iptables-nft`/`ip6tables-nft`, `systemd`). I template in `config/nftables/` e `config/docker/` **non sono auto-applicati** dall'agente né dalla pipeline. Segnaposto RFC: `2001:db8::/32`, `203.0.113.0/24`, `192.0.2.0/24`, `example.com`.

## 1. Modello di default

- `network-policy.yml` su `main`: `default_stack: ipv6-only`, `exceptions: []`.
- Reti Docker `edge`/`internal` create da `stacks/_network/compose.yml`: `enable_ipv6: true`, `enable_ipv4: false`, nessun gateway IPv4, nessun NAT IPv4, nessun masquerade; `internal: true` per i backend. IPv6 è instradato nativamente (nessun NAT66).
- Requisito minimo: Docker Engine ≥ 27.0 e Docker Compose con supporto `enable_ipv4: false`; validare con `docker compose -f stacks/_network/compose.yml config`.
- **Attenzione `daemon.json` / fallback IPv4:** rimuovere il pool IPv4 da `daemon.json` (es. togliere `default-address-pools` IPv4) **non garantisce** la disattivazione di IPv4: a seconda della versione di Docker Engine su Debian il daemon può ricadere su un pool di default IPv4 (es. `172.17.0.0/16` per il bridge `docker0` o pool di default per reti non configurate esplicitamente). La disattivazione effettiva richiede `enable_ipv4: false` esplicito nelle reti bridge (`stacks/_network/compose.yml`) e verifica live post-avvio del daemon; il bridge di default `docker0` può restare IPv4 e va isolato/disabilitato a livello Tier 3.
- Reverse proxy: unico componente che pubblica porte, con binding IPv6 esplicito `[::]:80:80/tcp`, `[::]:443:443/tcp`, solo per porte autorizzate.
- Backend/database: solo `internal`, nessun `ports:`, raggiungibili via `expose:` e indirizzo IPv6 statico `ipv6_address`.

## 2. Firewall host IPv6-only (nftables + DOCKER-USER su Debian)

Template non auto-applicato: `config/nftables/organic-docker.nft.example`.

### Compatibilità Debian: nftables nativo vs iptables-nft / DOCKER-USER

- Su Debian Docker usa di norma **iptables-nft / ip6tables-nft** (backend nft). Verificare con `iptables-nft -V`, `ip6tables-nft -V`, `update-alternatives --display iptables`, `nft list tables`.
- Docker crea e gestisce le tabelle **`ip filter`** e **`ip6 filter`** con le catene `DOCKER-USER`, `DOCKER`, `DOCKER-ISOLATION-STAGE-*` (oltre a `ip nat`/`ip6 nat`). Non mischiare `iptables-legacy`.
- **Dove vanno le regole di filtro dei container:** nelle catene **`DOCKER-USER` di entrambe le tabelle `ip filter` e `ip6 filter`**, che vengono attraversate prima delle regole di pubblicazione di Docker. Il default-drop deve essere **simmetrico IPv4 e IPv6**: `established,related accept`, ICMPv6 essenziale, egress dal bridge `br-edge`, sole eccezioni di ingresso esplicite (reverse proxy IPv6 su porte definite; IPv4 solo con eccezione `dual-stack` `ingress-and-egress` approvata), poi `drop`.
- La tabella nftables nativa **`inet organic_docker`** è la baseline host (`input`/`forward` policy `drop`, ICMPv6 essenziale, reverse proxy IPv6 esplicito, drop verso subnet backend placeholder): non sostituisce `DOCKER-USER`. Docker's `DOCKER-USER` ha un `RETURN` finale: per questo il template esegue `flush chain ip filter DOCKER-USER` e `flush chain ip6 filter DOCKER-USER` prima di riscrivere le regole (applicare **solo dopo** `systemctl is-active docker`). Se si accodano regole senza flush finiscono dopo il `RETURN` e non filtrano nulla.
- Verifica dopo l'applicazione e dopo ogni riavvio/aggiornamento Docker: `nft list ruleset`, `iptables-nft -S DOCKER-USER`, `ip6tables-nft -S DOCKER-USER`.
- Validare sempre in finestra di manutenzione con `nft -c -f` prima di `nft -f` e avere accesso out-of-band (console) contro il lockout. Ogni modifica firewall è Tier 3.

Punti chiave del template:

- Tabella `inet organic_docker`, policy `drop` su `input` e `forward` per **entrambe** le famiglie; consentire loopback, `established,related`, ICMPv6 essenziale (Neighbor Solicitation/Advertisement 135/136, Router Advertisement 134, Packet Too Big 2, unreachable/time-exceeded/parameter-problem) e echo-request rate-limited. **Mai** droppare tutto ICMPv6.
- `input`: solo management (SSH IPv6, prefissi espliciti) e porte del reverse proxy IPv6 autorizzate.
- `forward`: egress IPv6 da `br-edge`; nessun forwarding verso la rete `internal` (`br-internal`); ingresso esterno solo verso il reverse proxy su porte IPv6 esplicite; drop esplicito simmetrico IPv6/IPv4 verso i backend placeholder.
- `DOCKER-USER` in `ip filter` **e** `ip6 filter`: default drop simmetrico del forwarding verso i container; le eccezioni dual-stack approvate richiedono una regola esplicita e documentata prima del drop (solo `ingress-and-egress` per IPv4 in ingresso).
- `config/docker/daemon.json.example` è validato staticamente da `scripts/validate-static.sh` (JSON valido, `ipv6: true`, `ip6tables: true`, `fixed-cidr-v6` IPv6, nessun pool IPv4); l'applicazione a `/etc/docker/daemon.json` resta Tier 3 dopo verifica Docker Engine ≥ 27 su Debian e backup del file esistente. La validazione statica **non** prova che IPv4 sia disattivo: eseguire sempre i controlli live sotto dopo il riavvio di Docker. Anche senza pool IPv4 nel file, Docker può usare il pool di default IPv4 secondo la versione; controllare `IPAM.Config` di ogni rete e il bridge di default.

Esempio sintetico di verifica live dopo l'avvio di Docker e l'applicazione delle regole:

```bash
systemctl is-active docker
docker info 2>&1 | grep -i -E 'server version|ipv6|storage driver'
docker network ls
# Attesi: EnableIPv4=false/EnableIPv6=true e IPAM.Config senza subnet IPv4 su edge/internal;
# su versioni senza campo EnableIPv4 controllare comunque IPAM.Config e ip -4 addr.
docker network inspect edge internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}}'
docker network inspect bridge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} ipam={{json .IPAM.Config}}'
ip -4 addr show 2>/dev/null || true        # atteso: nessun indirizzo IPv4 su bridge edge/internal; verificare docker0
nft list ruleset
iptables-nft -S DOCKER-USER
ip6tables-nft -S DOCKER-USER
ss -6 -tulpn
ss -4 -tulpn                              # atteso: nessun listener applicativo IPv4
# Da host esterno con connettività IPv6:
curl -6 -I https://<fqdn-oauth-esempio>
curl -4 --max-time 3 https://<fqdn-oauth-esempio>   # atteso: fallimento in ipv6-only
```

## 3. Dipendenze IPv4-only: NAT64/DNS64 o eccezione egress-only

1. **Preferenza — NAT64/DNS64 al gateway (Tier 3 operatore).** Il servizio resta IPv6-only; il resolver sintetizza AAAA verso il prefisso NAT64 per gli A esterni. Documentare prefisso/regole in `.ai/CONTEXT.md` e `docs/`, verificare `getent ahostsv6 <endpoint>` e il traffico. Nessun IPv4 nel container/compose.
2. **Fallback — eccezione `dual-stack` con `scope: egress-only`.** Solo se NAT64/DNS64 non è praticabile e approvata dall'operatore in `network-policy.yml` su `main`:
   ```yaml
   exceptions:
     - service: example-webhook
       stack: dual-stack
       scope: egress-only
       approved_by: "<tuo-username>"
       reason: "Endpoint esterno privo di record AAAA e NAT64 non disponibile"
       review_after: "2027-06-01"
   ```
   Anche con eccezione, non esporre porte IPv4 in ingresso: l'agente/policy check rifiuta violazioni `ingress` con scope `egress-only`.
3. **`ingress-and-egress`** solo con necessità provata (client IPv4-only che devono raggiungere il servizio): richiede regole firewall IPv4 esplicite, binding IPv4 documentati e scadenza ravvicinata. Da evitare come default.
4. Policy scadute: `scripts/check-network-policy.sh --check-expiry --base main` fallisce oltre `review_after`; l'eventuale job schedulato opzionale di manutenzione segnala anche le scadenze entro 30 giorni.

## 4. Controllo statico e parser

`scripts/check-network-policy.sh` usa un parser **strutturato** quando disponibile: YAML → JSON con `python3` + PyYAML (`python3-yaml`) oppure `yq` (mikefarah v4), analisi con `scripts/lib/network_policy_analyzer.pl` (`JSON::PP`). Copre flow syntax (es. `ports: ["0.0.0.0:8080:8080"]`), apici, anchor/alias e stringhe multilinea. In CI il parser è obbligatorio (`NETWORK_POLICY_PARSER=structured`); il fallback **AWK line-based** resta solo per ambienti senza parser strutturato, stampa un `WARN` esplicito su stderr e ha limiti noti (flow mapping complessi, anchor/alias, multilinea).

Oltre a IPv4 (`0.0.0.0`, binding IPv4, subnet RFC 1918, `ipv4_address`, `enable_ipv4: true`, masquerade IPv4, `ports:` senza `[::]`), il check blocca sempre (non copribile da eccezione di rete nel Compose PR): `network_mode/pid/ipc/uts: host`, `privileged: true`, `cap_add` larghi (`ALL`, `SYS_ADMIN`, `NET_ADMIN`, `SYS_PTRACE`, `SYS_MODULE`), bind-mount di path critici (`/`, `/etc`, `/proc`, `/sys`, `/boot`, `docker.sock`). Eventuali eccezioni future richiedono approvazione umana esplicita su file protetto.

La policy è sempre letta dal branch base di riferimento (`main` locale in modalità offline-first; `origin/main` quando usato in CI remota), mai dal branch della proposta/PR. Se `network-policy.yml` manca sul branch base il check fallisce **strict fail-hard** (exit `2`); il flag `--allow-missing-base-policy` / repository variable `ALLOW_MISSING_BASE_POLICY=true` è ammesso solo per il bootstrap iniziale e va rimosso dopo il merge.
