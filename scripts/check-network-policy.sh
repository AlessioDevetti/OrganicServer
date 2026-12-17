#!/usr/bin/env bash
set -euo pipefail
# ======================================================================
# OrganicServer — check-network-policy.sh
#
# Applica network-policy.yml (letto SEMPRE dal branch di base di
# riferimento, MAI dal branch della PR/MR).
# Default base: main locale (offline-first), fallback origin/main per CI
# remota; override con --base <ref>.
#
# Regola: default ipv6-only senza NAT. Configurazioni IPv4 nei Compose
# (0.0.0.0, binding IPv4, subnet RFC 1918, ipv4_address,
# enable_ipv4: true, masquerade IPv4, porte pubblicate senza [::]) sono
# ammesse SOLO se il servizio ha una eccezione dual-stack valida,
# approvata e non scaduta nella policy del branch di base.
#
# Controlli bloccanti NON copribili da eccezione di rete (bypass
# isolamento/hardening host): network_mode/pid/ipc/uts: host,
# privileged: true, cap_add larghi (ALL, SYS_ADMIN, NET_ADMIN,
# SYS_PTRACE, SYS_MODULE), bind-mount di path critici host (
# /, /etc, /proc, /sys, /boot, docker.sock). Eventuali eccezioni future
# richiedono approvazione umana su file protetto, non il Compose PR.
#
# Uso:
#   scripts/check-network-policy.sh [--base <ref>] [--head <ref>]
#       [--check-expiry] [--allow-missing-base-policy]
#       [--parser auto|structured|awk] [file...]
#
#   --allow-missing-base-policy: SOLO bootstrap iniziale; se la policy
#       manca sul branch base usa default ipv6-only senza eccezioni.
#       Senza questo flag la policy mancante è errore fail-hard (exit 2).
#   --parser: auto (default), structured (python3+PyYAML o yq; errore se
#       assente), awk (forza fallback con warning).
#
# Parser strutturato: YAML -> JSON con python3+PyYAML oppure yq
# (mikefarah v4), analisi JSON con scripts/lib/network_policy_analyzer.pl
# (Perl + JSON::PP). Copre flow syntax, apici, anchor/alias, multilinea.
# Fallback dichiarato: AWK line-based, usato solo se il parser
# strutturato non è disponibile; stampa WARN su stderr e ha limiti noti
# (flow mapping complessi, anchor/alias, stringhe multilinea).
#
# Exit code: 0 = conforme, 1 = violazione/scadenza, 2 = errore/parser.
# ======================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BASE="${BASE_REF:-}"
HEAD_REF="${HEAD_REF:-HEAD}"
CHECK_EXPIRY=0
ALLOW_MISSING_BASE_POLICY=0
PARSER_PREF="${NETWORK_POLICY_PARSER:-auto}"
FILES=()
ANALYZER="$REPO_ROOT/scripts/lib/network_policy_analyzer.pl"

usage() { sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) [ "$#" -ge 2 ] || { echo "check-network-policy: --base richiede un valore" >&2; exit 2; }; BASE="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || { echo "check-network-policy: --head richiede un valore" >&2; exit 2; }; HEAD_REF="$2"; shift 2 ;;
    --check-expiry) CHECK_EXPIRY=1; shift ;;
    --allow-missing-base-policy) ALLOW_MISSING_BASE_POLICY=1; shift ;;
    --parser) [ "$#" -ge 2 ] || { echo "check-network-policy: --parser richiede un valore" >&2; exit 2; }; PARSER_PREF="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; while [ "$#" -gt 0 ]; do FILES+=("$1"); shift; done ;;
    -*) echo "check-network-policy: opzione sconosciuta: $1" >&2; exit 2 ;;
    *) FILES+=("$1"); shift ;;
  esac
done

case "$PARSER_PREF" in
  auto|structured|awk) ;;
  *) echo "check-network-policy: --parser deve essere auto|structured|awk" >&2; exit 2 ;;
esac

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
  echo "check-network-policy: ref base non trovata: $BASE" >&2
  exit 2
fi

