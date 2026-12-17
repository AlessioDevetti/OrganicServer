#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — deploy-changed-stacks.sh
#
# ESEGUIBILE SOLO DALL'OPERATORE/PIPELINE SUL BRANCH PROTETTO DI DEFAULT (main).
# Non è uno script dell'agente AI e non va concesso all'utente agente.
# Funziona sia in locale/offline (main locale, nessun origin) sia dal job CI.
#
# Flusso deterministico:
#   1. verifica branch protetto (main) + working tree pulito
#   2. lock esclusivo con flock (nessun deploy concorrente)
#   3. pre-check: spazio disco, lock apt/dpkg, drift critico
#   4. salva before_sha come punto di rollback
#   5. identifica SOLO gli stack modificati tra before_sha e after_sha
#   6. per stack stateful (marker stacks/<stack>/.stateful) esegue
#      l'hook di backup stacks/<stack>/backup.sh PRIMA del recreate
#      (git revert NON ripristina migrazioni DB o volumi!)
#   7. docker compose pull + up -d --remove-orphans
#   8. healthcheck deterministici: stato container/health Docker e
#      endpoint opzionali in stacks/<stack>/healthchecks.txt
#      (righe: https://host/path oppure tcp://host:port)
#   9. in caso di fallimento: rollback file allo before_sha, recreate,
#      notify-failure.sh, exit 1
#  10. successo: registra deployed_sha nello state file per check-drift.sh
#
# Modalità locale/offline (default di OrganicServer):
#   dopo il merge umano su main locale:
#   scripts/deploy-changed-stacks.sh <before_sha> HEAD
# (equivalenti: --before <sha> --after <sha>; richiede branch main pulito).
#
# Uso:
#   scripts/deploy-changed-stacks.sh [<before_sha> [<after_sha>]]
#                                    [--before <sha>] [--after <sha>]
# Env: DEFAULT_BRANCH=main, DEPLOY_LOCK_FILE, ORGANIC_STATE_FILE,
#      MIN_FREE_MB=1024, MAX_DISK_USED_PCT=90, HEALTH_TIMEOUT=90
#
# Exit code: 0 = OK/anchor, 1 = deploy fallito (rollback+alert), 2 = uso.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"
LOCK_FILE="${DEPLOY_LOCK_FILE:-/tmp/organic-deploy.lock}"
STATE_FILE="${ORGANIC_STATE_FILE:-/var/lib/organic-server/deployed-state}"
MIN_FREE_MB="${MIN_FREE_MB:-1024}"
MAX_DISK_USED_PCT="${MAX_DISK_USED_PCT:-90}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"
BEFORE=""
AFTER="${AFTER_SHA:-${GITHUB_SHA:-HEAD}}"
POSITIONAL=()

usage() { sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --before) [ "$#" -ge 2 ] || { echo "deploy: --before richiede sha" >&2; exit 2; }; BEFORE="$2"; shift 2 ;;
    --after) [ "$#" -ge 2 ] || { echo "deploy: --after richiede sha" >&2; exit 2; }; AFTER="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "deploy: argomento sconosciuto: $1" >&2; exit 2 ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done

if [ "${#POSITIONAL[@]}" -ge 1 ] && [ -z "$BEFORE" ]; then BEFORE="${POSITIONAL[0]}"; fi
if [ "${#POSITIONAL[@]}" -ge 2 ] && [ "${#POSITIONAL[@]}" -le 2 ]; then AFTER="${POSITIONAL[1]}"; fi
if [ "${#POSITIONAL[@]}" -gt 2 ]; then echo "deploy: troppi argomenti posizionali" >&2; exit 2; fi

log()  { printf '[deploy] %s\n' "$*"; }
die()  { printf '[deploy] ERROR: %s\n' "$*" >&2; exit "${2:-2}"; }

notify() {
  local source="$1" message="$2"
  if [ -x "$REPO_ROOT/scripts/notify-failure.sh" ]; then
    "$REPO_ROOT/scripts/notify-failure.sh" --source "$source" --message "$message" || true
  else
    printf '[deploy] WARN: notify-failure.sh non eseguibile\n' >&2
  fi
}

# ---------------------------------------------------------------------
# 1. Solo branch protetto di default.
# ---------------------------------------------------------------------
if [ -n "${GITHUB_REF:-}" ] && [ "$GITHUB_REF" != "refs/heads/${DEFAULT_BRANCH}" ]; then
  die "deploy consentito solo su refs/heads/${DEFAULT_BRANCH} (GITHUB_REF=$GITHUB_REF)"
