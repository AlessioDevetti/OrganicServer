#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — init-local-instance.sh
#
# Supporto leggero all'onboarding locale su Debian. Non tocca produzione,
# Docker, firewall o rete: opera solo su remote Git del repository corrente
# e, se richiesto, crea un repository Git bare locale.
#
# Sicurezza: se `origin` punta ancora al repository pubblico del template
# (default pattern: AlessioDevetti/OrganicServer) rifiuta di procedere,
# per evitare leak accidentali di dati reali dell'infrastruttura. Le azioni
# di distacco (--rename-origin-upstream / --remove-origin / --init-bare)
# sono ammesse perché rimuovono o sostituiscono il remote pubblico.
# --dry-run non modifica nulla; --allow-public-template è SOLO per test
# usa-e-getta e stampa un warning.
#
# Uso:
#   scripts/init-local-instance.sh [--dry-run] [--allow-public-template]
#       [--rename-origin-upstream | --remove-origin | --init-bare <path>]
#
# Exit code: 0 = OK, 1 = operazione fallita, 2 = sicurezza/uso.
# ======================================================================

PUBLIC_TEMPLATE_PATTERN="${PUBLIC_TEMPLATE_PATTERN:-AlessioDevetti/OrganicServer}"
DRY_RUN=0
ALLOW_PUBLIC_TEMPLATE=0
ACTION=""
BARE_PATH=""

log() { printf '[init-local] %s\n' "$*"; }
die() { printf '[init-local] ERROR: %s\n' "$*" >&2; exit 2; }

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --allow-public-template) ALLOW_PUBLIC_TEMPLATE=1; shift ;;
    --rename-origin-upstream) [ -z "$ACTION" ] || die "specificare una sola azione"; ACTION="rename"; shift ;;
    --remove-origin) [ -z "$ACTION" ] || die "specificare una sola azione"; ACTION="remove"; shift ;;
    --init-bare)
      [ "$#" -ge 2 ] || die "--init-bare richiede un path"
      [ -z "$ACTION" ] || die "specificare una sola azione"
      ACTION="bare"; BARE_PATH="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "argomento sconosciuto: $1" ;;
  esac
done

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "non è un repository Git"
REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

origin_url="$(git remote get-url origin 2>/dev/null || true)"
is_public=0
if [ -n "$origin_url" ] && printf '%s' "$origin_url" | grep -Eiq "$PUBLIC_TEMPLATE_PATTERN"; then
  is_public=1
fi

if [ "$is_public" -eq 1 ]; then
  log "ATTENZIONE: origin punta al repository pubblico del template: $origin_url"
  if [ "$DRY_RUN" -eq 0 ] && [ "$ALLOW_PUBLIC_TEMPLATE" -eq 0 ] && [ -z "$ACTION" ]; then
    cat >&2 <<'EOF'
[init-local] RIFIUTO: non scrivere dati reali con origin pubblico.
Scegliere una delle azioni di distacco (operatore):
  scripts/init-local-instance.sh --rename-origin-upstream
  scripts/init-local-instance.sh --remove-origin
  scripts/init-local-instance.sh --init-bare /var/lib/organic-server/repo.git
oppure puntare origin a un repository privato controllato.
EOF
    exit 2
  fi
  if [ "$ALLOW_PUBLIC_TEMPLATE" -eq 1 ]; then
    log "WARN: --allow-public-template attivo (solo test usa-e-getta)"
  fi
fi

if [ -z "$ACTION" ]; then
  if [ "$is_public" -eq 1 ] && [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run: verrebbe richiesto il distacco dal remote pubblico"
    exit 0
  fi
  if [ -z "$origin_url" ]; then
    log "OK: nessun remote origin configurato (repo locale/offline)"
  elif [ "$is_public" -eq 1 ]; then
    log "dry-run/allow: origin pubblico ancora presente; nessuna modifica eseguita"
  else
    log "OK: origin non punta al template pubblico ($origin_url)"
  fi
  exit 0
fi

case "$ACTION" in
  rename)
    [ -n "$origin_url" ] || die "remote origin assente"
    if git remote get-url upstream >/dev/null 2>&1; then
      die "remote upstream già esistente"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      log "dry-run: git remote rename origin upstream"
    else
      git remote rename origin upstream
      log "origin rinominato in upstream; configurare un origin locale/privato o usare --init-bare"
    fi
    ;;
  remove)
    [ -n "$origin_url" ] || die "remote origin assente"
    if [ "$DRY_RUN" -eq 1 ]; then
      log "dry-run: git remote remove origin"
    else
      git remote remove origin
      log "remote origin rimosso; il repository locale è la source of truth"
    fi
    ;;
  bare)
    [ -n "$BARE_PATH" ] || die "--init-bare richiede un path"
    if [ -e "$BARE_PATH" ] && [ -n "$(ls -A "$BARE_PATH" 2>/dev/null || true)" ]; then
      die "path bare già esistente e non vuoto: $BARE_PATH"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      log "dry-run: git init --bare $BARE_PATH e origin -> $BARE_PATH"
    else
      mkdir -p "$(dirname "$BARE_PATH")" 2>/dev/null || true
      git init --bare "$BARE_PATH" >/dev/null
      if [ -n "$origin_url" ]; then
        git remote set-url origin "$BARE_PATH"
      else
        git remote add origin "$BARE_PATH"
      fi
      log "creato repo bare locale $BARE_PATH e impostato come origin"
      log "prossimo passo (operatore): git push -u origin main"
    fi
    ;;
  *) die "azione sconosciuta" ;;
esac

log "nessuna modifica a produzione, Docker, firewall o rete"
exit 0
