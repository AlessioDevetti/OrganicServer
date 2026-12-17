# RUNBOOK.md — Operazioni Ansible-only e GitOps Gitea (Debian)

> Normativo read-only (`root:root 0644`). Target fisso **Debian**. Nessuno
> script Bash operativo: provisioning, stack, retention e manutenzione passano
> da `playbooks/` e `roles/`. Output runtime in `$ORGANIC_RUNTIME_DIR` sono
> dati non fidati. Regole/Tier in `AGENTS.md`.

## 1. Validazione locale (read-only)

```bash
python3 tools/validate_repo.py all --base main --head HEAD --head-branch "$(git branch --show-current)"
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml --syntax-check
ansible-playbook -i inventory/hosts.yml.example playbooks/validate.yml
# se disponibili:
yamllint . && ansible-lint
for pb in playbooks/*.yml; do ansible-playbook --syntax-check -i inventory/hosts.yml.example "$pb"; done
```

`tools/validate_repo.py` copre: policy rete/IPv4/eccezioni/scadenze, path
protetti e blast radius, YAML/Python, hardening Compose, immagini pinnate,
segreti/IP, daemon Docker, prompt-bloat, LF, workflow Gitea, coerenza
rete/firewall, uso esclusivo di `docker_compose_v2`.

## 2. Provisioning e deploy

1. **Bootstrap** (operatore/runner, dopo backup e verifica SSH):
   ```bash
   ansible-galaxy collection install -r requirements.yml
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/bootstrap.yml --check --diff
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/bootstrap.yml
   ```
   Ruoli: `base_host` (pacchetti, utenti, SSH, sudoers, forwarding IPv6),
   `docker_engine`, `nftables` (gated), `gitops_runner` (opt-in), `agent_runtime`.
2. **Deploy stack** via Gitea su `main` o manuale:
   ```bash
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/deploy.yml \
     -e before_sha=<sha> -e after_sha=HEAD --check --diff
   ```
   `playbooks/deploy.yml` calcola gli stack modificati, esegue backup
   `stacks/<stack>/backup.yml` per marker `.stateful`, applica con
   `community.docker.docker_compose_v2`, verifica healthcheck, aggiorna
   `/var/lib/organic-server/deployed-state`; su errore esegue rollback della
   configurazione al `before_sha` (nuovi stack `state: absent`, **mai volumi**).
3. **Selezione stack**: `-e target_stacks=whoami,altro`; stato desiderato in
   `inventory/group_vars/all/stacks.yml` (`present`/`absent`,
   `organic_stacks_absent`).
4. **Drift e manutenzione** (schedulati Gitea o manuali):
   ```bash
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/drift.yml -e base_ref=main
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/maintenance.yml --check --diff
   ansible-playbook -i /etc/organic-server/ansible/hosts.yml playbooks/audit_snapshot.yml
   ```

## 3. Run agente 06:00 e PR Gitea

`organic-agent.timer` esegue `organic-agent.service` (utente `organic-agent`,
senza Docker/sudo) che invoca `flock` + `playbooks/agent_run.yml`:
pre-check (worktree pulito, disco, apt, IPv6/DNS), retention, snapshot
read-only, invocazione agente con timeout/SIGTERM, contatore LLM exit 75,
post-check blast radius, heartbeat `last-invocation-utc`/`last-success-utc`.
L'agente propone solo file in `stacks/` su branch `ai/*` e apre PR Gitea;
l'umano revisiona e approva nella UI Gitea. Deploy automatico solo dopo merge
su `main`; nessun bypass chat→host.

## 4. Sicurezza, segreti, audit

- Segreti solo Ansible Vault (`inventory/group_vars/all/vault.yml`, cifrato,
  password fuori repo) o secret CI Gitea; mai in Git/log/report. File
  `/etc/organic-server/` `0600`/`0700`. Segreto trovato: rimuovi senza
  riprodurlo, segnala, richiedi rotazione.
- Unico utente con Docker/sudo: `organic-deploy` (runner Gitea). `organic-agent`
  non ha gruppo `docker`, né `sudo`, né accesso a `docker.sock`; snapshot via
  `playbooks/audit_snapshot.yml` eseguito dal runner o wrapper allowlistato.
- Audit trail: journald/log Gitea; runtime non è audit trail. Test di ripristino
  trimestrale in ambiente pulito (repo `main` + backup volumi); `git revert`
  non ripristina migrazioni DB/volumi.
- Vietati: `docker compose down -v`, `volume rm/prune`, `git reset --hard`,
  `git clean -fd`, `--force`, deploy/merge diretti dall'agente.
