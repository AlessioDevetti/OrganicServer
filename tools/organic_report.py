#!/usr/bin/env python3
"""Report non bloccante post-upgrade NixOS per OrganicServer.

Scrive un JSON validato e troncato in runtime (UNTRUSTED RUNTIME DATA) e,
se il token è disponibile, aggiorna lo commit status Gitea con permessi minimi.
Non solleva mai eccezioni verso systemd: timeout stretti, errori loggati e
uscita 0 (il report non deve bloccare target o agente).
"""
from __future__ import annotations

import datetime as dt
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

SCHEMA_VERSION = 1
VALID_OUTCOMES = {"success", "failure"}
REQUIRED_FIELDS = {
    "schema_version",
    "timestamp_utc",
    "host",
    "outcome",
    "commit",
    "nixos_version",
    "summary",
    "logs",
}
MAX_SUMMARY_CHARS = 280
MAX_DESCRIPTION_CHARS = 140
DEFAULT_MAX_LOG_LINES = 80
DEFAULT_MAX_LOG_CHARS = 4000
CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
REDACT_RE = re.compile(
    r"(?i)\b(password|passwd|token|secret|authorization|api[_-]?key)(\s*[=:]\s*)\S+"
)


def truncate_log(text: str, max_lines: int, max_chars: int) -> str:
    """Sanifica, redige e tronca un log prima di salvarlo."""
    text = ANSI_RE.sub("", text or "")
    text = CONTROL_RE.sub("", text)
    text = REDACT_RE.sub(r"\1\2<redacted>", text)
    lines = text.splitlines()[:max_lines]
    out = "\n".join(line[:300] for line in lines)
    if len(out) > max_chars:
        out = out[: max_chars - 1].rstrip() + "…"
    return out


def validate_report(payload: dict[str, Any]) -> None:
    """Valida lo schema minimo del payload; solleva ValueError se non conforme."""
    if not isinstance(payload, dict):
        raise ValueError("report deve essere un oggetto JSON")
    missing = sorted(REQUIRED_FIELDS - set(payload))
    if missing:
        raise ValueError(f"campi obbligatori mancanti: {', '.join(missing)}")
    if payload.get("schema_version") != SCHEMA_VERSION:
        raise ValueError("schema_version non supportata")
    if payload.get("outcome") not in VALID_OUTCOMES:
        raise ValueError("outcome deve essere success o failure")
    for key in ("timestamp_utc", "host", "commit", "nixos_version", "summary", "logs"):
        if not isinstance(payload[key], str):
            raise ValueError(f"{key} deve essere stringa")
    if not payload["timestamp_utc"].endswith("Z") or "T" not in payload["timestamp_utc"]:
        raise ValueError("timestamp_utc deve essere ISO-8601 UTC")
    if len(payload["summary"]) > MAX_SUMMARY_CHARS:
        raise ValueError("summary oltre lunghezza massima")
    if len(payload["logs"]) > DEFAULT_MAX_LOG_CHARS:
        raise ValueError("logs oltre lunghezza massima")


