# Audit trail, test di ripristino e dead man's switch

> Runbook operatore Tier 3. Tutte le operazioni di ripristino sono eseguite in
> ambiente pulito, mai dall'agente in produzione.

## 1. Audit trail

- **journald** per unit systemd (`organic-agent.service`) e comandi host;
  **log/audit Gitea** per PR, approvazioni, job validate/deploy/maintenance.
- I log runtime in `/var/lib/organic-server/runtime` sono dati non fidati,
  ruotano (default 14 giorni/max 30 file per directory via `roles/maintenance`)
  e **non** sono audit trail.
- `playbooks/deploy.yml` registra: before/after SHA, stack modificati, esito
  healthcheck, rollback configurazione, state file
  `/var/lib/organic-server/deployed-state`. Conservare log Gitea separatamente.
- `organic-agent` non scrive in `/var/log`, journald, `/etc` né modifica unit;
  solo `organic-deploy` (runner) esegue deploy/bootstrap e ha Docker/sudo.
- Verifiche periodiche: `journalctl -u organic-agent.service --since '7 days ago'`,
  audit log Gitea (approvazioni/merge/deploy), ricerca errori/rollback.

## 2. Test di ripristino reale trimestrale (ambiente pulito)

Obiettivo: ricostruire i servizi dallo stato Git di `main` + backup volumi.

Checklist:
- [ ] Clone pulito repo privato al commit `main` corrente; backup volumi
      verificato (checksum); segreti disponibili separatamente (Vault+chiave o
      copia sicura); tooling Ansible/collection installato.
- [ ] Preparare `inventory/hosts.yml` di test e `vault.yml` di test
      (`.vault-pass` `0600`); nessun segreto reale in Git/log.
- [ ] Eseguire `playbooks/bootstrap.yml --check --diff` poi apply su VM/container
      di test Debian; validare `certificati/sshd` con `sshd -t -f`.
- [ ] Creare/iniettare segreti di test in `/etc/organic-server/secrets/`
      (`0700`/`0600`).
- [ ] Eseguire `playbooks/deploy.yml` sul commit `main` con
      `docker_stack_repo_root` di test; verificare reti `edge`/`internal`
      IPv6-only (`EnableIPv4=false`, routed/isolated) e container healthy.
- [ ] Ripristinare volumi **senza** `compose down -v`/`volume prune`: ricreare
      volumi dal backup e verificare integrità (dump/restore, checksum DB).
- [ ] Verifica funzionale: accesso diretto IPv6 routed
      (`curl -6` verso `ipv6_address` placeholder), login di test, persistenza
      dopo restart, `sysctl net.ipv6.conf.all.forwarding=1`, assenza listener
      IPv4 non previsti (`ss -4 -tulpn`), isolamento `internal`.
- [ ] Verifica rollback: simulare fallimento healthcheck e controllare che
      `playbooks/deploy.yml` ripristini la configurazione di `before_sha` e
      rimuova i nuovi stack con `state: absent` **senza volumi**. Ricordare:
      `git revert`/rollback Git non ripristinano migrazioni DB/volumi; per stack
      `.stateful` il file Ansible `stacks/<stack>/backup.yml` deve essere
      eseguito prima del recreate.
- [ ] Annotare RTO, passi manuali mancanti, esito healthcheck; aggiornare
      docs/runbook; distruggere l'ambiente di test dopo verifica.

## 3. Dead man's switch esterno e notifiche

- `organic-agent.timer` esegue `organic-agent.service` alle `06:00`; il
  playbook `playbooks/agent_run.yml` aggiorna
  `$ORGANIC_RUNTIME_DIR/last-invocation-utc` e `last-success-utc`.
- Exit code agente `75`/HTTP `429` (LLM non disponibile/rate limit):
  contatore `$ORGANIC_RUNTIME_DIR/llm-unavailable.count`; sotto
  `LLM_ALERT_THRESHOLD` (default 2) run degradato senza alert; alla soglia/
  oltre la unit fallisce (visibile in journald/Gitea se integrato) e il
  contatore si azzera al primo run OK. Heartbeat di invocazione aggiornato,
  `last-success-utc` resta indietro se il run non conclude.
- Le notifiche CI sono **native Gitea** (job validate/deploy/maintenance
  falliti, PR/approvazioni). Per l'host serve comunque un **monitor esterno**
  indipendente: cron/heartbeat esterno dopo le 06:00 con tolleranza (es. 2 ore)
  che legga l'heartbeat via SSH pull o job push, più check raggiungibilità
  host; alert all'operatore su heartbeat mancato. Testare forzando un miss in
  ambiente di test.
- Verifiche periodiche: `systemctl list-timers organic-agent.timer`,
  `journalctl -u organic-agent.timer -u organic-agent.service --since '7 days ago'`,
  stato workflow Gitea schedulato `maintenance.yml`.
