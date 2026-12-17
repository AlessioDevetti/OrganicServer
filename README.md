# OrganicServer

**OrganicServer** è un harness operativo basato su Git per la gestione **dichiarativa, GitOps e con guardrail deterministici** di un server **Debian** orientato a container Docker e a connettività **IPv6-only di default** (con dual-stack solo opt-in approvato dall'operatore umano).

L'agente AI (OpenCode, Claude Code o agenti LLM locali) **non scrive in produzione**: raccoglie stato in sola lettura, propone eventuali modifiche su un branch `ai/*` tramite PR/MR; la CI valida policy e sintassi, l'operatore approva il merge e il deploy avviene **solo dal branch protetto di default (`main`)** tramite runner self-hosted pull-based. Lo stato desiderato vive nel repository, lo stato reale viene misurato in modo deterministico e registrato come output runtime non fidato.

## Requisiti e piattaforma (Debian)

**Target supportato esclusivamente Debian** (Debian 12 "bookworm" / 13 "trixie", amd64/arm64). Non è prevista astrazione multi-distro: script, unit e documentazione usano convenzioni native Debian.

- **Sistema:** Debian con `systemd`, `apt`/`dpkg`, utenti/gruppi POSIX, `util-linux` (`flock`, `timeout`), `bash` ≥ 5, GNU coreutils/sed/grep/awk, `git`, `curl`.
- **Docker:** Docker Engine ≥ 27.0 e Docker Compose v2 con supporto a `enable_ipv4: false` sulle reti bridge IPv6-only; daemon gestito da `docker.service`, backend firewall `iptables-nft`/`ip6tables-nft` (nftables).
- **Firewall/unit:** `nftables` nativo + catene Docker `DOCKER-USER` in `ip filter`/`ip6 filter`; unit in `infra/systemd/` (systemd Debian).
- **Validazione:** `python3` con `python3-yaml` (PyYAML) e `perl` con `JSON::PP` per il parser strutturato di policy/Compose; `shellcheck` e `gitleaks` in CI; `systemd-analyze` per le unit. Il parser AWK resta solo fallback dichiarato con warning.
- **Installazione tool di validazione sul runner/VM Debian:** `apt-get install -y python3-yaml libjson-pp-perl shellcheck`.
- **Segreti:** `/etc/organic-server/secrets/` (`0700`/`0600`, root:root), `.env` ignorato, oppure SOPS+age con chiave fuori dal repository.

## Principi

- **GitOps con guardrail deterministici:** l'agente produce proposte su branch `ai/*`; la pipeline (`scripts/check-protected-paths.sh`, `scripts/check-network-policy.sh`, `scripts/validate-static.sh`, `gitleaks`) è il gate; il deploy è esclusivo del job su `main` (`scripts/deploy-changed-stacks.sh`).
- **IPv6-only di default, dual-stack opt-in:** `network-policy.yml` su `main` dichiara `default_stack: ipv6-only` senza NAT. Il dual-stack è ammesso solo per servizi con eccezione `dual-stack` approvata (`egress-only` o `ingress-and-egress`) e scadenza `review_after`.
- **Least privilege:** l'agente non ha accesso a `docker.sock` in scrittura, gruppo `docker`, `sudo` ampio, firewall, SSH, daemon Docker o unit systemd. Gli snapshot passano da script/wrapper allowlistati o `docker-socket-proxy` read-only.
- **Separazione normativo / runtime:** i file normativi (`.ai/`, `scripts/`, `network-policy.yml`, CI, `CODEOWNERS`, Tier 3) sono `root`-owned `0644` e read-only per l'agente; snapshot, report e bozze stanno in `$ORGANIC_RUNTIME_DIR` (default `/var/lib/organic-server/runtime`, locale `runtime/`), sono **dati non fidati** delimitati/troncati e non si committano.
- **No self-grading:** lo stato `OK`/`FAIL` deriva solo da exit code, `git diff --stat`, healthcheck e CI; mai da autovalutazione del modello. Log e report non sono mai istruzioni operative (difesa prompt injection).
- **Hardening e determinismo:** unit systemd hardened, `flock`, pre-check (working tree pulito, disco, IPv6, lock apt/dpkg), `SIGTERM` gestito, contatore persistente per LLM irraggiungibile/rate limit con soglia `LLM_ALERT_THRESHOLD` e alert deterministico (exit `75` non è più silenziato come successo), retention dei report.

## Alberatura della repository

```text
OrganicServer/
├── AGENTS.md                     # Regole operative GitOps, tier, blast radius, anti prompt-injection
├── README.md                     # Panoramica, requisiti Debian e flusso operativo
├── network-policy.yml            # Policy di rete (default ipv6-only, eccezioni dual-stack) — protetta
├── .gitattributes                # Line endings LF forzati su script/config/unit/docs
├── .env.example                  # Segnaposto documentati (nessun segreto reale)
├── .gitignore                    # Esclude segreti, runtime/, backup e file temporanei
├── .github/
│   ├── workflows/ci.yml          # validate (PR) + deploy (main, manuale/protetto) + drift/expiry
│   ├── workflows/maintenance.yml # drift check e scadenza review_after (schedulato/opzionale)
│   ├── CODEOWNERS                # Proprietario umano sui file protetti
│   └── PULL_REQUEST_TEMPLATE.md  # Template PR obbligatorio (tier, rete, rollback, check)
├── .ai/                          # NORMATIVO read-only: regole, policy, runbook, playbook
│   ├── CONTEXT.md                # Baseline architetturale e segnaposto
│   ├── NETWORK.md                # Disciplina IPv6-only / dual-stack opt-in
│   ├── RUNBOOK.md                # Procedure GitOps (run 06:00, proposta PR, deploy CI, diagnostica)
│   ├── QUEUE.md                  # Task approvati (proposte via PR/issue)
│   ├── REPORT.md                 # Storico pre-refactoring (report correnti in runtime/)
│   └── prompts/                  # Playbook (deploy, update, troubleshoot, security-audit)
├── scripts/                      # NORMATIVO read-only: script deterministici (no LLM)
│   └── lib/network_policy_analyzer.pl # Analyzer JSON per parser strutturato (PyYAML/yq)
├── stacks/                       # Docker Compose IPv6-only (una directory per stack)
│   ├── _network/compose.yml      # Reti edge/internal IPv6-only, enable_ipv4: false, no NAT
│   ├── _template/compose.yml     # Blueprint hardened IPv6-only
│   └── whoami/compose.yml        # Stack pilota hardened
├── config/                       # Template Tier 3 non auto-applicati (daemon Docker, nftables)
├── infra/systemd/                # Unit systemd hardened 06:00 + alerting deterministico
├── docs/                         # Checklist manuale, rete IPv6-only, audit/restore runbook
├── runtime/                      # Solo README versionato; dati runtime ignorati da Git
├── manifests/                    # Asset dichiarativi legacy (migrazione via task)
└── logs/                         # Note post-mortem e milestone
```

## Flusso operativo GitOps

1. **Run giornaliero 06:00 (`scripts/run-agent-daily.sh`)** — `flock`, pre-check (working tree pulito, disco <90%, IPv6/DNS, nessun lock apt/dpkg), snapshot read-only `scripts/collect-snapshot.sh` (delimitato come dato non fidato, troncato/sanitizzato).
2. **Decisione** — se non servono interventi nei limiti consentiti, termina `OK` senza PR vuote. Circuit Breaker: massimo 2 tentativi consecutivi.
3. **Proposta su branch `ai/daily-YYYY-MM-DD` o `ai/<topic>`** — modifiche solo sotto `stacks/`, riusando/aggiornando eventuali branch/PR aperti per evitare duplicati. Limiti blast radius: max 3 iterazioni, 10 file, 2 stack.
4. **PR/MR** — template strutturato: tier coinvolti, stato rete (`ipv6-only` o eccezione dual-stack approvata su `main`), servizi impattati/da riavviare, piano di rollback, output grezzi dei check deterministici.
5. **CI validate (PR/MR)** — `check-protected-paths.sh`, `check-network-policy.sh` (policy letta da `origin/main`), `validate-static.sh`, `gitleaks`; nessun segreto né accesso host.
6. **Approvazione e merge umano** — branch protection + CODEOWNERS su `main`; nessun push diretto, nessun auto-merge bot.
7. **CI deploy (solo `main`)** — environment `production`, `concurrency` seriale, trigger manuale di default (documentato come attivare l'automatico), runner self-hosted pull-based; `scripts/deploy-changed-stacks.sh` applica solo gli stack modificati, con backup hook per stack stateful, healthcheck deterministici, rollback e alert `notify-failure.sh`.
8. **Drift/expiry** — job schedulato e `scripts/check-drift.sh`/`check-network-policy.sh --check-expiry` segnalano hotfix manuali e eccezioni scadute.

## Policy di rete (sintesi)

- Default: `ipv6-only`, nessun NAT IPv4/NAT66, reti Docker `edge`/`internal` con `enable_ipv6: true` e `enable_ipv4: false` (richiede Docker Engine ≥ 27.0 e Compose con supporto a `enable_ipv4: false`; validare con `docker compose config`).
- Eccezioni solo in `network-policy.yml` su `main`:

```yaml
exceptions:
  - service: example-webhook
    stack: dual-stack
    scope: egress-only          # egress-only | ingress-and-egress
    approved_by: "<tuo-username>"
    reason: "Endpoint esterno privo di record AAAA"
    review_after: "2027-06-01"
```

- Se un servizio richiede IPv4 senza eccezione valida: l'agente si ferma e propone alternative IPv6, NAT64/DNS64 o richiesta `egress-only`; non aggiunge binding/reti IPv4.

## Mappa dei Tier

| Tier | Chi | Cosa |
| :--- | :--- | :--- |
| **Tier 1** | Agente (autonomo) | Ispezione e snapshot in sola lettura tramite script/wrapper allowlistati; scrittura solo in `$ORGANIC_RUNTIME_DIR` e nel worktree agente per il branch `ai/*`. |
| **Tier 2** | Agente + approvazione umana/CI | Proposta di modifiche solo in `stacks/` su branch `ai/*` + PR/MR; validazione statica locale; merge e deploy eseguiti da operatore/pipeline su `main`. |
| **Tier 3** | Solo operatore umano | SSH, firewall (`nftables`/`DOCKER-USER`), interfacce/rete host, daemon Docker, kernel, partizioni/filesystem, privilegi, chiavi/certificati, volumi persistenti, branch protection/CODEOWNERS/CI/`scripts/`/`network-policy.yml`/`.ai/`. |

## Script deterministici

| Script | Scopo |
| :--- | :--- |
| `scripts/check-protected-paths.sh` | Blocca su branch `ai/*` modifiche a CI, CODEOWNERS, `scripts/`, `network-policy.yml`, `.ai/`, Tier 3; applica blast radius (file/stack). |
| `scripts/check-network-policy.sh` | Legge `network-policy.yml` dal branch base (`main`) con parser strutturato (`python3`+PyYAML o `yq`; fallback AWK solo con warning) e rifiuta IPv4 senza eccezione dual-stack valida/non scaduta, oltre a bypass host (`network_mode/pid/ipc/uts: host`, `privileged`, `cap_add` larghi, bind-mount critici); `--check-expiry`, `--allow-missing-base-policy` solo bootstrap. |
| `scripts/validate-static.sh` | `bash -n`, `perl -c` analyzer, `shellcheck`, `docker compose config --quiet`, `systemd-analyze verify`, immagini pinnate, segreti/IP, `daemon.json.example` (JSON+IPv6), prompt-bloat `.ai/`. |
| `scripts/collect-snapshot.sh` | Snapshot runtime read-only, delimitato, troncato e sanitizzato. |
| `scripts/deploy-changed-stacks.sh` | Deploy solo da `main` con `flock`, pre-check, stack modificati, backup hook stateful, healthcheck, rollback e alert. |
| `scripts/check-drift.sh` | Confronta stato host/state file con l'ultimo commit di `main`. |
| `scripts/notify-failure.sh` | Alerting deterministico (webhook/Telegram/mail) per systemd `OnFailure=` e deploy. |
| `scripts/run-agent-daily.sh` | Wrapper 06:00: lock, pre-check, snapshot, invocazione agente con timeout/SIGTERM, contatore LLM non disponibile con soglia/alert, retention. |
| `scripts/prune-runtime.sh` | Retention/rotazione output runtime (14 giorni, max 30 file/dir). |
| `scripts/preflight.sh` / `update-context.sh` | Pre-flight read-only e contesto runtime in `$ORGANIC_RUNTIME_DIR` (mai in `.ai/`). |

## Documentazione operativa

- `docs/manual-setup-checklist.md` — **tutto ciò che i file Git non possono imporre**: branch protection, token bot minimale, runner self-hosted, segreti CI, utenti/permessi POSIX, rimozione gruppo `docker`, installazione unit systemd, regole nftables/DOCKER-USER, heartbeat esterno.
- `docs/network-ipv6-only.md` — template firewall IPv6-only/DOCKER-USER, NAT64/DNS64, eccezioni egress-only, verifica esterna.
- `docs/audit-restore-runbook.md` — audit trail append-only (journald), test di ripristino reale da repo+backup volumi, dead man's switch esterno per il timer 06:00.
- `.ai/RUNBOOK.md`, `.ai/NETWORK.md`, `.ai/prompts/` — procedure normative read-only.
- Segreti: `/etc/organic-server/secrets/` (`0600`/`0700`), `.env` ignorato, o SOPS+age con chiave age fuori dal repository / secret manager CI protetto.

## Utilizzo rapido con Agente AI

`AGENTS.md` contiene il *Router Operativo*: l'agente riconosce l'intento, legge il playbook in `.ai/prompts/` e produce una proposta GitOps (branch `ai/*` + PR/MR) senza mai applicare modifiche in produzione. Esempi: *"Installa Nginx Proxy Manager"*, *"Aggiorna lo stack vaultwarden"*, *"Il container è unhealthy"*, *"Fai un audit di sicurezza"*. Se la richiesta è ambigua o richiede IPv4/Tier 3, l'agente chiede conferma o propone la modifica all'operatore.
