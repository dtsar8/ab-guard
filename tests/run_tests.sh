#!/usr/bin/env bash
# Unit tests for bin/ab-guard.sh (no root, temp dirs only).
set -u
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AB_GUARD_ROOT="$T/root" AB_GUARD_SLOTS="$T/slots" AB_GUARD_STAMP_DIR="$T/stamp" AB_GUARD_POLICY="$T/policy.conf"
G=bin/ab-guard.sh
pass=0; fail=0
ck() { if eval "$2"; then echo "ok - $1"; pass=$((pass+1)); else echo "FAIL - $1"; fail=$((fail+1)); fi; }

ARCH=$(dpkg --print-architecture 2>/dev/null || uname -m)
printf 'level=3\nallow: example-app=1.0\npython3=*\ndeny: systemd sudo\nhold: linux-image-generic\n' > "$AB_GUARD_POLICY"
ck "allow-listed package"        "$G check example-app 1.0 $ARCH >/dev/null"
ck "deny-listed blocked"         "! $G check systemd 253 $ARCH >/dev/null"
ck "unknown blocked at level 3"  "! $G check curl 8.0 $ARCH >/dev/null"
ck "arch mismatch blocked"       "! $G check example-app 1.0 not-an-arch >/dev/null"

ck "stamp initially invalid"     "! $G stamp validate >/dev/null"
$G stamp write corr-1 a 600
ck "stamp valid after write"     "$G stamp validate | grep -q valid"
$G stamp write corr-2 a -10
ck "expired stamp invalid"       "! $G stamp validate >/dev/null"
$G stamp clear
ck "cleared stamp invalid"       "! $G stamp validate >/dev/null"

mkdir -p "$T/payload"; echo v2 > "$T/payload/app.txt"
ck "update switches slot on good health" "$G update --correlation-id c1 --payload $T/payload --health 'true' >/dev/null && [ \"\$(cat $AB_GUARD_SLOTS/current/app.txt)\" = v2 ]"
ck "stamp valid after update"            "$G stamp validate >/dev/null"
ck "state done persisted"                "grep -q '^phase=done' $AB_GUARD_SLOTS/operation.state"
ck "bad health rolls back"               "! $G update --correlation-id c2 --payload $T/payload --health 'false' >/dev/null && grep -q '^phase=rolled_back' $AB_GUARD_SLOTS/operation.state"
ck "slot still on previous good version" "[ -f $AB_GUARD_SLOTS/current/app.txt ]"
# resume: pretend a reboot after switch, before verification
$G slot switch >/dev/null
printf 'correlation_id=c3\ntarget_slot=%s\nphase=switched\n' "$($G slot state | sed -n 's/.*current=\([ab]\).*/\1/p')" > "$AB_GUARD_SLOTS/operation.state"
ck "resume verifies and finishes" "$G resume --health 'true' >/dev/null && grep -q '^phase=done' $AB_GUARD_SLOTS/operation.state"

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
