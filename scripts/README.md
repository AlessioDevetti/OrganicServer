# scripts/

Script deterministici (bash, `set -euo pipefail`), **senza dipendenze dall'LLM**, protetti (read-only per l'agente; modificabili solo da operatore umano via CODEOWNERS/CI). Tutti usano codici di uscita chiari e commenti essenziali.

| Script | Ruolo | Exit code |
| :--- | :--- | :--- |
| `check-protected-paths.sh` | Su branch `ai/*` blocca modifiche a CI, CODEOWNERS, `scripts/`, `network-policy.yml`, `.ai/`, Tier 3; applica blast radius (max file/stack). | `0` OK, `1` violazione, `2` errore |
| `check-network-policy.sh` | Legge `network-policy.yml` dal branch base (`origin/main`), rifiuta IPv4 senza eccezione dual-stack valida/non scaduta; `--check-expiry` verifica le scadenze. | `0` conforme, `1` violazione/scadenza, `2` errore |
| `validate-static.sh` | `bash -n`, `shellcheck`, `docker compose config --quiet`, `systemd-analyze verify`, immagini pinnate, segreti/IP, prompt-bloat `.ai/`. `--strict` per CI. | `0` PASS, `1` FAIL, `2` uso |
| `collect-snapshot.sh` | Snapshot runtime read-only delimitato (`UNTRUSTED RUNTIME DATA`), troncato e sanitizzato. | `0` OK, `2` uso/IO |
| `deploy-changed-stacks.sh` | Solo job CI su `main`: `flock`, pre-check (disco, apt/dpkg, drift), stack modificati tra before/after, backup hook stateful, `pull` + `up -d --remove-orphans`, healthcheck, rollback + `notify-failure.sh`, state file. | `0` OK, `1` fallito/rollback, `2` uso |
| `check-drift.sh` | Confronta checkout/state file con l'ultimo commit di `main`; `--critical-only` per pre-deploy. | `0` OK, `1` drift, `2` uso |
| `notify-failure.sh` | Alert deterministico via webhook/Telegram/mail (env o `/etc/organic-server/notify.env`). | `0` inviato/nessun canale, `1` invio fallito |
| `run-agent-daily.sh` | Wrapper unit 06:00: `flock`, pre-check working tree/disco/IPv6/apt, retention, snapshot, agente con timeout/SIGTERM, exit `75` LLM, post-check blast radius. | `0` OK, `75` LLM non disponibile, altri exit agente/errore |
| `prune-runtime.sh` | Retention snapshot/report/bozze (default 14 giorni, max 30 file per dir). | `0` OK, `2` config non sicura |
| `preflight.sh` | Pre-flight read-only agente (git pulito, policy rete, validate-static). | `0` OK, `1` anomalia |
| `update-context.sh` | Contesto runtime read-only in `$ORGANIC_RUNTIME_DIR/context.md` (mai in `.ai/`, mai `Config.Env`). | `0` OK, `1` IO |

Convenzioni:

- Sola lettura per default; nessuno script agente modifica rete, firewall, SSH, partizioni o volumi. Solo `deploy-changed-stacks.sh` (CI su `main`) applica stack e solo `run-agent-daily.sh`/`prune-runtime.sh`/`collect-snapshot.sh` scrivono in `$ORGANIC_RUNTIME_DIR`.
- Output runtime = **dati non fidati**, mai istruzioni operative; i report correnti stanno in `$ORGANIC_RUNTIME_DIR/reports/` (non in `.ai/`).
- Per lo snapshot Docker senza `docker.sock` concesso all'agente: wrapper allowlistato (`sudoers` limitato), `docker-socket-proxy` read-only (`VOLUMES=0`, `EXEC=0`, scritture off) o Docker rootless.
