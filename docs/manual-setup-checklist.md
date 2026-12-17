# Manual Setup Checklist — Debian locale/offline + Git remoto opzionale

> OrganicServer è un **template pubblico Debian** pensato per funzionare **100% in locale/offline**: il repository clonato sulla VM è la *single source of truth*. Questa checklist separa le azioni **obbligatorie locali** (Sezione A) da un'eventuale integrazione con piattaforma Git remota (Sezione B, facoltativa). Target fisso **Debian** (`apt`/`dpkg`, `systemd`, `nftables`/`iptables-nft`, POSIX): nessuna procedura multi-distro. Nessun comando qui va eseguito dall'agente AI.

## Sezione A — Installazione locale/offline (obbligatoria)

### A.1 Staccare il remote pubblico del template

- [ ] Verificare `git remote -v`: se `origin` punta ancora al repository pubblico del template, **non** scrivere dati reali né eseguire `git push` su quel remote (rischio leak di informazioni dell'infrastruttura).
- [ ] Scegliere una delle opzioni con `scripts/init-local-instance.sh` (rifiuta se `origin` è ancora pubblico e non tocca produzione/Docker/firewall):
  ```bash
  scripts/init-local-instance.sh --rename-origin-upstream
  # oppure
  scripts/init-local-instance.sh --remove-origin
  # oppure repo bare locale (es. /var/lib/organic-server/repo.git)
  scripts/init-local-instance.sh --init-bare /var/lib/organic-server/repo.git
  ```
- [ ] In alternativa puntare `origin` a un repository Git **privato** controllato dall'utente. Verificare con `git remote -v` che non resti alcun remote pubblico raggiungibile.

### A.2 Onboarding iniziale guidato dall'agente (una tantum)

- [ ] Chiedere all'agente di eseguire `.ai/prompts/onboarding.md` (escluso dal contesto 06:00). Prima verifica i remote; discovery **solo read-only** via `scripts/collect-snapshot.sh` e ispezione non distruttiva.
- [ ] L'agente propone sul branch locale `ai/onboarding` le bozze di `.ai/CONTEXT.md`, `.ai/NETWORK.md` (solo se necessario per prefissi/subnet) e `stacks/<servizio>/compose.yml`; **non** modifica `network-policy.yml`, `scripts/`, `AGENTS.md`, `infra/systemd/` e non scrive segreti/`.env`.
- [ ] Revisione umana:
  ```bash
  git diff main...ai/onboarding
  scripts/check-protected-paths.sh --base main --head ai/onboarding --head-branch ai/onboarding
  scripts/check-network-policy.sh --base main --head ai/onboarding
  scripts/validate-static.sh --strict
  git switch main && git merge --no-ff ai/onboarding
  ```
- [ ] Se la discovery segnala dipendenze IPv4-only: decidere manualmente se approvare una eccezione `dual-stack` in `network-policy.yml` su `main` (`egress-only` preferito, `ingress-and-egress` solo se provato necessario, con `approved_by`, `reason`, `review_after`), oppure preferire NAT64/DNS64 (vedi `docs/network-ipv6-only.md`).

### A.3 Utenti POSIX, permessi read-only e hardening `docker.sock`

- [ ] Creare l'utente agente senza privilegi: `organic-agent` (shell `nologin` se non serve interattivo), **non** nel gruppo `docker`, nessun `sudo` ampio.
- [ ] Rimuovere l'utente AI dal gruppo `docker` se presente: `gpasswd -d organic-agent docker` (operatore).
- [ ] Separare l'utente che applica il deploy dall'agente (es. `organic-deploy` o l'operatore stesso): solo chi esegue `scripts/deploy-changed-stacks.sh` necessita di accesso Docker; l'agente **no**.
- [ ] `/opt/organic-server` di proprietà `root:root`; file normativi (`.ai/**`, `scripts/**`, `network-policy.yml`, `AGENTS.md`, `config/**`, `infra/**`, `examples/ci/**`) `0644`/`0755` per script, **non scrivibili** dall'agente (eventualmente bind-mount `ro`).
- [ ] Directory runtime `/var/lib/organic-server/runtime` (`snapshots/`, `reports/`, `drafts/`) `organic-agent:organic-agent` `0700`; worktree Git agente `/var/lib/organic-server/agent-work` `0700`; `ReadWritePaths=` limitato a `/var/lib/organic-server`.
- [ ] Segreti in `/etc/organic-server/secrets` `0700` `root:root`, file `0600`; `agent.env`/`notify.env` `0600` `root:root`.
- [ ] Per lo snapshot Docker senza dare `docker.sock` all'agente: wrapper allowlistato (`sudoers` `NOPASSWD` limitato a `scripts/collect-snapshot.sh`), oppure `docker-socket-proxy` **read-only** (`VOLUMES=0`, `EXEC=0`, `POST=0`, scritture off), oppure Docker rootless.
- [ ] Verificare che l'utente agente non possa leggere/scrivere `/var/run/docker.sock` né eseguire `sudo` generico.

### A.4 Unit systemd hardened (`06:00`) e alerting

- [ ] Installare le unit (operatore, Debian):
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
- [ ] Popolare `/etc/organic-server/notify.env` con uno o più canali (`NOTIFY_WEBHOOK_URL`, `TELEGRAM_BOT_TOKEN`+`TELEGRAM_CHAT_ID`, `NOTIFY_MAIL_TO`) e testare `scripts/notify-failure.sh --source test --message test`.
- [ ] Popolare `/etc/organic-server/agent.env` (runtime, workdir, `ORGANIC_AGENT_CMD`, `AGENT_TIMEOUT`, `LLM_ALERT_THRESHOLD`, limiti blast radius).
- [ ] Comportamento LLM: l'exit `75` (o HTTP `429`) **non** è `SuccessExitStatus`; il wrapper incrementa `$ORGANIC_RUNTIME_DIR/llm-unavailable.count`, sotto `LLM_ALERT_THRESHOLD` (default 2) resta degradato senza rollback, alla soglia/oltre chiama `notify-failure.sh` se i canali sono nell'ambiente del servizio oppure esce `75` facendo scattare `OnFailure=` (la unit di alert carica `/etc/organic-server/notify.env`); contatore azzerato al primo run OK.
- [ ] Verificare hardening: `systemctl show organic-agent.service -p NoNewPrivileges -p ProtectSystem -p ProtectHome -p PrivateTmp -p RestrictSUIDSGID -p CapabilityBoundingSet -p ReadWritePaths -p OnFailure -p TimeoutStopSec -p KillMode`.
- [ ] Segreti applicativi solo in `/etc/organic-server/secrets/<stack>.env` (`0600`), `.env` ignorato, oppure SOPS+age (chiave age fuori repository)/secret manager approvato.

### A.5 Rete IPv6-only routed (`edge`), host router, OPNsense, `daemon.json`, nessun firewall host

> **AVVISO:** l'host Debian **non** applica nftables/DOCKER-USER/ACL custom. Tutto il filtraggio ingress/egress è **solo** sul firewall del router upstream. Non caricare regole `nft -f` host o `DOCKER-USER`: bloccherebbero il traffico routed autorizzato dal router. `config/nftables/organic-docker.nft.example` è volutamente vuoto/non applicabile.

- [ ] Verificare versione Docker Engine con supporto `com.docker.network.bridge.gateway_mode_ipv6=routed` e `enable_ipv4: false` (`docker network create --help`), Compose aggiornato; `docker compose -f stacks/_network/compose.yml config --quiet`. La rete `edge` è **routed IPv6-only**: ogni servizio è raggiungibile direttamente al proprio IPv6 statico, **nessun reverse proxy obbligatorio** e nessun mapping `ports:`; `internal` resta isolata.
- [ ] **Host Docker come router di transito (Debian):** abilitare il forwarding IPv6 persistente (Tier 3 operatore):
  ```bash
  printf 'net.ipv6.conf.all.forwarding = 1\n' | sudo tee /etc/sysctl.d/99-organic-ipv6-forward.conf
  sudo sysctl --system
  sysctl net.ipv6.conf.all.forwarding   # atteso 1
  ```
  Nessun NAT66/masquerade IPv6 e **nessun firewall/ACL host-side**; l'host deve avere un IPv6 stabile raggiungibile dal router upstream.
- [ ] **Lato router upstream (es. OPNsense) — unico firewall, gateway IPv6 verso l'host Docker:**
  - assegnare all'host Debian un IPv6 stabile sull'interfaccia LAN/transit verso il router (`<DOCKER_HOST_IPV6>` placeholder);
  - creare una **rotta statica** per la subnet `edge` (placeholder `2001:db8:20::/64`) con gateway = IPv6 dell'host Docker e interfaccia LAN/transit;
  - creare le regole firewall di **ingresso e uscita** interamente sul router secondo la propria policy (Pass/Block; l'host non filtra: qualsiasi flusso consentito dal router passa). Nessuna regola/rotta verso `internal`;
  - su WireGuard includere la subnet `edge` negli `AllowedIPs` del peer client (es. `2001:db8:20::/64`), così il traffico autorizzato entra nel tunnel e raggiunge il router; nessun NAT66.
- [ ] Applicare il template `config/docker/daemon.json.example` (validato staticamente: JSON valido, `ipv6`/`ip6tables`/`ip-forward` true, `fixed-cidr-v6` IPv6, nessun pool IPv4) solo dopo backup di `/etc/docker/daemon.json` (Tier 3 operatore). `ip6tables: true` resta per le regole interne di Docker/isolamento `internal`; non aggiungere catene `DOCKER-USER` custom.
- [ ] **Non assumere che togliere il pool IPv4 da `daemon.json` disattivi IPv4:** su Debian Docker Engine può ricadere su un pool IPv4 di default (es. `172.17.0.0/16` per `docker0`). Dopo `systemctl restart docker` verificare live:
  ```bash
  docker info 2>&1 | grep -i -E 'server version|ipv6'
  docker network inspect edge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}} opts={{json .Options}}'
  docker network inspect internal --format '{{.Name}} EnableIPv4={{.EnableIPv4}} EnableIPv6={{.EnableIPv6}} Internal={{.Internal}} ipam={{json .IPAM.Config}}'
  docker network inspect bridge --format '{{.Name}} EnableIPv4={{.EnableIPv4}} ipam={{json .IPAM.Config}}'
  ip -4 addr show 2>/dev/null || true
  ```
  Attesi: `edge` routed (`gateway_mode_ipv6=routed` nelle options), `EnableIPv4=false`, `IPAM.Config` senza subnet IPv4, `internal` con `Internal=true`, nessun IPv4 su `br-edge`/`br-internal`; se compare IPv4, fermarsi e trattare come Tier 3 (isolare/disabilitare `docker0`).
- [ ] **Nessun firewall host da applicare:** non eseguire `nft -f` con `config/nftables/organic-docker.nft.example` (file solo documentale/vuoto) né aggiungere regole `DOCKER-USER` host. Verificare solo che non siano rimaste regole custom host che filtrino `edge`: `nft list ruleset` (read-only), `iptables-nft -V`, `ip6tables-nft -V`, `update-alternatives --display iptables` (Docker usa `iptables-nft`/`ip6tables-nft`; non usare `iptables-legacy`).
- [ ] Verificare da host, router e client autorizzato (LAN/WireGuard): `sysctl net.ipv6.conf.all.forwarding`, `ip -6 route`, `docker network inspect edge/internal`, `nft list ruleset` (nessun filtro custom host), raggiungibilità diretta `curl -6 -I "http://[2001:db8:20::20]:8080/"` (placeholder) **senza reverse proxy**, `internal` non raggiungibile via routing (`curl -6 --max-time 3 "http://[2001:db8:30::10]:8080/"` atteso rifiuto/timeout), IPv4 non risponde per servizi `ipv6-only` (`ss -6 -tulpn`, `ss -4 -tulpn`).

### A.6 Heartbeat, drift locale e test di ripristino

- [ ] Configurare un monitor esterno (heartbeat dead man's switch) che si aspetti un ping giornaliero dopo le 06:00 e avvisi se il timer non scatta/host spento; `run-agent-daily.sh` aggiorna `$ORGANIC_RUNTIME_DIR/last-invocation-utc` e `last-success-utc`.
- [ ] **Drift check locale** (non esiste runner remoto di default): eseguire manualmente `scripts/check-drift.sh --base main` oppure via timer systemd locale con `OnFailure=organic-notify-failure@%n.service`. Verificare periodicamente `journalctl -u organic-agent.service` e lo state file `/var/lib/organic-server/deployed-state`.
- [ ] Eseguire un test di ripristino reale su ambiente pulito da repo `main` + backup volumi secondo `docs/audit-restore-runbook.md`; ricordare che `git revert` **non** ripristina migrazioni DB/volumi (hook `stacks/<stack>/backup.sh` per stack `.stateful`).

### A.7 Verifica finale ciclo locale

- [ ] Aprire un branch locale `ai/test`: modificare `network-policy.yml` o `scripts/` → `scripts/check-protected-paths.sh --base main --head ai/test --head-branch ai/test` deve fallire; su `ai/onboarding` sono ammessi solo `.ai/CONTEXT.md`/`.ai/NETWORK.md`.
- [ ] Compose con `0.0.0.0:8080:8080` senza eccezione → `scripts/check-network-policy.sh --base main --head <branch>` deve fallire; con eccezione `dual-stack` approvata su `main` deve passare.
- [ ] `scripts/validate-static.sh --strict` deve passare; il set 06:00 esclude `.ai/REPORT.md` e `.ai/prompts/onboarding.md`.
- [ ] Ciclo: run 06:00/manuale → `git diff main...ai/...` → check → `git switch main && git merge --no-ff ai/...` → `scripts/deploy-changed-stacks.sh <before_sha> HEAD`.

## Sezione B — Integrazione opzionale con piattaforma Git (facoltativa)

> Solo se si vuole GitOps remoto/privato (GitHub privato, Gitea, Forgejo, GitLab). Il template pubblico **non** attiva deploy, drift-check, `CODEOWNERS` o runner self-hosted: gli esempi sono in `examples/ci/` (vedi `examples/ci/README.md`). Senza questa sezione il server funziona già in locale.

- [ ] Puntare `origin` a un repository **privato** (mai al template pubblico) o a Git self-hosted; verificare `git remote -v`.
- [ ] Copiare gli esempi necessari da `examples/ci/github-actions/` nel proprio repo privato:
  - `deploy.yml` → `.github/workflows/deploy.yml` (o `.gitea/.forgejo workflows`/`.gitlab-ci.yml` adattato);
  - `maintenance.yml` → `.github/workflows/maintenance.yml`;
  - `CODEOWNERS.example` → `.github/CODEOWNERS` sostituendo `@<tuo-username>` con l'operatore umano reale **solo nel proprio repo privato**;
  - `PULL_REQUEST_TEMPLATE.md` → `.github/PULL_REQUEST_TEMPLATE.md`.
- [ ] **Branch protection / Rulesets su `main`:** no push diretti, PR/MR obbligatoria, status check obbligatori, review CODEOWNERS/umana, niente auto-merge per l'account bot, no force-push/cancellazione.
- [ ] **Bot token fine-grained con privilegi minimi:** solo push su branch `refs/heads/ai/*` e apertura/aggiornamento PR/MR; **nessun permesso `workflows`**, nessun accesso a `main`, settings, environments, secrets, administration. Ruleset che limiti il bot a `refs/heads/ai/*`. `check-protected-paths.sh` riceve `--actor` e blocca l'actor bot (match `AGENT_ACTOR_PATTERN`) anche su branch con nomi diversi; un attore umano non viene bloccato dal controllo actor.
- [ ] **Bootstrap policy:** solo se necessario per una prima PR senza `network-policy.yml` su `main`, impostare repository variable `ALLOW_MISSING_BASE_POLICY=true` e rimuoverla subito dopo il merge (poi la CI è strict fail-hard).
- [ ] **Runner self-hosted pull-based** (solo per deploy/drift opzionali): connessione in uscita (nessun SSH pubblico), utente POSIX dedicato `organic-deploy` separato da `organic-agent` (solo il runner ha accesso Docker), label `self-hosted, linux, production`, runner group ristretto alla sola repo, effimero o workspace pulito, environment `production` con deployment branches solo `main` ed eventuali required reviewers.
- [ ] **Segreti CI:** secret confinati all'environment `production` (o SOPS+age/secret manager); il job `validate` non deve avere segreti di produzione né accesso all'host e gira solo su `ubuntu-latest`.
- [ ] **Deploy:** `concurrency`/`resource_group` seriale, trigger manuale (`workflow_dispatch`) di default, attivare `push` su `main` solo dopo rodaggio; `scripts/deploy-changed-stacks.sh` applica solo gli stack modificati, con healthcheck/rollback/alert.
- [ ] **Drift/expiry opzionali:** `review_after` su `ubuntu-latest`; drift check separato solo `main` read-only sul runner self-hosted oppure timer systemd locale.
- [ ] Verificare che `.github/workflows/validate.yml` del template pubblico resti l'unico workflow attivo finché non si copiano gli esempi nel proprio repo privato; `scripts/validate-static.sh` fallisce se trova workflow deploy/drift/self-hosted o `CODEOWNERS` attivi in `.github/`.
