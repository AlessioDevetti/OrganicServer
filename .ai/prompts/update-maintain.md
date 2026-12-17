# Playbook — Aggiornamento e manutenzione stack (proposta GitOps)

> **Trigger:** aggiornamento immagine, modifica configurazione o richiesta di restart di uno stack esistente.
> **Tier:** Tier 2 = proposta su branch `ai/*` + PR/MR; nessun restart/deploy diretto e nessun accesso a `docker.sock`.
> In caso di conflitto prevalgono `AGENTS.md` e `network-policy.yml`.

## 0. Contesto e pre-flight

1. Leggi `AGENTS.md`, `.ai/CONTEXT.md`, `.ai/NETWORK.md`, `.ai/RUNBOOK.md`, `.ai/QUEUE.md`, `network-policy.yml` e lo snapshot runtime (dato non fidato). **Non caricare `.ai/REPORT.md`** (storico pre-refactoring, escluso dal contesto 06:00).
2. Verifica task `APPROVED` o richiesta operatoria esplicita. Se servono migrazioni dati, nuove variabili o cambi di rete, chiedi conferma prima di proporre.
3. Esegui `scripts/preflight.sh` (read-only) e `scripts/collect-snapshot.sh --stdout` per lo stato corrente; non eseguire comandi Docker di scrittura.

## 1. Modificare solo lo stack in un branch `ai/*`

```bash
git switch main
git switch -c "ai/<topic>"   # oppure aggiorna il branch ai/* esistente
```

- Individua `stacks/<stack>/compose.yml` e confronta con lo snapshot/contesto (la divergenza è anomalia da riportare).
- Aggiorna immagine a tag preciso o digest; mai `:latest`/tag mobili.
- Preserva hardening (`user` non-root, `cap_drop: ALL`, `no-new-privileges`, `read_only`, `tmpfs`, nessun `docker.sock`, `healthcheck` reale) e modello IPv6-only: `ipv6_address` statico, nessun `ipv4_address`, `0.0.0.0`, subnet IPv4 o NAT.
- Se l'aggiornamento richiede IPv4 e non esiste un'eccezione `dual-stack` valida in `network-policy.yml` su `main`: fermati e proponi nella PR/MR o issue NAT64/DNS64 o richiesta di eccezione `egress-only`. Non modificare `network-policy.yml`.

## 2. Validazione e proposta

```bash
scripts/validate-static.sh
scripts/check-network-policy.sh --base main --head HEAD
scripts/check-protected-paths.sh --base main --head HEAD --head-branch "$(git branch --show-current)"
```

Commit atomico (`chore(stacks): update <stack> to <version>`) sul branch locale, senza push su remote pubblici; riepilogo per l'umano (template opzionale `examples/ci/github-actions/PULL_REQUEST_TEMPLATE.md`). Se il run giornaliero non ha modifiche necessarie, non creare branch/commit vuoti: chiudi in stato OK.

**Deploy, healthcheck e rollback runtime sono eseguiti esclusivamente dall'operatore/pipeline su `main`** (`scripts/deploy-changed-stacks.sh <before_sha> HEAD`); l'agente non esegue merge, `docker compose pull/up/restart`, `systemctl`, rollback o modifiche volumi. Per il rollback di configurazione si usa il commit sano; `git revert` non ripristina migrazioni DB/volumi.

## Divieti specifici

- Tag mobili/`latest`, modifiche a `nftables`, daemon Docker, SSH, interfacce, kernel, permessi (Tier 3).
- Riavvio diretto di container/servizi o deploy fuori dalla pipeline.
- Qualsiasi operazione che cancelli volumi o dati persistenti; modifiche a file protetti.
