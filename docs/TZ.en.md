# ab-guard — Technical Specification

Safe package updates and installations on Linux IoT and AI devices:
NVIDIA Jetson (L4T / JetPack), Raspberry Pi (Raspberry Pi OS, Debian), single-board computers
and Ubuntu on x86_64 and arm64.

The `ab` prefix stands for A/B slots: the new version is installed next to the old one,
verified, and only then made current. If verification fails, an automatic rollback to the
previous version runs.

## 1. Why

Updating a remote device is dangerous in three ways:

1. The device **does not boot** after the update (kernel, bootloader, initramfs).
2. The update has "installed" but **does not work**: a service did not start, the health check failed.
3. The device is **lost from the network or from management** and cannot be recovered without a site visit.

A plain `apt upgrade` protects against none of these. ab-guard adds inventory, a policy of what
may and may not change, checks before and after, an A/B slot with rollback, and continuous drift control.

## 2. Goals

| # | Goal | How to verify |
|---|---|---|
| G1 | Know what is installed at any moment | An inventory snapshot matches `dpkg` on the device |
| G2 | Allow only approved packages, versions and sources | Installing a forbidden package is blocked and logged |
| G3 | Never leave a device running a broken version | Broken package → health-check failure → automatic rollback, previous version works |
| G4 | An update cannot break booting | Kernel, bootloader and initramfs are not changed below level 4 |
| G5 | See drift without updates | A manual install outside ab-guard appears in the next snapshot |
| G6 | Rollback after a reboot mid-update | Operation state is persistent; after boot the correct terminal state is reported |
| G7 | One codebase for all target platforms | Tests on Ubuntu x86_64/arm64, Raspberry Pi OS, JetPack/L4T |

## 3. Platforms and their differences

| Platform | Difference that ab-guard accounts for |
|---|---|
| Ubuntu x86_64 / arm64 | Reference branch; A/B slots via directories and symlinks or packages |
| Raspberry Pi OS (Debian) | Debian sources, kernel naming differs; architecture check before install is mandatory |
| NVIDIA Jetson (L4T) | Vendor bootloader and kernel; replacing kernel/bootloader is forbidden below level 4; L4T version must match the package |

## 4. Protection levels

The level is set by policy on the device and recorded in the inventory.

| Level | Name | Behaviour |
|---|---|---|
| **0** | Off | ab-guard does not run. Lab benches only; the state is flagged as unprotected. |
| **1** | Audit | Inventory snapshots and journal. Changes are allowed but recorded. Drift is visible in the report. |
| **2** | Warn | As level 1, plus operator notification for every change outside the allow-list. Does not block. |
| **3** | Block | Forbidden: deny-listed packages, versions outside the allow-list, unsigned/foreign sources, removing `hold`. The operation is refused before installation and logged. |
| **4** | Full protection (A/B) | Packages from the signed allow-list only. Install into the inactive slot, health check with timeout, atomic switch, automatic rollback on failure. Kernel, bootloader and initramfs are not touched by this operation at all. |

A level change requires a new signed policy. Level 4 cannot be lowered by a command on the device.

## 5. Lists: formation and maintenance

All lists are signed policy files in git. The device compares fact against policy on every snapshot.

### 5.1. Installed inventory (fact)

A snapshot is built from the system's own sources, not from the agent's memory:

- packages: `dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\t${Status}\n'`;
- held packages: `apt-mark showhold`;
- package sources: `/etc/apt/sources.list` and `/etc/apt/sources.list.d/`;
- services: `systemctl list-unit-files --state=enabled`;
- platform: `uname -a`, L4T/JetPack version on Jetson, board model;
- checksums of critical files from the deny-list (`debsums` or an own path list).

Snapshot format: TSV or JSON, sorted by package name, with date and policy version.
The snapshot is stored on the device and sent to the operator after every operation.

### 5.2. What may change (allow-list)

A package is allowed only if all of the following hold:

- the package name matches;
- the source (a repository from the allowed list, signed with the right key);
- the version satisfies the constraint (`=`, `>=`, range);
- the architecture matches the platform (arm64 must not be installed on armhf and vice versa);
- the operation is not on the deny-list.

The starter allow-list is built as: snapshot of a known-good device minus the deny-list,
hand-edited by a person, then signed. "Automatically allow everything already installed" is
forbidden: a snapshot can contain junk.

### 5.3. What must not change (deny-list and immutable)

Never changed by this operation, at any level:

- kernel, kernel modules, initramfs, bootloader and its configuration;
- `systemd`, `dbus`, `sudo`, `ssh`/`sshd`, the network stack below application services;
- ab-guard itself, its policy, keys and journal;
- files from the critical-path list (service configs, keys, certificates) — managed versions only.

Deny-listed packages are additionally marked `apt-mark hold` where the platform supports it.
Removing a hold is a separate approved operation, not a side effect of an update.

### 5.4. Drift

