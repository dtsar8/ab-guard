"""Policy: protection level + allow/deny/hold lists -> allow/block decision."""
from __future__ import annotations
import json
from pathlib import Path


class PolicyError(ValueError):
    pass


def load_policy(path: str | Path) -> dict:
    data = json.loads(Path(path).read_text())
    level = data.get("level")
    if level not in (0, 1, 2, 3, 4):
        raise PolicyError(f"bad protection level: {level!r}")
    return data


def arch_ok(policy_arch: str, pkg_arch: str) -> bool:
    return policy_arch == pkg_arch or pkg_arch == "all"


def decide(policy: dict, name: str, version: str, arch: str, host_arch: str,
           source: str | None = None) -> tuple[str, str]:
    """Return (verdict, reason): verdict in {allow, warn, block, deny}."""
    level = policy["level"]
    if level == 0:
        return "allow", "level 0: guard disabled"
    if name in policy.get("deny", []) or name in policy.get("hold", []):
        return ("block", "deny/hold list") if level >= 3 else ("warn", "deny/hold list")
    if not arch_ok(host_arch, arch):
        return ("block", "architecture mismatch") if level >= 3 else ("warn", "architecture mismatch")
    allowed = policy.get("allow", {})
    if name not in allowed:
        if level >= 4:
            return "block", "not in allow-list"
        if level == 3:
            return "block", "not in allow-list"
        return "warn", "not in allow-list"
    rule = allowed[name]
    if isinstance(rule, dict):
        if source and rule.get("source") and source != rule["source"]:
            return ("block", "source not allowed") if level >= 3 else ("warn", "source not allowed")
        pin = rule.get("version")
        if pin and str(pin) != "any" and version != str(pin):
            return ("block", "version not allowed") if level >= 3 else ("warn", "version not allowed")
    return "allow", "in allow-list"
