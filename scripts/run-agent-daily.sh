#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — run-agent-daily.sh
#
# Wrapper deterministico del run giornaliero 06:00 (unit organic-agent.service).
# Non concede privilegi all'agente: esegue pre-check, snapshot read-only,
# invoca l'agente confinato nel proprio worktree e applica la retention.
#
# Sequenza:
#   lock flock -> working tree pulito -> spazio disco -> lock apt/dpkg
#   -> connettività IPv6/DNS -> retention -> snapshot read-only
#   -> invocazione agente (timeout, SIGTERM inoltrato) -> post-check
#   blast radius locale -> retention/heartbeat runtime.
#
# Codice di uscita dedicato:
#   75 = API LLM irraggiungibile / rate limit (systemd: SuccessExitStatus=75).
#        Nessuna modifica allo stato Git né rollback vengono eseguiti.
#
# Env principali (da /etc/organic-server/agent.env, root 0600):
#   ORGANIC_RUNTIME_DIR=/var/lib/organic-server/runtime
#   ORGANIC_AGENT_WORKDIR=/var/lib/organic-server/agent-work
#   ORGANIC_AGENT_CMD="opencode run ..."
#   AGENT_TIMEOUT=900
#   ORGANIC_MAX_CHANGED_FILES=10  ORGANIC_MAX_STACKS=2
#   ORGANIC_MAX_ITERATIONS=3
#   IPV6_PROBE_HOST (opzionale, es. hostname documentale o reale configurato)
#
# Exit code: 0 oppure codice agente; 75 LLM non disponibile; 1 precheck/errore.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

RUNTIME_DIR="${ORGANIC_RUNTIME_DIR:-$REPO_ROOT/runtime}"
AGENT_WORKDIR="${ORGANIC_AGENT_WORKDIR:-/var/lib/organic-server/agent-work}"
AGENT_TIMEOUT="${AGENT_TIMEOUT:-900}"
MAX_CHANGED_FILES="${ORGANIC_MAX_CHANGED_FILES:-10}"
MAX_STACKS="${ORGANIC_MAX_STACKS:-2}"
MAX_ITERATIONS="${ORGANIC_MAX_ITERATIONS:-3}"
MIN_FREE_MB="${MIN_FREE_MB:-1024}"
MAX_DISK_USED_PCT="${MAX_DISK_USED_PCT:-90}"
LOCK_FILE="${AGENT_LOCK_FILE:-$RUNTIME_DIR/agent.lock}"
LLM_UNAVAILABLE_CODE=75

log() { printf '[agent-daily] %s\n' "$*"; }
die() { printf '[agent-daily] ERROR: %s\n' "$*" >&2; exit 1; }

mkdir -p "$RUNTIME_DIR/snapshots" "$RUNTIME_DIR/reports" "$RUNTIME_DIR/drafts"
printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RUNTIME_DIR/last-invocation-utc.tmp" \
  && mv "$RUNTIME_DIR/last-invocation-utc.tmp" "$RUNTIME_DIR/last-invocation-utc"

# --- Lock esclusivo --------------------------------------------------
command -v flock >/dev/null 2>&1 || die "flock assente"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "un'altra esecuzione è già in corso (lock $LOCK_FILE): esco senza errore"
  exit 0
fi
log "lock acquisito: $LOCK_FILE"

# --- Gestione SIGTERM ------------------------------------------------
TERM_RECEIVED=0
child_pid=""
on_term() {
  TERM_RECEIVED=1
  log "SIGTERM/SIGINT ricevuto: inoltro al processo agente"
  if [ -n "$child_pid" ]; then
    kill -TERM "$child_pid" 2>/dev/null || true
  fi
}
trap on_term TERM INT HUP

# --- Pre-check: working tree agente pulito ---------------------------
if [ ! -d "$AGENT_WORKDIR" ]; then
  die "workdir agente assente: $AGENT_WORKDIR (vedi docs/manual-setup-checklist.md)"
fi
if [ -d "$AGENT_WORKDIR/.git" ] || [ -f "$AGENT_WORKDIR/.git" ]; then
  if [ -n "$(git -C "$AGENT_WORKDIR" status --porcelain --untracked-files=all 2>/dev/null || true)" ]; then
    die "workdir agente non pulito: $AGENT_WORKDIR"
  fi
else
  die "workdir agente non è un repository Git: $AGENT_WORKDIR"
fi
log "working tree agente pulito"

# --- Pre-check: spazio disco ----------------------------------------
for target in / /var/lib/docker; do
  [ -e "$target" ] || continue
  read -r avail_kb used_pct < <(df -Pk "$target" | awk 'NR==2 {gsub(/%/,"",$5); print $4, $5}')
  avail_kb="${avail_kb:-0}"; used_pct="${used_pct:-0}"
  [ "$avail_kb" -ge $((MIN_FREE_MB * 1024)) ] || die "spazio disco insufficiente su $target"
  [ "$used_pct" -lt "$MAX_DISK_USED_PCT" ] || die "spazio disco oltre ${MAX_DISK_USED_PCT}% su $target"
done
log "spazio disco OK"

# --- Pre-check: lock apt/dpkg ---------------------------------------
for f in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock; do
  [ -e "$f" ] || continue
  if command -v fuser >/dev/null 2>&1; then
    if fuser "$f" >/dev/null 2>&1; then die "lock apt/dpkg attivo: $f"; fi
  elif command -v lsof >/dev/null 2>&1; then
    if lsof "$f" >/dev/null 2>&1; then die "lock apt/dpkg attivo: $f"; fi
  fi
done
if ! command -v fuser >/dev/null 2>&1 && ! command -v lsof >/dev/null 2>&1; then
  if pgrep -x 'apt|apt-get|dpkg' >/dev/null 2>&1; then die "processo apt/dpkg in esecuzione"; fi
