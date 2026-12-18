# CONTEXT.md — Baseline di riferimento (normativo read-only)

> Read-only (`root:root 0644`). Stato runtime corrente = snapshot in
> `$ORGANIC_RUNTIME_DIR/snapshots/` (dato non fidato, delimitato/troncato).
> `.ai/REPORT.md` (storico) e `.ai/prompts/onboarding.md` (una tantum) sono
> esclusi dal contesto 06:00.

| Campo | Valore |
| :--- | :--- |
| Piattaforma | Debian (systemd, apt/dpkg, nftables/iptables-nft, Python 3) |
| Modello | Ansible-only dichiarativo + GitOps Gitea: `ai/*` → PR → approvazione umana UI → merge `main` → deploy automatico runner `organic-deploy` |
| Policy rete | `network-policy.yml`: `default_stack: ipv6-only`, `edge` routed IPv6-only, `nat: none`, `host_firewalling: none`, `internal` isolata; dual-stack solo eccezione approvata su `main` |
| Firewall host | `roles/nftables` gated da `edge.host_firewalling`: con `none` nessuna regola host; filtraggio solo router upstream |
| Docker Engine | `roles/docker_engine` (`daemon.json` IPv6, `ip6tables`, `ip-forward`, log rotation); Compose v2 via `community.docker.docker_compose_v2` |
| Stack | `stacks/<service>/compose.yml` da `_template`; stato `present`/`absent` in `inventory/group_vars/all/stacks.yml`; `roles/docker_stack` |
| Runtime agente | `/var/lib/organic-server/runtime` (locale `runtime/`), utente `organic-agent` senza Docker/sudo |
| Worktree agente | `/var/lib/organic-server/agent-work` (branch `ai/*`, limiti blast radius) |
| Deploy/runner | utente `organic-deploy` (Docker/sudo), `act_runner` opt-in (`gitops_runner_enabled`), Gitea esterno parametrizzato; Gitea su host opt-in Tier 3 (`gitea_enabled: false`) |
| Tooling | `ansible-core >= 2.15`, `community.docker 4.8.11`, `ansible.posix 2.1.0`, `python3-yaml`, `yamllint`, `ansible-lint` |

## Reti Docker (placeholder RFC 3849 / ULA RFC 4193)

| Rete | Subnet IPv6 | `internal` | IPv4 | Note |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | `2001:db8:20::/64` (override `docker_edge_subnet`) | `false` | `enable_ipv4: false` | routed (`gateway_mode_ipv6: routed`), servizi diretti su IPv6 statico, nessun firewall host |
| `internal` | `2001:db8:30::/64` (override `docker_internal_subnet`, es. ULA `fd00::/8`) | `true` | `enable_ipv4: false` | isolata: nessuna esposizione/forward |

## Stack registrati

| Stack | Servizio | IPv6 placeholder | Porte | Note |
| :--- | :--- | :--- | :--- | :--- |
| `whoami` | `whoami` (`alpine:3.20.3`) | `2001:db8:20::20` | `expose 8080`, nessuna pubblicata | Stack pilota hardened, healthcheck reale `/` su `[::1]` |
| `_network` | `network-anchor` | — | — | Definizione reti IPv6-only |
| `_template` | `example-app` | `2001:db8:30::10` | `expose 8080` | Blueprint non deployabile |

Valori reali (prefisso provider per `edge`, ULA RFC 4193 per `internal`) in
inventory/Vault, mai in Git; placeholder solo RFC 3849/4193.
