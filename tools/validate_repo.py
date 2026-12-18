#!/usr/bin/env python3
"""OrganicServer — validazione statica e policy repository.

Sostituisce i vecchi script Bash:
  - check-network-policy.sh
  - check-protected-paths.sh
  - validate-static.sh
  - network_policy_analyzer.pl

Uso:
  python3 tools/validate_repo.py [all|network|protected|static|expiry]
      [--base <ref>] [--head <ref>] [--head-branch <branch>] [--actor <login>]
      [--strict] [--allow-missing-base-policy] [--check-expiry]

Exit code: 0 conforme, 1 violazione/FAIL, 2 errore d'uso o input.
Target: Debian, Python 3 + PyYAML. Nessuna modifica allo stato host/repo.
"""
from __future__ import annotations

import argparse
import ast
import datetime as dt
import fnmatch
import ipaddress
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

try:
    import yaml
except ImportError:  # pragma: no cover - errore ambiente
    print("validate_repo: PyYAML richiesto (python3-yaml)", file=sys.stderr)
    sys.exit(2)

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)

FLOATING_TAGS = {"latest", "stable", "main", "master", "edge", "rolling", "nightly"}
BROAD_CAPS = {"ALL", "SYS_ADMIN", "NET_ADMIN", "SYS_PTRACE", "SYS_MODULE"}
CRITICAL_BASES = ("/etc", "/proc", "/sys", "/boot")
SECRET_RE = re.compile(
    r"-----BEGIN ([A-Z0-9 ]+)?PRIVATE KEY-----|AKIA[0-9A-Z]{16}|"
    r"gh[pousr]_[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}"
)
IPV4_RE = re.compile(r"(?<![0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])")
IPV6_SCAN_RE = re.compile(r"([0-9a-fA-F]{1,4}:){2,}[0-9a-fA-F:]*")
REVIEW_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")
AGENT_ACTOR_RE = re.compile(r"(^|[^a-z0-9])(bot|agent|ai)([^a-z0-9]|$)", re.I)
DATE_TODAY = dt.datetime.now(dt.timezone.utc).date().isoformat()


class ValidationError(Exception):
    """Errore di input/ref/parsing (exit 2)."""


def emit(msg: str, *, err: bool = False) -> None:
    print(msg, file=sys.stderr if err else sys.stdout)


def run(cmd: list[str], *, check: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, check=check)


def git(args: list[str]) -> str:
    proc = run(["git", *args])
    if proc.returncode != 0:
        raise ValidationError(proc.stderr.strip() or f"git {' '.join(args)} fallito")
    return proc.stdout


def git_show(ref: str, path: str) -> bytes | None:
    proc = subprocess.run(
        ["git", "show", f"{ref}:{path}"], cwd=ROOT, capture_output=True
    )
    return proc.stdout if proc.returncode == 0 else None


def git_verify(ref: str) -> bool:
    return run(["git", "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"]).returncode == 0


def resolve_base(base: str | None) -> str:
    if base:
        if not git_verify(base):
            raise ValidationError(f"ref base non trovata: {base}")
        return base
    for candidate in ("main", "origin/main"):
        if git_verify(candidate):
            return candidate
    return "main"


def merge_base(base: str, head: str) -> str:
    proc = run(["git", "merge-base", base, head])
    return proc.stdout.strip() if proc.returncode == 0 and proc.stdout.strip() else base


def changed_paths(base: str, head: str, diff_filter: str | None = None) -> list[str]:
    args = ["diff", "--name-only"]
    if diff_filter:
        args.append(f"--diff-filter={diff_filter}")
    args += [merge_base(base, head), head]
    out = git(args)
    return [line for line in out.splitlines() if line]


def tracked_files() -> list[str]:
    out = git(["ls-files", "-z"])
    return [p for p in out.split("\0") if p]


def sval(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (dict, list)):
        return ""
    return str(value)


def trim(value: Any) -> str:
    return sval(value).strip()


