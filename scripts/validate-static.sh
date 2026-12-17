#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — validate-static.sh
#
# Validazione statica deterministica, senza accesso alla produzione:
#   1. bash -n sugli script
#   2. shellcheck (se presente)
#   3. docker compose -f ... config --quiet (se Docker Compose presente)
#   4. systemd-analyze verify sulle unit (se presente; path/utenti Debian normalizzati)
#   5. immagini pinnate (no :latest / tag mobili / tag mancante)
#   6. scansione segreti: gitleaks (se presente) + pattern minimi
#   7. scansione IP non documentali in code/config
#   8. daemon.json.example: JSON valido, IPv6/ip6tables/ip-forward attivi, no pool IPv4
#   9. prompt-bloat: due misure separate (byte/righe/token stimati):
#      (a) intera .ai/ storico incluso; (b) set minimo caricato 06:00
#      (AGENTS.md + CONTEXT/NETWORK/QUEUE/RUNBOOK + prompts, esclusi
#      REPORT.md e onboarding.md)
#  10. line endings: nessun file tracciato con CRLF nel working tree
#  11. template pubblico: solo validate.yml attivo, nessun deploy/CODEOWNERS
#      o PULL_REQUEST_TEMPLATE attivo in .github/ (esempi in examples/ci/)
#  12. coerenza rete edge routed in stacks/_network/compose.yml e network-policy.yml
#
# Uso:
#   scripts/validate-static.sh [--strict]
#
# --strict: considera FAIL l'assenza di bash, docker compose e shellcheck
#           (usato in CI). gitleaks/systemd-analyze restano opzionali e
#           vengono dichiarati SKIPPED se assenti.
#
# Soglie configurabili (env):
#   AI_MAX_BYTES=131072  AI_MAX_LINES=2500  AI_MAX_TOKENS=32768
#
# Exit code: 0 = PASS, 1 = FAIL, 2 = errore d'uso.
# Target: Debian (bash/GNU coreutils; python3 per verifica daemon.json se
# presente, altrimenti SKIPPED).
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

STRICT=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1; shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "validate-static: argomento sconosciuto: $1" >&2; exit 2 ;;
  esac
done

AI_MAX_BYTES="${AI_MAX_BYTES:-131072}"
AI_MAX_LINES="${AI_MAX_LINES:-2500}"
AI_MAX_TOKENS="${AI_MAX_TOKENS:-32768}"

