#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — notify-failure.sh
#
# Script deterministico di alerting, completamente indipendente dall'LLM.
# Richiamato da systemd (OnFailure=organic-notify-failure@%n.service) e
# da deploy-changed-stacks.sh / pipeline.
#
# Canali configurabili via variabili d'ambiente o
# /etc/organic-server/notify.env (permessi 0600, mai in Git):
#   NOTIFY_WEBHOOK_URL        POST JSON {"source":"...","message":"..."}
#   TELEGRAM_BOT_TOKEN + TELEGRAM_CHAT_ID   sendMessage Telegram
#   NOTIFY_MAIL_TO            invio con mail(1) se disponibile
#
# Uso:
#   notify-failure.sh [--source <origine>] [--message <testo>]
#                     [--stdin]   legge il messaggio da stdin
# Exit code: 0 = inviato o nessun canale configurato, 1 = invio fallito.
# ======================================================================

SOURCE="unknown"
MESSAGE=""
READ_STDIN=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --source) [ "$#" -ge 2 ] || { echo "notify-failure: --source richiede un valore" >&2; exit 2; }; SOURCE="$2"; shift 2 ;;
    --message) [ "$#" -ge 2 ] || { echo "notify-failure: --message richiede un valore" >&2; exit 2; }; MESSAGE="$2"; shift 2 ;;
    --stdin) READ_STDIN=1; shift ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "notify-failure: argomento sconosciuto: $1" >&2; exit 2 ;;
  esac
done

if [ "$READ_STDIN" -eq 1 ] || [ -z "$MESSAGE" ]; then
  if [ ! -t 0 ]; then
    stdin_msg="$(cat)"
    if [ -n "$stdin_msg" ]; then MESSAGE="$stdin_msg"; fi
  fi
fi
[ -n "$MESSAGE" ] || MESSAGE="OrganicServer failure event"

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e ':a' -e 'N' -e '$!ba' -e 's/\n/\\n/g'
}

SENT=0
FAILED=0

if [ -n "${NOTIFY_WEBHOOK_URL:-}" ]; then
  if command -v curl >/dev/null 2>&1; then
    payload="{\"source\":\"$(json_escape "$SOURCE")\",\"message\":\"$(json_escape "$MESSAGE")\"}"
    if curl --fail --silent --show-error --max-time 10 \
        -H 'Content-Type: application/json' -X POST -d "$payload" "$NOTIFY_WEBHOOK_URL" >/dev/null; then
      SENT=$((SENT + 1))
    else
      echo "notify-failure: webhook fallito" >&2
      FAILED=$((FAILED + 1))
    fi
  else
    echo "notify-failure: NOTIFY_WEBHOOK_URL configurato ma curl assente" >&2
    FAILED=$((FAILED + 1))
  fi
fi

if [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_CHAT_ID:-}" ]; then
  if command -v curl >/dev/null 2>&1; then
    if curl --fail --silent --show-error --max-time 10 \
        "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
        --data-urlencode "text=[${SOURCE}] ${MESSAGE}" >/dev/null; then
      SENT=$((SENT + 1))
    else
      echo "notify-failure: invio Telegram fallito" >&2
      FAILED=$((FAILED + 1))
    fi
  else
    echo "notify-failure: Telegram configurato ma curl assente" >&2
    FAILED=$((FAILED + 1))
  fi
fi

if [ -n "${NOTIFY_MAIL_TO:-}" ]; then
  if command -v mail >/dev/null 2>&1; then
    if printf '[%s]\n%s\n' "$SOURCE" "$MESSAGE" | mail -s "OrganicServer failure: ${SOURCE}" "$NOTIFY_MAIL_TO"; then
      SENT=$((SENT + 1))
    else
      echo "notify-failure: invio mail fallito" >&2
      FAILED=$((FAILED + 1))
    fi
  else
    echo "notify-failure: NOTIFY_MAIL_TO configurato ma mail(1) assente" >&2
    FAILED=$((FAILED + 1))
  fi
fi

if [ "$SENT" -eq 0 ] && [ "$FAILED" -eq 0 ]; then
  printf 'notify-failure: nessun canale configurato; evento non inviato (%s: %s)\n' "$SOURCE" "$MESSAGE" >&2
  exit 0
fi
if [ "$FAILED" -gt 0 ]; then
  printf 'notify-failure: %d canali falliti, %d inviati\n' "$FAILED" "$SENT" >&2
  exit 1
fi
printf 'notify-failure: evento inviato su %d canali\n' "$SENT"
exit 0
