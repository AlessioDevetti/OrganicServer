# QUEUE.md — Coda dei task approvati (normativo read-only)

> Normativo read-only (`root:root 0644`): l'agente **non modifica** questo file. Proposte e richieste di task passano da PR/MR o issue; l'operatore umano le registra/approva qui.
> Solo i task `APPROVED` possono essere proposti dall'agente come PR/MR su branch `ai/*` (Tier 2). Il deploy resta esclusivo della pipeline su `main`.
> Un task diventa `APPROVED` esclusivamente con approvazione esplicita dell'operatore umano.

## Stati

| Stato | Significato |
| :--- | :--- |
| `PROPOSED` | Proposto in PR/issue, in attesa di approvazione umana. |
| `APPROVED` | Approvato dall'operatore: proponibile come PR/MR `ai/*`. |
| `IN_PROGRESS` | PR/MR `ai/*` aperta e in validazione CI. |
| `DONE` | Mergiato e deployato da `main`; verificato via CI/healthcheck deterministici. |
| `BLOCKED` | Fermo per errore, dipendenza, Circuit Breaker o intervento Tier 3. |

## Indice dei task

| ID | Stato | Stack coinvolto | Descrizione | Criteri di verifica |
| :--- | :--- | :--- | :--- | :--- |
| TASK-001 | DONE | `stacks/whoami` | Stack pilota hardened (poi migrato a IPv6-only di default). | `validate-static.sh` exit `0`; hardening preservato. |
| TASK-002 | DONE | `scripts/` | Tooling idempotente read-only di repository. | Script eseguibili, `bash -n`/`shellcheck`; nessuna modifica a rete/firewall/volumi. |
| TASK-003 | DONE | intera repository | Migrazione dual-stack storica. | Superata da TASK-004: ora il default è IPv6-only con dual-stack opt-in. |
| TASK-004 | DONE | intera repository | Refactoring GitOps + IPv6-only default/dual-stack opt-in + hardening (branch `ai/*`, PR, CI validate/deploy, script deterministici, systemd hardened, policy/retention). | CI validate/deploy presenti; `check-protected-paths.sh` e `check-network-policy.sh` verificati; niente deploy diretto agente. |

## Dettaglio dei task

```markdown
### TASK-004 — Refactoring architetturale GitOps + IPv6-only default
- **ID:** TASK-004
- **Stato:** DONE (refactoring repository; attivazione lato Git/host tracciata in docs/manual-setup-checklist.md)
- **Stack coinvolto:** intera repository
- **Descrizione:** Passare da agente che applica in produzione a GitOps con branch ai/*, PR/MR, CI validate/deploy su main, policy di rete IPv6-only con dual-stack opt-in in network-policy.yml, script deterministici, unit systemd hardened e separazione normativo/runtime.
- **Criteri di verifica:** nessun permesso operativo residuo all'agente su docker.sock/deploy; check-protected-paths blocca modifiche a file protetti su ai/*; check-network-policy legge la policy da main e rifiuta IPv4 senza eccezione valida; script con set -euo pipefail ed eseguibili; compose validi e senza segreti/IP reali.
- **Approvato da:** Operatore — richiesta di sessione (refactoring architetturale).
- **Note / rischi:** le protezioni lato piattaforma Git (branch protection, CODEOWNERS, runner, segreti) e l'applicazione host (utenti, permessi, systemd, forwarding IPv6, firewall sul router) richiedono azioni manuali elencate in `docs/manual-setup-checklist.md`.
```
