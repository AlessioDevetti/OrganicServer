#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — preflight.sh (read-only, Tier 1)
#
# Pre-flight dell'agente: nessuna modifica allo stato, nessun accesso in
# scrittura a Docker o all'host. Architettura di default IPv6-only senza
# NAT; il dual-stack è ammesso solo con eccezione in network-policy.yml.
#
# Exit code: 0 = OK, 1 = almeno un'anomalia. Non modifica mai stato.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
FAIL=0

err()  { printf 'PREFLIGHT-FAIL: %s\n' "$*" >&2; FAIL=1; }
ok()   { printf 'preflight-ok:  %s\n' "$*"; }
warn() { printf 'preflight-warn: %s\n' "$*" >&2; }
sec()  { printf '\n== %s ==\n' "$*"; }

sec "Repository"
if [ -n "$(git status --porcelain)" ]; then
  err "working tree non pulito: $(git status --porcelain | head -n 5 | tr '\n' ' ')"
else
  ok "working tree pulito (branch: $(git branch --show-current))"
fi

sec "Policy di rete e validazione statica"
if [ -x scripts/check-network-policy.sh ]; then
  if scripts/check-network-policy.sh; then ok "network policy conforme"; else err "network policy non conforme"; fi
else
  warn "scripts/check-network-policy.sh assente"
fi
if [ -x scripts/validate-static.sh ]; then
  if scripts/validate-static.sh; then ok "validate-static"; else err "validate-static fallito"; fi
else
  warn "scripts/validate-static.sh assente"
fi

sec "Risorse host (best effort, sola lettura)"
for c in df free uptime; do
  if command -v "$c" >/dev/null 2>&1; then ok "$c disponibile"; else warn "$c assente"; fi
done

sec "Socket in ascolto (informativo, sola lettura)"
if command -v ss >/dev/null 2>&1; then
  if ss -6 -tulpn >/dev/null 2>&1; then
    ok "ss IPv6 disponibile"
  else
    warn "ss -6 non eseguibile"
  fi
  if ss -4 -tulpn >/dev/null 2>&1; then
    ok "ss IPv4 disponibile"
  else
    warn "ss -4 non eseguibile"
  fi
else
  warn "ss assente"
fi

printf '\n'
if [ "$FAIL" -ne 0 ]; then
  printf 'PREFLIGHT RESULT: FAIL (%d anomalie)\n' "$FAIL" >&2
  exit 1
fi
printf 'PREFLIGHT RESULT: OK\n'
exit 0
