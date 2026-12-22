"""Installed-package inventory from dpkg/apt (deterministic, testable)."""
from __future__ import annotations
import subprocess
from dataclasses import dataclass


@dataclass(frozen=True)
class Package:
    name: str
    version: str
    arch: str
    status: str


def parse_dpkg_query(text: str) -> list[Package]:
    pkgs = []
    for line in text.splitlines():
        parts = line.split("\t")
        if len(parts) == 4 and parts[0]:
            pkgs.append(Package(*parts))
    return sorted(pkgs, key=lambda p: p.name)


def collect(runner=subprocess.run) -> list[Package]:
    out = runner(
        ["dpkg-query", "-W", "-f=${Package}\t${Version}\t${Architecture}\t${Status}\n"],
        capture_output=True, text=True, check=True,
    )
    return parse_dpkg_query(out.stdout)


def collect_holds(runner=subprocess.run) -> list[str]:
    out = runner(["apt-mark", "showhold"], capture_output=True, text=True, check=False)
    return sorted(l.strip() for l in out.stdout.splitlines() if l.strip())


def snapshot(packages: list[Package], holds: list[str]) -> dict:
    return {
        "packages": [p.__dict__ for p in packages],
        "holds": holds,
    }


def diff_snapshots(old: dict, new: dict) -> dict:
    a = {p["name"]: p for p in old.get("packages", [])}
    b = {p["name"]: p for p in new.get("packages", [])}
    return {
        "added": sorted(set(b) - set(a)),
        "removed": sorted(set(a) - set(b)),
        "changed": sorted(n for n in set(a) & set(b)
                            if (a[n]["version"], a[n]["arch"]) != (b[n]["version"], b[n]["arch"])),
    }