TMP_DIR="$(mktemp -d 2>/dev/null || mktemp -d -t organic-policy)"
# Invocata indirettamente via trap.
# shellcheck disable=SC2329
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT INT TERM
POLICY_FILE="$TMP_DIR/network-policy.yml"

POLICY_REL="network-policy.yml"
if git cat-file -e "${BASE}:${POLICY_REL}" 2>/dev/null; then
  git show "${BASE}:${POLICY_REL}" > "$POLICY_FILE"
elif git cat-file -e "${BASE}:policy/network-policy.yml" 2>/dev/null; then
  POLICY_REL="policy/network-policy.yml"
  git show "${BASE}:${POLICY_REL}" > "$POLICY_FILE"
elif [ "$ALLOW_MISSING_BASE_POLICY" -eq 1 ]; then
  echo "check-network-policy: WARN $POLICY_REL assente su $BASE -> bootstrap esplicito: default ipv6-only, exceptions=[]" >&2
  printf 'default_stack: ipv6-only\nexceptions: []\n' > "$POLICY_FILE"
  POLICY_REL="$POLICY_REL (bootstrap default, assente su base)"
else
  echo "check-network-policy: FAIL-HARD $POLICY_REL assente su $BASE (nessun fallback implicito; usare --allow-missing-base-policy solo per il bootstrap iniziale)" >&2
  exit 2
fi

# ---------------------------------------------------------------------
# Selezione parser strutturato (YAML -> JSON) o fallback AWK.
# ---------------------------------------------------------------------
CONVERTER=""
PARSER_NOTE=""
if command -v perl >/dev/null 2>&1 && perl -MJSON::PP -e '1' >/dev/null 2>&1 && [ -f "$ANALYZER" ]; then
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' >/dev/null 2>&1; then
    CONVERTER="python"
  elif command -v yq >/dev/null 2>&1 && yq --version 2>&1 | grep -qi 'mikefarah'; then
    CONVERTER="yq"
  else
    PARSER_NOTE="serve python3 con PyYAML (python3-yaml) oppure yq mikefarah v4"
  fi
else
  PARSER_NOTE="serve perl con JSON::PP e scripts/lib/network_policy_analyzer.pl"
fi

USE_STRUCTURED=0
case "$PARSER_PREF" in
  structured)
    if [ -z "$CONVERTER" ]; then
      echo "check-network-policy: parser strutturato richiesto ma non disponibile ($PARSER_NOTE)" >&2
      exit 2
    fi
    USE_STRUCTURED=1
    ;;
  awk)
    USE_STRUCTURED=0
    echo "check-network-policy: WARN parser AWK richiesto esplicitamente (fallback line-based: flow syntax/anchor/alias/multilinea non gestiti)" >&2
    ;;
  auto)
    if [ -n "$CONVERTER" ]; then
      USE_STRUCTURED=1
    else
      USE_STRUCTURED=0
      echo "check-network-policy: WARN parser strutturato non disponibile ($PARSER_NOTE): uso fallback AWK line-based (limiti: flow syntax, anchor/alias, apici complessi e stringhe multilinea non gestiti)" >&2
    fi
    ;;
esac

convert_yaml_to_json() {
  local src="$1" dst="$2"
  case "$CONVERTER" in
    python)
      python3 - "$src" "$dst" <<'PY' || return 1
import json
import sys
import yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    docs = list(yaml.safe_load_all(fh))
data = docs[0] if docs else {}
if data is None:
    data = {}
with open(sys.argv[2], "w", encoding="utf-8") as out:
    json.dump(data, out)
PY
      ;;
    yq)
      yq -o=json '.' "$src" > "$dst" || return 1
      ;;
    *)
      return 1
      ;;
  esac
}

TODAY="$(date -u +%Y-%m-%d)"