fi
CURRENT_BRANCH="$(git branch --show-current 2>/dev/null || true)"
if [ -n "$CURRENT_BRANCH" ]; then
  if [ "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ]; then
    die "deploy consentito solo sul branch protetto '$DEFAULT_BRANCH' (corrente: '$CURRENT_BRANCH')"
  fi
elif [ -z "${GITHUB_ACTIONS:-}" ]; then
  die "HEAD detached fuori dal runner CI: impossibile provare branch protetto"
fi

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  die "working tree non pulito: deploy interrotto"
fi

# ---------------------------------------------------------------------
# 2. Lock esclusivo (flock).
# ---------------------------------------------------------------------
command -v flock >/dev/null 2>&1 || die "flock assente: impossibile garantire serializzazione"
mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  die "un altro deploy è in corso (lock $LOCK_FILE)" 1
fi
log "lock acquisito: $LOCK_FILE"

# ---------------------------------------------------------------------
# 3. Pre-check: spazio disco, apt/dpkg, drift critico.
# ---------------------------------------------------------------------
check_disk() {
  local target="$1" avail_kb used_pct
  [ -e "$target" ] || return 0
  read -r avail_kb used_pct < <(df -Pk "$target" | awk 'NR==2 {gsub(/%/,"",$5); print $4, $5}')
  avail_kb="${avail_kb:-0}"; used_pct="${used_pct:-0}"
  if [ "$avail_kb" -lt $((MIN_FREE_MB * 1024)) ]; then
    die "spazio disco insufficiente su $target: $((avail_kb / 1024)) MiB liberi (min ${MIN_FREE_MB} MiB)"
  fi
  if [ "$used_pct" -ge "$MAX_DISK_USED_PCT" ]; then
    die "spazio disco oltre soglia su $target: ${used_pct}% usato (max ${MAX_DISK_USED_PCT}%)"
  fi
}
check_disk /
if [ -d /var/lib/docker ]; then
  check_disk /var/lib/docker
fi
log "spazio disco OK"

check_apt_locks() {
  local f
  for f in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock; do
    [ -e "$f" ] || continue
    if command -v fuser >/dev/null 2>&1; then
      if fuser "$f" >/dev/null 2>&1; then die "lock apt/dpkg attivo: $f"; fi
    elif command -v lsof >/dev/null 2>&1; then
      if lsof "$f" >/dev/null 2>&1; then die "lock apt/dpkg attivo: $f"; fi
    fi
  done
  if ! command -v fuser >/dev/null 2>&1 && ! command -v lsof >/dev/null 2>&1; then
    if pgrep -x 'apt|apt-get|dpkg' >/dev/null 2>&1; then
      die "processo apt/dpkg in esecuzione: deploy interrotto"
    fi
  fi
}
check_apt_locks
log "nessun lock apt/dpkg attivo"

# Drift critico: modifiche locali/untracked nei path applicati.
if [ -x "$REPO_ROOT/scripts/check-drift.sh" ]; then
  if ! "$REPO_ROOT/scripts/check-drift.sh" --critical-only; then
    die "drift critico rilevato sui file applicati: deploy interrotto"
  fi
else
  if [ -n "$(git status --porcelain -- stacks config scripts network-policy.yml)" ]; then
    die "drift critico: modifiche locali nei path applicati"
  fi
fi
log "drift critico assente"

# ---------------------------------------------------------------------
# 4. Before/after e identificazione stack modificati.
# ---------------------------------------------------------------------
git cat-file -e "${AFTER}^{commit}" 2>/dev/null || die "after_sha non valido: $AFTER"
if [ -z "$BEFORE" ]; then
  BEFORE="${BEFORE_SHA:-${GITHUB_EVENT_BEFORE:-}}"
fi
if [ -z "$BEFORE" ] || ! git cat-file -e "${BEFORE}^{commit}" 2>/dev/null; then
  # Fallback deterministico: state file dell'ultimo deploy, poi AFTER^.
  if [ -f "$STATE_FILE" ]; then
    stored="$(sed -n 's/^sha=//p' "$STATE_FILE" | head -n 1)"
    if [ -n "$stored" ] && git cat-file -e "${stored}^{commit}" 2>/dev/null; then
      BEFORE="$stored"
    fi
  fi
fi
if [ -z "$BEFORE" ] || ! git cat-file -e "${BEFORE}^{commit}" 2>/dev/null; then
  if git rev-parse --verify --quiet "${AFTER}^" >/dev/null; then
    BEFORE="$(git rev-parse "${AFTER}^")"
  else
    BEFORE="$(git hash-object -t tree /dev/null)"
  fi
fi
AFTER_FULL="$(git rev-parse "$AFTER")"
BEFORE_FULL="$(git rev-parse "$BEFORE")"
log "rollback point (before): $BEFORE_FULL"
log "target (after):          $AFTER_FULL"

# Verifica che after sia sul branch protetto (antenato del ref main).
if git rev-parse --verify --quiet "$DEFAULT_BRANCH" >/dev/null; then
  if ! git merge-base --is-ancestor "$AFTER_FULL" "$DEFAULT_BRANCH"; then
    die "after_sha non appartiene al branch protetto $DEFAULT_BRANCH"
  fi
fi

mapfile -t STACKS < <(
  git diff --name-only "$BEFORE_FULL" "$AFTER_FULL" -- 'stacks/' 2>/dev/null \
    | sed -n 's#^stacks/\([^/]*\)/.*#\1#p' \
    | grep -v '^_' | sort -u || true
)

if [ "${#STACKS[@]}" -eq 0 ]; then
  log "nessuno stack modificato tra $BEFORE_FULL e $AFTER_FULL: nessuna azione"
  if mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null; then
    if {
      printf 'sha=%s\n' "$AFTER_FULL"
      printf 'deployed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      printf 'stacks=\n'
    } > "$STATE_FILE.tmp"; then
      if mv "$STATE_FILE.tmp" "$STATE_FILE"; then
        :
      else
        log "WARN: impossibile aggiornare state file $STATE_FILE"
      fi
    else
      log "WARN: impossibile aggiornare state file $STATE_FILE"
    fi
  else
    log "WARN: impossibile aggiornare state file $STATE_FILE"
  fi
  exit 0
fi

log "stack modificati: ${STACKS[*]}"
mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || die "directory state file non creabile: $(dirname "$STATE_FILE")"
[ -w "$(dirname "$STATE_FILE")" ] || die "directory state file non scrivibile: $(dirname "$STATE_FILE")"

# ---------------------------------------------------------------------
# 5. Funzioni di healthcheck deterministico.
# ---------------------------------------------------------------------
wait_health() {
  local compose="$1" stack="$2"
  local deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
  while :; do
    local bad=0 cid status health
    local -a cids=()
    mapfile -t cids < <(docker compose -f "$compose" ps -q 2>/dev/null || true)
    if [ "${#cids[@]}" -eq 0 ]; then
      log "health $stack: nessun container attivo"
      bad=1
    else
      for cid in "${cids[@]}"; do
        [ -n "$cid" ] || continue
        status="$(docker inspect --format '{{.State.Status}}' "$cid" 2>/dev/null || echo unknown)"
        health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || echo unknown)"
        log "health $stack: $(docker inspect --format '{{.Name}}' "$cid" 2>/dev/null || echo "$cid") status=$status health=$health"
        if [ "$status" != "running" ]; then bad=1; fi
        if [ "$health" = "unhealthy" ] || [ "$health" = "starting" ]; then bad=1; fi
        if [ "$status" = "exited" ] || [ "$status" = "dead" ]; then bad=1; fi
      done
    fi
    [ "$bad" -eq 0 ] && break
    if [ "$(date +%s)" -ge "$deadline" ]; then
      log "health $stack: timeout dopo ${HEALTH_TIMEOUT}s"
      return 1
    fi
    sleep 5
  done

  # Endpoint opzionali dichiarati per stack.
  local hcfile="$REPO_ROOT/stacks/$stack/healthchecks.txt"
  if [ -f "$hcfile" ]; then
    local entry
    while IFS= read -r entry; do
      entry="$(printf '%s' "$entry" | sed 's/[[:space:]]#.*$//' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
      [ -n "$entry" ] || continue
      case "$entry" in
        http://*|https://*)
          if ! curl --fail --silent --show-error --max-time 5 "$entry" >/dev/null; then
            log "health $stack: endpoint HTTP fallito: $entry"
            return 1
          fi
          ;;
        tcp://*)
          rest="${entry#tcp://}"
          host="${rest%:*}"
          port="${rest##*:}"
          if command -v nc >/dev/null 2>&1; then
            nc -z -w 5 "$host" "$port" || { log "health $stack: endpoint TCP fallito: $entry"; return 1; }
          else
            timeout 5 bash -c "exec 3<>/dev/tcp/${host}/${port}" 2>/dev/null || { log "health $stack: endpoint TCP fallito: $entry"; return 1; }
          fi
          ;;
        *)
          log "health $stack: formato healthcheck non valido: $entry"
          return 1
          ;;
      esac
    done < "$hcfile"
  fi
  log "health $stack: OK"
  return 0
}

