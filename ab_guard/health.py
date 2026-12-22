"""Health check: run a command with a timeout, report pass/fail."""
from __future__ import annotations
import subprocess


def run_check(argv: list[str], timeout_s: float = 30.0) -> tuple[bool, str]:
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout_s, check=False)
        return r.returncode == 0, (r.stdout + r.stderr).strip()[-500:]
    except subprocess.TimeoutExpired:
        return False, "timeout"
    except Exception as e:
        return False, str(e)