# ---------------------------------------------------------------------
# Estrazione eccezioni dalla policy.
# Output raw: DEFAULT<TAB>valore oppure EXC<TAB>service<TAB>stack<TAB>scope<TAB>approved_by<TAB>reason<TAB>review_after
# ---------------------------------------------------------------------
extract_policy_awk() {
  awk '
function strip_comment(line,   out, i, c, q, prev) {
  out = ""; q = "";
  for (i = 1; i <= length(line); i++) {
    c = substr(line, i, 1);
    if (q != "") {
      if (c == q) q = "";
      out = out c;
    } else if (c == "\"" || c == "\047") {
      q = c; out = out c;
    } else if (c == "#") {
      prev = (i > 1) ? substr(line, i - 1, 1) : " ";
      if (prev ~ /[ \t]/) break;
      out = out c;
    } else {
      out = out c;
    }
  }
  return out;
}
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s; }
function unquote(s) {
  s = trim(s);
  if (length(s) >= 2 && ((substr(s,1,1) == "\"" && substr(s,length(s),1) == "\"") || (substr(s,1,1) == "\047" && substr(s,length(s),1) == "\047"))) {
    s = substr(s, 2, length(s) - 2);
  }
  return s;
}
function reset_exc() {
  service = ""; stack = ""; scope = ""; approved_by = ""; reason = ""; review_after = "";
}
function emit_exc() {
  printf "EXC\t%s\t%s\t%s\t%s\t%s\t%s\n", service, stack, scope, approved_by, reason, review_after;
}
function parse_kv(s,   p, k, v) {
  p = index(s, ":");
  if (p == 0) return;
  k = trim(substr(s, 1, p - 1));
  v = unquote(substr(s, p + 1));
  if (k == "service") service = v;
  else if (k == "stack") stack = v;
  else if (k == "scope") scope = v;
  else if (k == "approved_by") approved_by = v;
  else if (k == "reason") reason = v;
  else if (k == "review_after") review_after = v;
}
BEGIN { in_exc = 0; n = 0; }
{
  line = $0; sub(/\r$/, "", line); line = strip_comment(line);
  if (line ~ /^[ \t]*$/) next;
  if (line ~ /^[^ \t]/) {
    if (line ~ /^exceptions:/) { in_exc = 1; next; }
    if (line ~ /^default_stack:/) {
      v = line; sub(/^default_stack:[ \t]*/, "", v); printf "DEFAULT\t%s\n", unquote(v);
      in_exc = 0; next;
    }
    in_exc = 0; next;
  }
  if (!in_exc) next;
  if (line ~ /^[ \t]*-[ \t]*/) {
    if (n > 0) emit_exc();
    n++; reset_exc();
    sub(/^[ \t]*-[ \t]*/, "", line);
    if (line != "") parse_kv(line);
  } else if (n > 0 && line ~ /^[ \t]+[A-Za-z_][A-Za-z0-9_]*:/) {
    parse_kv(trim(line));
  }
}
END { if (n > 0) emit_exc(); }
' "$1"
}

if [ "$USE_STRUCTURED" -eq 1 ]; then
  if ! convert_yaml_to_json "$POLICY_FILE" "$TMP_DIR/policy.json"; then
    echo "check-network-policy: errore conversione YAML policy con $CONVERTER" >&2
    exit 2
  fi
  if ! perl "$ANALYZER" --mode policy "$TMP_DIR/policy.json" > "$TMP_DIR/policy-raw.tsv"; then
    echo "check-network-policy: errore analisi policy" >&2
    exit 2
  fi
else
  extract_policy_awk "$POLICY_FILE" > "$TMP_DIR/policy-raw.tsv"
fi

