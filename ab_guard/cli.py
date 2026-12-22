"""ab-guard CLI: snapshot, check, stamp, slot commands."""
from __future__ import annotations
import argparse
import json
import sys

from ab_guard import inventory, policy, slots as slots_mod, stamp


def main(argv=None) -> int:
    p = argparse.ArgumentParser(prog="ab-guard")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("snapshot")
    c = sub.add_parser("check"); c.add_argument("name"); c.add_argument("version")
    c.add_argument("--arch", default="arm64"); c.add_argument("--host-arch", default="arm64")
    c.add_argument("--source"); c.add_argument("--policy", required=True)
    s = sub.add_parser("stamp"); s.add_argument("action", choices=["write", "validate", "clear"])
    s.add_argument("--dir", default="state"); s.add_argument("--correlation-id", default="")
    s.add_argument("--slot", default="a"); s.add_argument("--ttl", type=int, default=900)
    sl = sub.add_parser("slot"); sl.add_argument("action", choices=["state", "switch", "rollback"])
    sl.add_argument("--root", default="slots"); sl.add_argument("--target")
    a = p.parse_args(argv)
    if a.cmd == "snapshot":
        print(json.dumps(inventory.snapshot(inventory.collect(), inventory.collect_holds()), indent=2))
        return 0
    if a.cmd == "check":
        pol = policy.load_policy(a.policy)
        verdict, reason = policy.decide(pol, a.name, a.version, a.arch, a.host_arch, a.source)
        print(f"{verdict}: {reason}")
        return 0 if verdict in ("allow", "warn") else 1
    if a.cmd == "stamp":
        if a.action == "write":
            print(json.dumps(stamp.write(a.dir, a.correlation_id, a.slot, a.ttl)))
        elif a.action == "validate":
            ok, why = stamp.validate(a.dir); print(why); return 0 if ok else 1
        else:
            stamp.clear(a.dir)
        return 0
    if a.cmd == "slot":
        m = slots_mod.Slots(a.root)
        if a.action == "state":
            print(json.dumps(m.state()))
        elif a.action == "switch":
            m.switch(a.target or m.previous()); print(m.current)
        else:
            print(m.rollback())
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
