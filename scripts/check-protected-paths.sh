#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — check-protected-paths.sh
#
# Impedisce agli attori agente di modificare file protetti: pipeline CI,
# CODEOWNERS, scripts/, network-policy.yml, istruzioni normative .ai/,
# configurazioni Tier 3 (SSH, firewall, kernel, partizioni, unit systemd).
#
# Attore agente = branch che matcha AGENT_BRANCH_PATTERN (default ^ai/)
#   OPPURE actor (--actor / GITHUB_ACTOR) che matcha AGENT_ACTOR_PATTERN
#   (default: token bot/agent/ai; case-insensitive). Il controllo actor
#   blocca un bot anche se apre una PR da un branch con nome diverso da ai/*.
#
# Applica inoltre un limite di blast radius sugli attori agente:
#   max file modificati (default 10, env MAX_CHANGED_FILES)
#   max stack impattati (default 2,  env MAX_CHANGED_STACKS)
#
# Uso:
#   scripts/check-protected-paths.sh [--base <ref>] [--head <ref>]
#                                    [--head-branch <nome>] [--actor <login>]
# Default: base = main locale (fallback origin/main per CI remota),
#          head = HEAD, head-branch = branch corrente (o --head-branch),
#          actor = $GITHUB_ACTOR se impostato.
# Eccezione onboarding: sul branch ai/onboarding sono ammessi solo
# .ai/CONTEXT.md e .ai/NETWORK.md (oltre a stacks/); ogni altro path
# protetto resta vietato.
# Env: AGENT_ACTOR_PATTERN (default regex bot|agent|ai come token).
#
# Exit code: 0 = OK, 1 = violazione, 2 = errore d'uso/git.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BASE="${BASE_REF:-}"
HEAD_REF="${HEAD_REF:-HEAD}"
HEAD_BRANCH="${HEAD_BRANCH:-}"
ACTOR="${GITHUB_ACTOR:-}"
AGENT_PATTERN="${AGENT_BRANCH_PATTERN:-^ai/}"
AGENT_ACTOR_PATTERN="${AGENT_ACTOR_PATTERN:-(^|[^a-z0-9])(bot|agent|ai)([^a-z0-9]|$)}"
ONBOARDING_BRANCH="${ONBOARDING_BRANCH:-ai/onboarding}"
MAX_CHANGED_FILES="${MAX_CHANGED_FILES:-10}"
MAX_CHANGED_STACKS="${MAX_CHANGED_STACKS:-2}"

usage() {
  sed -n '2,34p' "$0" | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) [ "$#" -ge 2 ] || { echo "check-protected-paths: --base richiede un valore" >&2; exit 2; }; BASE="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || { echo "check-protected-paths: --head richiede un valore" >&2; exit 2; }; HEAD_REF="$2"; shift 2 ;;
    --head-branch) [ "$#" -ge 2 ] || { echo "check-protected-paths: --head-branch richiede un valore" >&2; exit 2; }; HEAD_BRANCH="$2"; shift 2 ;;
    --actor) [ "$#" -ge 2 ] || { echo "check-protected-paths: --actor richiede un valore" >&2; exit 2; }; ACTOR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "check-protected-paths: argomento sconosciuto: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$BASE" ]; then
  # Offline-first: il branch locale main è la base di riferimento.
  # Fallback a origin/main solo se main locale non esiste (CI remota).
  if git rev-parse --verify --quiet main >/dev/null; then
    BASE="main"
  elif git rev-parse --verify --quiet origin/main >/dev/null; then
    BASE="origin/main"
  else
    BASE="main"
  fi
fi

if ! git rev-parse --verify --quiet "${BASE}^{commit}" >/dev/null; then
  echo "check-protected-paths: ref base non trovata: $BASE" >&2
  exit 2
fi
if ! git rev-parse --verify --quiet "${HEAD_REF}^{commit}" >/dev/null; then
  echo "check-protected-paths: ref head non trovata: $HEAD_REF" >&2
  exit 2
fi

if [ -z "$HEAD_BRANCH" ]; then
  HEAD_BRANCH="$(git rev-parse --abbrev-ref "$HEAD_REF" 2>/dev/null || true)"
  if [ -z "$HEAD_BRANCH" ] || [ "$HEAD_BRANCH" = "HEAD" ]; then
    HEAD_BRANCH="${GITHUB_HEAD_REF:-${CI_MERGE_REQUEST_SOURCE_BRANCH_NAME:-$(git branch --show-current 2>/dev/null || true)}}"
  fi
fi

# Diff a tre punti: confronta il merge-base con la head della PR/MR.
MERGE_BASE="$(git merge-base "$BASE" "$HEAD_REF" 2>/dev/null || echo "$BASE")"

changed_list="$(git diff --name-only "$MERGE_BASE" "$HEAD_REF" 2>/dev/null || true)"
if [ -z "$changed_list" ]; then
  echo "check-protected-paths: nessun file modificato tra $BASE e $HEAD_REF"
  exit 0
fi

IS_AGENT_BRANCH=0
IS_AGENT_ACTOR=0
if printf '%s\n' "$HEAD_BRANCH" | grep -Eq "$AGENT_PATTERN"; then
  IS_AGENT_BRANCH=1
