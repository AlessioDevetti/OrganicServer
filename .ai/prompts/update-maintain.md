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
git fetch origin
git switch -c "ai/<topic>" origin/main   # oppure aggiorna il branch ai/* esistente
```

- Individua `stacks/<stack>/compose.yml` e confronta con lo snapshot/contesto (la divergenza è anomalia da riportare).
- Aggiorna immagine a tag preciso o digest; mai `:latest`/tag mobili.
- Preserva hardening (`user` non-root, `cap_drop: ALL`, `no-new-privileges`, `read_only`, `tmpfs`, nessun `docker.sock`, `healthcheck` reale) e modello IPv6-only: `ipv6_address` statico, nessun `ipv4_address`, `0.0.0.0`, subnet IPv4 o NAT.
- Se l'aggiornamento richiede IPv4 e non esiste un'eccezione `dual-stack` valida in `network-policy.yml` su `main`: fermati e proponi nella PR/MR o issue NAT64/DNS64 o richiesta di eccezione `egress-only`. Non modificare `network-policy.yml`.

## 2. Validazione e proposta

```bash
scripts/validate-static.sh
scripts/check-network-policy.sh --base origin/main --head HEAD
scripts/check-protected-paths.sh --base origin/main --head HEAD --head-branch "$(git branch --show-current)"
```

Commit atomico (`chore(stacks): update <stack> to <version>`), push del solo branch `ai/*` e apri/aggiorna la PR/MR con il template (tier, stato rete, servizi impattati/da riavviare, piano di rollback, output check). Se il run giornaliero non ha modifiche necessarie, non aprire PR vuote: chiudi in stato OK.

**Deploy, healthcheck e rollback runtime sono eseguiti esclusivamente dalla pipeline sul branch protetto** (`scripts/deploy-changed-stacks.sh`); l'agente non esegue `docker compose pull/up/restart`, `systemctl`, rollback o modifiche di volumi. Per il rollback di configurazione l'operatore/CI usa il commit sano; `git revert` non ripristina migrazioni DB/volumi.

## Divieti specifici

- Tag mobili/`latest`, modifiche a `nftables`, daemon Docker, SSH, interfacce, kernel, permessi (Tier 3).
- Riavvio diretto di container/servizi o deploy fuori dalla pipeline.
- Qualsiasi operazione che cancelli volumi o dati persistenti; modifiche a file protetti.