FAIL=0
pass() { printf 'PASS: %s\n' "$*"; }
skip() { printf 'SKIPPED: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

echo "== 1. Sintassi bash =="
shopt -s nullglob
scripts=( scripts/*.sh )
if [ "${#scripts[@]}" -eq 0 ]; then
  skip "nessuno script in scripts/"
else
  for s in "${scripts[@]}"; do
    if bash -n "$s" 2>/dev/null; then
      pass "bash -n $s"
    else
      fail "bash -n $s"
      bash -n "$s" >&2 || true
    fi
  done
fi

echo "== 1b. Sintassi analyzer Perl =="
if [ -f scripts/lib/network_policy_analyzer.pl ]; then
  if command -v perl >/dev/null 2>&1; then
    if perl -c scripts/lib/network_policy_analyzer.pl >/dev/null 2>&1; then
      pass "perl -c scripts/lib/network_policy_analyzer.pl"
    else
      fail "perl -c scripts/lib/network_policy_analyzer.pl"
      perl -c scripts/lib/network_policy_analyzer.pl >&2 || true
    fi
  else
    skip "perl non installato"
  fi
else
  skip "scripts/lib/network_policy_analyzer.pl assente"
fi

echo "== 2. shellcheck =="
if command -v shellcheck >/dev/null 2>&1; then
  if [ "${#scripts[@]}" -gt 0 ]; then
    if shellcheck "${scripts[@]}"; then
      pass "shellcheck ${#scripts[@]} script"
    else
      fail "shellcheck ha segnalato problemi"
    fi
  fi
else
  if [ "$STRICT" -eq 1 ]; then fail "shellcheck assente (--strict)"; else skip "shellcheck non installato"; fi
fi

echo "== 3. Sintassi Docker Compose =="
shopt -s nullglob
compose_files=( stacks/*/compose.yml )
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  if [ "${#compose_files[@]}" -eq 0 ]; then
    skip "nessun compose.yml sotto stacks/"
  else
    for f in "${compose_files[@]}"; do
      if docker compose -f "$f" config --quiet >/dev/null 2>&1; then
        pass "docker compose config --quiet $f"
      else
        fail "docker compose config --quiet $f"
        docker compose -f "$f" config --quiet >&2 || true
      fi
    done
  fi
else
  if [ "$STRICT" -eq 1 ]; then fail "docker compose assente (--strict)"; else skip "docker compose non installato/daemon non raggiungibile"; fi
fi

echo "== 4. systemd-analyze verify =="
shopt -s nullglob
unit_files=( infra/systemd/*.service infra/systemd/*.timer )
if command -v systemd-analyze >/dev/null 2>&1; then
  if [ "${#unit_files[@]}" -eq 0 ]; then
    skip "nessuna unit in infra/systemd/"
  else
    unit_tmp="$(mktemp -d 2>/dev/null || mktemp -d -t organic-units)"
    mkdir -p "$unit_tmp/var-lib"
    tmp_units=()
    for u in "${unit_files[@]}"; do
      # Verifica sintassi/direttive normalizzando path, utente/gruppo e
      # OnFailure specifici dell'host Debian, così non fallisce su CI/altri
      # ambienti. Le unit reali restano installate dall'operatore in
      # /etc/systemd/system su Debian.
      tmp_unit="$unit_tmp/$(basename "$u")"
      sed -e "s#/opt/organic-server#$REPO_ROOT#g" \
          -e "s#/var/lib/organic-server#$unit_tmp/var-lib#g" \
          -e 's/^User=organic-agent$/User=nobody/' \
          -e 's/^Group=organic-agent$/Group=nogroup/' \
          -e 's/^OnFailure=.*$/# OnFailure omitted in offline verify/' \
          "$u" > "$tmp_unit"
      tmp_units+=("$tmp_unit")
    done
    if systemd-analyze verify "${tmp_units[@]}" >/dev/null 2>&1; then
      pass "systemd-analyze verify (${#unit_files[@]} unit)"
    else
      fail "systemd-analyze verify (${#unit_files[@]} unit)"
      systemd-analyze verify "${tmp_units[@]}" >&2 || true
    fi
    rm -rf "$unit_tmp"
  fi
else
  skip "systemd-analyze non installato"
fi

echo "== 5. Immagini pinnate =="
if [ "${#compose_files[@]}" -eq 0 ]; then
  skip "nessun compose.yml"
else
  for f in "${compose_files[@]}"; do
    while IFS= read -r line; do
      img="$(printf '%s' "$line" | sed -n 's/^[[:space:]]*image:[[:space:]]*//p' | sed 's/[[:space:]]#.*$//' | tr -d '"' | tr -d "'" | sed 's/[[:space:]]*$//')"
      [ -n "$img" ] || continue
      if printf '%s' "$img" | grep -q '@sha256:'; then
        continue
      fi
      last="${img##*/}"
      if printf '%s' "$last" | grep -q ':'; then
        tag="${last##*:}"
        case "$tag" in
          latest|stable|main|master|edge|rolling|nightly)
            fail "tag immagine flottante '$img' in $f"
            ;;
        esac
      else
        fail "immagine senza tag/digest '$img' in $f"
      fi
    done < <(grep -nE '^[[:space:]]*image:' "$f" || true)
  done
  pass "controllo immagini completato su ${#compose_files[@]} compose"
fi

echo "== 6. Scansione segreti =="
if command -v gitleaks >/dev/null 2>&1; then
  if gitleaks detect --source . --no-git --redact --verbose; then
    pass "gitleaks"
  else
    fail "gitleaks ha rilevato possibili segreti"
  fi
else
  skip "gitleaks non installato (usare pattern minimi sottostanti)"
fi

# File .env reali tracciati (ammesso solo .env.example e *.env.example).
bad_env="$(git ls-files | grep -E '(^|/)\.env($|\.)' | grep -vE '(^|/)\.env\.example$' || true)"
if [ -n "$bad_env" ]; then
  fail "file .env tracciato in Git: $(printf '%s' "$bad_env" | tr '\n' ' ')"
else
  pass "nessun file .env reale tracciato"
fi

# Pattern minimi (esclude questo script, che contiene le regex).
secret_patterns='-----BEGIN ([A-Z0-9 ]+)?PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}'
if git grep -nIE "$secret_patterns" -- . ':(exclude)scripts/validate-static.sh' >/tmp/organic-secret-scan.$$ 2>/dev/null; then
  if [ -s "/tmp/organic-secret-scan.$$" ]; then
    fail "pattern segreto rilevato nei file tracciati (valori non stampati):"
    sed 's/:.*$/: <redacted>/' "/tmp/organic-secret-scan.$$" >&2
  else
    pass "pattern segreti minimi"
  fi
else
  pass "pattern segreti minimi"
fi
rm -f "/tmp/organic-secret-scan.$$"

echo "== 7. Scansione IP non documentali =="
# Ammessi: loopback/unspecified e range di documentazione RFC 5737/3849/4193.
ip_hits="$(mktemp 2>/dev/null || mktemp -t organic-ip)"
while IFS= read -r f; do
  [ -f "$f" ] || continue
  case "$f" in
    *.md|docs/*|logs/*|runtime/*|.git/*) continue ;;
  esac
  # IPv4 non appartenenti ai range di documentazione o loopback.
  { grep -nEo '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$f" 2>/dev/null || true; } | while IFS= read -r hit; do
    line="${hit%%:*}"; ip="${hit#*:}"
    case "$ip" in
      0.0.0.0|127.0.0.1|192.0.2.*|198.51.100.*|203.0.113.*) ;;
      *) printf '%s:%s: IPv4 non documentale\n' "$f" "$line" >> "$ip_hits" ;;
    esac
  done
  # IPv6: consentiti 2001:db8::/32, ULA fd00::/8, loopback/unspecified.
  { grep -nEo '([0-9a-fA-F]{1,4}:){2,}[0-9a-fA-F:]*' "$f" 2>/dev/null || true; } | while IFS= read -r hit; do
    line="${hit%%:*}"; ip="${hit#*:}"
    case "$ip" in
      2001:db8:*|fd*:*|::1|::) ;;
      *) printf '%s:%s: IPv6 non documentale (%s)\n' "$f" "$line" "$ip" >> "$ip_hits" ;;
    esac
  done
done < <(git ls-files -- 'stacks/*' 'config/*' 'scripts/*' '*.yml' '*.yaml' '*.json' '*.example' '*.nft' '*.sh' | grep -v '^scripts/validate-static.sh$' || true)
if [ -s "$ip_hits" ]; then
  fail "possibili indirizzi IP reali/non documentali:"
  sort -u "$ip_hits" >&2
else
  pass "nessun IP reale/non documentale in code/config"
fi
rm -f "$ip_hits"

echo "== 8. daemon.json.example (JSON + IPv6) =="
DAEMON_JSON="config/docker/daemon.json.example"
if [ -f "$DAEMON_JSON" ]; then
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    if python3 - "$DAEMON_JSON" <<'PY'
import json
import sys

path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:
    print(f"daemon.json non valido: {exc}", file=sys.stderr)
    sys.exit(1)
if not isinstance(data, dict):
    print("daemon.json deve essere un oggetto JSON", file=sys.stderr)
    sys.exit(1)
if data.get("ipv6") is not True:
    print("daemon.json: 'ipv6' deve essere true", file=sys.stderr)
    sys.exit(1)
if data.get("ip6tables") is not True:
    print("daemon.json: 'ip6tables' deve essere true", file=sys.stderr)
    sys.exit(1)
if data.get("ip-forward") is not True:
    print("daemon.json: 'ip-forward' deve essere true per la modalità routed", file=sys.stderr)
    sys.exit(1)
cidr = data.get("fixed-cidr-v6")
if not isinstance(cidr, str) or ":" not in cidr:
    print("daemon.json: 'fixed-cidr-v6' IPv6 mancante/non valido", file=sys.stderr)
    sys.exit(1)
pools = data.get("default-address-pools")
if isinstance(pools, list):
    for pool in pools:
        if isinstance(pool, dict):
            base = str(pool.get("base", ""))
            if base and ":" not in base:
                print(f"daemon.json: default-address-pools IPv4 non ammesso: {base}", file=sys.stderr)
                sys.exit(1)
print("daemon.json.example: JSON valido, ipv6/ip6tables attivi, fixed-cidr-v6 IPv6")
PY
    then
      pass "$DAEMON_JSON"
    else
      fail "$DAEMON_JSON"
    fi
  else
    skip "python3 non installato: verifica JSON daemon.json non eseguita"
  fi
else
  fail "$DAEMON_JSON assente"
fi

echo "== 9. Prompt bloat: .ai/ completo vs set 06:00 (esclusi REPORT.md e onboarding.md) =="
measure_ai_set() {
  local f b l
  MEASURE_COUNT=0; MEASURE_BYTES=0; MEASURE_LINES=0
  for f in "$@"; do
    [ -f "$f" ] || continue
    b="$(wc -c < "$f" | tr -d ' ')"
    l="$(wc -l < "$f" | tr -d ' ')"
    MEASURE_COUNT=$((MEASURE_COUNT + 1))
    MEASURE_BYTES=$((MEASURE_BYTES + b))
    MEASURE_LINES=$((MEASURE_LINES + l))
  done
  MEASURE_TOKENS=$(( (MEASURE_BYTES + 3) / 4 ))
}

full_ai=( .ai/*.md .ai/prompts/*.md )
measure_ai_set "${full_ai[@]}"
full_count=$MEASURE_COUNT; full_bytes=$MEASURE_BYTES; full_lines=$MEASURE_LINES; full_tokens=$MEASURE_TOKENS
echo "prompt-bloat (a) intera .ai/ (storico REPORT.md incluso): ${full_count} file, ${full_bytes} byte, ${full_lines} righe, ~${full_tokens} token"

daily_ai=( AGENTS.md .ai/CONTEXT.md .ai/NETWORK.md .ai/QUEUE.md .ai/RUNBOOK.md )
for f in .ai/prompts/*.md; do
  [ "$f" = ".ai/prompts/onboarding.md" ] && continue
  [ -f "$f" ] && daily_ai+=("$f")
done
measure_ai_set "${daily_ai[@]}"
daily_count=$MEASURE_COUNT; daily_bytes=$MEASURE_BYTES; daily_lines=$MEASURE_LINES; daily_tokens=$MEASURE_TOKENS
echo "prompt-bloat (b) set minimo caricato 06:00 (AGENTS.md + CONTEXT/NETWORK/QUEUE/RUNBOOK + prompts; esclusi .ai/REPORT.md e .ai/prompts/onboarding.md): ${daily_count} file, ${daily_bytes} byte, ${daily_lines} righe, ~${daily_tokens} token"
echo "limiti: ${AI_MAX_BYTES} byte / ${AI_MAX_LINES} righe / ${AI_MAX_TOKENS} token"

if [ "$daily_bytes" -gt "$AI_MAX_BYTES" ]; then fail "prompt bloat set giornaliero: byte $daily_bytes > $AI_MAX_BYTES"; fi
if [ "$daily_lines" -gt "$AI_MAX_LINES" ]; then fail "prompt bloat set giornaliero: righe $daily_lines > $AI_MAX_LINES"; fi
if [ "$daily_tokens" -gt "$AI_MAX_TOKENS" ]; then fail "prompt bloat set giornaliero: token stimati $daily_tokens > $AI_MAX_TOKENS"; fi
if [ "$full_bytes" -gt "$AI_MAX_BYTES" ]; then fail "prompt bloat .ai/ completo: byte $full_bytes > $AI_MAX_BYTES"; fi
if [ "$full_lines" -gt "$AI_MAX_LINES" ]; then fail "prompt bloat .ai/ completo: righe $full_lines > $AI_MAX_LINES"; fi
if [ "$full_tokens" -gt "$AI_MAX_TOKENS" ]; then fail "prompt bloat .ai/ completo: token stimati $full_tokens > $AI_MAX_TOKENS"; fi
if [ "$daily_bytes" -le "$AI_MAX_BYTES" ] && [ "$daily_lines" -le "$AI_MAX_LINES" ] && [ "$daily_tokens" -le "$AI_MAX_TOKENS" ] \
   && [ "$full_bytes" -le "$AI_MAX_BYTES" ] && [ "$full_lines" -le "$AI_MAX_LINES" ] && [ "$full_tokens" -le "$AI_MAX_TOKENS" ]; then
  pass "limiti prompt bloat rispettati"
fi

echo "== 10. Line endings LF =="
if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  crlf_files="$(git ls-files --eol 2>/dev/null | awk '$2 == "w/crlf" {print $NF}' || true)"
  if [ -n "$crlf_files" ]; then
    fail "file con CRLF nel working tree (vedi .gitattributes e git add --renormalize):"
    printf '%s\n' "$crlf_files" >&2
  else
    pass "nessun file tracciato con CRLF"
  fi
else
  skip "git non disponibile per git ls-files --eol"
fi

echo "== 11. Template pubblico: nessun deploy/CODEOWNERS attivo in .github/ =="
if [ -d .github/workflows ]; then
  bad_workflows=""
  for wf in .github/workflows/*; do
    [ -f "$wf" ] || continue
    if [ "$(basename "$wf")" != "validate.yml" ]; then
      bad_workflows="${bad_workflows} ${wf}"
    fi
  done
  if [ -n "$bad_workflows" ]; then
    fail "workflow non-validate attivi nel template pubblico:${bad_workflows} (spostare in examples/ci/)"
  else
    pass "unico workflow attivo: .github/workflows/validate.yml"
  fi
  if [ -f .github/workflows/validate.yml ] && grep -Ev '^[[:space:]]*#' .github/workflows/validate.yml | grep -Eq 'self-hosted|deploy-changed-stacks|drift-check|runs-on:.*production'; then
    fail "validate.yml contiene riferimenti attivi a runner self-hosted/deploy/drift non ammessi nel template pubblico"
  else
    pass "validate.yml senza deploy/drift/self-hosted attivi"
  fi
else
  fail ".github/workflows/validate.yml assente"
fi
for active_owner in .github/CODEOWNERS CODEOWNERS .github/PULL_REQUEST_TEMPLATE.md; do
  if [ -e "$active_owner" ]; then
    fail "$active_owner attivo nel template pubblico (usare examples/ci/)"
  fi
done
if [ -e .github/CODEOWNERS ] || [ -e CODEOWNERS ] || [ -e .github/PULL_REQUEST_TEMPLATE.md ]; then
  true
else
  pass "nessun CODEOWNERS/PULL_REQUEST_TEMPLATE attivo in .github/"
fi

echo "== 12. Coerenza rete edge routed (IPv6-only, no NAT, no firewall host, no reverse proxy obbligatorio) =="
if [ -f stacks/_network/compose.yml ] && grep -Eq 'gateway_mode_ipv6:[[:space:]]*"?routed"?' stacks/_network/compose.yml; then
  pass "stacks/_network/compose.yml: edge gateway_mode_ipv6 routed"
else
  fail "stacks/_network/compose.yml: manca gateway_mode_ipv6 routed su edge"
fi
if [ -f network-policy.yml ] && grep -Eq '^[[:space:]]*gateway_mode_ipv6:[[:space:]]*routed' network-policy.yml; then
  pass "network-policy.yml: policy edge routed con filtraggio upstream"
else
  fail "network-policy.yml: manca edge.gateway_mode_ipv6: routed"
fi
if [ -f config/nftables/organic-docker.nft.example ] \
   && grep -Ev '^[[:space:]]*(#|$)' config/nftables/organic-docker.nft.example | grep -Eq '(^|[[:space:]])(table|chain|flush|drop|accept)([[:space:]]|$)'; then
  fail "config/nftables/organic-docker.nft.example contiene regole host attive: il firewall è delegato al router"
else
  pass "nessun firewall/ACL nftables o DOCKER-USER host attivo (firewall delegato al router)"
fi

echo
if [ "$FAIL" -gt 0 ]; then
  echo "VALIDATE-STATIC RESULT: FAIL ($FAIL)"
  exit 1
fi
echo "VALIDATE-STATIC RESULT: PASS"
exit 0
