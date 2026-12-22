# ab-guard: Anwendungsbeispiele

Alle Beispiele laufen auf einem Laptop ohne Root-Rechte. Umgebungsvariablen zeigen ab-guard
auf ein temporäres Zustandsverzeichnis; im Produktivbetrieb stehen sie in `/etc/ab-guard/device-data.env`
(Vorlage: `config/device-data.env.example`).

```bash
export AB_GUARD_ROOT=/tmp/ab-guard-demo
export AB_GUARD_SLOTS=$AB_GUARD_ROOT/slots
export AB_GUARD_STAMP_DIR=$AB_GUARD_ROOT/stamp
export AB_GUARD_POLICY=config/policy.example.conf
```

## Inventar

```console
$ bin/ab-guard.sh inventory | head -5
7zip       25.01+dfsg-1~deb13u1   amd64   install ok installed
adduser    3.152                  all     install ok installed
adwaita-icon-theme-antix 3.30.2~antix1 all install ok installed
HOLDS:
```

Ausgabe: eine TSV-Zeile pro Paket (`Name, Version, Architektur, dpkg-Status`), sortiert,
danach die gehaltenen Pakete unter `HOLDS:`.

## Policy-Prüfung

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

Exit-Code 0 heißt: Das Paket darf installiert werden (allow oder warn), 1 heißt: blockiert.

## Guard-Stempel

```console
$ bin/ab-guard.sh stamp write corr-demo-1 b 600
$ cat $AB_GUARD_STAMP_DIR/guard-stamp
correlation_id=corr-demo-1
slot=b
expires=1797974067
$ bin/ab-guard.sh stamp validate
valid
```

Das dritte Argument ist die TTL in Sekunden. Ein abgelaufener Stempel meldet `stamp expired`
mit Exit-Code 1; `stamp clear` entfernt ihn.

## Slot-Zustand

```console
$ bin/ab-guard.sh slot state
current=a previous=b
```

## Update mit Health-Check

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

Bei einem fehlschlagenden Health-Kommando wird das Update automatisch zurückgerollt:

```console
$ bin/ab-guard.sh update --correlation-id corr-demo-3 --payload payload --health "false"
rolled_back: health check failed, back on b
$ echo $?
1
```

Nach einem Reboot mitten im Update beendet `resume` die unterbrochene Operation oder rollt sie zurück:

```console
$ bin/ab-guard.sh resume --health "true"
done: slot b
```

## apt-Hook

`bin/ab-guard.sh` als `/usr/local/sbin/ab-guard.sh` installieren und den Hook registrieren:

```
DPkg::Pre-Install-Pkgs { "/usr/local/sbin/ab-guard.sh hook"; };
```

Ohne gültigen Stempel verweigert apt die Installation (Hook-Exit 100, Journal-Eintrag in
`$AB_GUARD_STAMP_DIR/hook-journal.log`). Mit Stempel läuft die Installation, außer die
Policy-Deny-Liste enthält das Paket. Vollständiger Szenario-Test:
`scripts/test-apt-hook.sh` (expected output lines: `OK refused`, `OK policy block`,
`OK installed`, `OK scoped install`, `PASS apt-hook`).

## Root-Operationen über Wrapper

Wichtige Root-Operationen werden nie direkt offengelegt. Der Operator (lokale Shell oder
Remote-Kanal) kann `ab-guard.sh` nicht mit sudo aufrufen und keine eigenen Argumente,
Kommandos oder Health-Checks übergeben. Die einzigen Einstiegspunkte sind zwei feste,
Root-eigene Wrapper:

- `ab-guard-rollback` — führt immer exakt `ab-guard.sh slot rollback` aus;
- `ab-guard-resume` — führt immer `ab-guard.sh resume` aus, mit dem Health-Kommando aus
  der Root-eigenen Policy-Datei.

Beide Wrapper weisen jedes Argument zurück. Die Sudoers-Regel erlaubt der Operator-Gruppe
nur diese zwei Wrapper-Pfade ohne Passwort (siehe `config/sudoers/ab-guard.example`), die
Wrapper und ihr Verzeichnis gehören Root und sind für die Operator-Gruppe nicht schreibbar,
und der systemd-Dienst läuft unprivilegiert. Eine Remote-Aktion bildet daher immer auf einen
Wrapper-Namen ab, nie auf ein beliebiges Kommando (siehe `config/remote-actions.example.ini`).
