# QUEUE.md — Coda dei task approvati (normativo read-only)

> Normativo read-only (`root:root 0644`): l'agente **non modifica** questo file.
> Solo i task `APPROVED` possono essere proposti come PR Gitea su branch `ai/*`
> (Tier 2, file consentiti `stacks/`). Il deploy resta esclusivo della pipeline
> su `main` (runner `organic-deploy`). Un task diventa `APPROVED` solo con
> approvazione esplicita dell'operatore umano.

## Stati

| Stato | Significato |
| :--- | :--- |
| `PROPOSED` | Proposto in PR/issue, in attesa di approvazione umana. |
| `APPROVED` | Approvato dall'operatore: proponibile come PR `ai/*`. |
| `IN_PROGRESS` | PR `ai/*` aperta e in validazione CI Gitea. |
| `DONE` | Mergiato su `main` e deployato; verificato via CI/healthcheck/playbook. |
| `BLOCKED` | Fermo per errore, dipendenza, Circuit Breaker o Tier 3. |

## Indice dei task

| ID | Stato | Area coinvolta | Descrizione | Criteri di verifica |
| :--- | :--- | :--- | :--- | :--- |
| TASK-001 | DONE | `stacks/whoami` | Stack pilota hardened IPv6-only routed. | `tools/validate_repo.py` exit `0`; hardening preservato. |
| TASK-002 | DONE | tooling repository | Tooling deterministico read-only. | CLI Python testabile; nessuna modifica host. |
| TASK-003 | DONE | intera repository | Migrazione dual-stack storica (superata da IPv6-only default). | Policy IPv6-only. |
| TASK-004 | DONE | intera repository | Refactoring GitOps + IPv6-only + hardening. | Validatori e policy attivi. |
| TASK-005 | DONE | intera repository | Refactoring Ansible-only + GitOps Gitea + CLI `tools/validate_repo.py` + rimozione script Bash. | Parità 1:1 validatori/playbook; workflow Gitea; nessuno script operativo. |

## Dettaglio task

```markdown
### TASK-005 — Refactoring Ansible-only e GitOps Gitea
- **ID:** TASK-005
- **Stato:** DONE (branch ai/ansible-only, revisione umana richiesta prima del merge)
- **Area:** intera repository
- **Descrizione:** Tutto lo stato host/stack gestito da ruoli e playbook Ansible
  idempotenti (`--check --diff`), deploy Gitea su `main` con runner isolato
  `organic-deploy`, validazione standalone `tools/validate_repo.py`, IPv6-first
  con firewall host gated (`host_firewalling: none`), hardening default.
- **Criteri di verifica:** yamllint/ansible-lint/syntax-check/validate.yml;
  parità funzioni dei vecchi script; path protetti estesi; nessun segreto/IP
  reale; rimozione `scripts/` solo dopo parità elencata.
```