fi
if [ -n "$ACTOR" ] && printf '%s\n' "$ACTOR" | grep -Eiq "$AGENT_ACTOR_PATTERN"; then
  IS_AGENT_ACTOR=1
fi
if [ "$IS_AGENT_BRANCH" -eq 0 ] && [ "$IS_AGENT_ACTOR" -eq 0 ]; then
  echo "check-protected-paths: branch '$HEAD_BRANCH' e actor '${ACTOR:-<nessuno>}' non agent: solo informativo"
  printf '%s\n' "$changed_list" | sed 's/^/  modified: /'
  exit 0
fi

VIOLATIONS=0
is_protected() {
  local path="$1"
  # Onboarding locale: solo le due bozze dati/contesto sono ammesse.
  if [ "$HEAD_BRANCH" = "$ONBOARDING_BRANCH" ] \
     && { [ "$path" = ".ai/CONTEXT.md" ] || [ "$path" = ".ai/NETWORK.md" ]; }; then
    return 1
  fi
  case "$path" in
    # Pipeline CI/CD, template PR ed esempi CI
    .github/*|.gitlab-ci.yml|.gitlab/*|.gitea/*|.forgejo/*|examples/ci/*) return 0 ;;
    # CODEOWNERS in qualsiasi posizione standard
    CODEOWNERS|*/CODEOWNERS|*CODEOWNERS.example) return 0 ;;
    # Script deterministici e policy di rete
    scripts/*|network-policy.yml|policy/network-policy.yml) return 0 ;;
    # Istruzioni normative e playbook
    AGENTS.md|.ai/*) return 0 ;;
    # Configurazioni Tier 3 (SSH, firewall, kernel, partizioni, systemd, daemon Docker)
    config/*|infra/*) return 0 ;;
    # Pattern espliciti Tier 3 fuori dalle directory canoniche
    *sshd_config*|*authorized_keys*|*nftables*|*.nft|*sysctl*|*/fstab|*.service|*.timer|*systemd*) return 0 ;;
    *) return 1 ;;
  esac
}

AGENT_REASON="branch '$HEAD_BRANCH'"
[ "$IS_AGENT_BRANCH" -eq 1 ] || AGENT_REASON="actor '$ACTOR'"
if [ "$IS_AGENT_BRANCH" -eq 1 ] && [ "$IS_AGENT_ACTOR" -eq 1 ]; then
  AGENT_REASON="branch '$HEAD_BRANCH' + actor '$ACTOR'"
fi
echo "check-protected-paths: attore agente rilevato ($AGENT_REASON) (base $MERGE_BASE, head $HEAD_REF)"
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if is_protected "$path"; then
    echo "PROTECTED-PATH-VIOLATION: $path non può essere modificato da un attore agente ($AGENT_REASON)" >&2
    VIOLATIONS=$((VIOLATIONS + 1))
  fi
done <<EOF
$changed_list
EOF

# Blast radius deterministico.
FILE_COUNT="$(printf '%s\n' "$changed_list" | sed '/^$/d' | wc -l | tr -d ' ')"
STACKS="$(printf '%s\n' "$changed_list" | sed -n 's#^stacks/\([^/]*\)/.*#\1#p' | grep -v '^_' | sort -u || true)"
STACK_COUNT="$(printf '%s\n' "$STACKS" | sed '/^$/d' | wc -l | tr -d ' ')"

if [ "$FILE_COUNT" -gt "$MAX_CHANGED_FILES" ]; then
  echo "BLAST-RADIUS-VIOLATION: $FILE_COUNT file modificati (massimo $MAX_CHANGED_FILES)" >&2
  VIOLATIONS=$((VIOLATIONS + 1))
fi
if [ "$STACK_COUNT" -gt "$MAX_CHANGED_STACKS" ]; then
  echo "BLAST-RADIUS-VIOLATION: $STACK_COUNT stack impattati (massimo $MAX_CHANGED_STACKS): $(printf '%s' "$STACKS" | tr '\n' ' ')" >&2
  VIOLATIONS=$((VIOLATIONS + 1))
fi
# Un run agente deve comunque restare confinato a stacks/: i file fuori
# perimetro vengono segnalati come violazione di blast radius.
out_of_scope="$(printf '%s\n' "$changed_list" | grep -vE '^stacks/' || true)"
if [ "$HEAD_BRANCH" = "$ONBOARDING_BRANCH" ]; then
  out_of_scope="$(printf '%s\n' "$out_of_scope" | grep -vE '^\.ai/(CONTEXT|NETWORK)\.md$' || true)"
fi
if [ -n "$out_of_scope" ]; then
  echo "BLAST-RADIUS-VIOLATION: attore agente limitato a stacks/, file fuori perimetro:" >&2
  printf '%s\n' "$out_of_scope" | sed 's/^/  /' >&2
  VIOLATIONS=$((VIOLATIONS + 1))
fi

if [ "$VIOLATIONS" -gt 0 ]; then
  echo "check-protected-paths: FAIL ($VIOLATIONS violazioni)" >&2
  exit 1
fi
echo "check-protected-paths: OK ($FILE_COUNT file, $STACK_COUNT stack)"
exit 0