Every snapshot is compared with the previous one and with the policy. Differences fall into three classes:
allowed (in the allow-list), forbidden (in the deny-list, or not in the allow-list at levels 3–4) and
unknown (a new package from any source). At levels 1–2 they are only recorded; at levels 3–4 unknown and
forbidden entries are blocked at the next install operation.

## 6. The ab-guardd daemon

A persistent service on the device, systemd unit `ab-guard.service`, starts at boot, needs no network,
and runs as a dedicated user with minimal rights. Elevated rights are needed only for short install
operations and are recorded.

Duties of the daemon:

1. Watch package-manager events: the apt hook `DPkg::Pre-Install-Pkgs` before installation and a check afterwards; events are never silently dropped.
2. Before any change: a "before" snapshot, policy comparison, and a journaled statement of intent.
3. During the operation: a journal with a `correlation_id` per operation; duplicates are not executed.
4. After installation: a health check (package version, service state, smoke command from the policy) with a timeout; on failure, rollback to the previous slot/version and a repeated health check.
5. After a reboot mid-operation: restore state from the persistent file and report the correct terminal state for the original `correlation_id`.
6. Periodically: a control snapshot and a drift report (interval in the policy; default one day, plus a snapshot at daemon start).

The daemon publishes no control commands outward and opens no network ports.
Control is local, or through the device's existing operator channel.

## 7. A/B and rollback

- Two slots: current and standby. The new version is installed into the standby slot.
- Switching is atomic: the symlink or pointer to the slot changes in one operation.
- After switching, the health check runs. Failure or timeout → pointer back, standby slot marked bad, event journaled.
- For package updates without a slot structure, rollback uses the previous `.deb` from the local rollback cache; if there is no cache, the operation at level 4 is refused before installation.
- Kernel and bootloader are not part of this scheme. Updating them is a separate procedure outside ab-guard.

## 8. Journal and reporting

Every operation and every snapshot is written to the device journal and available to the operator:

- `correlation_id`, start and end time, duration;
- packages: name, version "was/became", source;
- policy decision: allowed / refused / rolled back, with the rule reference;
- health-check result and, on rollback, the cause;
- the protection level in effect during the operation.

## 9. Acceptance criteria

1. On a healthy device the snapshot matches `dpkg` and the policy.
2. Installing a package outside the allow-list at level 3 is refused before any change and logged.
3. Installing a broken package at level 4 ends in rollback; the previous version works and the device is reachable.
4. A reboot mid-installation ends in a correct terminal state with no manual intervention.
5. A manual install outside ab-guard shows up in the next snapshot as drift.
6. Forbidden packages (kernel, bootloader, `systemd`, `sudo`, ab-guard itself) are not changed at any level.
7. A package of the wrong architecture is refused before installation.
8. All checks pass on Ubuntu, Raspberry Pi OS and Jetson/L4T; tests are green in CI.

## 10. Functional requirements (added after analysing an existing module)

The mechanism to reproduce — by reimplementation, not by copying:

1. **One-command installation of the guard components** (`ensure`/`remove`): the guard binary into a system directory, an apt config with a pre-install hook, a stamp directory. Removal is symmetric and leaves no dangling hooks.
2. **Guard stamp**: a file in a protected directory, written only after a successful check; contains `correlation_id`, issue time and expiry. The apt hook allows installation only with a valid stamp.
3. **Stamp validation**: exists, unexpired, matching the current policy and slot. An expired or foreign stamp does not count.
4. **Scoped bypass**: rollback, restore and service checks are not blocked by the hook, but every bypass call is journaled with its `correlation_id`. Normal package installation via bypass is forbidden.
5. **Full-image recency**: check that the last successful A/B run was recent (threshold in the policy); if stale, installation is blocked until a new health check.
6. **A/B slots**: directories `a` and `b`, the `current` pointer switches atomically, the previous slot is kept for rollback.
7. **A/B test application**: a separate harness that mounts a slot and runs checks and a boot check without touching the live system; rollback is verified in its own scenario.

## 11. Repository layout and stepwise implementation

```
ab_guard/            package (stdlib only)
  inventory.py       dpkg/hold/service snapshot, snapshot diff
  policy.py          JSON policy: level, allow/deny/hold, per-package decision
  stamp.py           guard stamp: write, expiry check, clear
  slots.py           A/B slots, atomic switch, rollback, persistent state
  health.py          health check by command with timeout
  apt_hook.py        apt pre-install hook: stamp, scoped bypass, policy deny, journal
  cli.py             commands: snapshot, check, stamp, slot
config/policy.example.json
systemd/ab-guard.service
scripts/test-apt-hook.sh
tests/               unittest: inventory, policy, stamp, slots, apt hook
```

Steps: 1) skeleton and tests for pure comparison; 2) policies for levels 1–3; 3) stamp and apt hook;
4) slots and rollback; 5) level 4 with health check; 6) daemon and periodic drift control.

Step 3 is implemented and tested (container on PC and on the device).

## 12. Provenance and dates

The implementation is written anew from this specification. The source project's history is not
carried over; commit dates are the dates of the new work. Licence Apache-2.0.
