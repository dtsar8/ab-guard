#!/usr/bin/env bash
# DEB-path integration test for the apt hook (Ubuntu container; run on PC or on the board).
# shellcheck disable=SC2016 # single-quoted remote script is intentional
set -u
timeout 900 docker run --rm -v "$PWD:/src:ro" -w /src \
  -e AB_GUARD_STAMP_DIR=/var/lib/ab-guard -e AB_GUARD_POLICY=/etc/ab-guard/policy.conf \
  ubuntu:24.04 bash -c '
set -u
apt-get update -qq >/dev/null && apt-get install -y -qq bash dpkg-dev >/dev/null 2>&1
install -m 0755 /src/bin/ab-guard.sh /usr/local/sbin/ab-guard.sh
mkdir -p /etc/ab-guard /var/lib/ab-guard
printf "%s\n" "DPkg::Pre-Install-Pkgs { \"/usr/local/sbin/ab-guard.sh hook\"; };" > /etc/apt/apt.conf.d/00-ab-guard
echo "== 1) no stamp: install must be refused"
if apt-get install -y hello >/dev/null 2>&1; then echo "FAIL: installed without stamp"; exit 1; else echo "OK refused"; fi
echo "== 2) policy denies hello: stamp does not override"
printf "level=3\nallow: python3=*\ndeny: hello\nhold:\n" > /etc/ab-guard/policy.conf
/usr/local/sbin/ab-guard.sh stamp write test-1 a 600
if apt-get install -y hello >/dev/null 2>&1; then echo "FAIL: deny-list bypassed"; exit 1; else echo "OK policy block"; fi
echo "== 3) valid stamp + no deny: install allowed"
printf "level=3\nallow: hello=*\ndeny:\nhold:\n" > /etc/ab-guard/policy.conf
apt-get install -y hello >/dev/null 2>&1 && command -v hello >/dev/null && echo "OK installed" || { echo "FAIL install with stamp"; exit 1; }
echo "== 4) scoped bypass without stamp"
/usr/local/sbin/ab-guard.sh stamp clear
AB_GUARD_SCOPED=rollback apt-get install -y sl >/dev/null 2>&1 && echo "OK scoped install" || { echo "FAIL scoped"; exit 1; }
echo "== journal lines:"; wc -l < /var/lib/ab-guard/hook-journal.log
echo PASS apt-hook
'
