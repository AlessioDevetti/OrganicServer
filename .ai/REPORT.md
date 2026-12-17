# REPORT.md — Registro storico (normativo read-only)

> File normativo read-only (`root:root 0644`): **non più aggiornato dall'agente**.
> Report giornalieri e audit sono output runtime **non fidati** in
> `$ORGANIC_RUNTIME_DIR/reports/` con retention gestita da `roles/maintenance`
> (default 14 giorni, max 30 file per directory). Questo file conserva lo
> storico delle sessioni precedenti.

## Pending Human Approval

> Modifiche Tier 3: proposte via PR Gitea o issue; registro operativo corrente
> runtime e non committato.

_Nessuna richiesta pendente._

## Storico esecuzioni

### 2026-11-25 — Dry-run stack pilota (`TASK-001`)
- Stack `whoami` creato e validato staticamente; deploy runtime non eseguito.
- Esito: `PARTIAL`; follow-up in `.ai/QUEUE.md`.

### 2026-11-25 — Migrazione dual-stack e tooling (`TASK-002`, `TASK-003`)
- Implementati tooling read-only e migrazione dual-stack storica.
- Esito: `DONE` (dry-run).

### 2026-12-17 — Refactoring GitOps + IPv6-only (`TASK-004`)
- Introdotti policy IPv6-only/eccezioni dual-stack, validatori deterministici,
  unit systemd hardened, documentazione.

### 2026-12-17 — Refactoring Ansible-only + Gitea (`TASK-005`)
- Tutto lo stato host/stack migrato a ruoli/playbook Ansible
  (`community.docker.docker_compose_v2`), CLI standalone
  `tools/validate_repo.py`, workflow `.gitea/workflows/` (validate/deploy/
  maintenance), separazione `organic-agent`/`organic-deploy`, nftables gated
  (`host_firewalling: none`), healthcheck reale whoami, rimozione `scripts/`
  dopo parità 1:1.
- Esito: refactoring repository completato; cutover host/Gitea richiede
  checklist manuale e `--check --diff` sul server reale.
