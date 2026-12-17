# Rete IPv6-only, firewall e dipendenze IPv4-only

> Documento operativo per l'operatore umano (Tier 3). I template in `config/nftables/` e `config/docker/` **non sono auto-applicati** dall'agente né dalla pipeline. Segnaposto RFC: `2001:db8::/32`, `203.0.113.0/24`, `example.com`.

## 1. Modello di default

- `network-policy.yml` su `main`: `default_stack: ipv6-only`, `exceptions: []`.
- Reti Docker `edge`/`internal` create da `stacks/_network/compose.yml`: `enable_ipv6: true`, `enable_ipv4: false`, nessun gateway IPv4, nessun NAT IPv4, nessun masquerade; `internal: true` per i backend. IPv6 è instradato nativamente (nessun NAT66).
- Requisito minimo: Docker Engine ≥ 27.0 e Docker Compose con supporto `enable_ipv4: false`; validare con `docker compose -f stacks/_network/compose.yml config`.
- Reverse proxy: unico componente che pubblica porte, con binding IPv6 esplicito `[::]:80:80/tcp`, `[::]:443:443/tcp`, solo per porte autorizzate.
- Backend/database: solo `internal`, nessun `ports:`, raggiungibili via `expose:` e indirizzo IPv6 statico `ipv6_address`.

## 2. Firewall host IPv6-only (nftables + DOCKER-USER)

Template non auto-applicato: `config/nftables/organic-docker.nft.example`.

Punti chiave:

- Tabella `inet organic_docker`, policy `drop` su `input` e `forward`; consentire loopback, `established,related`, ICMPv6 essenziale (Neighbor Solicitation/Advertisement 135/136, Router Advertisement 134, Packet Too Big 2, unreachable/time-exceeded/parameter-problem) e echo-request rate-limited. **Mai** droppare tutto ICMPv6.
- `input`: solo management (SSH IPv6, prefissi espliciti) e porte del reverse proxy IPv6 autorizzate.
- `forward`: nessun forwarding verso la rete `internal` (`br-internal`); consentire solo destinazioni IPv6 `(indirizzo, porta)` esplicitamente approvate su un servizio `edge`.
- `DOCKER-USER` (tabella `ip filter`): precede le regole Docker e applica **default drop** del forwarding IPv4 verso i container, così Docker non espone accidentalmente porte su IPv4. Le eccezioni dual-stack approvate richiedono una regola esplicita e documentata **prima** del drop.
- Compatibilità: Docker crea le proprie chain; validare in finestra di manutenzione con `nft -c -f` prima di `nft -f` e avere accesso out-of-band (console) contro il lockout. Ogni modifica firewall è Tier 3.

Esempio sintetico di verifica dopo l'applicazione:

```bash
nft list ruleset
ss -6 -tulpn
ss -4 -tulpn                              # atteso: nessun listener applicativo IPv4
docker network inspect edge internal --format '{{.Name}} EnableIPv6={{.EnableIPv6}} EnableIPv4={{.EnableIPv4}} Internal={{.Internal}}'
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
4. Policy scadute: `scripts/check-network-policy.sh --check-expiry --base origin/main` fallisce oltre `review_after`; il job schedulato di manutenzione segnala anche le scadenze entro 30 giorni.

## 4. Note sui limiti del controllo statico

`scripts/check-network-policy.sh` analizza i Compose con un parser AWK line-based (nessuna dipendenza esterna): rimuove i commenti YAML, ignora i file di documentazione, riconosce `0.0.0.0`, binding IPv4, subnet/gateway IPv4, `ipv4_address`, `enable_ipv4: true`, masquerade IPv4, `network_mode: host` e pubblicazioni `ports:` senza `[::]`. Non risolve anchor/alias o flow mapping complessi: una revisione umana resta necessaria in casi avanzati. La policy è sempre letta da `origin/main`, mai dalla PR/MR.
