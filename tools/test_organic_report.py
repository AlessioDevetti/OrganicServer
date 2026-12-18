#!/usr/bin/env python3
"""Test unitari per tools/organic_report.py (nessuna rete/host mutation)."""
from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest
import urllib.error
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("organic_report", ROOT / "tools" / "organic_report.py")
assert SPEC and SPEC.loader
orpt = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(orpt)


class ReportTest(unittest.TestCase):
    def test_truncate_and_redact(self) -> None:
        text = "token=super-secret-value\npassword: hunter2\n" + "x" * 1000
        out = orpt.truncate_log(text, max_lines=2, max_chars=100)
        self.assertNotIn("super-secret-value", out)
        self.assertNotIn("hunter2", out)
        self.assertIn("<redacted>", out)
        self.assertLessEqual(len(out), 100)

    def test_validate_report_ok_and_bad(self) -> None:
        payload = {
            "schema_version": 1,
            "timestamp_utc": "2026-01-01T00:00:00Z",
            "host": "target",
            "outcome": "failure",
            "commit": "abc123",
            "nixos_version": "26.11",
            "summary": "test",
            "logs": "ok",
        }
        orpt.validate_report(payload)
        with self.assertRaises(ValueError):
            orpt.validate_report({**payload, "outcome": "maybe"})
        with self.assertRaises(ValueError):
            orpt.validate_report({k: v for k, v in payload.items() if k != "logs"})

    def test_write_report_json_and_no_token_skip(self) -> None:
        payload = {
            "schema_version": 1,
            "timestamp_utc": "2026-01-01T00:00:00Z",
            "host": "target",
            "outcome": "success",
            "commit": "abc123",
            "nixos_version": "26.11",
            "summary": "ok",
            "logs": "",
        }
        with tempfile.TemporaryDirectory() as tmp:
            dest = orpt.write_report(payload, pathlib.Path(tmp))
            data = json.loads(dest.read_text(encoding="utf-8"))
            self.assertEqual(data["outcome"], "success")
        self.assertFalse(orpt.post_gitea_status(payload))

    def test_gitea_error_logs_warning_and_does_not_raise(self) -> None:
        payload = {
            "schema_version": 1,
            "timestamp_utc": "2026-01-01T00:00:00Z",
            "host": "target",
            "outcome": "failure",
            "commit": "abc123",
            "nixos_version": "26.11",
            "summary": "test",
            "logs": "",
        }
        env = {
            "ORGANIC_GITEA_TOKEN": "placeholder-token",
            "ORGANIC_GITEA_URL": "https://git.example.com",
            "ORGANIC_GITEA_REPO": "owner/organic-server",
        }
        err = io.StringIO()
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(orpt.urllib.request, "urlopen", side_effect=urllib.error.URLError("offline")), \
             contextlib.redirect_stderr(err):
            result = orpt.post_gitea_status(payload)
        self.assertFalse(result)
        self.assertIn("WARN", err.getvalue())
        self.assertIn("Gitea", err.getvalue())


if __name__ == "__main__":
    unittest.main()
