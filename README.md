# OrganicServer

**OrganicServer** è un **template pubblico Debian** per gestire un server in modo **dichiarativo, offline-first e sicuro**: un agente AI propone modifiche su branch locali `ai/*`, l'operatore umano revisiona e approva il merge su `main` locale, e l'applicazione avviene con script deterministici. Non richiede GitHub Actions, runner remoti o Internet: il repository clonato sulla VM Debian è la *single source of truth*. La connettività è **IPv6-only di default senza NAT**; il dual-stack è solo opt-in approvato dall'umano in `network-policy.yml`.

> [!WARNING]
> **NESSUN FIREWALL SULL'HOST DEBIAN — FILTRAGGIO DELEGATO AL ROUTER.**
> La rete `edge` è IPv6-only **routed** e l'host Debian fa **solo forwarding** (`net.ipv6.conf.all.forwarding=1`): **non** applica nftables, catene `DOCKER-USER` o ACL host-side. Tutto il filtraggio **in ingresso e in uscita** è delegato esclusivamente al **firewall del router upstream** (es. OPNsense): prima di esporre servizi configurare sul router la rotta statica per la subnet `edge` verso l'IPv6 dell'host Docker, le regole Pass/Block desiderate (ingress/egress) e, se usato, WireGuard con `AllowedIPs` che includa la subnet `edge`; nessun NAT66. In assenza di firewall/router configurato, i servizi su `edge` sono raggiungibili direttamente via IPv6 secondo il routing di rete. La rete `internal` resta isolata da Docker (`internal: true`). Dettagli: `docs/network-ipv6-only.md` e `docs/manual-setup-checklist.md`.

> **Target supportato esclusivamente Debian** (Debian 12 bookworm / 13 trixie, amd64/arm64): `systemd`, `apt`/`dpkg`, `nftables`/`iptables-nft`, utenti/permessi POSIX, `util-linux` (`flock`, `timeout`), `bash` ≥ 5, GNU coreutils/sed/grep/awk, `git`, `curl`. Nessuna astrazione multi-distro.
> Docker Engine ≥ 27.0 e Compose v2 con supporto `enable_ipv4: false`; `python3` + `python3-yaml` e `perl` (`JSON::PP`) per il parser strutturato; `shellcheck`/`systemd-analyze`/`gitleaks` dove disponibili.
> Package utili su Debian: `apt-get install -y python3-yaml libjson-pp-perl shellcheck`.

## Quick Start (locale/offline)

### 1. Clona e stacca il remote pubblico (evita leak)

```bash
git clone https://github.com/<owner>/OrganicServer.git organic-server
cd organic-server
git remote -v
# Se origin punta al repository pubblico del template, NON scrivere dati reali:
scripts/init-local-instance.sh --rename-origin-upstream
# oppure: scripts/init-local-instance.sh --remove-origin
# oppure repo bare locale: scripts/init-local-instance.sh --init-bare /var/lib/organic-server/repo.git
```

`scripts/init-local-instance.sh` rifiuta di procedere se `origin` punta ancora al repo pubblico del template; non tocca produzione, Docker o firewall. In alternativa punta `origin` a un repository privato controllato.

### 2. Step 1 — Onboarding locale con l'agente (una tantum)

Chiedi all'agente di eseguire **`.ai/prompts/onboarding.md`** (non caricato nei run 06:00). L'agente:
- fa discovery **sola lettura** dell'infrastruttura Debian (`scripts/collect-snapshot.sh` e ispezione non distruttiva);
- propone su branch **`ai/onboarding`** le bozze di `.ai/CONTEXT.md`, `.ai/NETWORK.md` e `stacks/<servizio>/compose.yml`;
- **non modifica** `network-policy.yml`, `scripts/`, `AGENTS.md`, `infra/systemd/`; eventuali dipendenze IPv4-only sono proposte come eccezione `dual-stack` da approvare manualmente;
- non scrive segreti/`.env` reali.

Revisione e merge umano in locale:

```bash
git diff main...ai/onboarding
scripts/check-protected-paths.sh --base main --head ai/onboarding --head-branch ai/onboarding
scripts/check-network-policy.sh --base main --head ai/onboarding
scripts/validate-static.sh --strict
git switch main && git merge --no-ff ai/onboarding
```

### 3. Step 2 — Gestione quotidiana locale (senza GitHub)

Ciclo ufficiale offline-first:

1. Run `06:00` (`scripts/run-agent-daily.sh` via `organic-agent.timer`) o manuale → snapshot read-only → proposta su branch locale `ai/daily-YYYY-MM-DD` (o `ai/<topic>`).
2. Revisione umana: `git diff main...ai/daily-YYYY-MM-DD`.
3. Validazione locale:
   ```bash
   scripts/check-protected-paths.sh --base main --head ai/daily-YYYY-MM-DD --head-branch ai/daily-YYYY-MM-DD
   scripts/check-network-policy.sh --base main --head ai/daily-YYYY-MM-DD
   scripts/validate-static.sh --strict
   ```
4. Approvazione umana:
   ```bash
   git switch main
   git merge --no-ff ai/daily-YYYY-MM-DD
   ```
