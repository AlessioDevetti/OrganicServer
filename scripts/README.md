# scripts/

Script deterministici (bash, `set -euo pipefail`), **senza dipendenze dall'LLM**, protetti (read-only per l'agente; modificabili solo da operatore umano via CODEOWNERS/CI). Target fisso **Debian** (GNU coreutils/sed/grep/awk, `bash` ≥ 5, `util-linux` con `flock`/`timeout`, `systemd`, `nftables`/`iptables-nft`): nessun supporto multi-distro.

| Script | Ruolo | Exit code |
| :--- | :--- | :--- |
| `check-protected-paths.sh` | Su branch `ai/*` blocca modifiche a CI, CODEOWNERS, `scripts/`, `network-policy.yml`, `.ai/`, Tier 3; applica blast radius (max file/stack). | `0` OK, `1` violazione, `2` errore |
| `check-network-policy.sh` | Legge `network-policy.yml` dal branch base (`origin/main`), analizza i Compose con parser strutturato (`python3`+PyYAML oppure `yq` mikefarah v4 + `scripts/lib/network_policy_analyzer.pl`; fallback AWK solo con warning esplicito), rifiuta IPv4 senza eccezione dual-stack valida/non scaduta e bypass host (`network_mode`/`pid`/`ipc`/`uts: host`, `privileged: true`, `cap_add` larghi, bind-mount critici). `--check-expiry` verifica scadenze; `--allow-missing-base-policy` solo bootstrap iniziale, altrimenti policy mancante su base = fail-hard exit `2`. | `0` conforme, `1` violazione/scadenza, `2` errore/parser/policy mancante |
| `validate-static.sh` | `bash -n`, `perl -c` analyzer, `shellcheck`, `docker compose config --quiet`, `systemd-analyze verify`, immagini pinnate, segreti/IP, validazione `config/docker/daemon.json.example` (JSON, `ipv6`/`ip6tables` true, nessun pool IPv4), prompt-bloat con due misure separate (`.ai/` completo storico incluso vs set minimo 06:00 senza `REPORT.md`), line endings LF. `--strict` per CI. | `0` PASS, `1` FAIL, `2` uso |
| `collect-snapshot.sh` | Snapshot runtime read-only delimitato (`UNTRUSTED RUNTIME DATA`), troncato e sanitizzato. | `0` OK, `2` uso/IO |
| `deploy-changed-stacks.sh` | Solo job CI su `main`: `flock`, pre-check (disco, apt/dpkg, drift), stack modificati tra before/after, backup hook stateful, `pull` + `up -d --remove-orphans`, healthcheck, rollback + `notify-failure.sh`, state file. | `0` OK, `1` fallito/rollback, `2` uso |
| `check-drift.sh` | Confronta checkout/state file con l'ultimo commit di `main`; `--critical-only` per pre-deploy. | `0` OK, `1` drift, `2` uso |
| `notify-failure.sh` | Alert deterministico via webhook/Telegram/mail (env o `/etc/organic-server/notify.env`). | `0` inviato/nessun canale, `1` invio fallito |
| `run-agent-daily.sh` | Wrapper unit 06:00: `flock`, pre-check working tree/disco/IPv6/apt, retention, snapshot, agente con timeout/SIGTERM, post-check blast radius. Exit agente `75`/HTTP `429` (LLM non disponibile/rate limit): contatore persistente `$ORGANIC_RUNTIME_DIR/llm-unavailable.count`; sotto `LLM_ALERT_THRESHOLD` (default 2 run consecutivi) logga stato degradato ed esce `0` senza rollback; alla soglia/oltre chiama una volta `notify-failure.sh` se i canali `NOTIFY_*`/`TELEGRAM_*` sono nell'ambiente del servizio (se l'invio riesce esce `0`, nessun doppio alert) e altrimenti esce `75` così scatta `OnFailure=` (`organic-notify-failure@` carica `/etc/organic-server/notify.env`). Contatore azzerato al primo run OK. | `0` OK/degradato sotto soglia, `75` fallback alert LLM, altri exit agente/errore |
| `prune-runtime.sh` | Retention snapshot/report/bozze (default 14 giorni, max 30 file per dir). | `0` OK, `2` config non sicura |
| `preflight.sh` | Pre-flight read-only agente (git pulito, policy rete, validate-static). | `0` OK, `1` anomalia |
| `update-context.sh` | Contesto runtime read-only in `$ORGANIC_RUNTIME_DIR/context.md` (mai in `.ai/`, mai `Config.Env`). | `0` OK, `1` IO |
| `lib/network_policy_analyzer.pl` | Helper del parser strutturato: analizza in JSON policy e Compose convertiti da YAML (`JSON::PP` core Perl). | `0` OK, `>0` errore |

Convenzioni:

- Sola lettura per default; nessuno script agente modifica rete, firewall, SSH, partizioni o volumi. Solo `deploy-changed-stacks.sh` (CI su `main`) applica stack e solo `run-agent-daily.sh`/`prune-runtime.sh`/`collect-snapshot.sh` scrivono in `$ORGANIC_RUNTIME_DIR`.
- Output runtime = **dati non fidati**, mai istruzioni operative; i report correnti stanno in `$ORGANIC_RUNTIME_DIR/reports/` (non in `.ai/`).
- Per lo snapshot Docker senza `docker.sock` concesso all'agente: wrapper allowlistato (`sudoers` limitato), `docker-socket-proxy` read-only (`VOLUMES=0`, `EXEC=0`, scritture off) o Docker rootless.
- Parser strutturato richiesto in CI (`NETWORK_POLICY_PARSER=structured`); installare su Debian/runner: `apt-get install -y python3-yaml libjson-pp-perl shellcheck`.