DEFAULT_STACK=""
: > "$TMP_DIR/policy.tsv"
WARNINGS=0
while IFS=$'\t' read -r kind a b c d e f; do
  if [ "$kind" = "DEFAULT" ]; then
    DEFAULT_STACK="$a"
    continue
  fi
  [ "$kind" = "EXC" ] || continue
  service="$a"; stack="$b"; scope="$c"; approved_by="$d"; reason="$e"; review_after="$f"

  if [ -z "$service" ] || [ "$stack" != "dual-stack" ] \
     || { [ "$scope" != "egress-only" ] && [ "$scope" != "ingress-and-egress" ]; } \
     || [ -z "$approved_by" ] || [ -z "$review_after" ]; then
    echo "NETWORK-POLICY-WARNING: eccezione malformata ignorata (service='$service' stack='$stack' scope='$scope')" >&2
    WARNINGS=$((WARNINGS + 1))
    continue
  fi
  if printf '%s' "$approved_by" | grep -Eq '[<>]'; then
    echo "NETWORK-POLICY-WARNING: eccezione per '$service' ignorata: approved_by placeholder/non valido" >&2
    WARNINGS=$((WARNINGS + 1))
    continue
  fi
  if ! printf '%s' "$review_after" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
    echo "NETWORK-POLICY-WARNING: eccezione per '$service' ignorata: review_after non è YYYY-MM-DD" >&2
    WARNINGS=$((WARNINGS + 1))
    continue
  fi
  status="VALID"
  if [[ "$review_after" < "$TODAY" ]]; then
    status="EXPIRED"
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$service" "$stack" "$scope" "$approved_by" "$reason" "$review_after" "$status" >> "$TMP_DIR/policy.tsv"
done < "$TMP_DIR/policy-raw.tsv"

if [ "$DEFAULT_STACK" != "ipv6-only" ]; then
  echo "NETWORK-POLICY-FAIL: default_stack deve essere 'ipv6-only' su $BASE (trovato: '${DEFAULT_STACK:-vuoto}')" >&2
  exit 2
fi

if [ "$CHECK_EXPIRY" -eq 1 ]; then
  FAIL=0
  if [ ! -s "$TMP_DIR/policy.tsv" ]; then
    echo "check-network-policy: nessuna eccezione dual-stack in $POLICY_REL su $BASE"
  fi
  while IFS=$'\t' read -r service stack scope approved_by reason review_after status; do
    [ -n "$service" ] || continue
    if [ "$status" = "EXPIRED" ]; then
      echo "NETWORK-POLICY-EXPIRED: service='$service' scope='$scope' review_after=$review_after (scaduta, richiede rinnovo umano)" >&2
      FAIL=1
    else
      printf 'check-network-policy: exception attiva service=%s scope=%s review_after=%s approved_by=%s\n' \
        "$service" "$scope" "$review_after" "$approved_by"
      if exp_epoch="$(date -u -d "$review_after" +%s 2>/dev/null)" && today_epoch="$(date -u -d "$TODAY" +%s 2>/dev/null)"; then
        days_left=$(( (exp_epoch - today_epoch) / 86400 ))
        if [ "$days_left" -le 30 ]; then
          echo "NETWORK-POLICY-WARNING: eccezione per '$service' scade tra $days_left giorni ($review_after)" >&2
        fi
      fi
    fi
  done < "$TMP_DIR/policy.tsv"
  if [ "$FAIL" -ne 0 ]; then exit 1; fi
  echo "check-network-policy: scadenze OK (base $BASE, oggi $TODAY)"
  exit 0
fi

