#!/usr/bin/env bash
# shellcheck disable=SC2016 # single-quoted remote script is intentional
# DEB-path integration test for the apt hook (Ubuntu container, no board needed yet).
set -u
timeout 900 docker run --rm -v "$PWD:/src:ro" -w /src \
  -e PYTHONPATH=/src -e AB_GUARD_STAMP_DIR=/var/lib/ab-guard -e AB_GUARD_POLICY=/etc/ab-guard/policy.json \
  ubuntu:24.04 bash -c '
set -u
apt-get update -qq >/dev/null && apt-get install -y -qq python3 dpkg-dev >/dev/null 2>&1
mkdir -p /etc/ab-guard /var/lib/ab-guard
printf "%s\n" "DPkg::Pre-Install-Pkgs { \"/usr/bin/python3 -m ab_guard.apt_hook\"; };" > /etc/apt/apt.conf.d/00-ab-guard
echo "== 1) no stamp: install must be refused"
if apt-get install -y hello >/dev/null 2>&1; then echo "FAIL: installed without stamp"; exit 1; else echo "OK refused"; fi
echo "== 2) policy denies hello: stamp does not override"
printf "%s" "{\"level\":3,\"allow\":{},\"deny\":[\"hello\"],\"hold\":[]}" > /etc/ab-guard/policy.json
PYTHONPATH=/src python3 -m ab_guard.cli stamp write --dir /var/lib/ab-guard --correlation-id test-1 >/dev/null
if apt-get install -y hello >/dev/null 2>&1; then echo "FAIL: deny-list bypassed"; exit 1; else echo "OK policy block"; fi
echo "== 3) valid stamp + no deny: install allowed"
rm /etc/ab-guard/policy.json
apt-get install -y hello >/dev/null 2>&1 && echo "OK installed: $(which hello)" || { echo "FAIL install with stamp"; exit 1; }
echo "== 4) scoped bypass without stamp"
PYTHONPATH=/src python3 -m ab_guard.cli stamp clear --dir /var/lib/ab-guard
AB_GUARD_SCOPED=rollback apt-get install -y sl >/dev/null 2>&1 && echo "OK scoped install: $(which sl)" || { echo "FAIL scoped"; exit 1; }
echo "== journal:"; wc -l < /var/lib/ab-guard/hook-journal.jsonl
echo PASS apt-hook
'