def truthy(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return sval(value).strip().lower() in {"true", "yes", "on", "1"}


def unquote(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def has_ipv4(value: Any) -> bool:
    return bool(IPV4_RE.search(sval(value)))


def critical_host_path(path: Any) -> str:
    value = trim(path)
    if not value:
        return ""
    value = value.replace("\\", "/")
    value = re.sub(r"/+", "/", value)
    if value != "/":
        value = value.rstrip("/")
    if value in ("/var/run/docker.sock", "/run/docker.sock") or value.endswith("/docker.sock"):
        return "docker.sock"
    if value == "/":
        return "root filesystem"
    for base in CRITICAL_BASES:
        if value == base or value.startswith(base + "/"):
            return base
    return ""


# ---------------------------------------------------------------------------
# Network policy
# ---------------------------------------------------------------------------

def load_policy(base: str, allow_missing: bool) -> tuple[dict[str, Any], str]:
    for rel in ("network-policy.yml", "policy/network-policy.yml"):
        raw = git_show(base, rel)
        if raw is not None:
            try:
                data = yaml.safe_load(raw.decode("utf-8"))
            except yaml.YAMLError as exc:
                raise ValidationError(f"YAML policy non valido in {rel}: {exc}") from exc
            if not isinstance(data, dict):
                raise ValidationError("la policy deve essere una mappa YAML")
            return data, f"{base}:{rel}"
    if allow_missing:
        emit(
            "check-network-policy: WARN policy assente sul base -> bootstrap esplicito: "
            "default ipv6-only, exceptions=[]",
            err=True,
        )
        return {"default_stack": "ipv6-only", "exceptions": []}, "(bootstrap default)"
    raise ValidationError(
        "FAIL-HARD network-policy.yml assente sul base (usare "
        "--allow-missing-base-policy solo per bootstrap iniziale)"
    )


def is_dual_stack(policy: dict[str, Any]) -> bool:
    return trim(policy.get("default_stack")) == "dual-stack-ipv6-first"


def policy_errors(policy: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    default_stack = trim(policy.get("default_stack"))
    if default_stack not in ("ipv6-only", "dual-stack-ipv6-first"):
        errors.append(
            "default_stack deve essere 'dual-stack-ipv6-first' (o legacy 'ipv6-only'); "
            f"trovato: '{default_stack or 'vuoto'}'"
        )
    edge = policy.get("edge") if isinstance(policy.get("edge"), dict) else {}
    if trim(edge.get("gateway_mode_ipv6")) != "routed":
        errors.append("edge.gateway_mode_ipv6 deve essere routed")
    if trim(edge.get("nat")) != "none":
        errors.append("edge.nat deve essere none")
    if trim(edge.get("host_firewalling")) != "none":
        errors.append("edge.host_firewalling deve essere none")
    if default_stack == "dual-stack-ipv6-first":
        if trim(policy.get("ipv6_first")).lower() != "true":
            errors.append("ipv6_first deve essere true")
        if trim(policy.get("ipv4_fallback")).lower() != "true":
            errors.append("ipv4_fallback deve essere true")
        if trim(edge.get("ipv4_ingress")) != "forbidden":
            errors.append("edge.ipv4_ingress deve essere forbidden")
        if trim(edge.get("ingress_filtering")) != "upstream-router":
            errors.append("edge.ingress_filtering deve essere upstream-router")
        if trim(edge.get("egress_filtering")) != "upstream-router":
            errors.append("edge.egress_filtering deve essere upstream-router")
    return errors


def parse_exceptions(policy: dict[str, Any]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    raw_exceptions = policy.get("exceptions", [])
    if not isinstance(raw_exceptions, list):
        emit("NETWORK-POLICY-WARNING: exceptions non è una lista; ignorata", err=True)
        return result
    for item in raw_exceptions:
        if not isinstance(item, dict):
            emit("NETWORK-POLICY-WARNING: eccezione malformata ignorata", err=True)
            continue
        service = trim(item.get("service"))
        stack = trim(item.get("stack"))
        scope = trim(item.get("scope"))
        approved_by = trim(item.get("approved_by"))
        reason = trim(item.get("reason"))
        review_after = trim(item.get("review_after"))
        if (
            not service
            or stack != "dual-stack"
            or scope not in ("egress-only", "ingress-and-egress")
            or not approved_by
            or not review_after
        ):
            emit(
                f"NETWORK-POLICY-WARNING: eccezione malformata ignorata "
                f"(service='{service}' stack='{stack}' scope='{scope}')",
                err=True,
            )
            continue
        if "<" in approved_by or ">" in approved_by:
            emit(
                f"NETWORK-POLICY-WARNING: eccezione per '{service}' ignorata: "
                "approved_by placeholder/non valido",
                err=True,
            )
            continue
        if not REVIEW_RE.match(review_after):
            emit(
                f"NETWORK-POLICY-WARNING: eccezione per '{service}' ignorata: "
                "review_after non è YYYY-MM-DD",
                err=True,
            )
            continue
        try:
            dt.date.fromisoformat(review_after)
        except ValueError:
            emit(
                f"NETWORK-POLICY-WARNING: eccezione per '{service}' ignorata: "
                "review_after data non valida",
                err=True,
            )
            continue
        entry = result.setdefault(
            service,
            {
                "valid": False,
                "expired": False,
                "scope": "",
                "review": "",
                "reason": reason,
                "approved_by": approved_by,
            },
        )
        if review_after < DATE_TODAY:
            entry["expired"] = True
            if not entry["review"]:
                entry["review"] = review_after
        else:
            entry["valid"] = True
            if entry["scope"] != "ingress-and-egress":
                entry["scope"] = scope
            entry["review"] = review_after
            entry["reason"] = reason
            entry["approved_by"] = approved_by
    return result


def check_expiry(base: str, policy_ref: str | None = None) -> int:
    ref = policy_ref or base
    policy, source = load_policy(ref, allow_missing=False)
    errors = policy_errors(policy)
    if errors:
        for error in errors:
            emit(f"NETWORK-POLICY-FAIL: {error} su {ref}", err=True)
        return 2
    exceptions = parse_exceptions(policy)
    fail = 0
    if not exceptions:
        emit(f"check-network-policy: nessuna eccezione dual-stack in {source}")
    today = dt.date.today()
    for service, entry in exceptions.items():
        review_after = entry["review"]
        if entry["expired"] and not entry["valid"]:
            emit(
                f"NETWORK-POLICY-EXPIRED: service='{service}' scope='{entry['scope']}' "
                f"review_after={review_after} (scaduta, richiede rinnovo umano)",
                err=True,
            )
            fail = 1
            continue
        emit(
            f"check-network-policy: exception attiva service={service} "
            f"scope={entry['scope']} review_after={review_after} "
            f"approved_by={entry['approved_by']}"
        )
        try:
            days_left = (dt.date.fromisoformat(review_after) - today).days
        except ValueError:
            continue
        if days_left <= 30:
            emit(
                f"NETWORK-POLICY-WARNING: eccezione per '{service}' scade tra "
                f"{days_left} giorni ({review_after})",
                err=True,
            )
    if fail:
        return 1
    emit(f"check-network-policy: scadenze OK (policy {ref}, oggi {DATE_TODAY})")
    return 0


def collect_text_values(value: Any) -> list[str]:
    if isinstance(value, dict):
        out: list[str] = []
        for item in value.values():
            out.extend(collect_text_values(item))
        return out
    if isinstance(value, list):
        out = []
        for item in value:
            out.extend(collect_text_values(item))
        return out
    return [sval(value)] if sval(value) else []


def check_compose_data(
    path: str,
    data: dict[str, Any],
    exceptions: dict[str, dict[str, Any]],
    dual_stack: bool = False,
) -> tuple[list[str], int, int]:
    violations: list[str] = []
    allowed_count = 0
    warning_count = 0
    stack_name = trim(data.get("name")) or Path(path).parent.name
    services = data.get("services") if isinstance(data.get("services"), dict) else {}

    def emit_result(
        service: str, stack: str, items: list[tuple[str, str, str]]
    ) -> None:
        nonlocal allowed_count, warning_count
        for kind, loc, msg in items:
            target = service or stack or "*"
            label = service or stack
            if kind == "hard":
                violations.append(
                    f"VIOLATION|{loc}|service={label}|hardening/isolamento host vietato "
                    f"(richiede approvazione umana su file protetto)|{msg}"
                )
                continue
            ex = exceptions.get(target)
            if ex and ex["valid"]:
                scope = ex["scope"]
                if scope == "ingress-and-egress" or (
                    scope == "egress-only" and kind != "ingress"
                ):
                    allowed_count += 1
                    emit(
                        f"NETWORK-POLICY-ALLOWED: {loc} service={target} scope={scope} "
                        f"review_after={ex['review']} — {msg}"
                    )
                    continue
                if kind == "ingress" and scope == "egress-only":
                    violations.append(
                        f"VIOLATION|{loc}|service={target}|eccezione egress-only non copre "
                        f"ingresso IPv4|{msg}"
                    )
                    continue
            if ex and ex["expired"]:
                violations.append(
                    f"VIOLATION|{loc}|service={target}|eccezione scaduta "
                    f"(review_after={ex['review']})|{msg}"
                )
                continue
            violations.append(
                f"VIOLATION|{loc}|service={label}|nessuna eccezione dual-stack approvata "
                f"sul branch base|{msg}"
            )
            warning_count += 0

    for svc in sorted(services):
        cfg = services[svc]
        if not isinstance(cfg, dict):
            continue
        items: list[tuple[str, str, str]] = []
        base = f"{path}:services.{svc}"

        for key in ("network_mode", "pid", "ipc", "uts"):
            value = cfg.get(key)
            if value is not None and not isinstance(value, (dict, list)) and trim(value).lower() == "host":
                items.append(
                    (
                        "hard",
                        f"{base}.{key}",
                        f"{key}: host vietato (bypass isolamento host; richiede "
                        "approvazione umana su file protetto)",
                    )
                )
        if truthy(cfg.get("privileged")):
            items.append(
                (
                    "hard",
                    f"{base}.privileged",
                    "privileged: true vietato (richiede approvazione umana su file protetto)",
                )
            )
        cap_add = cfg.get("cap_add")
        caps: list[str] = []
        if isinstance(cap_add, list):
            caps = [sval(x) for x in cap_add]
        elif cap_add is not None and not isinstance(cap_add, dict):
            caps = sval(cap_add).split(",")
        for cap in caps:
            normalized = trim(cap).upper()
            normalized = re.sub(r"^CAP_", "", normalized)
            if normalized in BROAD_CAPS:
                items.append(
                    (
                        "hard",
                        f"{base}.cap_add",
                        f"cap_add largo vietato: {trim(cap)} (richiede approvazione "
                        "umana su file protetto)",
                    )
                )
        volumes = cfg.get("volumes")
        if isinstance(volumes, list):
            for idx, vol in enumerate(volumes, start=1):
                src = ""
                if isinstance(vol, dict):
                    src = sval(vol.get("source")) or sval(vol.get("src"))
                elif isinstance(vol, str):
                    src = vol.split(":", 2)[0]
                src = trim(src)
                critical = critical_host_path(src)
                if critical:
                    items.append(
                        (
                            "hard",
                            f"{base}.volumes[{idx}]",
                            f"bind-mount critico host vietato: {src} ({critical})",
                        )
                    )
        networks = cfg.get("networks")
        if isinstance(networks, dict):
            for net in sorted(networks):
                ncfg = networks[net]
                if isinstance(ncfg, dict) and "ipv4_address" in ncfg:
                    items.append(
                        (
                            "network",
                            f"{base}.networks.{net}.ipv4_address",
                            f"ipv4_address vietato in ipv6-only: {sval(ncfg.get('ipv4_address'))}",
                        )
                    )
        ports = cfg.get("ports")
        if isinstance(ports, list):
            for idx, port in enumerate(ports, start=1):
                ploc = f"{base}.ports[{idx}]"
                if isinstance(port, dict):
                    host_ip = trim(port.get("host_ip")) if "host_ip" in port else ""
                    if not host_ip:
                        items.append(
                            (
                                "ingress",
                                ploc,
                                "porta pubblicata senza host_ip IPv6 esplicito [::] "
                                "(IPv4 implicito)",
                            )
                        )
                    elif has_ipv4(host_ip) or host_ip == "0.0.0.0":
                        items.append(("ingress", ploc, f"host_ip IPv4: {host_ip}"))
                    elif ":" not in host_ip:
                        items.append(
                            ("ingress", ploc, f"host_ip non IPv6 esplicito: {host_ip}")
                        )
                else:
                    entry = unquote(sval(port))
                    if not entry:
                        continue
                    if entry.startswith("[::]") or entry.startswith(":::"):
                        continue
                    if has_ipv4(entry) or "0.0.0.0" in entry:
                        items.append(("ingress", ploc, f"binding porta IPv4: {entry}"))
                    elif ":" in entry or entry.isdigit():
                        items.append(
                            (
                                "ingress",
                                ploc,
                                f"porta pubblicata senza [::] esplicito (IPv4 implicito): {entry}",
                            )
                        )
        for value in collect_text_values(cfg):
            if "docker.sock" in value:
                items.append(
                    (
                        "hard",
                        f"{base}",
                        f"riferimento a docker.sock vietato: {value[:120]}",
                    )
                )
                break
        if any("0.0.0.0" in value for value in collect_text_values(cfg)):
            # Il controllo porte copre già i casi tipici; questo preserva il
            # rilevamento testuale dell'old AWK anche fuori da `ports:`.
            if not any("0.0.0.0" in item[2] for item in items):
                items.append(
                    (
                        "ingress",
                        f"{base}",
                        "binding 0.0.0.0 vietato in ipv6-only",
                    )
                )
        emit_result(svc, stack_name, items)

    top_items: list[tuple[str, str, str]] = []
    top_networks = data.get("networks")
    if isinstance(top_networks, dict):
        for net in sorted(top_networks):
            nd = top_networks[net]
            if not isinstance(nd, dict):
                continue
            base = f"{path}:networks.{net}"
            if truthy(nd.get("enable_ipv4")) and not dual_stack:
                top_items.append(
                    ("network", f"{base}.enable_ipv4", "enable_ipv4: true in ipv6-only")
                )
            driver_opts = nd.get("driver_opts")
            if isinstance(driver_opts, dict):
                for opt in sorted(driver_opts):
                    opt_l = opt.lower()
                    val = driver_opts[opt]
                    if "enable_ipv4" in opt_l and truthy(val) and not dual_stack:
                        top_items.append(
                            (
                                "network",
                                f"{base}.driver_opts.{opt}",
                                f"opzione IPv4 attiva: {opt}",
                            )
                        )
                    if "enable_ip_masquerade" in opt_l and truthy(val) and not dual_stack:
                        top_items.append(
                            (
                                "network",
                                f"{base}.driver_opts.{opt}",
                                f"masquerade/NAT IPv4 attivo: {opt}",
                            )
                        )
                    if "gateway_mode_ipv6" in opt_l and trim(val).lower() == "nat":
                        top_items.append(
                            (
                                "network",
                                f"{base}.driver_opts.{opt}",
                                "NAT66/gateway_mode_ipv6 nat non ammesso (usare routed)",
                            )
                        )
            if "ipv4_address" in nd:
                top_items.append(
                    (
                        "network",
                        f"{base}.ipv4_address",
                        f"ipv4_address vietato in ipv6-only: {sval(nd.get('ipv4_address'))}",
                    )
                )
            ipam = nd.get("ipam")
            if isinstance(ipam, dict) and isinstance(ipam.get("config"), list):
                for idx, cfg in enumerate(ipam["config"], start=1):
                    if not isinstance(cfg, dict):
                        continue
                    for key in ("subnet", "gateway", "ip_range", "host_bind", "base"):
                        if key in cfg:
                            val = sval(cfg.get(key))
                            if has_ipv4(val) and not dual_stack:
                                top_items.append(
                                    (
                                        "network",
                                        f"{base}.ipam.config[{idx}].{key}",
                                        f"subnet/gateway IPv4 in ipv6-only: {val}",
                                    )
                                )
    if top_items:
        emit_result("", stack_name, top_items)
    return violations, allowed_count, warning_count


def select_compose_files(base: str, head: str) -> list[str]:
    files: list[str] = []
    for path in changed_paths(base, head, "ACMR"):
        if not path.endswith((".yml", ".yaml")):
            continue
        if not (
            re.search(r"(^|/)(docker-)?compose[^/]*\.ya?ml$", path)
            or re.search(r"^stacks/.*\.ya?ml$", path)
        ):
            continue
        if Path(path).is_file() and path not in files:
            files.append(path)
    for path in sorted(Path("stacks").glob("*/compose.yml")) if Path("stacks").exists() else []:
        rel = path.as_posix()
        if rel not in files:
            files.append(rel)
    return files


def check_network(base: str, head: str, allow_missing: bool, policy_ref: str | None = None) -> int:
    ref = policy_ref or base
    try:
        policy, source = load_policy(ref, allow_missing)
    except ValidationError as exc:
        emit(f"check-network-policy: {exc}", err=True)
        return 2
    errors = policy_errors(policy)
    if errors:
        for error in errors:
            emit(f"NETWORK-POLICY-FAIL: {error} su {ref}", err=True)
        return 2
    dual_stack = is_dual_stack(policy)
    exceptions = parse_exceptions(policy)
    files = select_compose_files(base, head)
    if not files:
        emit("check-network-policy: nessun file Compose da analizzare")
        return 0
    total_violations = 0
    total_allowed = 0
    for path in files:
        if not Path(path).is_file():
            emit(f"check-network-policy: file non trovato: {path}", err=True)
            return 2
        try:
            data = yaml.safe_load(Path(path).read_text(encoding="utf-8"))
        except (OSError, yaml.YAMLError) as exc:
            emit(f"check-network-policy: errore YAML Compose in {path}: {exc}", err=True)
            return 2
        if not isinstance(data, dict):
            emit(f"check-network-policy: {path} non è una mappa Compose valida", err=True)
            return 2
        violations, allowed, _ = check_compose_data(path, data, exceptions, dual_stack=dual_stack)
        for violation in violations:
            status, rest = violation.split("|", 1)
            emit(f"NETWORK-POLICY-{status}: {rest}", err=True)
            total_violations += 1
        total_allowed += allowed
    emit(
        f"check-network-policy: parser=python-yaml; modalita="
        f"{'dual-stack-ipv6-first' if dual_stack else 'ipv6-only'}; "
        f"analizzati {len(files)} file Compose (policy da {source}, oggi {DATE_TODAY}): "
        f"{total_violations} violazioni, {total_allowed} eccezioni applicate"
    )
    return 1 if total_violations else 0


# ---------------------------------------------------------------------------
# Protected paths
# ---------------------------------------------------------------------------

def is_protected(path: str, head_branch: str, onboarding_branch: str) -> bool:
    if head_branch == onboarding_branch and path in (
        ".ai/CONTEXT.md",
        ".ai/NETWORK.md",
    ):
        return False
    patterns = (
        ".github/*",
        ".gitlab-ci.yml",
        ".gitlab/*",
        ".gitea/*",
        ".forgejo/*",
        "examples/ci/*",
        "CODEOWNERS",
        "*/CODEOWNERS",
        "*CODEOWNERS.example",
        "scripts/*",
        "network-policy.yml",
        "policy/network-policy.yml",
        "AGENTS.md",
        ".ai/*",
        "config/*",
        "infra/*",
        "roles/*",
        "playbooks/*",
        "inventory/*",
        "ansible.cfg",
        "requirements.yml",
        "tools/*",
        "filter_plugins/*",
        "flake.nix",
        "flake.lock",
        "lib/*",
        "modules/*",
        "hosts/*",
    )
    for pattern in patterns:
        if fnmatch.fnmatch(path, pattern):
            return True
    if any(token in path for token in ("sshd_config", "authorized_keys", "nftables", "systemd")):
        return True
    if path.endswith((".nft", ".service", ".timer")) or "/fstab" in path or "sysctl" in path:
        return True
    return False


def check_protected(
    base: str,
    head: str,
    head_branch: str,
    actor: str,
    max_files: int,
    max_stacks: int,
    onboarding_branch: str,
) -> int:
    if not git_verify(base):
        emit(f"check-protected-paths: ref base non trovata: {base}", err=True)
        return 2
    if not git_verify(head):
        emit(f"check-protected-paths: ref head non trovata: {head}", err=True)
        return 2
    if not head_branch:
        proc = run(
            [
                "git",
                "rev-parse",
                "--abbrev-ref",
                head,
            ]
        )
        head_branch = proc.stdout.strip() if proc.returncode == 0 else ""
        if not head_branch or head_branch == "HEAD":
            head_branch = (
                os.environ.get("GITHUB_HEAD_REF")
                or os.environ.get("CI_MERGE_REQUEST_SOURCE_BRANCH_NAME")
                or run(["git", "branch", "--show-current"]).stdout.strip()
            )
    changed = changed_paths(base, head)
    if not changed:
        emit(f"check-protected-paths: nessun file modificato tra {base} e {head}")
        return 0
    agent_branch = bool(re.search(os.environ.get("AGENT_BRANCH_PATTERN", "^ai/"), head_branch))
    agent_actor = bool(actor and AGENT_ACTOR_RE.search(actor))
    if not agent_branch and not agent_actor:
        emit(
            f"check-protected-paths: branch '{head_branch}' e actor "
            f"'{actor or '<nessuno>'}' non agent: solo informativo"
        )
        for path in changed:
            emit(f"  modified: {path}")
        return 0
    reason = f"branch '{head_branch}'" if agent_branch else f"actor '{actor}'"
    if agent_branch and agent_actor:
        reason = f"branch '{head_branch}' + actor '{actor}'"
    emit(
        f"check-protected-paths: attore agente rilevato ({reason}) "
        f"(base {merge_base(base, head)}, head {head})"
    )
    violations = 0
    for path in changed:
        if is_protected(path, head_branch, onboarding_branch):
            emit(
                f"PROTECTED-PATH-VIOLATION: {path} non può essere modificato da un "
                f"attore agente ({reason})",
                err=True,
            )
            violations += 1
    stacks = sorted(
        {
            path.split("/")[1]
            for path in changed
            if path.startswith("stacks/") and len(path.split("/")) > 2
            and not path.split("/")[1].startswith("_")
        }
    )
    if len(changed) > max_files:
        emit(
            f"BLAST-RADIUS-VIOLATION: {len(changed)} file modificati (massimo {max_files})",
            err=True,
        )
        violations += 1
    if len(stacks) > max_stacks:
        emit(
            f"BLAST-RADIUS-VIOLATION: {len(stacks)} stack impattati "
            f"(massimo {max_stacks}): {' '.join(stacks)}",
            err=True,
        )
        violations += 1
    out_of_scope = [path for path in changed if not path.startswith("stacks/")]
    if head_branch == onboarding_branch:
        out_of_scope = [
            path
            for path in out_of_scope
            if path not in (".ai/CONTEXT.md", ".ai/NETWORK.md")
        ]
    if out_of_scope:
        emit(
            "BLAST-RADIUS-VIOLATION: attore agente limitato a stacks/, "
            "file fuori perimetro:",
            err=True,
        )
        for path in out_of_scope:
            emit(f"  {path}", err=True)
        violations += 1
    if violations:
        emit(f"check-protected-paths: FAIL ({violations} violazioni)", err=True)
        return 1
    emit(f"check-protected-paths: OK ({len(changed)} file, {len(stacks)} stack)")
    return 0


# ---------------------------------------------------------------------------
# Static checks
# ---------------------------------------------------------------------------

class StaticReport:
    def __init__(self, strict: bool) -> None:
        self.strict = strict
        self.failures = 0

    def pass_(self, msg: str) -> None:
        print(f"PASS: {msg}")

    def skip(self, msg: str) -> None:
        if self.strict:
            self.fail(msg + " (--strict)")
        else:
            print(f"SKIPPED: {msg}")

    def fail(self, msg: str) -> None:
        self.failures += 1
        print(f"FAIL: {msg}", file=sys.stderr)


def cmd_available(name: str) -> bool:
    return shutil.which(name) is not None


def image_pinned(image: str) -> bool:
    if "@sha256:" in image:
        return True
    last = image.rsplit("/", 1)[-1]
    if ":" not in last:
        return False
    tag = last.rsplit(":", 1)[1]
    return tag.lower() not in FLOATING_TAGS


def check_static(strict: bool) -> int:
    rep = StaticReport(strict)
    files = tracked_files()

    print("== 1. Sintassi YAML e Python ==")
    yaml_errors: list[str] = []
    for path in files:
        if path.endswith((".yml", ".yaml")) and Path(path).is_file():
            try:
                list(yaml.safe_load_all(Path(path).read_text(encoding="utf-8")))
            except Exception as exc:  # noqa: BLE001
                yaml_errors.append(f"{path}: {exc}")
    if yaml_errors:
        for err in yaml_errors:
            rep.fail(f"YAML non valido: {err}")
    else:
        rep.pass_(f"YAML parse ({sum(p.endswith(('.yml', '.yaml')) for p in files)} file)")
    py_errors: list[str] = []
    for path in files:
        if path.endswith(".py") and Path(path).is_file():
            try:
                ast.parse(Path(path).read_text(encoding="utf-8"), filename=path)
            except SyntaxError as exc:
                py_errors.append(f"{path}: {exc}")
    if py_errors:
        for err in py_errors:
            rep.fail(f"Python non valido: {err}")
    else:
        rep.pass_("sintassi Python (tools/*.py)")

    print("== 2. yamllint / ansible-lint / syntax-check ==")
    if cmd_available("yamllint"):
        proc = run(["yamllint", "-q", "."])
        if proc.returncode == 0:
            rep.pass_("yamllint")
        else:
            rep.fail(f"yamllint: {proc.stdout.strip()} {proc.stderr.strip()}")
    else:
        rep.skip("yamllint non installato")
    if cmd_available("ansible-lint"):
        proc = run(["ansible-lint"])
        if proc.returncode == 0:
            rep.pass_("ansible-lint")
        else:
            rep.fail(f"ansible-lint: {proc.stdout.strip()} {proc.stderr.strip()}")
    else:
        rep.skip("ansible-lint non installato")
    playbooks = sorted(Path("playbooks").glob("*.yml")) if Path("playbooks").exists() else []
    if cmd_available("ansible-playbook"):
        syntax_fail = 0
        for pb in playbooks:
            proc = run(["ansible-playbook", "--syntax-check", "-i", "inventory/hosts.yml.example", str(pb)])
            if proc.returncode != 0:
                rep.fail(f"ansible-playbook --syntax-check {pb}: {proc.stderr.strip()}")
                syntax_fail += 1
        if not syntax_fail:
            rep.pass_(f"ansible-playbook --syntax-check ({len(playbooks)} playbook)")
    else:
        rep.skip("ansible-playbook non installato: syntax-check/playbooks non eseguito")

    print("== 3. Docker Compose ==")
    compose_files = sorted(Path("stacks").glob("*/compose.yml")) if Path("stacks").exists() else []
    if cmd_available("docker") and run(["docker", "compose", "version"]).returncode == 0:
        if not compose_files:
            rep.skip("nessun compose.yml sotto stacks/")
        for cf in compose_files:
            proc = run(["docker", "compose", "-f", str(cf), "config", "--quiet"])
            if proc.returncode == 0:
                rep.pass_(f"docker compose config --quiet {cf}")
            else:
                rep.fail(f"docker compose config --quiet {cf}: {proc.stderr.strip()}")
    else:
        rep.skip("docker compose non installato/daemon non raggiungibile")

    print("== 4. Immagini pinnate ==")
    image_fail = 0
    for cf in compose_files:
        data = yaml.safe_load(Path(cf).read_text(encoding="utf-8"))
        services = data.get("services", {}) if isinstance(data, dict) else {}
        for svc, cfg in services.items() if isinstance(services, dict) else []:
            if not isinstance(cfg, dict):
                continue
            image = sval(cfg.get("image"))
            if image and not image_pinned(image):
                rep.fail(f"immagine non pinnata/tag flottante '{image}' in {cf}:{svc}")
                image_fail += 1
    # Pin delle immagini opt-in nei defaults dei ruoli.
    for defaults_path in sorted(Path("roles").glob("*/defaults/main.yml")) if Path("roles").exists() else []:
        data = yaml.safe_load(defaults_path.read_text(encoding="utf-8")) or {}
        if not isinstance(data, dict):
            continue
        for key, value in data.items():
            if key.endswith("_image") and isinstance(value, str) and value.strip():
                if not image_pinned(value):
                    rep.fail(f"immagine non pinnata '{key}={value}' in {defaults_path}")
                    image_fail += 1
    if not image_fail:
        rep.pass_("immagini pinnate (Compose e defaults ruoli)")

    print("== 5. Hardening stack Compose ==")
    hardening_errors: list[str] = []
    for cf in compose_files:
        if cf.parent.name == "_network":
            continue
        data = yaml.safe_load(Path(cf).read_text(encoding="utf-8")) or {}
        services = data.get("services", {}) if isinstance(data, dict) else {}
        for svc, cfg in services.items() if isinstance(services, dict) else []:
            if not isinstance(cfg, dict):
                continue
            label = f"{cf}:{svc}"
            user = trim(cfg.get("user"))
            if not user or user == "root" or user == "0" or user.startswith("0:"):
                hardening_errors.append(f"{label}: user non-root esplicito mancante")
            sec = cfg.get("security_opt") or []
            if not isinstance(sec, list) or "no-new-privileges:true" not in [sval(x) for x in sec]:
                hardening_errors.append(f"{label}: security_opt no-new-privileges:true mancante")
            cap_drop = cfg.get("cap_drop") or []
            if not isinstance(cap_drop, list) or "ALL" not in [sval(x) for x in cap_drop]:
                hardening_errors.append(f"{label}: cap_drop ALL mancante")
            if cfg.get("read_only") is not True:
                hardening_errors.append(f"{label}: read_only: true mancante")
            if trim(cfg.get("restart")) != "unless-stopped":
                hardening_errors.append(f"{label}: restart: unless-stopped mancante")
            hc = cfg.get("healthcheck")
            if not isinstance(hc, dict) or hc.get("disable") is True or not hc.get("test"):
                hardening_errors.append(f"{label}: healthcheck reale obbligatorio (disable vietato)")
            logging = cfg.get("logging")
            if not isinstance(logging, dict) or logging.get("driver") != "json-file":
                hardening_errors.append(f"{label}: logging json-file mancante")
            else:
                opts = logging.get("options") or {}
                if not isinstance(opts, dict) or not opts.get("max-size") or not opts.get("max-file"):
                    hardening_errors.append(f"{label}: logging options max-size/max-file mancanti")
            if not (cfg.get("mem_limit") or (isinstance(cfg.get("deploy"), dict) and cfg["deploy"].get("resources", {}).get("limits", {}).get("memory"))):
                hardening_errors.append(f"{label}: limite memoria mancante")
            if not cfg.get("pids_limit") and not cfg.get("cpus"):
                hardening_errors.append(f"{label}: limite risorse (pids_limit/cpus) mancante")
    for err in hardening_errors:
        rep.fail(err)
    if not hardening_errors:
        rep.pass_("hardening Compose (user, cap_drop, read_only, healthcheck, log, risorse)")

    print("== 6. Segreti e file tracciati ==")
    bad_env = [
        path
        for path in files
        if re.search(r"(^|/)\.env($|\.)", path)
        and not path.endswith("/.env.example")
        and path != ".env.example"
        and not path.endswith(".env.example")
    ]
    if bad_env:
        rep.fail(f"file .env tracciato in Git: {' '.join(bad_env)}")
    else:
        rep.pass_("nessun file .env reale tracciato")
    secret_hits: list[str] = []
    for path in files:
        if path == "tools/validate_repo.py" or not Path(path).is_file():
            continue
        try:
            text = Path(path).read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        if SECRET_RE.search(text):
            secret_hits.append(path)
    if secret_hits:
        rep.fail("pattern segreto rilevato nei file tracciati: " + " ".join(secret_hits))
    else:
        rep.pass_("pattern segreti minimi")
    if cmd_available("gitleaks"):
        proc = run(["gitleaks", "detect", "--source", ".", "--no-git", "--redact", "--verbose"])
        if proc.returncode == 0:
            rep.pass_("gitleaks")
        else:
            rep.fail("gitleaks ha rilevato possibili segreti")
    else:
        rep.skip("gitleaks non installato")

    print("== 7. Scansione IP non documentali ==")
    allowed_text_ext = (".yml", ".yaml", ".json", ".example", ".py", ".j2", ".sh", ".nft", ".cfg")
    ip_hits: list[str] = []
    for path in files:
        if path == "tools/validate_repo.py" or not Path(path).is_file():
            continue
        if path.startswith(("docs/", "logs/", "runtime/", ".git/")) or path.endswith(".md"):
            continue
        if not (path.endswith(allowed_text_ext) or path.startswith(("stacks/", "roles/", "playbooks/", "inventory/", "tools/", ".gitea/"))):
            continue
        text = Path(path).read_text(encoding="utf-8", errors="ignore")
        for lineno, line in enumerate(text.splitlines(), start=1):
            for match in IPV4_RE.finditer(line):
                ip = match.group(0)
                if ip == "0.0.0.0" or ip == "127.0.0.1":
                    continue
                if ip.startswith(("192.0.2.", "198.51.100.", "203.0.113.")):
                    continue
                ip_hits.append(f"{path}:{lineno}: IPv4 non documentale ({ip})")
            for match in IPV6_SCAN_RE.finditer(line):
                ip = match.group(0)
                try:
                    ipaddress.IPv6Address(ip)
                except ValueError:
                    # Evita falsi positivi su orari (es. 06:00:00) e frammenti YAML.
                    continue
                if ip.startswith("2001:db8:") or ip.startswith("fd") or ip in ("::1", "::"):
                    continue
                ip_hits.append(f"{path}:{lineno}: IPv6 non documentale ({ip})")
    for hit in sorted(set(ip_hits)):
        rep.fail(hit)
    if not ip_hits:
        rep.pass_("nessun IP reale/non documentale in code/config")

    print("== 8. Configurazione Docker Engine ==")
    daemon_defaults = Path("roles/docker_engine/defaults/main.yml")
    daemon_template = Path("roles/docker_engine/templates/daemon.json.j2")
    if daemon_defaults.is_file() and daemon_template.is_file():
        defaults = yaml.safe_load(daemon_defaults.read_text(encoding="utf-8")) or {}
        template = daemon_template.read_text(encoding="utf-8")
        problems: list[str] = []
        if defaults.get("docker_ipv6") is not True:
            problems.append("docker_ipv6 deve essere true")
        if defaults.get("docker_ip6tables") is not True:
            problems.append("docker_ip6tables deve essere true")
        if defaults.get("docker_ip_forward") is not True:
            problems.append("docker_ip_forward deve essere true")
        if ":" not in str(defaults.get("docker_fixed_cidr_v6", "")):
            problems.append("docker_fixed_cidr_v6 IPv6 mancante")
        for needle in ("ipv6", "fixed-cidr-v6", "ip6tables", "ip-forward", "max-size", "max-file"):
            if needle not in template:
                problems.append(f"template daemon.json.j2 privo di {needle}")
        old_daemon = Path("config/docker/daemon.json.example")
        if old_daemon.is_file():
            try:
                old = __import__("json").loads(old_daemon.read_text(encoding="utf-8"))
                if old.get("ipv6") is not True or old.get("ip6tables") is not True or old.get("ip-forward") is not True:
                    problems.append("config/docker/daemon.json.example incoerente")
            except Exception as exc:  # noqa: BLE001
                problems.append(f"config/docker/daemon.json.example non valido: {exc}")
        for problem in problems:
            rep.fail(problem)
        if not problems:
            rep.pass_("daemon.json regime IPv6 + log rotation")
    else:
        rep.fail("roles/docker_engine/defaults/main.yml o template daemon.json.j2 assente")

    print("== 9. Prompt bloat ==")
    ai_max_bytes = int(os.environ.get("AI_MAX_BYTES", "131072"))
    ai_max_lines = int(os.environ.get("AI_MAX_LINES", "2500"))
    ai_max_tokens = int(os.environ.get("AI_MAX_TOKENS", "32768"))

    def measure(paths: list[Path]) -> tuple[int, int, int, int]:
        total_b = total_l = count = 0
        for p in paths:
            if not p.is_file():
                continue
            data = p.read_bytes()
            total_b += len(data)
            total_l += data.count(b"\n")
            count += 1
        return count, total_b, total_l, (total_b + 3) // 4

    full_ai = sorted(Path(".ai").glob("*.md")) + sorted(Path(".ai/prompts").glob("*.md"))
    count, b, lines, tokens = measure(full_ai)
    print(f"prompt-bloat (a) intera .ai/: {count} file, {b} byte, {lines} righe, ~{tokens} token")
    daily = [
        Path("AGENTS.md"),
        Path(".ai/CONTEXT.md"),
        Path(".ai/NETWORK.md"),
        Path(".ai/QUEUE.md"),
        Path(".ai/RUNBOOK.md"),
    ] + [p for p in sorted(Path(".ai/prompts").glob("*.md")) if p.name != "onboarding.md"]
    dcount, db, dlines, dtokens = measure(daily)
    print(
        f"prompt-bloat (b) set 06:00: {dcount} file, {db} byte, {dlines} righe, ~{dtokens} token"
    )
    bloat_fail = False
    for label, val, limit in (
        ("set 06:00 byte", db, ai_max_bytes),
        ("set 06:00 righe", dlines, ai_max_lines),
        ("set 06:00 token", dtokens, ai_max_tokens),
        (".ai completo byte", b, ai_max_bytes),
        (".ai completo righe", lines, ai_max_lines),
        (".ai completo token", tokens, ai_max_tokens),
    ):
        if val > limit:
            rep.fail(f"prompt bloat {label}: {val} > {limit}")
            bloat_fail = True
    if not bloat_fail:
        rep.pass_(f"limiti prompt bloat rispettati ({ai_max_bytes}b/{ai_max_lines}r/{ai_max_tokens}t)")

    print("== 10. Line endings LF ==")
    crlf: list[str] = []
    for path in files:
        p = Path(path)
        if not p.is_file():
            continue
        data = p.read_bytes()
        if b"\x00" not in data and b"\r\n" in data:
            crlf.append(path)
    if crlf:
        rep.fail("file con CRLF: " + " ".join(crlf))
    else:
        rep.pass_("nessun file tracciato con CRLF")

    print("== 11. Workflow Gitea e template ==")
    wf_dir = Path(".gitea/workflows")
    wf_validate = wf_dir / "validate.yml"
    wf_deploy = wf_dir / "deploy.yml"
    wf_maint = wf_dir / "maintenance.yml"
    missing_wf = [str(p) for p in (wf_validate, wf_deploy, wf_maint) if not p.is_file()]
    if missing_wf:
        rep.fail("workflow Gitea mancanti: " + " ".join(missing_wf))
    else:
        vt = wf_validate.read_text(encoding="utf-8")
        dt_ = wf_deploy.read_text(encoding="utf-8")
        mt = wf_maint.read_text(encoding="utf-8")
        if "pull_request" not in vt or "tools/validate_repo.py" not in vt:
            rep.fail("validate.yml deve girare su pull_request e richiamare tools/validate_repo.py")
        if "nix flake" not in vt:
            rep.fail("validate.yml deve includere validazione nix flake")
        if "pull_request" in dt_ or "branches: [main]" not in dt_ or "nixos-rebuild switch --flake" not in dt_:
            rep.fail("deploy.yml deve girare solo su main ed eseguire nixos-rebuild switch --flake")
        if "organic-deploy" not in dt_:
            rep.fail("deploy.yml deve usare runner isolato organic-deploy")
        if "ansible-playbook" in dt_:
            rep.fail("deploy.yml non deve piu' usare Ansible")
        if "schedule" not in mt or "tools/validate_repo.py" not in mt or "nix flake" not in mt:
            rep.fail("maintenance.yml deve essere schedulato e usare validate_repo.py + nix flake")
        mt_active = "\n".join(
            line for line in mt.splitlines() if not line.lstrip().startswith("#")
        )
        if "nixos-rebuild switch" in mt_active:
            rep.fail("maintenance.yml non deve eseguire switch (solo dry-build/read-only)")
        if not any(
            "tools/validate_repo.py" in p.read_text(encoding="utf-8")
            for p in (wf_validate, wf_deploy, wf_maint)
        ):
            rep.fail("workflow Gitea senza validate_repo.py")
        if Path(".github/workflows").exists():
            rep.fail(".github/workflows ancora attivo: target GitOps è Gitea")
        if not Path(".gitea/PULL_REQUEST_TEMPLATE.md").is_file():
            rep.fail(".gitea/PULL_REQUEST_TEMPLATE.md assente")
        if not missing_wf and not rep.failures:
            rep.pass_("workflow Gitea (validate PR, deploy main, maintenance schedule)")
        elif not missing_wf:
            # evita falso positivo se altri check precedenti hanno già fallito
            pass

    print("== 12. Coerenza rete dual-stack IPv6-first, NixOS e policy ==")
    net_problems: list[str] = []
    try:
        policy = yaml.safe_load(Path("network-policy.yml").read_text(encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001
        net_problems.append(f"network-policy.yml non valido: {exc}")
        policy = {}
    if isinstance(policy, dict):
        net_problems.extend(policy_errors(policy))
    else:
        net_problems.append("network-policy.yml deve essere una mappa YAML")
        policy = {}
    dual_stack = is_dual_stack(policy)
    try:
        netdata = yaml.safe_load(Path("stacks/_network/compose.yml").read_text(encoding="utf-8"))
        nets = netdata.get("networks", {}) if isinstance(netdata, dict) else {}
        edge_net = nets.get("edge", {})
        internal_net = nets.get("internal", {})
        if edge_net.get("enable_ipv6") is not True:
            net_problems.append("stacks/_network: edge deve avere enable_ipv6: true")
        if internal_net.get("enable_ipv6") is not True:
            net_problems.append("stacks/_network: internal deve avere enable_ipv6: true")
        opts = edge_net.get("driver_opts", {})
        if opts.get("com.docker.network.bridge.gateway_mode_ipv6") != "routed":
            net_problems.append("stacks/_network: edge gateway_mode_ipv6 non routed")
        if edge_net.get("internal") is not False:
            net_problems.append("stacks/_network: edge non deve essere internal")
        if internal_net.get("internal") is not True:
            net_problems.append("stacks/_network: internal deve essere isolata")
        if dual_stack:
            if edge_net.get("enable_ipv4") is not True or internal_net.get("enable_ipv4") is not True:
                net_problems.append(
                    "stacks/_network: dual-stack richiede IPv4 attivo come fallback (non disabilitarlo forzatamente)"
                )
        elif edge_net.get("enable_ipv4") is not False or internal_net.get("enable_ipv4") is not False:
            net_problems.append("stacks/_network: ipv6-only legacy richiede enable_ipv4: false")
    except Exception as exc:  # noqa: BLE001
        net_problems.append(f"stacks/_network/compose.yml non valido: {exc}")

    # Controlli NixOS (target primario): flake, moduli, assertions, disco/report.
    nix_checks = {
        "flake.nix": ["nixosConfigurations", "sops-nix", "checks.x86_64-linux.target"],
        "lib/network-policy.nix": ["readFile", "defaultStack", "edgeGatewayModeIpv6"],
        "modules/policy-assertions.nix": ["assertions", "defaultStack", "edgeHostFirewalling", "ip6tables"],
        "modules/network-ipv6.nix": [
            "networking.firewall.enable = false",
            "net.ipv6.conf.all.forwarding",
            "addr_gen_mode",
            "rfc7217Interfaces",
            "edgeIpv4Subnet",
        ],
        "modules/docker.nix": [
            "ipv6 = true",
            "ip6tables = true",
            "iptables = true",
            '"ip-forward" = true',
            "fixed-cidr-v6",
            "autoPrune.enable = false",
        ],
        "modules/stacks.nix": ["systemd.services", "down --remove-orphans", "organic-network", "envSecrets"],
        "modules/disk-small.nix": [
            "configurationLimit",
            "nix.gc",
            "auto-optimise-store = true",
            "SystemMaxUse",
            "docker image prune",
            "docker builder prune",
        ],
        "modules/auto-upgrade.nix": [
            "system.autoUpgrade",
            "allowReboot = false",
            "organic-report@failure.service",
        ],
        "modules/report.nix": ["TimeoutStartSec = 30", "organic-report@", "%i", "ORGANIC_REPORT_COMMIT"],
        "modules/secrets.nix": ["sops.templates", "defaultSopsFile", "age.keyFile", "gitea_report_token"],
        "modules/users-ssh.nix": [
            "organic-agent",
            "organic-deploy",
            "NOPASSWD",
            "PermitRootLogin",
            "/run/current-system/sw/bin/nixos-rebuild switch --rollback",
        ],
        "hosts/target/default.nix": ["organic.network", "organic.stacks", "system.stateVersion", "organic.deploy.mode"],
        "tools/organic_report.py": ["validate_report", "truncate_log", "post_gitea_status", "REQUIRED_FIELDS"],
    }
    for rel, needles in nix_checks.items():
        p = Path(rel)
        if not p.is_file():
            net_problems.append(f"NixOS file mancante: {rel}")
            continue
        text = p.read_text(encoding="utf-8", errors="ignore")
        for needle in needles:
            if needle not in text:
                net_problems.append(f"{rel}: manca '{needle}'")
        if rel == "modules/users-ssh.nix" and 'command = "ALL"' in text:
            net_problems.append("modules/users-ssh.nix: sudoers ALL generico vietato")
    for rel in ("modules/disk-small.nix", "modules/stacks.nix"):
        p = Path(rel)
        if p.is_file():
            text = p.read_text(encoding="utf-8", errors="ignore")
            if "--volumes" in text or "volume prune" in text or "volume rm" in text:
                net_problems.append(f"{rel}: operazione distruttiva volumi vietata")

    # Controlli legacy Ansible finche' i ruoli esistono (rimozione in commit separato).
    if Path("roles").exists():
        nft_tasks = Path("roles/nftables/tasks/main.yml")
        nft_template = Path("roles/nftables/templates/organic.nft.j2")
        if not nft_tasks.is_file() or not nft_template.is_file():
            net_problems.append("roles/nftables incompleto")
        else:
            tasks_text = nft_tasks.read_text(encoding="utf-8")
            nft_text = nft_template.read_text(encoding="utf-8")
            if "host_firewalling" not in tasks_text or "none" not in tasks_text:
                net_problems.append("roles/nftables non gated su host_firewalling=none")
            for needle in ("table inet", "policy drop", "icmpv6", "iif lo", "ct state established,related"):
                if needle not in nft_text:
                    net_problems.append(f"roles/nftables template privo di '{needle}'")
        compose_module = False
        old_module = False
        for path in files:
            if not Path(path).is_file() or not path.endswith((".yml", ".yaml")):
                continue
            text = Path(path).read_text(encoding="utf-8", errors="ignore")
            if "community.docker.docker_compose_v2" in text:
                compose_module = True
            if "community.docker.docker_compose:" in text:
                old_module = True
        if not compose_module:
            net_problems.append("community.docker.docker_compose_v2 non usato (legacy Ansible)")
        if old_module:
            net_problems.append("community.docker.docker_compose (v1) vietato")
        for role, procfile, needle in (
            ("base_host", "roles/base_host/tasks/main.yml", "/usr/sbin/sshd -t -f %s"),
            ("docker_engine", "roles/docker_engine/tasks/main.yml", "dockerd --validate"),
            ("nftables", "roles/nftables/tasks/main.yml", "nft -c -f %s"),
        ):
            p = Path(procfile)
            if not p.is_file() or needle not in p.read_text(encoding="utf-8"):
                net_problems.append(f"validate esplicito mancante in {role} ({needle})")
    for problem in net_problems:
        rep.fail(problem)
    if not net_problems:
        rep.pass_("rete dual-stack IPv6-first, NixOS flake/moduli, assertions e policy coerenti")

    print("== 13. Sintassi Nix ==")
    nix_files = sorted(Path(".").glob("flake.nix")) + sorted(Path("lib").glob("*.nix")) + sorted(Path("modules").glob("*.nix")) + sorted(Path("hosts").glob("**/*.nix"))
    if not nix_files:
        rep.fail("nessun file Nix trovato")
    elif cmd_available("nix-instantiate"):
        nix_parse_fail = 0
        for nf in nix_files:
            proc = run(["nix-instantiate", "--parse", str(nf)])
            if proc.returncode != 0:
                rep.fail(f"nix-instantiate --parse {nf}: {proc.stderr.strip()}")
                nix_parse_fail += 1
        if not nix_parse_fail:
            rep.pass_(f"nix-instantiate --parse ({len(nix_files)} file Nix)")
    else:
        rep.skip("nix-instantiate/nix non installato: sintassi Nix e flake check non eseguiti")

    print()
    if rep.failures:
        print(f"VALIDATE-STATIC RESULT: FAIL ({rep.failures})")
        return 1
    print("VALIDATE-STATIC RESULT: PASS")
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", nargs="?", default="all", choices=["all", "network", "protected", "static", "expiry"])
    parser.add_argument("--base", default=None)
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--head-branch", default="")
    parser.add_argument("--actor", default=os.environ.get("GITHUB_ACTOR") or os.environ.get("GITEA_ACTOR") or "")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--allow-missing-base-policy", action="store_true")
    parser.add_argument("--check-expiry", action="store_true")
    parser.add_argument("--policy-ref", default=None, help="ref da cui leggere network-policy.yml (default: base)")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        base = resolve_base(args.base)
    except ValidationError as exc:
        emit(f"validate_repo: {exc}", err=True)
        return 2
    rc = 0
    if args.command == "expiry" or args.check_expiry:
        rc = max(rc, check_expiry(base, args.policy_ref))
    if args.command in ("network",):
        rc = max(rc, check_network(base, args.head, args.allow_missing_base_policy, args.policy_ref))
    if args.command in ("protected",):
        rc = max(
            rc,
            check_protected(
                base,
                args.head,
                args.head_branch,
                args.actor,
                int(os.environ.get("MAX_CHANGED_FILES", "10")),
                int(os.environ.get("MAX_CHANGED_STACKS", "2")),
                os.environ.get("ONBOARDING_BRANCH", "ai/onboarding"),
            ),
        )
    if args.command in ("static",):
        rc = max(rc, check_static(args.strict))
    if args.command == "all":
        if not args.check_expiry:
            rc = max(rc, check_expiry(base, args.policy_ref))
        rc = max(rc, check_network(base, args.head, args.allow_missing_base_policy, args.policy_ref))
        rc = max(
            rc,
            check_protected(
                base,
                args.head,
                args.head_branch,
                args.actor,
                int(os.environ.get("MAX_CHANGED_FILES", "10")),
                int(os.environ.get("MAX_CHANGED_STACKS", "2")),
                os.environ.get("ONBOARDING_BRANCH", "ai/onboarding"),
            ),
        )
        rc = max(rc, check_static(args.strict))
    return rc


if __name__ == "__main__":
    sys.exit(main())
