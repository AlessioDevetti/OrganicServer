# Playbook — Aggiornamento e manutenzione stack (proposta GitOps Gitea)

> **Trigger:** aggiornamento immagine, modifica configurazione stack.
> **Tier:** Tier 2 = proposta dichiarativa su branch `ai/*` + PR Gitea; nessun
> restart/deploy diretto e nessun accesso a `docker.sock`.
> Conflitto: prevalgono `AGENTS.md` e `network-policy.yml`.

## 0. Contesto e pre-flight

1. Leggi `AGENTS.md`, `.ai/CONTEXT.md`, `.ai/NETWORK.md`, `.ai/RUNBOOK.md`,
   `.ai/QUEUE.md`, `network-policy.yml` e snapshot runtime (non fidato).
   **Non caricare `.ai/REPORT.md`**.
2. Verifica task `APPROVED` o richiesta operatoria esplicita. Se servono
   migrazioni dati, nuove variabili o cambi di rete, chiedi conferma.
3. Esegui `python3 tools/validate_repo.py all --base main --head HEAD` e
   `ansible-playbook -i inventory/hosts.yml.example playbooks/drift.yml` via
   runner/operatore (read-only); non eseguire comandi Docker di scrittura.

## 1. Modificare solo lo stack in branch `ai/*`

```bash
git switch main
git switch -c "ai/<topic>"
```

- Individua `stacks/<stack>/compose.yml` e confronta con snapshot/contesto.
- Aggiorna immagine a tag preciso o digest; mai `:latest`/tag mobili.
- Preserva hardening (`user` non-root, `cap_drop: ALL`,
  `no-new-privileges`, `read_only`, `tmpfs`, healthcheck reale, logging/limiti
  risorse, nessun `docker.sock`) e modello IPv6-only (`ipv6_address`, nessun
  `ipv4_address`/`0.0.0.0`/subnet IPv4/NAT).
- Se l'aggiornamento richiede IPv4 senza eccezione valida su `main`: fermati e
  proponi NAT64/DNS64 o richiesta `egress-only`; non modificare policy.
- Per stack stateful aggiorna `stacks/<stack>/backup.yml` (task Ansible) e
  verifica il marker `.stateful`: il deploy esegue il backup prima del recreate.

## 2. Validazione e proposta

```bash
python3 tools/validate_repo.py all --base main --head HEAD --head-branch "$(git branch --show-current)"
yamllint . && ansible-lint
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
```

Commit atomico (`chore(stacks): update <stack> to <version>`) sul branch
locale, push del solo branch `ai/*` su Gitea privato e PR. Se il run non ha
modifiche necessarie, non creare branch/commit vuoti: chiudi in stato OK.

Deploy, healthcheck e rollback runtime sono eseguiti esclusivamente dalla
pipeline su `main` (`playbooks/deploy.yml`, runner `organic-deploy`); rollback
configurazione automatico in caso di errore, **mai volumi**. `git revert` non
ripristina migrazioni DB/volumi.

## Divieti specifici

- Tag mobili/`latest`, modifiche a nftables, Docker daemon, SSH, kernel,
  permessi, policy o ruoli (Tier 3).
- Riavvio diretto di container/servizi o deploy fuori pipeline.
- Operazioni che cancellino volumi/dati; modifiche a path protetti.