def read_command(argv: list[str], timeout: int = 5) -> str:
    try:
        proc = subprocess.run(
            argv,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return (proc.stdout or proc.stderr or "").strip()
    except Exception:  # noqa: BLE001 - il report non deve mai fallire
        return ""


def build_report(outcome: str) -> dict[str, Any]:
    max_lines = int(os.environ.get("ORGANIC_REPORT_MAX_LOG_LINES", str(DEFAULT_MAX_LOG_LINES)))
    max_chars = int(os.environ.get("ORGANIC_REPORT_MAX_LOG_CHARS", str(DEFAULT_MAX_LOG_CHARS)))
    max_lines = max(1, min(max_lines, 500))
    max_chars = max(200, min(max_chars, 16000))

    commit = os.environ.get("ORGANIC_REPORT_COMMIT", "unknown").strip() or "unknown"
    nixos_version = read_command(["nixos-version"], timeout=5) or "unknown"
    raw_logs = read_command(
        ["journalctl", "-u", "nixos-upgrade", "-n", str(max_lines), "--no-pager"],
        timeout=8,
    )
    logs = truncate_log(raw_logs, max_lines, max_chars)
    summary = (
        f"system.autoUpgrade {outcome}: commit {commit[:12]}, "
        f"NixOS {nixos_version[:80]}"
    )[:MAX_SUMMARY_CHARS]
    payload = {
        "schema_version": SCHEMA_VERSION,
        "timestamp_utc": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": socket.gethostname(),
        "outcome": outcome,
        "commit": commit,
        "nixos_version": nixos_version[:200],
        "summary": summary,
        "logs": logs,
        "untrusted_runtime_data": True,
    }
    validate_report(payload)
    return payload


def write_report(payload: dict[str, Any], report_dir: Path) -> Path:
    report_dir.mkdir(parents=True, exist_ok=True)
    stamp = payload["timestamp_utc"].replace("-", "").replace(":", "")
    dest = report_dir / f"upgrade-report-{stamp}-{payload['outcome']}.json"
    fd, tmp_name = tempfile.mkstemp(prefix=".report-", dir=report_dir, text=True)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, ensure_ascii=True, indent=2, sort_keys=True)
            fh.write("\n")
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, dest)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
    return dest


def _warn(message: str) -> None:
    print(f"organic-report: WARN {message}", file=sys.stderr)


def post_gitea_status(payload: dict[str, Any], timeout: int = 10) -> bool:
    """Aggiorna lo commit status Gitea; logga warning espliciti e non solleva."""
    token = os.environ.get("ORGANIC_GITEA_TOKEN", "").strip()
    base_url = os.environ.get("ORGANIC_GITEA_URL", "").strip().rstrip("/")
    repo = os.environ.get("ORGANIC_GITEA_REPO", "").strip().strip("/")
    commit = str(payload.get("commit", "")).strip()
    if not token or not base_url or not repo or not commit or commit == "unknown":
        _warn("commit status Gitea saltato: token/URL/repo/commit non disponibili")
        return False
    state = "success" if payload["outcome"] == "success" else "failure"
    description = payload["summary"][:MAX_DESCRIPTION_CHARS]
    body = json.dumps(
        {
            "state": state,
            "context": "organic/auto-upgrade",
            "description": description,
        }
    ).encode("utf-8")
    url = f"{base_url}/api/v1/repos/{repo}/statuses/{commit}"
    req = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={
            "Authorization": f"token {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            if not (200 <= response.status < 300):
                _warn(
                    f"invio commit status Gitea fallito: HTTP {response.status} "
                    "(target/agente non bloccati)"
                )
                return False
            return True
    except urllib.error.HTTPError as exc:
        _warn(f"invio commit status Gitea fallito: HTTP {exc.code} {exc.reason}")
        return False
    except urllib.error.URLError as exc:
        _warn(f"invio commit status Gitea fallito: rete non raggiungibile ({exc.reason})")
        return False
    except (OSError, ValueError) as exc:
        _warn(f"invio commit status Gitea fallito: {exc}")
        return False


def main(argv: list[str]) -> int:
    outcome = argv[1] if len(argv) > 1 else "failure"
    if outcome not in VALID_OUTCOMES:
        print(f"organic-report: outcome non valido '{outcome}', uso failure", file=sys.stderr)
        outcome = "failure"
    report_dir = Path(
        os.environ.get("ORGANIC_REPORT_DIR", "/var/lib/organic-server/runtime/reports")
    )
    try:
        payload = build_report(outcome)
        validate_report(payload)
        dest = write_report(payload, report_dir)
        posted = post_gitea_status(payload)
        print(
            f"organic-report: {outcome} scritto {dest} "
            f"(gitea_status={'ok' if posted else 'non aggiornato'})"
        )
    except Exception as exc:  # noqa: BLE001 - non bloccare mai target/agente
        print(f"organic-report: WARN report non inviato: {exc}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
