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
# LLM non disponibile / rate limit (exit agente 75 o HTTP 429):
#   contatore persistente in $ORGANIC_RUNTIME_DIR/llm-unavailable.count.
#   - sotto soglia LLM_ALERT_THRESHOLD (default 2 run consecutivi):
#     stato degradato loggato, exit 0, nessun rollback/alert;
#   - alla soglia e oltre: chiama notify-failure.sh una volta se i canali
#     sono presenti nell'ambiente del servizio; se l'invio riesce esce 0
#     (nessun doppio alert), altrimenti (o se i canali sono solo in
#     /etc/organic-server/notify.env caricato dalla unit di alert) esce 75
#     così scatta OnFailure= di systemd. Il contatore viene azzerato al
#     primo run OK.
#
# Env principali (da /etc/organic-server/agent.env, root 0600):
#   ORGANIC_RUNTIME_DIR=/var/lib/organic-server/runtime
#   ORGANIC_AGENT_WORKDIR=/var/lib/organic-server/agent-work
#   ORGANIC_AGENT_CMD="opencode run ..."
#   AGENT_TIMEOUT=900
#   LLM_ALERT_THRESHOLD=2
#   ORGANIC_MAX_CHANGED_FILES=10  ORGANIC_MAX_STACKS=2
#   ORGANIC_MAX_ITERATIONS=3
#   IPV6_PROBE_HOST (opzionale, es. hostname documentale o reale configurato)
#
# Exit code: 0 (OK o degradato sotto soglia); 75 solo fallback alert LLM;
#            altro codice agente o 1 precheck/errore.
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
LLM_ALERT_THRESHOLD="${LLM_ALERT_THRESHOLD:-2}"
case "$LLM_ALERT_THRESHOLD" in ''|*[!0-9]*|0) LLM_ALERT_THRESHOLD=2 ;; esac
LLM_COUNTER_FILE="$RUNTIME_DIR/llm-unavailable.count"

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
# Invocata indirettamente via trap.
# shellcheck disable=SC2329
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
# Contesto del run giornaliero: AGENTS.md + .ai/{CONTEXT,NETWORK,QUEUE,RUNBOOK}.md
# + .ai/prompts/*.md (esclusi onboarding.md e playbook una-tantum) +
# network-policy.yml. Esclusi esplicitamente dal contesto del run 06.00:
# .ai/REPORT.md (storico) e .ai/prompts/onboarding.md (onboarding locale).
export ORGANIC_AI_CONTEXT_EXCLUDES=".ai/REPORT.md,.ai/prompts/onboarding.md"

# --- Gestione LLM non disponibile / rate limit -----------------------
handle_llm_unavailable() {
  local reason="$1" count=0 notify_rc=0
  if [ -f "$LLM_COUNTER_FILE" ]; then
    count="$(tr -d '[:space:]' < "$LLM_COUNTER_FILE" 2>/dev/null || echo 0)"
  fi
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  count=$((count + 1))
  printf '%s\n' "$count" > "$LLM_COUNTER_FILE.tmp" && mv "$LLM_COUNTER_FILE.tmp" "$LLM_COUNTER_FILE"
  if [ "$count" -lt "$LLM_ALERT_THRESHOLD" ]; then
    log "LLM non disponibile ($reason): run degradato $count/$LLM_ALERT_THRESHOLD consecutivi; nessun alert/rollback"
    return 0
  fi
  log "LLM non disponibile ($reason): $count run consecutivi >= soglia $LLM_ALERT_THRESHOLD; invio alert deterministico"
  if [ -n "${NOTIFY_WEBHOOK_URL:-}${TELEGRAM_BOT_TOKEN:-}${NOTIFY_MAIL_TO:-}" ] && [ -x "$REPO_ROOT/scripts/notify-failure.sh" ]; then
    "$REPO_ROOT/scripts/notify-failure.sh" --source "agent-llm" \
      --message "LLM API non disponibile/rate limit per $count run consecutivi ($reason); unit organic-agent.service" || notify_rc=$?
  else
    # I canali sono normalmente in /etc/organic-server/notify.env (root 0600),
    # caricato dalla unit organic-notify-failure@: non li esponiamo all'agente.
    log "canali notifica non presenti nell'ambiente del servizio o notify-failure.sh assente: delego a OnFailure="
    notify_rc=1
  fi
  if [ "$notify_rc" -eq 0 ]; then
    log "alert gestito via notify-failure.sh; exit 0 per evitare doppio alert OnFailure"
    return 0
  fi
  log "alert delegato a OnFailure= (exit 75)"
  return 75
}

reset_llm_counter() {
  printf '0\n' > "$LLM_COUNTER_FILE.tmp" && mv "$LLM_COUNTER_FILE.tmp" "$LLM_COUNTER_FILE"
}

# --- Invocazione agente ----------------------------------------------
AGENT_CMD="${ORGANIC_AGENT_CMD:-opencode run}"
if ! command -v "${AGENT_CMD%% *}" >/dev/null 2>&1; then
  log "comando agente non trovato: ${AGENT_CMD%% *}"
  llm_rc=0
  handle_llm_unavailable "comando agente assente" || llm_rc=$?
  exit "$llm_rc"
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
  llm_rc=0
  handle_llm_unavailable "exit agente $rc" || llm_rc=$?
  exit "$llm_rc"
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
  if git -C "$AGENT_WORKDIR" rev-parse --verify --quiet main >/dev/null 2>&1; then
    base_ref="main"
  elif git -C "$AGENT_WORKDIR" rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    base_ref="origin/main"
  else
    base_ref="main"
  fi
  changed="$(git -C "$AGENT_WORKDIR" diff --name-only "$base_ref"...HEAD 2>/dev/null || true)"
  file_count="$(printf '%s\n' "$changed" | sed '/^$/d' | wc -l | tr -d ' ')"
  stack_count="$(printf '%s\n' "$changed" | sed -n 's#^stacks/\([^/]*\)/.*#\1#p' | grep -v '^_' | sort -u | sed '/^$/d' | wc -l | tr -d ' ')"
  if [ "$file_count" -gt "$MAX_CHANGED_FILES" ] || [ "$stack_count" -gt "$MAX_STACKS" ]; then
    die "blast radius locale superato: $file_count file, $stack_count stack (limiti $MAX_CHANGED_FILES / $MAX_STACKS)"
  fi
  log "blast radius locale OK: $file_count file, $stack_count stack"
fi

# --- Heartbeat e retention finale ------------------------------------
reset_llm_counter
printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$RUNTIME_DIR/last-success-utc.tmp" \
  && mv "$RUNTIME_DIR/last-success-utc.tmp" "$RUNTIME_DIR/last-success-utc"
if [ -x "$REPO_ROOT/scripts/prune-runtime.sh" ]; then
  ORGANIC_RUNTIME_DIR="$RUNTIME_DIR" "$REPO_ROOT/scripts/prune-runtime.sh" || true
fi
log "run completato"
exit 0
