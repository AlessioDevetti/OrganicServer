# Manual Setup Checklist — azioni che Git non può imporre

> Tutto ciò che è nei file del repository è **dichiarativo**: questa checklist elenca le configurazioni lato piattaforma Git e lato host **Debian** che l'operatore umano deve applicare e verificare manualmente. Target supportato esclusivamente Debian (`apt`/`dpkg`, `systemd`, `nftables`/`iptables-nft`, POSIX): nessuna procedura multi-distro. Nessun comando qui va eseguito dall'agente AI; l'agente non ha privilegi di scrittura su host/Git settings.

## 1. Branch protection su `main`

Configurare una branch protection rule / ruleset per `main`:

- [ ] **Bloccare push diretti** su `main` (anche per amministratori, o almeno per l'account bot): solo merge via PR/MR.
- [ ] **PR/MR obbligatoria** con almeno 1 approvazione umana; richiedere la review dei **CODEOWNERS** per i path protetti (`.github/**`, `CODEOWNERS`, `scripts/**`, `network-policy.yml`, `.ai/**`, `AGENTS.md`, `config/**`, `infra/**`).
- [ ] **Status check obbligatori**: job CI `validate` (inclusi `check-protected-paths`, `check-network-policy`, `validate-static`, `gitleaks`). Escludere il bypass di emergenza o limitarlo all'operatore con audit.
- [ ] **Dismiss stale approvals** su nuovo commit; richiedere risoluzione delle conversazioni; vietare force-push e cancellazione branch.
- [ ] **Nessun auto-merge** per l'account bot; l'account bot non deve poter approvare PR né fare merge.
- [ ] Il job `deploy` deve girare **solo** su `main` (environment `production` con required reviewers se si vuole doppio controllo).
- [ ] **Bootstrap iniziale della policy:** solo per la prima PR che introduce `network-policy.yml`, impostare la repository variable `ALLOW_MISSING_BASE_POLICY=true` (la CI passa `--allow-missing-base-policy`). Dopo il merge su `main` **rimuovere/azzerare** la variable: la CI deve girare strict fail-hard (exit `2`) se `network-policy.yml` manca su `origin/main`.

## 2. Account/token bot con privilegi minimi

- [ ] Creare un account bot dedicato (o GitHub App) distinto dall'operatore.
- [ ] Token **fine-grained** limitato a questa repository con soli permessi: **Contents: read/write** (push solo su branch `ai/*`), **Pull requests: read/write** (apertura/aggiornamento PR/MR), **Issues: read/write** se previsto per le proposte. Nessun permesso su `main`, workflows, settings, environments, secrets, administration, packages o organization admin.
- [ ] Configurare una **Ruleset** GitHub che limiti il bot a push **solo su `refs/heads/ai/*`** (nessun push/merge su `main` o altri branch) e senza permesso **`workflows`** (né permesso di modifica a `.github/workflows/**`, `CODEOWNERS`, `scripts/**`, `network-policy.yml`, `.ai/**`). La CI passa `--actor <PR author>` a `check-protected-paths.sh`: oltre al prefisso `ai/*`, anche l'actor bot (match `AGENT_ACTOR_PATTERN`, default token `bot`/`agent`/`ai`) viene bloccato sui path protetti e sul blast radius, anche se apre una PR da un branch con nome diverso. Un attore umano non viene bloccato dal controllo actor.
- [ ] Salvare il token solo come secret dell'ambiente/runner dell'agente (o file `/etc/organic-server/agent.env` `0600` root), mai in Git.
- [ ] Scadenza token e procedura di rotazione documentata; revoca immediata in caso di sospetta compromissione.

## 3. Runner self-hosted pull-based di produzione

- [ ] Installare il runner **solo** con connessione in uscita (polling GitHub/GitLab/Gitea verso Internet); **nessun** SSH aperto da Internet verso il server.
- [ ] Eseguire il runner con un utente POSIX dedicato (es. `organic-deploy`), separato da `organic-agent`; il runner ha accesso a Docker perché esegue il deploy, l'agente **no**.
- [ ] Registrare label dedicate (es. `self-hosted`, `linux`, `production`) e limitare il runner alla sola repository OrganicServer (runner group ristretto, non condiviso con repo pubbliche).
- [ ] Preferire runner effimero (container/VM ricreato per job) o pulire il workspace a ogni job; il workspace deploy deve essere un checkout pulito di `main`.
- [ ] Sul runner Debian installare i tool di validazione: `apt-get install -y python3-yaml libjson-pp-perl shellcheck` (il job validate usa il parser strutturato obbligatorio, `NETWORK_POLICY_PARSER=structured`, e `validate-static.sh --strict`).
- [ ] Environment `production`: deployment branches = solo `main`, eventuali required reviewers, secret di produzione confinati all'ambiente (non disponibili al job `validate` su PR).
- [ ] Job `deploy`: `concurrency`/`resource_group` seriale (nessun deploy concorrente); trigger **manuale** (`workflow_dispatch`) di default. In `.github/workflows/ci.yml` è presente il blocco per abilitare `push` su `main` solo dopo rodaggio.
- [ ] Permessi workflow: `contents: read` per il job validate (nessun accesso a segreti/host); `validate` gira solo su `ubuntu-latest` (mai sul runner self-hosted di produzione).
- [ ] Manutenzione: `maintenance.yml` tiene il controllo scadenze `review_after` su `ubuntu-latest`; il drift check reale gira separato sul runner self-hosted `production` solo su `main` e in sola lettura (`check-drift.sh --base origin/main`). In alternativa è ammesso un timer systemd locale sul server Debian con `OnFailure=notify-failure.sh`.

## 4. Segreti CI e notifiche

- [ ] Configurare i segreti del job deploy/ambiente `production` nel secret manager protetto della piattaforma (GitHub Environments secrets / GitLab protected variables / SOPS+age con chiave age fuori dal repository).
- [ ] POPolare sull'host (root-only `0600`) `/etc/organic-server/notify.env` con uno o più canali: `NOTIFY_WEBHOOK_URL`, `TELEGRAM_BOT_TOKEN`+`TELEGRAM_CHAT_ID`, `NOTIFY_MAIL_TO`.
- [ ] POPolare `/etc/organic-server/agent.env` (root `0600`) con runtime, workdir, comando agente, timeout/limiti blast radius; nessun segreto applicativo in chiaro se gestito via SOPS/secret manager.
- [ ] Segreti applicativi degli stack solo in `/etc/organic-server/secrets/<stack>.env` (`0600`, directory `0700`, root:root) oppure cifrati con SOPS+age; `.env` locale ignorato da Git.
- [ ] Verificare che `git grep`/gitleaks non trovino segreti; `.env.example` contiene solo segnaposto.
- [ ] Predisporre credenziali per gli hook di backup degli stack stateful (`stacks/<stack>/backup.sh` o `STATE_BACKUP_HOOK`) e testare un invio di `scripts/notify-failure.sh`.

## 5. Utenti POSIX, permessi read-only e unit systemd (host Debian)

- [ ] Creare l'utente agente senza privilegi: `organic-agent` (shell `nologin` se non serve interattivo), **non** nel gruppo `docker`, nessun `sudo` ampio.
- [ ] Rimuovere l'utente AI dal gruppo `docker` se presente: `gpasswd -d organic-agent docker` (operatore).
- [ ] Separare l'utente deploy (`organic-deploy`, runner CI) dall'agente; solo il deploy/runner può usare Docker (o rootless se applicabile).
- [ ] `/opt/organic-server` di proprietà `root:root`; i file normativi (`.ai/**`, `scripts/**`, `network-policy.yml`, `AGENTS.md`, `config/**`, `infra/**`, `.github/**`) `0644`/`0755` per script, **non scrivibili** dall'agente. In container/namespace si può bind-montare `.ai/` e `network-policy.yml` in `ro`.
- [ ] Directory runtime `/var/lib/organic-server/runtime` (`snapshots/`, `reports/`, `drafts/`) di proprietà `organic-agent:organic-agent` `0700`; worktree Git agente `/var/lib/organic-server/agent-work` (clone dedicato) `0700`; `ReadWritePaths=` della unit limitato a `/var/lib/organic-server`.
- [ ] Directory segreti `/etc/organic-server/secrets` `0700` `root:root`, file `0600`; `agent.env`/`notify.env` `0600` `root:root`.
- [ ] Per lo snapshot Docker senza dare `docker.sock` all'agente, scegliere una delle opzioni documentate in `scripts/collect-snapshot.sh`:
  - wrapper allowlistato: regola `sudoers` `NOPASSWD` limitata a `scripts/collect-snapshot.sh` eseguito come utente dedicato con accesso Docker read-only; oppure
  - `docker-socket-proxy` **read-only** con `VOLUMES=0`, `EXEC=0`, `POST=0`, scritture disabilitate, esposto solo all'utente snapshot; oppure
  - Docker rootless per i workload.
- [ ] Installare le unit (operatore):
  ```bash
  sudo install -m 0644 infra/systemd/organic-agent.service /etc/systemd/system/
  sudo install -m 0644 infra/systemd/organic-agent.timer /etc/systemd/system/
  sudo install -m 0644 infra/systemd/organic-notify-failure@.service /etc/systemd/system/
  sudo install -m 0600 infra/systemd/organic-agent.env.example /etc/organic-server/agent.env
  sudo install -m 0600 infra/systemd/notify.env.example /etc/organic-server/notify.env
  # popolare i due file, poi:
  sudo systemctl daemon-reload
  sudo systemd-analyze verify /etc/systemd/system/organic-agent.service
  sudo systemctl enable --now organic-agent.timer
  ```
  Non eseguire `systemctl enable/restart` o modifiche host dall'agente.
- [ ] Verificare hardening: `systemctl show organic-agent.service -p NoNewPrivileges -p ProtectSystem -p ProtectHome -p PrivateTmp -p RestrictSUIDSGID -p CapabilityBoundingSet -p ReadWritePaths -p OnFailure -p TimeoutStopSec -p KillMode`.

## 6. Firewall IPv6-only / DOCKER-USER e verifica esterna

- [ ] Verificare su Debian il backend firewall di Docker: `iptables-nft -V`, `ip6tables-nft -V`, `update-alternatives --display iptables`, `nft list tables` (attese tabelle Docker `ip filter` e `ip6 filter` con catene `DOCKER-USER`). Docker su Debian usa `iptables-nft`/`ip6tables-nft`: non passare a `iptables-legacy`.
- [ ] Revisionare `config/nftables/organic-docker.nft.example` e la guida `docs/network-ipv6-only.md`; adattare i segnaposto `<...>` con gli indirizzi IPv6 reali registrati in `.ai/CONTEXT.md`. Il template applica default-drop simmetrico IPv4 **e** IPv6 nelle catene `DOCKER-USER` di `ip filter` e `ip6 filter` (con `flush chain` prima delle regole), oltre alla tabella host `inet organic_docker`.
- [ ] Applicare in finestra di manutenzione (Tier 3 operatore), **dopo** `systemctl is-active docker`: `nft -c -f config/nftables/organic-docker.nft.example` poi `nft -f ...`; assicurare che `DOCKER-USER` (`ip filter` e `ip6 filter`) blocchi il forwarding verso i backend di default, che ICMPv6 (ND/RA/PTB) non sia filtrato e che solo il reverse proxy IPv6 abbia regole di ingresso esplicite.
- [ ] Verificare da **esterno** (rete IPv6 pubblica): porte reverse proxy raggiungibili su IPv6 (`curl -6`/`openssl s_client -6`), backend `internal` non raggiungibili **né su IPv6 né su IPv4**, IPv4 non risponde per i servizi `ipv6-only`.
- [ ] Verificare dall'host: `ss -6 -tulpn`, `ss -4 -tulpn`, `nft list ruleset`, `iptables-nft -S DOCKER-USER`, `ip6tables-nft -S DOCKER-USER`, `docker network inspect edge internal` (attesi `EnableIPv6=true`, `EnableIPv4=false`, `internal` coerente).
- [ ] Testare il blocco IPv4 e IPv6 verso i backend e il passaggio IPv6 del reverse proxy; predisporre rollback firewall documentato e accesso out-of-band (console) per evitare lockout.
- [ ] Applicare il template `config/docker/daemon.json.example` (già validato staticamente da `scripts/validate-static.sh`: JSON valido, `ipv6`/`ip6tables` true, `fixed-cidr-v6` IPv6, nessun pool IPv4) solo dopo verifica versione Docker Engine ≥ 27.0 su Debian e backup di `/etc/docker/daemon.json` (Tier 3).
- [ ] **Non assumere che togliere il pool IPv4 da `daemon.json` disattivi IPv4:** a seconda della versione di Docker Engine su Debian il daemon può ricadere su un pool IPv4 di default (es. `172.17.0.0/16` per `docker0` o pool di default). Dopo `systemctl restart docker`, verificare live che `enable_ipv4: false` sia effettivo su `edge`/`internal`:
  ```bash
  docker info 2>&1 | grep -i -E 'server version|ipv6'
  docker network inspect edge internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}}'
  docker network inspect bridge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} ipam={{json .IPAM.Config}}'
  ip -4 addr show 2>/dev/null || true
  ```
  Attesi: `EnableIPv4=false`, `IPAM.Config` senza subnet IPv4, nessun IPv4 sui bridge `br-edge`/`br-internal`; se compare ancora IPv4 (fallback pool di default o `docker0`) fermarsi e trattare come Tier 3 (isolare/disabilitare il bridge di default), non procedere al deploy.

## 7. Heartbeat / dead man's switch esterno per il timer 06:00

- [ ] Configurare un monitor esterno (es. servizio di cron monitoring/heartbeat o altro host) che si aspetti un ping giornaliero dopo le 06:00.
- [ ] `scripts/run-agent-daily.sh` aggiorna `$ORGANIC_RUNTIME_DIR/last-success-utc` (e `last-invocation-utc`). Un job esterno (cron/timer sul monitor) verifica che `last-invocation-utc` sia recente e invia il heartbeat; oppure l'agente/runner chiama un endpoint heartbeat autorizzato.
- [ ] Alert configurato su mancato heartbeat (timer non scattato, host spento, unit in errore); testare un miss simulato e la ricezione dell'alert.
- [ ] `organic-agent.service` ha `OnFailure=organic-notify-failure@%n.service` per i fallimenti della unit. L'exit `75` (LLM non disponibile/rate limit) **non** è `SuccessExitStatus`: il wrapper `run-agent-daily.sh` incrementa `$ORGANIC_RUNTIME_DIR/llm-unavailable.count`; sotto `LLM_ALERT_THRESHOLD` (default 2) resta degradato senza rollback, alla soglia/oltre chiama `notify-failure.sh` una volta se i canali sono nell'ambiente del servizio, altrimenti esce `75` facendo scattare `OnFailure=` (la unit `organic-notify-failure@` carica `/etc/organic-server/notify.env`).
- [ ] Verificare periodicamente che il timer sia attivo (`systemctl list-timers organic-agent.timer`) e che l'orologio/timezone dell'host siano corretti.

## 8. Verifica finale della catena di sicurezza

- [ ] Aprire una PR di prova da un branch `ai/test` che modifica `network-policy.yml` o `scripts/`: la CI `validate` deve fallire (`check-protected-paths.sh`).
- [ ] Aprire una PR di prova con un Compose contenente `0.0.0.0:8080:8080` senza eccezione: `check-network-policy.sh` deve fallire; con eccezione `dual-stack` approvata su `main` deve passare.
- [ ] Verificare che il job `validate` non abbia accesso a segreti di produzione né all'host; che il job `deploy` richieda ambiente protetto e giri solo su `main`.
- [ ] Verificare che l'utente agente non riesca a leggere/scrivere `/var/run/docker.sock` né a eseguire `sudo` generico.
- [ ] Eseguire un test di ripristino reale secondo `docs/audit-restore-runbook.md`.
