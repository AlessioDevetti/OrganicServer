#!/usr/bin/env python3
"""Test unitari per tools/validate_repo.py (nessuna rete/host mutation)."""
from __future__ import annotations

import importlib.util
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("validate_repo", ROOT / "tools" / "validate_repo.py")
assert SPEC and SPEC.loader
vr = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(vr)


def policy_with_exception(scope: str = "egress-only") -> dict:
    return {
        "default_stack": "ipv6-only",
        "exceptions": [
            {
                "service": "legacy",
                "stack": "dual-stack",
                "scope": scope,
                "approved_by": "operator",
                "reason": "endpoint IPv4-only",
                "review_after": "2099-01-01",
            }
        ],
    }


class HelpersTest(unittest.TestCase):
    def test_critical_host_paths(self) -> None:
        self.assertEqual(vr.critical_host_path("/var/run/docker.sock"), "docker.sock")
        self.assertEqual(vr.critical_host_path("/run/docker.sock"), "docker.sock")
        self.assertEqual(vr.critical_host_path("/etc/ssh/sshd_config"), "/etc")
        self.assertEqual(vr.critical_host_path("/"), "root filesystem")
        self.assertEqual(vr.critical_host_path("/srv/data"), "")

    def test_image_pinned(self) -> None:
        self.assertTrue(vr.image_pinned("alpine:3.20.3"))
        self.assertTrue(vr.image_pinned("image@sha256:" + "a" * 64))
        self.assertFalse(vr.image_pinned("alpine:latest"))
        self.assertFalse(vr.image_pinned("alpine"))
        self.assertFalse(vr.image_pinned("registry.example.com/app:main"))

    def test_protected_extended_paths(self) -> None:
        for path in (
            ".gitea/workflows/deploy.yml",
            "roles/nftables/tasks/main.yml",
            "roles/base_host/tasks/main.yml",
            "roles/gitops_runner/defaults/main.yml",
            "playbooks/deploy.yml",
            "inventory/group_vars/all/network.yml",
            "ansible.cfg",
            "requirements.yml",
            "tools/validate_repo.py",
            "flake.nix",
            "lib/network-policy.nix",
            "modules/stacks.nix",
            "hosts/target/default.nix",
            "network-policy.yml",
            "AGENTS.md",
        ):
            self.assertTrue(vr.is_protected(path, "ai/test", "ai/onboarding"), path)
        self.assertFalse(vr.is_protected("stacks/whoami/compose.yml", "ai/test", "ai/onboarding"))
        self.assertFalse(vr.is_protected(".ai/CONTEXT.md", "ai/onboarding", "ai/onboarding"))


class ComposePolicyTest(unittest.TestCase):
    def test_hardening_bypass_never_covered_by_exception(self) -> None:
        data = {
            "services": {
                "legacy": {
                    "privileged": True,
                    "network_mode": "host",
                    "cap_add": ["CAP_NET_ADMIN"],
                    "volumes": ["/var/run/docker.sock:/var/run/docker.sock"],
                    "ports": ["127.0.0.1:8080:8080"],
                    "networks": {"edge": {"ipv4_address": "192.0.2.10"}},
                }
            }
        }
        violations, allowed, _ = vr.check_compose_data(
            "stacks/legacy/compose.yml", data, vr.parse_exceptions(policy_with_exception("ingress-and-egress"))
        )
        # L'eccezione ingress-and-egress copre rete/porte IPv4, MAI i bypass hard.
        self.assertEqual(allowed, 2)
        hard = [v for v in violations if "hardening/isolamento host vietato" in v]
        self.assertGreaterEqual(len(hard), 4)
        self.assertTrue(all(v.startswith("VIOLATION|") for v in violations))

    def test_egress_only_allows_ipv4_address_not_ingress(self) -> None:
        data = {
            "services": {
                "legacy": {
                    "networks": {"edge": {"ipv4_address": "192.0.2.10"}},
                    "ports": ["[::]:8080:8080"],
                }
            }
        }
        violations, allowed, _ = vr.check_compose_data(
            "stacks/legacy/compose.yml", data, vr.parse_exceptions(policy_with_exception())
        )
        self.assertEqual(allowed, 1)
        self.assertEqual(violations, [])

    def test_ingress_not_covered_by_egress_only(self) -> None:
        data = {"services": {"legacy": {"ports": ["0.0.0.0:8080:8080"]}}}
        violations, allowed, _ = vr.check_compose_data(
            "stacks/legacy/compose.yml", data, vr.parse_exceptions(policy_with_exception())
        )
        self.assertEqual(allowed, 0)
        self.assertTrue(any("egress-only non copre ingresso" in v for v in violations))

    def test_ipv6_only_network_default(self) -> None:
        data = {"services": {"app": {"networks": {"edge": {"ipv6_address": "2001:db8:20::20"}}}}}
        violations, allowed, _ = vr.check_compose_data(
            "stacks/app/compose.yml", data, vr.parse_exceptions(policy_with_exception())
        )
        self.assertEqual(violations, [])
        self.assertEqual(allowed, 0)

    def test_dual_stack_allows_ipv4_network_fallback_not_ingress(self) -> None:
        policy = {
            "default_stack": "dual-stack-ipv6-first",
            "ipv6_first": "true",
            "ipv4_fallback": "true",
            "ipv4_ingress": "forbidden",
            "edge": {
                "gateway_mode_ipv6": "routed",
                "nat": "none",
                "host_firewalling": "none",
                "ingress_filtering": "upstream-router",
                "egress_filtering": "upstream-router",
                "ipv4_ingress": "forbidden",
            },
            "exceptions": [],
        }
        self.assertEqual(vr.policy_errors(policy), [])
        self.assertTrue(vr.is_dual_stack(policy))
        data = {
            "services": {
                "app": {
                    "networks": {"edge": {"ipv6_address": "2001:db8:20::20"}},
                    "ports": ["[::]:8080:8080"],
                }
            },
            "networks": {
                "edge": {
                    "enable_ipv6": True,
                    "enable_ipv4": True,
                    "ipam": {
                        "config": [
                            {"subnet": "2001:db8:20::/64", "gateway": "2001:db8:20::1"},
                            {"subnet": "192.0.2.0/24", "gateway": "192.0.2.1"},
                        ]
                    },
                }
            },
        }
        violations, allowed, _ = vr.check_compose_data(
            "stacks/app/compose.yml", data, vr.parse_exceptions(policy), dual_stack=True
        )
        self.assertEqual(violations, [])
        self.assertEqual(allowed, 0)

        ingress_data = {"services": {"app": {"ports": ["0.0.0.0:8080:8080"]}}}
        violations, allowed, _ = vr.check_compose_data(
            "stacks/app/compose.yml", ingress_data, vr.parse_exceptions(policy), dual_stack=True
        )
        self.assertEqual(allowed, 0)
        self.assertTrue(violations)


if __name__ == "__main__":
    unittest.main()
