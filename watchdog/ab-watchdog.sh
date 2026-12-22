#!/usr/bin/env bash
# Heartbeat watchdog for systemd: fails when the heartbeat file is stale or a service is down.
set -u
HB_FILE="${WATCHDOG_HEARTBEAT_FILE:-/run/ab-guard/heartbeat}"
SVC="${WATCHDOG_SERVICE:-}"
MAX_AGE="${WATCHDOG_MAX_AGE_S:-120}"
fail() { echo "ab-watchdog: $*" >&2; exit 1; }
[ -f "$HB_FILE" ] || fail "heartbeat file missing: $HB_FILE"
mtime=$(stat -c %Y "$HB_FILE") || fail "cannot stat heartbeat file"
age=$(( $(date +%s) - mtime ))
[ "$age" -le "$MAX_AGE" ] || fail "heartbeat stale: age=${age}s max=${MAX_AGE}s"
if [ -n "$SVC" ]; then
  systemctl is-active --quiet "$SVC" || fail "service not active: $SVC"
fi
command -v systemd-notify >/dev/null 2>&1 && systemd-notify --ready 2>/dev/null || true
echo "ok: heartbeat age=${age}s"
