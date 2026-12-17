# Audit trail, test di ripristino e dead man's switch

> Runbook per l'operatore umano. Complementa `docs/manual-setup-checklist.md`. Tutte le operazioni di ripristino sono eseguite dall'operatore in un ambiente pulito, mai dall'agente in produzione.

## 1. Audit trail append-only fuori dai path scrivibili dall'agente

- Preferire **journald** come registro append-only di sistema per unit, comandi di deploy e alert: gli agenti loggano in `journald` (unit `organic-agent.service`, `organic-notify-failure@*.service`), non in file modificabili dall'agente.
- Configurare la persistenza/forwarding di journald fuori dall'host se serve conservazione a lungo termine (`/etc/systemd/journald.conf` è Tier 3 operatore; es. `Storage=persistent` con forward a syslog remoto/WORM). I log runtime dell'agente in `/var/lib/organic-server/runtime` sono dati non fidati e ruotano (14 giorni); **non** sono audit trail.
- Il job di deploy (`scripts/deploy-changed-stacks.sh`) registra su stdout/journald: `before_sha`, `after_sha`, stack modificati, esito healthcheck, eventuale rollback e invio alert. Conservare i log del runner CI (audit log della piattaforma) separatamente.
- Garantire che l'utente `organic-agent` non possa scrivere in `/var/log`, `journald`, `/etc` né modificare le unit; solo `organic-deploy` (runner) esegue il deploy.
- Verifiche periodiche: `journalctl -u organic-agent.service --since '7 days ago'`, `journalctl -u organic-notify-failure@*`, ricerca di errori `fail`/`rollback`, controllo integrità log forwarding.

## 2. Test di ripristino reale periodico (ambiente pulito da repo + backup volumi)

Obiettivo: dimostrare che dallo **stato Git di `main`** + **backup volumi** sia possibile ricostruire i servizi, senza dipendere dall'host di produzione.

Frequenza consigliata: trimestrale o dopo cambi infrastrutturali Tier 3. Ambiente: VM/container/host di test isolato, **non** produzione.

Checklist:

- [ ] **Prerequisiti**: clone pulito della repository al commit `main` corrente (`git clone <repo> /tmp/organic-restore && cd /tmp/organic-restore && git checkout main`), backup volumi più recente verificato (checksum presente), segreti disponibili separatamente (SOPS+age o copia sicura), runner/CLI Docker disponibile nell'ambiente di test.
- [ ] **Configurazione minima**: applicare i segreti di test in `/etc/organic-server/secrets/` (`0600`/`0700`) con valori di test; nessun segreto reale in Git o nei log.
- [ ] **Ricrea reti**: validare `docker compose -f stacks/_network/compose.yml config` e creare le reti IPv6-only (`edge`/`internal`) secondo `.ai/NETWORK.md` con placeholder o prefisso di test.
- [ ] **Ripristina volumi**: per ogni stack stateful, ricreare i volumi dal backup più recente seguendo la procedura dell'applicazione (es. `docker volume create`, ripristino tar/strumento nativo DB) **senza** usare `docker compose down -v`. Verificare integrità DB (dump/restore log, `PRAGMA integrity_check`/equivalente).
- [ ] **Avvia stack**: usare la stessa logica dichiarativa del deploy (`docker compose -f stacks/<stack>/compose.yml up -d --remove-orphans` nell'ambiente di test) e gli healthcheck configurati (`stacks/<stack>/healthchecks.txt` se presente).
- [ ] **Verifica funzionale**: accesso diretto ai servizi su IPv6 routed (`curl -6` verso l'indirizzo statico edge, senza reverse proxy obbligatorio), login applicativo di test, persistenza dati dopo restart. Verificare assenza di listener IPv4 non previsti (`ss -4 -tulpn`), forwarding IPv6 (`sysctl net.ipv6.conf.all.forwarding` = 1) e isolamento `internal`.
- [ ] **Verifica rollback configurazione**: simulare il fallimento di uno stack e verificare che `deploy-changed-stacks.sh` riporti i file a `before_sha` e che i volumi restino intatti. Ricordare: **`git revert`/rollback Git non ripristinano migrazioni DB o volumi**; per gli stack con marker `.stateful` l'hook `stacks/<stack>/backup.sh` deve essere eseguito prima del recreate.
- [ ] **Misure**: annotare tempo di ripristino (RTO), eventuali passi manuali mancanti nei runbook, esito healthcheck; aggiornare documentazione/runbook e aprire task per i gap.
- [ ] **Pulizia**: distruggere l'ambiente di test solo dopo aver verificato i risultati; non copiare segreti reali né report con dati sensibili in Git.

## 3. Dead man's switch esterno per il timer 06:00

- `infra/systemd/organic-agent.timer` esegue `organic-agent.service` alle `06:00` (`Persistent=false`, delay 0). Il wrapper `scripts/run-agent-daily.sh` aggiorna `$ORGANIC_RUNTIME_DIR/last-invocation-utc` e `last-success-utc`; `OnFailure=` invia alert via `scripts/notify-failure.sh`.
- Un host spento, un timer disabilitato o un errore di systemd possono impedire l'alert locale: serve un **monitor esterno** indipendente.
- Configurazione consigliata:
  1. Creare un monitor cron/heartbeat esterno (servizio esterno o altro host) con periodo atteso giornaliero dopo le 06:00 e tolleranza (es. 2 ore).
  2. Un piccolo job sul server (timer di sistema o `ExecStartPost`) verifica che `last-invocation-utc` sia aggiornato e invia il ping al monitor esterno; oppure esporre un controllo remoto via SSH pull che legge l'heartbeat. Il monitor deve avere anche un check indipendente di raggiungibilità host.
  3. Configurare alert verso l'operatore (email/webhook/Telegram) su heartbeat mancato; testare forzando un miss (disabilitare il timer in ambiente di test o simulare host spento) e verificare la ricezione dell'alert.
- L'exit code `75` (o HTTP `429`) dell'agente (LLM API irraggiungibile/rate limit) **non** è `SuccessExitStatus`: il wrapper incrementa `$ORGANIC_RUNTIME_DIR/llm-unavailable.count`; sotto `LLM_ALERT_THRESHOLD` (default 2 run consecutivi) logga stato degradato senza rollback e senza attivare `OnFailure`; alla soglia/oltre chiama una volta `notify-failure.sh` se i canali sono nell'ambiente del servizio, altrimenti (caso normale: canali in `/etc/organic-server/notify.env` caricato dalla unit di alert) esce `75` facendo scattare `OnFailure=`. Il contatore si azzera al primo run OK; l'heartbeat di invocazione viene aggiornato, mentre `last-success-utc` resta indietro per distinguere un run tecnicamente eseguito ma non concluso.
- Verifiche periodiche: `systemctl list-timers organic-agent.timer`, `journalctl -u organic-agent.timer -u organic-agent.service --since '7 days ago'`, test di un heartbeat e chiusura del loop con l'operatore.
