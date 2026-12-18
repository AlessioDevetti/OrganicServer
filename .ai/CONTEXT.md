# CONTEXT.md — Baseline di riferimento (normativo read-only)

> Read-only (`root:root 0644`). Stato runtime corrente = snapshot/report in
> `$ORGANIC_RUNTIME_DIR` (dati non fidati, delimitati/troncati).
> `.ai/REPORT.md` (storico) e `.ai/prompts/onboarding.md` (una tantum) sono
> esclusi dal contesto giornaliero.

| Campo | Valore |
| :--- | :--- |
| Piattaforma | NixOS flake (`nixosConfigurations.target`), Debian/Ansible legacy in transizione |
| Modello | GitOps Gitea: `ai/*` → PR → approvazione umana UI → merge `main` → deploy; agente consultato su richiesta (es. OpenClaw), non loop continuo |
| Policy rete | `network-policy.yml`: `dual-stack-ipv6-first`, `edge` routed, `nat: none`, `host_firewalling: none`, `internal` isolata, `ipv4_ingress: forbidden`; validata in CI e build-time Nix |
| Deploy | Modalità A default: CI runner `organic-deploy` → `nixos-rebuild switch --flake .#target`; Modalità B opt-in Tier 3: `system.autoUpgrade` pull da `main` |
| Report | `organic-report.service` + `organic-report@.service` non bloccanti (timeout 30s), commit status Gitea con token minimo, JSON validato/troncato in runtime `UNTRUSTED RUNTIME DATA` |
| Segreti | `sops-nix`, chiave age fuori repo, `sops.templates` per `.env` stack/report |
| Disco | ~20 GB: `configurationLimit` 3, `nix.gc` daily `--delete-older-than 3d`, `auto-optimise-store`, journald 200M, prune Docker sicuro senza volumi |
| Utenti | `organic-agent` (senza Docker/sudo), `organic-deploy` (runner/operatore con Docker/sudo) |
| Tooling CI | `python3` + PyYAML, `nix` (flake check/build), validatore `tools/validate_repo.py`, `tools/organic_report.py` |

## Reti Docker (placeholder RFC 3849 / RFC 5737 / ULA RFC 4193)

| Rete | IPv6 | IPv4 fallback | `internal` | Note |
| :--- | :--- | :--- | :--- | :--- |
| `edge` | `2001:db8:20::/64` | `192.0.2.0/24` | `false` | routed (`gateway_mode_ipv6: routed`), servizi diretti su IPv6 statico, nessun filtro host |
| `internal` | `2001:db8:30::/64` | `198.51.100.0/24` | `true` | isolata: nessuna esposizione/forward |

## Stack registrati

| Stack | Servizio | IPv6 placeholder | Porte | Note |
| :--- | :--- | :--- | :--- | :--- |
| `whoami` | `whoami` (`alpine:3.20.3`) | `2001:db8:20::20` | `expose 8080`, nessuna pubblicata | Healthcheck reale su `[::1]`, orchestration `modules/stacks.nix` |
| `_network` | `network-anchor` | — | — | Reti condivise dual-stack |
| `_template` | `example-app` | `2001:db8:30::10` | `expose 8080` | Blueprint non deployabile |

Valori reali (prefisso provider, ULA, IPv4 fallback) in configurazione host
locale/Vault, mai in Git pubblico; placeholder solo RFC.