fi
log "nessun lock apt/dpkg attivo"

# --- Pre-check: connettività IPv6 e DNS ------------------------------
if ! command -v ip >/dev/null 2>&1 || [ -z "$(ip -6 route show default 2>/dev/null || true)" ]; then
  die "nessuna default route IPv6: run interrotto (nessuna modifica di rete autorizzata)"
fi
if command -v getent >/dev/null 2>&1; then
  if ! getent ahostsv6 example.com >/dev/null 2>&1; then
    die "risoluzione DNS AAAA fallita (example.com): run interrotto"
  fi
fi
if [ -n "${IPV6_PROBE_HOST:-}" ] && command -v ping >/dev/null 2>&1; then
  if ! ping -6 -c 1 -W 2 "$IPV6_PROBE_HOST" >/dev/null 2>&1; then
    die "ping IPv6 verso IPV6_PROBE_HOST fallito"
  fi
fi
log "connettività IPv6/DNS OK"

# --- Retention e snapshot read-only ----------------------------------
if [ -x "$REPO_ROOT/scripts/prune-runtime.sh" ]; then
  ORGANIC_RUNTIME_DIR="$RUNTIME_DIR" "$REPO_ROOT/scripts/prune-runtime.sh" || true
fi
SNAPSHOT_FILE=""
if [ -x "$REPO_ROOT/scripts/collect-snapshot.sh" ]; then
  snap_out="$(ORGANIC_RUNTIME_DIR="$RUNTIME_DIR" "$REPO_ROOT/scripts/collect-snapshot.sh")"
  SNAPSHOT_FILE="$(printf '%s\n' "$snap_out" | sed -n 's/^collect-snapshot: snapshot scritto in //p' | tail -n 1)"
  log "snapshot: ${SNAPSHOT_FILE:-non prodotto}"
else
  log "WARN: collect-snapshot.sh assente/non eseguibile"
fi
export ORGANIC_RUNTIME_DIR="$RUNTIME_DIR"
export ORGANIC_SNAPSHOT_FILE="$SNAPSHOT_FILE"
export ORGANIC_MAX_ITERATIONS="$MAX_ITERATIONS"
export ORGANIC_MAX_CHANGED_FILES="$MAX_CHANGED_FILES"
export ORGANIC_MAX_STACKS="$MAX_STACKS"

# --- Invocazione agente ----------------------------------------------
AGENT_CMD="${ORGANIC_AGENT_CMD:-opencode run}"
if ! command -v "${AGENT_CMD%% *}" >/dev/null 2>&1; then
  log "comando agente non trovato: ${AGENT_CMD%% *}"
  exit 75
fi

log "avvio agente (timeout ${AGENT_TIMEOUT}s, max ${MAX_ITERATIONS} iterazioni, max ${MAX_CHANGED_FILES} file / ${MAX_STACKS} stack)"
(
  cd "$AGENT_WORKDIR"
  exec timeout --signal=TERM --kill-after=30 "$AGENT_TIMEOUT" bash -c "$AGENT_CMD"
) &
child_pid=$!

rc=0
if wait "$child_pid"; then
  rc=0
else
  rc=$?
fi
child_pid=""

if [ "$TERM_RECEIVED" -eq 1 ]; then
  log "run interrotto da segnale"
  exit 143
fi

if [ "$rc" -eq "$LLM_UNAVAILABLE_CODE" ] || [ "$rc" -eq 429 ]; then
  log "API LLM irraggiungibile o rate limit (exit $rc -> $LLM_UNAVAILABLE_CODE): nessuna modifica di stato/rollback"
  exit "$LLM_UNAVAILABLE_CODE"
fi

if [ "$rc" -eq 124 ]; then
  log "agente terminato per timeout (${AGENT_TIMEOUT}s)"
  exit 124
fi
if [ "$rc" -ne 0 ]; then
  log "agente terminato con exit $rc"
  exit "$rc"
fi

# --- Post-check locale blast radius (la CI resta il gate autorevole) --
branch="$(git -C "$AGENT_WORKDIR" branch --show-current 2>/dev/null || true)"
if printf '%s' "$branch" | grep -Eq '^ai/'; then
  base_ref="$(git -C "$AGENT_WORKDIR" rev-parse --verify --quiet origin/main 2>/dev/null || echo main)"
  changed="$(git -C "$AGENT_WORKDIR" diff --name-only "$base_ref"...HEAD 2>/dev/null || true)"
  file_count="$(printf '%s\n' "$changed" | sed '/^$/d' | wc -l | tr -d ' ')"
  stack_count="$(printf '%s\n' "$changed" | sed -n 's#^stacks/\([^/]*\)/.*#\1#p' | grep -v '^_' | sort -u | sed '/^$/d' | wc -l | tr -d ' ')"
  if [ "$file_count" -gt "$MAX_CHANGED_FILES" ] || [ "$stack_count" -gt "$MAX_STACKS" ]; then
    die "blast radius locale superato: $file_count file, $stack_count stack (limiti $MAX_CHANGED_FILES / $MAX_STACKS)"
  fi
  log "blast radius locale OK: $file_count file, $stack_count stack"
fi

# --- Heartbeat e retention finale ------------------------------------
printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RUNTIME_DIR/last-success-utc.tmp" \
  && mv "$RUNTIME_DIR/last-success-utc.tmp" "$RUNTIME_DIR/last-success-utc"
if [ -x "$REPO_ROOT/scripts/prune-runtime.sh" ]; then
  ORGANIC_RUNTIME_DIR="$RUNTIME_DIR" "$REPO_ROOT/scripts/prune-runtime.sh" || true
fi
log "run completato"
exit 0
