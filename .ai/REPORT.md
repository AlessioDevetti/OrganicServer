# REPORT.md — Registro storico (normativo read-only)

> File normativo read-only (`root:root 0644`): **non più aggiornato dall'agente**.
> I report giornalieri e di audit dell'agente sono output runtime **non fidati** in `$ORGANIC_RUNTIME_DIR/reports/` con retention gestita da `scripts/prune-runtime.sh` (default 14 giorni, max 30 file per directory). Questo file conserva solo lo storico delle sessioni precedenti al refactoring GitOps.

## Pending Human Approval

> Modifiche Tier 3 richieste: le proposte vanno in PR/MR o issue; il registro operativo corrente è runtime e non committato.

_Nessuna richiesta pendente._

## Storico esecuzioni (pre-refactoring GitOps)

### 2026-11-25 09:40 — Dry-run stack pilota (`TASK-001`)
- Stack `whoami` creato e validato staticamente; deploy runtime non eseguito (ambiente senza Docker).
- Esito: `PARTIAL`; follow-up registrati in `.ai/QUEUE.md`.

### 2026-11-25 — Migrazione dual-stack e script (`TASK-002`, `TASK-003`)
- Implementati script read-only e migrazione dual-stack storica.
- Esito: `DONE` (dry-run).

### 2026-12-17 — Refactoring GitOps + IPv6-only default (`TASK-004`)
- Introdotti `network-policy.yml` (`default_stack: ipv6-only`, `exceptions: []`), script deterministici (`check-protected-paths.sh`, `check-network-policy.sh`, `validate-static.sh`, `collect-snapshot.sh`, `deploy-changed-stacks.sh`, `check-drift.sh`, `notify-failure.sh`, `run-agent-daily.sh`, `prune-runtime.sh`), pipeline CI `.github/workflows/`, `CODEOWNERS`, template PR, unit systemd hardened, documentazione (`docs/manual-setup-checklist.md`, `docs/network-ipv6-only.md`, `docs/audit-restore-runbook.md`).
- Rimossi permessi/deploy diretti dell'agente; output runtime separati in `runtime/`/`/var/lib/organic-server/runtime` e trattati come dati non fidati; stato OK/FAIL solo da check deterministici.
- Esito: refactoring repository completato; attivazione lato Git/host richiede checklist manuale.