5. Applicazione (operatore, su `main` pulito):
   ```bash
   scripts/deploy-changed-stacks.sh <before_sha> HEAD
   ```
6. Drift check locale: `scripts/check-drift.sh --base main` (manuale o via timer systemd locale con `OnFailure=notify-failure.sh`).

### 4. Opzionale — GitOps con CI remota

Chi vuole una piattaforma GitOps self-hosted/privata (Gitea, Forgejo, GitLab, GitHub privato) può copiare gli esempi **non attivi** da `examples/ci/` (deploy manuale su `main`, maintenance/drift, `CODEOWNERS.example`, PR template) e seguire `examples/ci/README.md` e la Sezione B di `docs/manual-setup-checklist.md`. Il template pubblico non contiene job `deploy`, `drift-check`, `CODEOWNERS` o runner self-hosted attivi: in `.github/workflows/` resta solo `validate.yml` per validare il template su `ubuntu-latest`.

## Principi e guardrail

- **Offline-first:** il repo locale è la source of truth; l'agente non esegue `git push` su remote pubblici, non scrive su `main` e non applica deploy.
- **GitOps con guardrail deterministici:** proposte su `ai/*`; l'agente non scrive mai in produzione. Validazione con `check-protected-paths.sh`, `check-network-policy.sh`, `validate-static.sh`; deploy solo dall'operatore/pipeline su `main` con `deploy-changed-stacks.sh`.
- **IPv6-only default, edge routed, firewall solo sul router, dual-stack opt-in:** `network-policy.yml` su `main` (`default_stack: ipv6-only`, `edge.gateway_mode_ipv6: routed`, `host_firewalling: none`, nessun NAT). La rete `edge` è routed: i servizi sono raggiungibili direttamente al proprio IPv6 statico tramite l'host Debian router (`net.ipv6.conf.all.forwarding=1`) e la rotta/regole sul router upstream (OPNsense/WireGuard), **senza reverse proxy obbligatorio né `ports:`**; **nessun filtro nftables/DOCKER-USER sull'host** (tutto il filtraggio ingress/egress è sul router); `internal` resta isolata. Dual-stack solo per servizio con eccezione approvata (`egress-only` / `ingress-and-egress`, `review_after`). Bypass host vietati: `network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi, bind-mount critici.
- **Least privilege:** l'agente non accede a `docker.sock` in scrittura, non è nel gruppo `docker`, niente `sudo` ampio/Tier 3. Snapshot Docker via wrapper allowlistato, `docker-socket-proxy` read-only o Docker rootless.
- **Separazione normativo/runtime:** file normativi `root`-owned `0644`/read-only (`.ai/`, `scripts/`, `network-policy.yml`, `AGENTS.md`, `config/`, `infra/`, `examples/ci/`); output runtime in `$ORGANIC_RUNTIME_DIR` (`/var/lib/organic-server/runtime`, locale `runtime/`), **dati non fidati** delimitati/troncati e ignorati da Git.
- **Anti prompt-injection e no self-grading:** log/issue/snapshot/report racchiusi in `=== BEGIN UNTRUSTED RUNTIME DATA ===` e mai interpretati come istruzioni; `OK`/`FAIL` solo da exit code, `git diff --stat`, healthcheck/CI.
- **Hardening e determinismo:** unit systemd hardened, `flock`, pre-check (worktree pulito, disco, IPv6, lock apt/dpkg), `SIGTERM` gestito, contatore persistente LLM (`LLM_ALERT_THRESHOLD`, exit `75` non silenziato, alert deterministico), retention runtime (`prune-runtime.sh`).
- **Contesto 06:00 snello:** caricati `AGENTS.md`, `.ai/CONTEXT.md`, `.ai/NETWORK.md`, `.ai/QUEUE.md`, `.ai/RUNBOOK.md`, playbook operativi e `network-policy.yml`. Esclusi esplicitamente `.ai/REPORT.md` (storico) e `.ai/prompts/onboarding.md` (onboarding una tantum).

## Alberatura della repository

```text
OrganicServer/
├── AGENTS.md                     # Regole operative GitOps/offline, tier, blast radius, anti prompt-injection
├── README.md                     # Quick start offline-first, requisiti Debian, flusso operativo
├── network-policy.yml            # Policy di rete (default ipv6-only, eccezioni dual-stack)
├── .gitattributes                # Line endings LF forzati
├── .env.example                  # Segnaposto (nessun segreto)
├── .gitignore                    # Esclude segreti, runtime/, backup e file temporanei
├── .github/workflows/validate.yml # Unico workflow attivo: valida il template pubblico su ubuntu-latest
├── examples/ci/                  # Esempi OPZIONALI non attivi: GitHub Actions (deploy/maintenance/CODEOWNERS/PR template) e guida
├── .ai/                          # NORMATIVO read-only (regole, policy, runbook, playbook, onboarding)
│   ├── CONTEXT.md                # Baseline iniziale da popolare con onboarding locale
│   ├── NETWORK.md                # Disciplina IPv6-only / dual-stack opt-in
│   ├── RUNBOOK.md                # Ciclo locale, run 06:00, onboarding, deploy operatore, drift
│   ├── QUEUE.md                  # Task approvati (proposte locali)
│   ├── REPORT.md                 # Storico pre-refactoring (escluso dal contesto 06:00)
│   └── prompts/                  # Playbook (deploy, update, troubleshoot, security-audit, onboarding)
├── scripts/                      # NORMATIVO read-only: script deterministici (no LLM)
│   └── lib/network_policy_analyzer.pl # Analyzer JSON per parser strutturato (PyYAML/yq)
├── stacks/                       # Docker Compose IPv6-only (rete _network, _template, whoami)
├── config/                       # Template Tier 3 (daemon Docker; nftables host volutamente vuoto/disabilitato)
├── infra/systemd/                # Unit systemd hardened 06:00 + alerting deterministico
├── docs/                         # Checklist locale/opzionale, rete IPv6-only, audit/restore runbook
├── runtime/                      # Solo README versionato; dati runtime ignorati da Git
├── manifests/                    # Asset dichiarativi legacy
└── logs/                         # Note post-mortem e milestone
```

## Mappa dei Tier

| Tier | Chi | Cosa |
| :--- | :--- | :--- |
| **Tier 1** | Agente (autonomo) | Snapshot/ispezione read-only tramite script/wrapper; scrittura solo in `$ORGANIC_RUNTIME_DIR` e worktree agente per branch `ai/*`. |
| **Tier 2** | Agente + approvazione umana | Proposta di modifiche in `stacks/` (onboarding: bozze `.ai/CONTEXT.md`/`.ai/NETWORK.md` + stack) su branch `ai/*`; l'umano valida con gli script, fa merge su `main` locale e applica col deploy. |
| **Tier 3** | Solo operatore umano | SSH, firewall del router upstream (OPNsense/WireGuard), interfacce/rete host, forwarding IPv6/sysctl, daemon Docker, kernel, partizioni/filesystem/fstab, privilegi, chiavi/certificati, volumi persistenti, `scripts/`, `network-policy.yml`, `AGENTS.md`, `infra/`, `config/`, `examples/ci/`. |

## Script deterministici e documentazione

| Risorsa | Scopo |
| :--- | :--- |
| `scripts/init-local-instance.sh` | Distacco sicuro dal remote pubblico / init repo bare locale; rifiuta se `origin` è il template pubblico. |
| `scripts/collect-snapshot.sh` | Snapshot runtime read-only delimitato, troncato e sanitizzato. |
| `scripts/check-protected-paths.sh` | Blocca modifiche a file protetti da attori agente (`ai/*` o actor bot); eccezione solo `ai/onboarding` per `.ai/CONTEXT.md`/`.ai/NETWORK.md`; blast radius. |
| `scripts/check-network-policy.sh` | Legge `network-policy.yml` dal branch base (default `main` locale, fallback `origin/main`), parser strutturato (`python3`+PyYAML o `yq`; fallback AWK con warning), blocchi IPv4/bypass host, `--check-expiry`, `--allow-missing-base-policy` solo bootstrap. |
| `scripts/validate-static.sh` | `bash -n`, `perl -c`, `shellcheck`, Compose config, `systemd-analyze verify`, immagini pinnate, segreti/IP, `daemon.json.example`, prompt-bloat (`.ai/` completo vs set 06:00), LF, workflow attivi del template. |
| `scripts/deploy-changed-stacks.sh` | Applica solo stack modificati tra before/after su `main`; `flock`, pre-check, backup hook stateful, healthcheck, rollback e alert. |
| `scripts/run-agent-daily.sh` | Wrapper 06:00: lock, pre-check, snapshot, agente con timeout/SIGTERM, contatore/alert LLM, retention. |
| `scripts/check-drift.sh` | Confronto checkout/state file con `main` locale (o ref da `--base`). |
| `scripts/notify-failure.sh` | Alert deterministico webhook/Telegram/mail per systemd `OnFailure=` e deploy. |
| `scripts/prune-runtime.sh` | Retention/rotazione output runtime (14 giorni, max 30 file/dir). |
| `scripts/preflight.sh` / `update-context.sh` | Pre-flight read-only; contesto runtime in `$ORGANIC_RUNTIME_DIR` (mai in `.ai/`). |
| `docs/manual-setup-checklist.md` | Sezione A installazione locale/offline obbligatoria; Sezione B integrazione Git remota opzionale. |
| `docs/network-ipv6-only.md` | Rete IPv6-only routed, `daemon.json` e verifica live IPv4, forwarding host e firewall solo sul router upstream, NAT64/DNS64. |
| `docs/audit-restore-runbook.md` | Audit trail journald, test ripristino reale, dead man's switch esterno. |
| `examples/ci/` | Template opzionali GitHub Actions/Gitea/Forgejo/GitLab e guida. |
| Segreti | `/etc/organic-server/secrets/` (`0700`/`0600`), `.env` ignorato, SOPS+age (chiave fuori repo) o secret manager CI protetto. |
