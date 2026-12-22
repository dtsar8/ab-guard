"""Guard stamp: short-lived permission created only after a successful check."""
from __future__ import annotations
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path


def _now() -> datetime:
    return datetime.now(timezone.utc)


def stamp_path(stamp_dir: str | Path) -> Path:
    return Path(stamp_dir) / "guard-stamp.json"


def write(stamp_dir, correlation_id: str, slot: str, ttl_s: int = 900) -> dict:
    d = Path(stamp_dir); d.mkdir(parents=True, exist_ok=True)
    now = _now()
    stamp = {
        "correlation_id": correlation_id,
        "slot": slot,
        "issued_at": now.isoformat(),
        "expires_at": (now + timedelta(seconds=ttl_s)).isoformat(),
    }
    stamp_path(d).write_text(json.dumps(stamp, indent=2))
    return stamp


def validate(stamp_dir, at: datetime | None = None) -> tuple[bool, str]:
    p = stamp_path(stamp_dir)
    if not p.exists():
        return False, "no stamp"
    try:
        stamp = json.loads(p.read_text())
        exp = datetime.fromisoformat(stamp["expires_at"])
    except Exception as e:
        return False, f"unreadable stamp: {e}"
    if (at or _now()) >= exp:
        return False, "stamp expired"
    return True, "valid"


def clear(stamp_dir) -> None:
    stamp_path(stamp_dir).unlink(missing_ok=True)
