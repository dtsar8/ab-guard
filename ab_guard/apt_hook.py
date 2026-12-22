"""apt DPkg Pre-Install hook: allow only with a valid guard stamp (or scoped bypass).

Hook protocol: apt passes temporary .deb paths, one per line, on stdin.
Exit 0 allows the install, exit 100 refuses it (message on stderr).
Scoped bypass is allowed only for rollback/restore/service and is journaled.
"""
from __future__ import annotations
import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from ab_guard import policy as policy_mod
from ab_guard import stamp as stamp_mod

SCOPED = {"rollback", "restore", "service"}


def deb_info(path: str) -> dict | None:
    try:
        out = subprocess.run(["dpkg-deb", "-f", path, "Package", "Version", "Architecture"],
                             capture_output=True, text=True, timeout=30, check=False)
        fields = {}
        for line in out.stdout.splitlines():
            if ": " in line:
                k, v = line.split(": ", 1)
                fields[k.strip()] = v.strip()
        return fields if fields.get("Package") else None
    except Exception:
        return None


def gate(stamp_dir, scoped: str | None, deb_paths: list[str],
         policy_path: str | None = None, host_arch: str = "arm64") -> tuple[bool, str]:
    """Return (allowed, reason). Deny-list in policy overrides even a valid stamp."""
    if policy_path and Path(policy_path).exists():
        pol = policy_mod.load_policy(policy_path)
        for p in deb_paths:
            info = deb_info(p)
            if info:
                verdict, why = policy_mod.decide(pol, info["Package"], info.get("Version", ""),
                                                 info.get("Architecture", host_arch), host_arch)
                if verdict == "block":
                    return False, f"policy blocks {info['Package']}: {why}"
    if scoped in SCOPED:
        return True, f"scoped bypass: {scoped}"
    ok, why = stamp_mod.validate(stamp_dir)
    if ok:
        return True, "valid stamp"
    return False, f"no valid stamp ({why}); create one after a successful check"


def journal(stamp_dir, allowed: bool, reason: str, scoped: str | None, debs: list[str]) -> None:
    d = Path(stamp_dir)
    d.mkdir(parents=True, exist_ok=True)
    rec = {"time": datetime.now(timezone.utc).isoformat(), "allowed": allowed,
           "reason": reason, "scoped": scoped, "debs": [Path(p).name for p in debs]}
    with open(d / "hook-journal.jsonl", "a") as f:
        f.write(json.dumps(rec) + "\n")


def main(argv=None) -> int:
    stamp_dir = os.environ.get("AB_GUARD_STAMP_DIR", "/var/lib/ab-guard")
    policy_path = os.environ.get("AB_GUARD_POLICY")
    scoped = os.environ.get("AB_GUARD_SCOPED")
    host_arch = os.environ.get("AB_GUARD_HOST_ARCH", "arm64")
    debs = [l.strip() for l in sys.stdin.read().splitlines() if l.strip()]
    allowed, reason = gate(stamp_dir, scoped, debs, policy_path, host_arch)
    journal(stamp_dir, allowed, reason, scoped, debs)
    if not allowed:
        print(f"ab-guard: install refused: {reason}", file=sys.stderr)
        return 100
    return 0


if __name__ == "__main__":
    sys.exit(main())
