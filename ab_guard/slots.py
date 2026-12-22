"""A/B slots: directories a/b, atomic 'current' switch, persistent state."""
from __future__ import annotations
import json
import os
from pathlib import Path


class SlotError(RuntimeError):
    pass


class Slots:
    def __init__(self, root: str | Path):
        self.root = Path(root)
        for name in ("a", "b"):
            (self.root / name).mkdir(parents=True, exist_ok=True)
        if not (self.root / "current").exists() and not (self.root / "current").is_symlink():
            os.symlink("a", self.root / "current")

    @property
    def current(self) -> str:
        return Path(os.readlink(self.root / "current")).name

    def previous(self) -> str:
        return "b" if self.current == "a" else "a"

    def switch(self, target: str) -> None:
        if target not in ("a", "b"):
            raise SlotError(f"bad slot {target!r}")
        tmp = self.root / ".current.tmp"
        tmp.unlink(missing_ok=True)
        os.symlink(target, tmp)
        os.replace(tmp, self.root / "current")  # atomic

    def rollback(self) -> str:
        self.switch(self.previous())
        return self.current

    def state(self) -> dict:
        return {"current": self.current, "previous": self.previous()}

    def save_state(self, extra: dict) -> None:
        (self.root / "state.json").write_text(json.dumps({**self.state(), **extra}, indent=2))

    def load_state(self) -> dict:
        p = self.root / "state.json"
        return json.loads(p.read_text()) if p.exists() else {}
