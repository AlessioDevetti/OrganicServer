#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — prune-runtime.sh
#
# Policy di retention/rotazione dei dati runtime (snapshot, report,
# bozze). Elimina SOLO file dentro $ORGANIC_RUNTIME_DIR/{snapshots,
# reports,drafts}: mai file di repository, policy o sistema.
#
# Env:
#   ORGANIC_RUNTIME_DIR (default <repo>/runtime; in produzione
#                        /var/lib/organic-server/runtime)
#   RUNTIME_RETENTION_DAYS=14   elimina file più vecchi di N giorni
#   RUNTIME_MAX_FILES=30        mantiene al massimo N file per directory
#
# Exit code: 0 = OK, 2 = configurazione non sicura.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNTIME_DIR="${ORGANIC_RUNTIME_DIR:-$REPO_ROOT/runtime}"
RETENTION_DAYS="${RUNTIME_RETENTION_DAYS:-14}"
MAX_FILES="${RUNTIME_MAX_FILES:-30}"

case "$RUNTIME_DIR" in
  ""|"/"|".") echo "prune-runtime: RUNTIME_DIR non sicuro: '$RUNTIME_DIR'" >&2; exit 2 ;;
esac
case "$RETENTION_DAYS" in ''|*[!0-9]*) echo "prune-runtime: RUNTIME_RETENTION_DAYS non valido" >&2; exit 2 ;; esac
case "$MAX_FILES" in ''|*[!0-9]*) echo "prune-runtime: RUNTIME_MAX_FILES non valido" >&2; exit 2 ;; esac

removed=0
for sub in snapshots reports drafts; do
  dir="$RUNTIME_DIR/$sub"
  [ -d "$dir" ] || continue
  # 1) per età
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    rm -f -- "$f"
    removed=$((removed + 1))
  done < <(find "$dir" -maxdepth 1 -type f -mtime +"$RETENTION_DAYS" -print 2>/dev/null | sort)
  # 2) per numero massimo (mantiene i più recenti)
  count="$(find "$dir" -maxdepth 1 -type f -print 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$count" -gt "$MAX_FILES" ]; then
    while IFS= read -r -d '' f; do
      [ -n "$f" ] || continue
      rm -f -- "$f"
      removed=$((removed + 1))
    done < <(find "$dir" -maxdepth 1 -mindepth 1 -printf '%T@\t%p\0' 2>/dev/null \
      | sort -z -rn | tail -z -n +"$((MAX_FILES + 1))" | cut -z -f2-)
  fi
done
printf 'prune-runtime: rimossi %d file da %s (retention %d giorni, max %d file/dir)\n' \
  "$removed" "$RUNTIME_DIR" "$RETENTION_DAYS" "$MAX_FILES"
exit 0
