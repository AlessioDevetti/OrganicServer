# Rete IPv6-only routed, firewall e dipendenze IPv4-only (target Debian)

> Documento operativo per l'operatore umano (Tier 3). Target fisso **Debian** (`nftables`, Docker con `iptables-nft`/`ip6tables-nft`, `systemd`). I template in `config/nftables/` e `config/docker/` **non sono auto-applicati** dall'agente né dalla pipeline. Segnaposto RFC: `2001:db8::/32`, `203.0.113.0/24`, `192.0.2.0/24`, `example.com`.

## 1. Architettura: `edge` IPv6-only **routed**, nessun NAT, nessun reverse proxy obbligatorio

- `network-policy.yml` su `main`: `default_stack: ipv6-only`, `edge.gateway_mode_ipv6: routed`, `edge.nat: none`, `edge.ingress_filtering: upstream-router`, `exceptions: []`.
- `edge` (in `stacks/_network/compose.yml`): `enable_ipv6: true`, `enable_ipv4: false`, `internal: false`, `driver_opts`:
  - `com.docker.network.bridge.gateway_mode_ipv6: "routed"`
  - `com.docker.network.bridge.enable_ip_masquerade: "false"`
  Ogni servizio su `edge` è raggiungibile **direttamente** al proprio indirizzo IPv6 statico (`ipv6_address`) tramite l'host Docker router e la rotta/ACL del router upstream (es. OPNsense): **non serve un reverse proxy** e **non servono mapping `ports:`**.
