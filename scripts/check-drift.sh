#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — check-drift.sh
#
# Confronta lo stato applicato sull'host (checkout /opt/organic-server e
# state file scritto da deploy-changed-stacks.sh) con l'ultimo commit di
# main, per rilevare hotfix manuali fatti fuori da Git.
#
# Uso:
#   scripts/check-drift.sh [--critical-only] [--base <ref>]
#                          [--state-file <file>]
# --critical-only: controlla solo modifiche locali/untracked nei path
#                  applicati (usato da deploy-changed-stacks.sh prima del
#                  deploy, quando lo state file è per definizione indietro).
#
# Exit code: 0 = nessun drift, 1 = drift rilevato, 2 = errore.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CRITICAL_ONLY=0
BASE=""
STATE_FILE="${ORGANIC_STATE_FILE:-/var/lib/organic-server/deployed-state}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --critical-only) CRITICAL_ONLY=1; shift ;;
    --base) [ "$#" -ge 2 ] || { echo "check-drift: --base richiede un ref" >&2; exit 2; }; BASE="$2"; shift 2 ;;
    --state-file) [ "$#" -ge 2 ] || { echo "check-drift: --state-file richiede un file" >&2; exit 2; }; STATE_FILE="$2"; shift 2 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "check-drift: argomento sconosciuto: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$BASE" ]; then
  # Offline-first: base = main locale; fallback origin/main per CI remota.
  if git rev-parse --verify --quiet main >/dev/null; then
    BASE="main"
  elif git rev-parse --verify --quiet origin/main >/dev/null; then
    BASE="origin/main"
  else
    BASE="main"
  fi
fi
if ! git rev-parse --verify --quiet "${BASE}^{commit}" >/dev/null; then
  echo "check-drift: ref base non trovata: $BASE" >&2
  exit 2
fi

DRIFT=0
report() { printf 'DRIFT: %s\n' "$*" >&2; DRIFT=$((DRIFT + 1)); }

# 1. Modifiche non committate o file non tracciati nei path applicati.
dirty="$(git status --porcelain --untracked-files=all -- stacks config scripts network-policy.yml 2>/dev/null || true)"
if [ -n "$dirty" ]; then
  report "working tree con modifiche locali/untracked nei path applicati:"
  printf '%s\n' "$dirty" >&2
fi

if [ "$CRITICAL_ONLY" -eq 1 ]; then
  if [ "$DRIFT" -gt 0 ]; then
    echo "check-drift: CRITICAL DRIFT ($DRIFT)" >&2
    exit 1
  fi
  echo "check-drift: nessun drift critico locale"
  exit 0
fi

# 2. HEAD rispetto al branch protetto di default.
if ! git diff --quiet "$BASE" HEAD -- stacks config scripts network-policy.yml 2>/dev/null; then
  report "HEAD non allineato a $BASE sui path applicati:"
  git diff --stat "$BASE" HEAD -- stacks config scripts network-policy.yml >&2 || true
fi

# 3. State file di deploy rispetto al commit di default.
if [ ! -f "$STATE_FILE" ]; then
  report "state file deploy assente: $STATE_FILE (deploy non tracciato)"
else
  deployed_sha="$(sed -n 's/^sha=//p' "$STATE_FILE" | head -n 1)"
  head_sha="$(git rev-parse "$BASE")"
  if [ -z "$deployed_sha" ]; then
    report "state file senza sha: $STATE_FILE"
  elif [ "$deployed_sha" != "$head_sha" ]; then
    report "sha deployato ($deployed_sha) diverso da $BASE ($head_sha)"
  else
    printf 'check-drift: deployed_sha=%s allineato a %s\n' "$deployed_sha" "$BASE"
  fi
fi

if [ "$DRIFT" -gt 0 ]; then
  echo "check-drift: DRIFT RILEVATO ($DRIFT)"
  exit 1
fi
echo "check-drift: OK (nessun drift rispetto a $BASE)"
exit 0
