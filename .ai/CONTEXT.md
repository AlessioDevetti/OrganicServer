# CONTEXT.md — Baseline di riferimento (normativo read-only)

> Read-only (`root:root 0644`), non aggiornato dall'agente in run normali; popolato con l'onboarding locale (`ai/onboarding`). Stato runtime corrente = snapshot in `$ORGANIC_RUNTIME_DIR/snapshots/` (dato non fidato, delimitato/troncato); `update-context.sh` scrive in `$ORGANIC_RUNTIME_DIR/context.md`, mai qui. `.ai/REPORT.md` (storico) e `.ai/prompts/onboarding.md` (una tantum) sono esclusi dal contesto 06:00.

| Campo | Valore |
| :--- | :--- |
| Piattaforma | Debian (systemd, apt/dpkg, nftables/iptables-nft) |
| Modello | Offline-first: repo locale = source of truth; read-only → branch `ai/*` → review/validazione locale → merge umano `main` → deploy operatore |
| Policy rete | `network-policy.yml`: `default_stack: ipv6-only`, `edge` routed IPv6-only con `host_firewalling: none` (nessun firewall/ACL/DOCKER-USER host; TUTTO il filtraggio ingress/egress è sul firewall del router upstream OPNsense/WireGuard), `internal` isolata, dual-stack solo eccezione approvata su `main`; host Docker router con `net.ipv6.conf.all.forwarding=1` |
| Runtime agente | `/var/lib/organic-server/runtime` (locale `runtime/`), non committato |
| Worktree agente | `/var/lib/organic-server/agent-work` (branch `ai/*`, limiti blast radius) |
| Deploy | operatore/pipeline su `main` (`scripts/deploy-changed-stacks.sh <before_sha> HEAD`); CI remota opzionale in `examples/ci/` |

## Reti Docker (placeholder RFC 3849)

| Rete | Subnet IPv6 | `internal` | IPv4 | Note |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | `2001:db8:20::/64` | `false` | `enable_ipv4: false` | routed (`gateway_mode_ipv6: routed`), servizi diretti su IPv6 statico, nessun firewall host (solo router upstream OPNsense/WireGuard), nessun reverse proxy obbligatorio |
| `internal` | `2001:db8:30::/64` | `true` | `enable_ipv4: false` | isolata: nessuna esposizione/forward |

## Stack registrati

| Stack | Servizio | IPv6 placeholder | Porte | Note |
| :--- | :--- | :--- | :--- | :--- |
| `whoami` | `whoami` (`traefik/whoami:v1.10.3`) | `2001:db8:20::20` | `expose 8080`, nessuna pubblicata | Stack pilota hardened su edge routed, raggiungibile direttamente su IPv6 (ACL router), healthcheck esterno `/health` |
| `_network` | `network-anchor` | — | — | Definizione reti IPv6-only |
| `_template` | `example-app` | `2001:db8:30::10` | `expose 8080` | Blueprint non deployabile |

Valori reali (prefisso provider per `edge`, ULA RFC 4193 per `internal`) li registra l'operatore dopo configurazione Tier 3.
