# ab-guard usage examples

All examples run on a laptop without root rights. Environment variables point ab-guard
at a temporary state directory; in production they are set in `/etc/ab-guard/device-data.env`
(template: `config/device-data.env.example`).

```bash
export AB_GUARD_ROOT=/tmp/ab-guard-demo
export AB_GUARD_SLOTS=$AB_GUARD_ROOT/slots
export AB_GUARD_STAMP_DIR=$AB_GUARD_ROOT/stamp
export AB_GUARD_POLICY=config/policy.example.conf
```

## Inventory

```console
$ bin/ab-guard.sh inventory | head -5
7zip       25.01+dfsg-1~deb13u1   amd64   install ok installed
adduser    3.152                  all     install ok installed
adwaita-icon-theme-antix 3.30.2~antix1 all install ok installed
HOLDS:
```

Output: one TSV line per package (`name, version, architecture, dpkg status`), sorted,
followed by held packages under `HOLDS:`.

## Policy check

```console
$ ARCH=$(dpkg --print-architecture)
$ bin/ab-guard.sh check example-app 1.0 $ARCH
allow: in allow-list
$ echo $?
0
$ bin/ab-guard.sh check systemd 253 $ARCH
block: deny/hold list
$ echo $?
1
```

Exit code 0 means the package may be installed (allow or warn), 1 means block.

## Guard stamp

```console
$ bin/ab-guard.sh stamp write corr-demo-1 b 600
$ cat $AB_GUARD_STAMP_DIR/guard-stamp
correlation_id=corr-demo-1
slot=b
expires=1797974067
$ bin/ab-guard.sh stamp validate
valid
```

The third argument is the TTL in seconds. An expired stamp validates as `stamp expired`
with exit code 1; `stamp clear` removes it.

## Slot state

```console
$ bin/ab-guard.sh slot state
current=a previous=b
```

## Update with health check

```console
$ mkdir -p payload && echo "app v2" > payload/app.txt
$ bin/ab-guard.sh update --correlation-id corr-demo-2 --payload payload --health "true"
done: slot b
$ echo $?
0
$ cat $AB_GUARD_SLOTS/operation.state
phase=done
$ ls $AB_GUARD_SLOTS/current
app.txt
```

With a failing health command the update is rolled back automatically:

```console
$ bin/ab-guard.sh update --correlation-id corr-demo-3 --payload payload --health "false"
rolled_back: health check failed, back on b
$ echo $?
1
```

After a reboot mid-update, `resume` finishes or rolls back the interrupted operation:

```console
$ bin/ab-guard.sh resume --health "true"
done: slot b
```

## apt hook

Install `bin/ab-guard.sh` as `/usr/local/sbin/ab-guard.sh` and register the hook:

```
DPkg::Pre-Install-Pkgs { "/usr/local/sbin/ab-guard.sh hook"; };
```

Without a valid stamp, apt refuses the install (hook exit 100, journal entry in
`$AB_GUARD_STAMP_DIR/hook-journal.log`). With a stamp the install proceeds, unless the
policy deny-list contains the package. Full scenario test:
`scripts/test-apt-hook.sh` (expected output lines: `OK refused`, `OK policy block`,
`OK installed`, `OK scoped install`, `PASS apt-hook`).

## Root operations via wrappers

Important root operations are never exposed directly. The operator (local shell or remote
channel) cannot call `ab-guard.sh` with sudo and cannot pass arguments, commands or health
checks of their own choosing. The only entry points are two fixed, root-owned wrappers:

- `ab-guard-rollback` — always runs exactly `ab-guard.sh slot rollback`;
- `ab-guard-resume` — always runs `ab-guard.sh resume`, with the health command taken
  from the root-owned policy file.

Both wrappers reject any argument. The sudoers rule grants the operator group passwordless
execution of these two wrapper paths only (see `config/sudoers/ab-guard.example`), the wrappers
and their directory are owned by root and are not writable by the operator group, and the
systemd service runs unprivileged. A remote action therefore maps to a wrapper name, never to
a free-form command (see `config/remote-actions.example.ini`).