run_backup_hook() {
  local stack="$1" dir="$REPO_ROOT/stacks/$1" ts="$2"
  if [ -f "$dir/.stateful" ]; then
    echo "WARNING: stack '$stack' marcato stateful: git revert NON ripristina migrazioni DB/volumi; serve il backup hook." >&2
    local hook="$dir/backup.sh"
    if [ -x "$hook" ]; then
      log "eseguo backup hook per $stack"
      "$hook" "$stack" "$ts" || return 1
    elif [ -n "${STATE_BACKUP_HOOK:-}" ] && [ -x "${STATE_BACKUP_HOOK}" ]; then
      "${STATE_BACKUP_HOOK}" "$stack" "$ts" || return 1
    else
      echo "ERROR: stack '$stack' stateful senza hook di backup eseguibile (stacks/$stack/backup.sh)" >&2
      return 1
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------
# 6. Rollback (solo configurazione; i volumi non vengono toccati).
# ---------------------------------------------------------------------
rollback_all() {
  local reason="$1" stack compose
  log "ROLLBACK verso $BEFORE_FULL: $reason"
  for stack in "${STACKS[@]}"; do
    compose="$REPO_ROOT/stacks/$stack/compose.yml"
    log "rollback stack: $stack"
    if git cat-file -e "${BEFORE_FULL}:stacks/${stack}/compose.yml" 2>/dev/null; then
      git checkout "$BEFORE_FULL" -- "stacks/$stack"
      docker compose -f "$compose" up -d --remove-orphans || log "WARN: rollback compose fallito per $stack"
      docker compose -f "$compose" ps || true
    else
      # Stack nuovo: rimuove i container, MAI i volumi (nessun -v).
      if [ -f "$compose" ]; then
        docker compose -f "$compose" down --remove-orphans || true
      fi
      log "nuovo stack rimosso dal runtime (volumi intatti; file Git restano nel workspace del runner)"
    fi
  done
  notify "deploy-rollback" "Deploy fallito: $reason. Rollback a $BEFORE_FULL eseguito per: ${STACKS[*]}. NOTA: git revert non ripristina migrazioni DB/volumi."
}

# ---------------------------------------------------------------------
# 7. Deploy dei soli stack modificati.
# ---------------------------------------------------------------------
TS="$(date -u +%Y%m%dT%H%M%SZ)"
DEPLOYED_STACKS=()
for stack in "${STACKS[@]}"; do
  dir="$REPO_ROOT/stacks/$stack"
  compose="$dir/compose.yml"
  if [ ! -f "$compose" ]; then
    log "stack $stack rimosso dal repository: nessun container da avviare (i volumi non vengono toccati)"
    continue
  fi
  if ! docker compose -f "$compose" config --quiet; then
    rollback_all "compose non valido per stack $stack"; exit 1
  fi
  if ! run_backup_hook "$stack" "$TS"; then
    rollback_all "backup hook fallito per stack $stack"; exit 1
  fi
  log "deploy stack: $stack"
  if ! docker compose -f "$compose" pull; then
    rollback_all "pull fallito per stack $stack"; exit 1
  fi
  if ! docker compose -f "$compose" up -d --remove-orphans; then
    rollback_all "up -d fallito per stack $stack"; exit 1
  fi
  if ! wait_health "$compose" "$stack"; then
    rollback_all "healthcheck fallito per stack $stack"; exit 1
  fi
  DEPLOYED_STACKS+=("$stack")
done

# ---------------------------------------------------------------------
# 8. Stato deploy per check-drift.sh.
# ---------------------------------------------------------------------
{
  printf 'sha=%s\n' "$AFTER_FULL"
  printf 'deployed_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'stacks=%s\n' "$(IFS=,; echo "${DEPLOYED_STACKS[*]:-}")"
} > "$STATE_FILE.tmp"
mv "$STATE_FILE.tmp" "$STATE_FILE"
log "deploy completato: sha=$AFTER_FULL stack=${DEPLOYED_STACKS[*]:-nessuno}"
exit 0