# ---------------------------------------------------------------------
# Selezione file Compose da analizzare.
# ---------------------------------------------------------------------
if [ "${#FILES[@]}" -eq 0 ]; then
  if git rev-parse --verify --quiet "${HEAD_REF}^{commit}" >/dev/null; then
    MERGE_BASE="$(git merge-base "$BASE" "$HEAD_REF" 2>/dev/null || echo "$BASE")"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      case "$p" in
        *.yml|*.yaml)
          if printf '%s' "$p" | grep -Eq '(^|/)(docker-)?compose[^/]*\.ya?ml$|^stacks/.*\.ya?ml$'; then
            if [ -f "$p" ]; then FILES+=("$p"); fi
          fi
          ;;
      esac
    done < <(git diff --name-only --diff-filter=ACMR "$MERGE_BASE" "$HEAD_REF" 2>/dev/null || true)
  fi
  shopt -s nullglob
  for f in stacks/*/compose.yml; do
    found=0
    for existing in "${FILES[@]:-}"; do
      [ "$existing" = "$f" ] && found=1 && break
    done
    [ "$found" -eq 0 ] && FILES+=("$f")
  done
  shopt -u nullglob
fi

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "check-network-policy: nessun file Compose da analizzare"
  exit 0
fi

# ---------------------------------------------------------------------
# Fallback AWK (line-based).
# ---------------------------------------------------------------------
AWK_PROG="$TMP_DIR/check.awk"
cat > "$AWK_PROG" <<'AWK'
function strip_comment(line,   out, i, c, q, prev) {
  out = ""; q = "";
  for (i = 1; i <= length(line); i++) {
    c = substr(line, i, 1);
    if (q != "") {
      if (c == q) q = "";
      out = out c;
    } else if (c == "\"" || c == "\047") {
      q = c; out = out c;
    } else if (c == "#") {
      prev = (i > 1) ? substr(line, i - 1, 1) : " ";
      if (prev ~ /[ \t]/) break;
      out = out c;
    } else {
      out = out c;
    }
  }
  return out;
}
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s; }
function unquote(s) {
  s = trim(s);
  if (length(s) >= 2 && ((substr(s,1,1) == "\"" && substr(s,length(s),1) == "\"") || (substr(s,1,1) == "\047" && substr(s,length(s),1) == "\047"))) {
    s = substr(s, 2, length(s) - 2);
  }
  return s;
}
function lead_indent(s,   i, n) {
  n = 0;
  for (i = 1; i <= length(s); i++) {
    if (substr(s, i, 1) == " ") n++;
    else break;
  }
  return n;
}
function has_ipv4(s) {
  return s ~ /([0-9]{1,3}\.){3}[0-9]{1,3}/;
}
function flag(kind, msg) {
  nviol++;
  v_kind[nviol] = kind;
  v_svc[nviol] = current_service;
  v_line[nviol] = NR;
  v_msg[nviol] = msg;
}
function check_port_entry(entry, line) {
  e = trim(entry);
  if (e == "") return;
  sub(/^-+[ \t]*/, "", e);
  e = unquote(e);
  if (e == "") return;
  if (e ~ /^\[::\]/ || e ~ /^:::/) return;
  if (has_ipv4(e) || e ~ /0\.0\.0\.0/) {
    flag("ingress", "binding porta IPv4: " e);
  } else if (e ~ /:/) {
    flag("ingress", "porta pubblicata senza [::] esplicito (IPv4 implicito): " e);
  } else if (e ~ /^[0-9]+/) {
    flag("ingress", "porta pubblicata senza [::] esplicito (IPv4 implicito): " e);
  }
}
function is_broad_cap(v,   c) {
  c = tolower(trim(v));
  c = unquote(c);
  sub(/^cap_/, "", c);
  return (c ~ /^(all|sys_admin|net_admin|sys_ptrace|sys_module)$/);
}
function check_cap_entry(v,   t, n, i, arr, c) {
  t = trim(v);
  sub(/^-+[ \t]*/, "", t);
  gsub(/^\[|\]$/, "", t);
  n = split(t, arr, ",");
  for (i = 1; i <= n; i++) {
    c = trim(arr[i]);
    c = unquote(c);
    if (is_broad_cap(c)) flag("hard", "cap_add largo vietato: " c " (richiede approvazione umana su file protetto)");
  }
}
function critical_host_path(p,   q, n, i, bases, base) {
  q = trim(p);
  q = unquote(q);
  if (q == "") return "";
  gsub(/\/+/, "/", q);
  if (length(q) > 1) sub(/\/$/, "", q);
  if (q == "/var/run/docker.sock" || q == "/run/docker.sock" || q ~ /\/docker\.sock$/) return "docker.sock";
  if (q == "/") return "root filesystem";
  n = split("/etc /proc /sys /boot", bases, " ");
  for (i = 1; i <= n; i++) {
    base = bases[i];
    if (q == base || index(q, base "/") == 1) return base;
  }
  return "";
}
function check_volume_entry(v,   e, src, crit) {
  e = trim(v);
  sub(/^-+[ \t]*/, "", e);
  e = unquote(e);
  if (e == "") return;
  if (e ~ /^[A-Za-z]+:[ \t]/) return;
  src = e;
  sub(/:.*/, "", src);
  crit = critical_host_path(src);
  if (crit != "") flag("hard", "bind-mount critico host vietato: " src " (" crit ")");
}
function check_volume_source(v,   src, crit) {
  src = unquote(v);
  crit = critical_host_path(src);
  if (crit != "") flag("hard", "bind-mount critico host vietato: " src " (" crit ")");
}
BEGIN {
  FS = "\t";
  while ((getline rec < policyfile) > 0) {
    split(rec, a, "\t");
    svc = a[1]; scope = a[3]; status = a[7];
    if (status == "VALID") {
      ex_has[svc] = 1;
      if (ex_scope[svc] != "ingress-and-egress") ex_scope[svc] = scope;
      ex_review[svc] = a[6];
    } else if (status == "EXPIRED") {
      ex_expired[svc] = 1;
      ex_review[svc] = a[6];
    }
  }
  close(policyfile);
  FS = " ";
  section = ""; current_service = ""; service_indent = 0;
  in_ports = 0; port_indent = 0;
  in_cap_add = 0; cap_indent = 0;
  in_volumes = 0; vol_indent = 0;
  stack_name = "";
}
{
  raw = $0; sub(/\r$/, "", raw);
  line = strip_comment(raw);
  trimmed = trim(line);
  indent = lead_indent(line);
  if (trimmed == "") next;

  if (indent == 0) {
    if (trimmed ~ /^name:[ \t]*/) {
      v = trimmed; sub(/^name:[ \t]*/, "", v); stack_name = unquote(v);
    }
    if (trimmed ~ /^services:/) { section = "services"; service_indent = 0; current_service = ""; in_ports = 0; in_cap_add = 0; in_volumes = 0; }
    else if (trimmed ~ /^networks:/) { section = "networks"; current_service = ""; in_ports = 0; in_cap_add = 0; in_volumes = 0; }
    else if (trimmed ~ /^[A-Za-z0-9_.-]+:/) { section = ""; current_service = ""; in_ports = 0; in_cap_add = 0; in_volumes = 0; }
  }

  if (section == "services") {
    if (indent > 0) {
      if (service_indent == 0) service_indent = indent;
      if (indent == service_indent && trimmed ~ /^[^-#][^:]*:/) {
        current_service = trimmed; sub(/:.*/, "", current_service); current_service = unquote(trim(current_service));
        in_ports = 0; in_cap_add = 0; in_volumes = 0;
      }
    }
  }

  if (section == "services" && current_service != "") {
    if (in_ports) {
      if (trimmed ~ /^-/ && indent >= port_indent) {
        sub(/^[ \t]*-[ \t]*/, "", trimmed);
        check_port_entry(trimmed);
        next;
      } else if (indent > port_indent) {
        check_port_entry(trimmed);
        next;
      } else {
        in_ports = 0;
      }
    }
    if (in_cap_add) {
      if (trimmed ~ /^-/ && indent >= cap_indent) {
        check_cap_entry(trimmed);
        next;
      } else if (indent > cap_indent) {
        check_cap_entry(trimmed);
        next;
      } else {
        in_cap_add = 0;
      }
    }
    if (in_volumes) {
      if (trimmed ~ /^-[ \t]*source:[ \t]*/) {
        val = trimmed; sub(/^-[ \t]*source:[ \t]*/, "", val);
        check_volume_source(val);
        next;
      } else if (trimmed ~ /^source:[ \t]*/) {
        val = trimmed; sub(/^source:[ \t]*/, "", val);
        check_volume_source(val);
        next;
      } else if (trimmed ~ /^-/ && indent >= vol_indent) {
        check_volume_entry(trimmed);
        next;
      } else if (indent > vol_indent) {
        next;
      } else {
        in_volumes = 0;
      }
    }
    if (trimmed ~ /^ports:[ \t]*/) {
      rest = trimmed; sub(/^ports:[ \t]*/, "", rest);
      if (rest != "") {
        gsub(/^\[|\]$/, "", rest);
        n = split(rest, arr, ",");
        for (i = 1; i <= n; i++) check_port_entry(arr[i]);
      }
      in_ports = 1; port_indent = indent;
      next;
    }
    if (trimmed ~ /^cap_add:[ \t]*/) {
      rest = trimmed; sub(/^cap_add:[ \t]*/, "", rest);
      if (rest != "") check_cap_entry(rest);
      in_cap_add = 1; cap_indent = indent;
      next;
    }
    if (trimmed ~ /^volumes:[ \t]*/) {
      rest = trimmed; sub(/^volumes:[ \t]*/, "", rest);
      if (rest != "") {
        gsub(/^\[|\]$/, "", rest);
        n = split(rest, arr, ",");
        for (i = 1; i <= n; i++) check_volume_entry(arr[i]);
      }
      in_volumes = 1; vol_indent = indent;
      next;
    }
  }

  checkline = trimmed;
  sub(/^-[ \t]*/, "", checkline);
  lower = tolower(checkline);

  if (lower ~ /^(network_mode|pid|ipc|uts):[ \t]*["\047]?host["\047]?[ \t]*$/) {
    flag("hard", "isolamento host/namespace vietato: " checkline " (richiede approvazione umana su file protetto)");
  }
  if (lower ~ /^privileged:[ \t]*(true|yes|on|1)[ \t]*$/) {
    flag("hard", "privileged: true vietato (richiede approvazione umana su file protetto)");
  }
  if (lower ~ /docker\.sock/) {
    flag("hard", "riferimento a docker.sock vietato: " checkline);
  }
  if (lower ~ /^ipv4_address:[ \t]*/) {
    flag("network", "ipv4_address vietato in ipv6-only: " checkline);
  } else if (lower ~ /^enable_ipv4:[ \t]*/) {
    val = lower; sub(/^enable_ipv4:[ \t]*/, "", val); val = trim(val);
    if (val ~ /^(true|yes|on|1)$/) flag("network", "enable_ipv4 attivo: " checkline);
  } else if (lower ~ /^gateway_mode_ipv4:[ \t]*isolated/) {
    # isolamento IPv4: non apre IPv4
  } else if (lower ~ /^host_ip:[ \t]*/) {
    val = checkline; sub(/^[^:]*:[ \t]*/, "", val); val = unquote(val);
    if (has_ipv4(val) || val == "0.0.0.0") flag("ingress", "host_ip IPv4: " checkline);
  } else if (lower ~ /^(subnet|gateway|ip_range|host_bind|base):[ \t]*/) {
    val = checkline; sub(/^[^:]*:[ \t]*/, "", val); val = unquote(val);
    if (has_ipv4(val)) flag("network", "subnet/gateway IPv4 in ipv6-only: " checkline);
  } else if (lower ~ /enable_ipv4/ && lower ~ /(true|yes|on)/) {
    flag("network", "opzione IPv4 attiva: " checkline);
  } else if (lower ~ /enable_ip_masquerade/ && lower ~ /(true|yes|on)/) {
    flag("network", "masquerade/NAT IPv4 attivo: " checkline);
  } else if (lower ~ /gateway_mode_ipv6/ && lower ~ /[:=][ \t]*["\047]?nat["\047]?([ \t]|$)/) {
    flag("network", "NAT66/gateway_mode_ipv6 nat non ammesso (usare routed): " checkline);
  }
  if (trimmed ~ /(^|[^0-9])0\.0\.0\.0([^0-9]|$)/) {
    flag("ingress", "binding 0.0.0.0 vietato in ipv6-only: " trimmed);
  }
}
END {
  for (i = 1; i <= nviol; i++) {
    svc = v_svc[i];
    kind = v_kind[i];
    target = (svc != "") ? svc : (stack_name != "" ? stack_name : "*");
    if (kind == "hard") {
      printf "VIOLATION|%s:%d|service=%s|hardening/isolamento host vietato (richiede approvazione umana su file protetto)|%s\n", FILENAME, v_line[i], (svc != "" ? svc : stack_name), v_msg[i];
      continue;
    }
    allowed = 0;
    if (ex_has[target]) {
      if (ex_scope[target] == "ingress-and-egress") allowed = 1;
      else if (ex_scope[target] == "egress-only" && kind != "ingress") allowed = 1;
      if (allowed) {
        printf "ALLOWED|%s:%d|service=%s|scope=%s|review_after=%s|%s\n", FILENAME, v_line[i], target, ex_scope[target], ex_review[target], v_msg[i];
        continue;
      }
      if (kind == "ingress" && ex_scope[target] == "egress-only") {
        printf "VIOLATION|%s:%d|service=%s|eccezione egress-only non copre ingresso IPv4|%s\n", FILENAME, v_line[i], target, v_msg[i];
        continue;
      }
    }
    if (ex_expired[target]) {
      printf "VIOLATION|%s:%d|service=%s|eccezione scaduta (review_after=%s)|%s\n", FILENAME, v_line[i], target, ex_review[target], v_msg[i];
      continue;
    }
    printf "VIOLATION|%s:%d|service=%s|nessuna eccezione dual-stack approvata sul branch base|%s\n", FILENAME, v_line[i], (svc != "" ? svc : stack_name), v_msg[i];
  }
}
AWK

TOTAL_VIOLATIONS=0
TOTAL_ALLOWED=0

process_result_row() {
  local row="$1"
  local status rest loc svcpart detail review msg
  status="${row%%|*}"
  rest="${row#*|}"
  loc="${rest%%|*}"
  rest="${rest#*|}"
  svcpart="${rest%%|*}"
  rest="${rest#*|}"
  detail="${rest%%|*}"
  rest="${rest#*|}"
  if [ "$status" = "ALLOWED" ]; then
    review="${rest%%|*}"
    msg="${rest#*|}"
    echo "NETWORK-POLICY-ALLOWED: $loc $svcpart $detail $review — $msg"
    TOTAL_ALLOWED=$((TOTAL_ALLOWED + 1))
  else
    echo "NETWORK-POLICY-VIOLATION: $loc $svcpart $detail — $rest" >&2
    TOTAL_VIOLATIONS=$((TOTAL_VIOLATIONS + 1))
  fi
}

if [ "$USE_STRUCTURED" -eq 1 ]; then
  ANALYZE_ARGS=()
  idx=0
  for f in "${FILES[@]}"; do
    if [ ! -f "$f" ]; then
      echo "check-network-policy: file non trovato: $f" >&2
      exit 2
    fi
    case "$f" in
      *.md|*.txt|README*) continue ;;
    esac
    idx=$((idx + 1))
    json="$TMP_DIR/compose-${idx}.json"
    if ! convert_yaml_to_json "$f" "$json"; then
      echo "check-network-policy: errore conversione YAML Compose con $CONVERTER: $f" >&2
      exit 2
    fi
    ANALYZE_ARGS+=("$f" "$json")
  done
  if [ "${#ANALYZE_ARGS[@]}" -eq 0 ]; then
    echo "check-network-policy: nessun file Compose analizzabile"
    exit 0
  fi
  RESULTS="$TMP_DIR/results.txt"
  if ! perl "$ANALYZER" --mode compose --policy-tsv "$TMP_DIR/policy.tsv" "${ANALYZE_ARGS[@]}" > "$RESULTS"; then
    echo "check-network-policy: errore analisi Compose" >&2
    exit 2
  fi
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    process_result_row "$row"
  done < "$RESULTS"
  PARSER_LABEL="structured/$CONVERTER+perl"
else
  for f in "${FILES[@]}"; do
    if [ ! -f "$f" ]; then
      echo "check-network-policy: file non trovato: $f" >&2
      exit 2
    fi
    case "$f" in
      *.md|*.txt|README*) continue ;;
    esac
    out="$(awk -v policyfile="$TMP_DIR/policy.tsv" -f "$AWK_PROG" "$f")"
    if [ -n "$out" ]; then
      while IFS= read -r row; do
        [ -n "$row" ] || continue
        process_result_row "$row"
      done <<EOF
$out
EOF
    fi
  done
  PARSER_LABEL="awk-fallback"
fi

echo "check-network-policy: parser=$PARSER_LABEL; analizzati ${#FILES[@]} file Compose (policy da $BASE:$POLICY_REL, oggi $TODAY): $TOTAL_VIOLATIONS violazioni, $TOTAL_ALLOWED eccezioni applicate, $WARNINGS warning"
if [ "$TOTAL_VIOLATIONS" -gt 0 ]; then
  exit 1
fi
exit 0