- `internal` resta **isolata** (`internal: true`): database e servizi interni non sono raggiungibili dall'esterno né hanno forward/egress; nessuna eccezione di routing.
- **Nessun NAT66/masquerade IPv6** e nessun NAT IPv4; IPv6 è instradato nativamente end-to-end.
- Requisito Docker: versione con supporto a `com.docker.network.bridge.gateway_mode_ipv6=routed` e `enable_ipv4: false` (verificare con `docker network create --help` e `docker compose -f stacks/_network/compose.yml config`; aggiornare Docker Engine/Compose su Debian se l'opzione routed non è supportata).
- **Attenzione `daemon.json` / fallback IPv4:** rimuovere il pool IPv4 da `daemon.json` **non garantisce** la disattivazione di IPv4: a seconda della versione di Docker Engine su Debian il daemon può ricadere su un pool di default IPv4 (es. `172.17.0.0/16` per `docker0`). La disattivazione effettiva richiede `enable_ipv4: false` esplicito nelle reti bridge (`stacks/_network/compose.yml`) e verifica live post-avvio; isolare/disabilitare `docker0` a livello Tier 3 se resta IPv4.
- Backend/database: solo `internal`, `expose:` e `ipv6_address`; nessun `ports:`. Servizi da esporre: `edge` routed con `ipv6_address` statico.

## 2. Host Debian come router di transito

- Abilitare il forwarding IPv6 **in modo persistente** sull'host (Tier 3 operatore):
  ```bash
  sudo tee /etc/sysctl.d/99-organic-ipv6-forward.conf >/dev/null <<'EOF'
  net.ipv6.conf.all.forwarding = 1
  EOF
  sudo sysctl --system
  sysctl net.ipv6.conf.all.forwarding    # atteso: 1
  ```
- L'host deve avere un indirizzo IPv6 raggiungibile dal router upstream (interfaccia LAN/transit) e **non** deve fare NAT66/masquerade sulla subnet `edge`.
- Verificare che `ip -6 route` mostri la rotta per la subnet `edge` (bridge `br-edge`) e che `ip6tables`/`nftables` non facciano masquerade IPv6.
- `config/docker/daemon.json.example` è coerente con routed: `ipv6: true`, `ip6tables: true`, `ip-forward: true`, `fixed-cidr-v6` IPv6 (placeholder RFC 3849 per il bridge di default), nessun pool IPv4. L'applicazione a `/etc/docker/daemon.json` resta Tier 3 dopo backup e verifica versione Docker; la validazione statica (`scripts/validate-static.sh`) non prova che IPv4 sia disattivo: eseguire i controlli live sotto.

## 3. Configurazione router upstream (es. OPNsense) e WireGuard

L'ACL/filtraggio centralizzato vive sul router: l'host Docker si limita a consentire il forward da/verso la subnet edge (e a bloccare `internal`).

1. **Gateway IPv6 / indirizzo host Docker:** assegnare all'host Debian un IPv6 stabile sull'interfaccia collegata al router (es. LAN/transit); usare quell'indirizzo come next-hop verso i container `edge`.
2. **Rotta statica su OPNsense:** `System → Routes → Configuration` (o equivalente): destinazione = subnet `edge` (placeholder `2001:db8:20::/64`, sostituire con il prefisso reale), gateway = IPv6 dell'host Docker (`<DOCKER_HOST_IPV6>`), interfaccia = LAN/transit. Verificare che il router non annunci la subnet edge all'esterno se non autorizzato.
3. **Regola Pass firewall OPNsense:** consentire solo dalle sorgenti autorizzate (es. interfaccia/interfaccia WireGuard o LAN specifica) verso la subnet `edge` (o i singoli indirizzi IPv6 statici) sulle porte necessarie; default deny sul resto. Nessuna regola verso la subnet `internal` (deve restare irraggiungibile). Esempio concettuale: Pass IPv6 da `WG_NET` a `EDGE_SUBNET` su tcp/443, udp/53, ecc. secondo necessità.
4. **WireGuard:** sul peer client includere la subnet `edge` in `AllowedIPs` (es. `2001:db8:20::/64`, oltre a eventuale subnet di management) così il traffico verso i servizi `edge` entra nel tunnel e arriva al router che applica la Pass rule; lato server abilitare l'inoltro/rotta verso l'host Docker. Non usare NAT66 sul router.
5. **Verifica end-to-end da client autorizzato (es. dentro WireGuard/LAN):**
   ```bash
   # dal client: il servizio edge risponde direttamente sul suo IPv6 statico
   curl -6 -I "http://[2001:db8:20::20]:8080/"
   # da sorgente non autorizzata o per internal: atteso timeout/rifiuto
   curl -6 --max-time 3 "http://[2001:db8:30::10]:8080/"
   ```
   (indirizzi placeholder RFC 3849/4193; sostituire con quelli reali in `.ai/CONTEXT.md`).

## 4. Firewall host Debian (nftables / DOCKER-USER)

Template non auto-applicato: `config/nftables/organic-docker.nft.example`.

### Compatibilità Debian: nftables nativo vs iptables-nft / DOCKER-USER

- Su Debian Docker usa **iptables-nft / ip6tables-nft** (backend nft). Verificare con `iptables-nft -V`, `ip6tables-nft -V`, `update-alternatives --display iptables`, `nft list tables`; non mischiare `iptables-legacy`.
- Docker crea e gestisce le tabelle **`ip filter`** e **`ip6 filter`** con catene `DOCKER-USER`, `DOCKER`, `DOCKER-ISOLATION-STAGE-*` (e `ip nat`/`ip6 nat`). Le regole di filtro/forward dei container vanno nelle catene **`DOCKER-USER` di entrambe le tabelle**.
- **Ordine di caricamento:** applicare **solo dopo** `systemctl is-active docker` (le catene `DOCKER-USER` devono esistere): il template esegue `flush chain ip filter DOCKER-USER` e `flush chain ip6 filter DOCKER-USER`; se le catene non esistono il `flush` fallisce. Al boot usare una unit oneshot `After=docker.service`/`Requires=docker.service`. Senza flush le regole finiscono dopo il `RETURN` di Docker e non filtrano.
- **Regole routed:** in `ip6 filter DOCKER-USER` e nel `forward` di `table inet organic_docker`:
  - `established,related` e ICMPv6 essenziale (ND/RA/PTB/unreachable) sempre consentiti;
  - **drop esplicito** verso la subnet `internal` (placeholder `2001:db8:30::/64`) prima di qualsiasi accept per edge;
  - `iifname "br-edge" accept` per l'egress IPv6 nativo dei container edge;
  - `ip6 daddr <EDGE_SUBNET_V6> accept` (placeholder `2001:db8:20::/64` nel template) per il traffico routed in ingresso dal router upstream verso i servizi edge: l'ACL (sorgenti WireGuard/LAN, porte) è delegata a OPNsense, quindi l'host **non** blocca le connessioni già autorizzate dal router e non richiede un reverse proxy;
  - IPv4 in ingresso solo per eccezione `dual-stack` `ingress-and-egress` approvata (default drop IPv4 in `ip filter DOCKER-USER`).
- La tabella nativa **`inet organic_docker`** è la baseline host (`input`/`forward` policy `drop`, ICMPv6 essenziale, drop esplicito internal prima degli accept edge, accept della subnet edge routed). `input` ospita solo management (SSH IPv6) perché i servizi routed non pubblicano porte sull'host.
- Validare in finestra di manutenzione con `nft -c -f` prima di `nft -f`, avere accesso out-of-band contro il lockout. Ogni modifica firewall/rete è Tier 3.

### Verifica live dopo l'avvio di Docker e l'applicazione delle regole

```bash
systemctl is-active docker
sysctl net.ipv6.conf.all.forwarding                  # atteso: 1
ip -6 addr show
ip -6 route show
docker info 2>&1 | grep -i -E 'server version|ipv6|storage driver'
docker network ls
# Attesi: edge EnableIPv4=false/EnableIPv6=true, IPAM IPv6, gateway mode routed;
# internal internal=true. Sostituire i placeholder con i valori reali.
docker network inspect edge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}} opts={{json .Options}}'
docker network inspect internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}}'
docker network inspect bridge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} ipam={{json .IPAM.Config}}'
ip -4 addr show 2>/dev/null || true                  # verificare assenza IPv4 su br-edge/br-internal e stato docker0
nft list ruleset
iptables-nft -S DOCKER-USER
ip6tables-nft -S DOCKER-USER
ss -6 -tulpn
ss -4 -tulpn                                         # atteso: nessun listener applicativo IPv4
# Dal client autorizzato dal router (LAN/WireGuard), senza reverse proxy:
curl -6 -I "http://[2001:db8:20::20]:8080/"
# internal non raggiungibile via routing (atteso timeout/rifiuto):
curl -6 --max-time 3 "http://[2001:db8:30::10]:8080/"
```

## 5. Dipendenze IPv4-only: NAT64/DNS64 o eccezione egress-only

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
3. **`ingress-and-egress`** solo con necessità provata (client IPv4-only che devono raggiungere il servizio): richiede regole firewall/router IPv4 esplicite, binding IPv4 documentati e scadenza ravvicinata. Da evitare come default.
4. Policy scadute: `scripts/check-network-policy.sh --check-expiry --base main` fallisce oltre `review_after`; l'eventuale job schedulato opzionale di manutenzione segnala anche le scadenze entro 30 giorni.

## 6. Controllo statico e parser

`scripts/check-network-policy.sh` usa un parser **strutturato** quando disponibile: YAML → JSON con `python3` + PyYAML (`python3-yaml`) oppure `yq` (mikefarah v4), analisi con `scripts/lib/network_policy_analyzer.pl` (`JSON::PP`). Copre flow syntax (es. `ports: ["0.0.0.0:8080:8080"]`), apici, anchor/alias e stringhe multilinea. In CI il parser è obbligatorio (`NETWORK_POLICY_PARSER=structured`); il fallback **AWK line-based** resta solo per ambienti senza parser strutturato, stampa un `WARN` esplicito su stderr e ha limiti noti (flow mapping complessi, anchor/alias, multilinea).

Il check accetta la rete `edge` con `com.docker.network.bridge.gateway_mode_ipv6: routed` (senza richiedere reverse proxy o `ports:`), rifiuta `gateway_mode_ipv6: nat` (NAT66 non ammesso), e blocca IPv4 (`0.0.0.0`, binding IPv4, subnet RFC 1918, `ipv4_address`, `enable_ipv4: true`, masquerade IPv4, `ports:` senza `[::]`) e i bypass host non copribili da eccezione di rete (`network_mode/pid/ipc/uts: host`, `privileged: true`, `cap_add` larghi, bind-mount di `/`, `/etc`, `/proc`, `/sys`, `/boot`, `docker.sock`).

La policy è sempre letta dal branch base di riferimento (`main` locale in modalità offline-first; `origin/main` quando usato in CI remota), mai dal branch della proposta/PR. Se `network-policy.yml` manca sul branch base il check fallisce **strict fail-hard** (exit `2`); il flag `--allow-missing-base-policy` / repository variable `ALLOW_MISSING_BASE_POLICY=true` è ammesso solo per il bootstrap iniziale e va rimosso dopo il merge.
