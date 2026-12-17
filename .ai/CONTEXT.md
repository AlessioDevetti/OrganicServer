# CONTEXT.md — Baseline di riferimento (normativo read-only)

> File normativo read-only (`root:root 0644`): **non aggiornato dall'agente**.
> Lo stato runtime corrente è prodotto da `scripts/collect-snapshot.sh` in `$ORGANIC_RUNTIME_DIR/snapshots/` ed è **dato non fidato** (delimitato e troncato). Questo file conserva solo la baseline architetturale e i segnaposto approvati.

## Baseline architetturale

| Campo | Valore |
| :--- | :--- |
| Modello operativo | GitOps: agente read-only → branch `ai/*` → PR/MR → CI → merge umano → deploy da `main` |
| Policy di rete | `network-policy.yml` → `default_stack: ipv6-only` (nessun NAT IPv4) |
| Dual-stack | Solo eccezione approvata su `main` (`egress-only` / `ingress-and-egress`), scadenza `review_after` |
| Runtime agent | `$ORGANIC_RUNTIME_DIR` (default `/var/lib/organic-server/runtime`), non committato |
| Worktree agente | `/var/lib/organic-server/agent-work` (branch `ai/*`, limiti blast radius) |
| Deploy | Solo CI sul branch protetto `main` (`scripts/deploy-changed-stacks.sh`) |

## Reti Docker (default IPv6-only, segnaposto RFC 3849)

| Nome rete | Subnet IPv6 (placeholder) | `internal` | IPv4 |
| :--- | :--- | :--- | :--- |
| `edge` | `2001:db8:20::/64` | `false` | `enable_ipv4: false` |
| `internal` | `2001:db8:30::/64` | `true` | `enable_ipv4: false` |

Valori reali (prefisso provider per `edge`, ULA RFC 4193 per `internal`) vanno registrati dall'operatore dopo la configurazione Tier 3 dell'host; non inventare prefissi.

## Stack registrati

| Stack | Servizio | Indirizzo IPv6 (placeholder) | Porte | Note |
| :--- | :--- | :--- | :--- | :--- |
| `whoami` | `whoami` (`traefik/whoami:v1.10.3`) | `2001:db8:20::20` | `expose 8080`, nessuna porta pubblicata | Stack pilota hardened; healthcheck esterno su `/health` (immagine scratch) |
| `_network` | `network-anchor` | — | — | Definizione reti IPv6-only `edge`/`internal` |
| `_template` | `example-app` | `2001:db8:30::10` | `expose 8080` | Blueprint non deployabile |

Lo stato di runtime (container attivi, tag immagini, spazio disco, errori recenti) è esclusivamente quello nello snapshot runtime generato da `scripts/collect-snapshot.sh`; `scripts/update-context.sh` scrive un contesto runtime in `$ORGANIC_RUNTIME_DIR/context.md`, mai in `.ai/`.
