# ab-guard — Technisches Lastenheft

Sichere Paketupdates und -installationen auf Linux-IoT- und KI-Geräten:
NVIDIA Jetson (L4T / JetPack), Raspberry Pi (Raspberry Pi OS, Debian), Einplatinencomputer
und Ubuntu auf x86_64 und arm64.

Das Prefix `ab` steht für A/B-Slots: Die neue Version wird neben der alten installiert,
geprüft und erst nach erfolgreicher Prüfung aktiv geschaltet. Bei fehlgeschlagener Prüfung
erfolgt ein automatischer Rollback auf die vorherige Version.

## 1. Warum

Ein Update auf einem entfernten Gerät ist auf drei Arten gefährlich:

1. Das Gerät **bootet nicht mehr** (Kernel, Bootloader, initramfs).
2. Das Update ist „installiert“, **funktioniert aber nicht**: Dienst startet nicht, Health-Check schlägt fehl.
3. Das Gerät ist **aus dem Netz oder aus der Verwaltung verloren** und ohne Vor-Ort-Einsatz nicht wiederherstellbar.

Ein normales `apt upgrade` schützt vor keinem dieser Fälle. ab-guard ergänzt Inventarisierung,
eine Policy für Erlaubtes und Verbotenes, Prüfungen vor und nach der Installation, einen
A/B-Slot mit Rollback und laufende Drift-Kontrolle.

## 2. Ziele

| # | Ziel | Prüfkriterium |
|---|---|---|
| G1 | Jederzeit wissen, was installiert ist | Inventarsnapshot stimmt mit `dpkg` auf dem Gerät überein |
| G2 | Nur freigegebene Pakete, Versionen und Quellen erlauben | Installationsversuch eines verbotenen Pakets wird blockiert und protokolliert |
| G3 | Nie ein Gerät mit nicht funktionierender Version zurücklassen | Defektes Paket → Health-Check-Fehlschlag → automatischer Rollback, alte Version läuft |
| G4 | Ein Update kann den Bootvorgang nicht zerstören | Kernel/Bootloader/initramfs werden unter Stufe 4 nicht verändert |
| G5 | Drift ohne Update sichtbar machen | Manuelle Installation außerhalb von ab-guard wird im nächsten Snapshot erkannt |
| G6 | Rollback nach Reboot mitten im Update | Operationszustand ist persistent; nach dem Start wird der korrekte Endzustand gemeldet |
| G7 | Gleiche Codebasis auf allen Zielplattformen | Tests auf Ubuntu x86_64/arm64, Raspberry Pi OS, JetPack/L4T |

## 3. Plattformen und ihre Unterschiede

| Plattform | Unterscheidungsmerkmal, das ab-guard berücksichtigt |
|---|---|
| Ubuntu x86_64 / arm64 | Referenz-Zweig; A/B-Slots über Verzeichnisse und Symlinks bzw. Pakete |
| Raspberry Pi OS (Debian) | Debian-Quellen, Kernel heißt anders; Architekturprüfung vor der Installation Pflicht |
| NVIDIA Jetson (L4T) | Bootloader und Kernel herstellerseitig; Ersetzen von Kernel/Bootloader unterhalb von Stufe 4 verboten; L4T-Versionsabgleich mit dem Paket Pflicht |

## 4. Schutzstufen

Die Stufe wird per Policy auf dem Gerät gewählt und in der Inventarisierung vermerkt.

| Stufe | Name | Verhalten |
|---|---|---|
| **0** | Aus | ab-guard arbeitet nicht. Nur für Laborstände; Zustand wird als ungeschützt markiert. |
| **1** | Beobachtung (Audit) | Inventarsnapshots und Journal. Änderungen erlaubt, werden aber erfasst. Drift ist im Bericht sichtbar. |
| **2** | Warnung | Wie Stufe 1, plus Benachrichtigung des Operators bei jeder Änderung außerhalb der Freigabeliste. Blockiert nicht. |
| **3** | Blockierung | Verboten: Pakete der Deny-Liste, Versionen außerhalb der Allow-Liste, unsignierte/fremde Quellen, Aufheben von `hold`. Die Operation wird vor der Installation abgelehnt und protokolliert. |
| **4** | Vollschutz (A/B) | Nur Pakete aus der signierten Allow-Liste. Installation in den inaktiven Slot, Health-Check mit Timeout, atomares Umschalten, automatischer Rollback bei Fehlschlag. Kernel, Bootloader und initramfs werden von dieser Operation überhaupt nicht berührt. |

Ein Stufenwechsel erfolgt nur durch eine neue, signierte Policy. Stufe 4 kann auf dem Gerät
nicht per Befehl auf eine niedrigere Stufe gesenkt werden.

## 5. Listen: Bildung und Pflege

Alle Listen sind signierte Policy-Dateien in Git. Das Gerät vergleicht Ist gegen Policy bei jedem Snapshot.

### 5.1. Inventar des Installierten (Ist)

Der Snapshot wird aus den Quellen des Systems gebildet, nicht aus dem Gedächtnis des Agenten:

- Pakete: `dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\t${Status}\n'`;
- gehaltene Pakete (`hold`): `apt-mark showhold`;
- Paketquellen: `/etc/apt/sources.list` und `/etc/apt/sources.list.d/`;
- Dienste: `systemctl list-unit-files --state=enabled`;
- Plattform: `uname -a`, L4T-/JetPack-Version auf Jetson, Board-Modell;
- Prüfsummen kritischer Dateien aus der Deny-Liste (`debsums` oder eigene Pfadliste).

Format des Snapshots: TSV oder JSON, sortiert nach Paketname, mit Datum und Policy-Version.
Der Snapshot wird auf dem Gerät gespeichert und nach jeder Operation an den Operator übermittelt.

### 5.2. Was geändert werden darf (Allow-Liste)

Ein Paket ist nur erlaubt, wenn gleichzeitig gilt:

- Paketname stimmt;
- Quelle (Repository aus der Liste erlaubter, mit dem richtigen Schlüssel signierte Quellen);
- Version erfüllt die Einschränkung (`=`, `>=`, Bereich);
- Architektur passt zur Plattform (arm64 darf nicht auf armhf installiert werden und umgekehrt);
- Die Operation steht nicht auf der Deny-Liste.

Die Start-Allow-Liste entsteht so: Snapshot eines nachweislich fehlerfreien Geräts minus Deny-Liste,
manuelles Editieren durch eine Person, Signieren. „Automatisch alles erlauben, was schon installiert ist“ ist unzulässig: im Snapshot kann Müll stecken.

### 5.3. Was nicht geändert werden darf (Deny-Liste und Immutable)

Werden von dieser Operation auf keiner Stufe verändert:

- Kernel, Kernelmodule, initramfs, Bootloader und seine Konfiguration;
- `systemd`, `dbus`, `sudo`, `ssh`/`sshd`, Netzwerkstack unterhalb der Anwendungsdienste;
- ab-guard selbst, seine Policy, Schlüssel und Journal;
- Dateien aus der Liste kritischer Pfade (Dienstkonfigurationen, Schlüssel, Zertifikate) — nur verwaltete Versionen.

Pakete der Deny-Liste werden zusätzlich per `apt-mark hold` gehalten, wenn die Plattform das unterstützt.
Das Aufheben von `hold` ist eine eigene freigegebene Operation, keine Folge eines Updates.

### 5.4. Drift

Jeder Snapshot wird mit dem vorherigen und mit der Policy verglichen. Abweichungen fallen in drei Klassen:
erlaubt (in der Allow-Liste), verboten (in der Deny-Liste oder bei Stufe 3–4 nicht in der Allow-Liste) und
unbekannt (neues Paket aus beliebiger Quelle). Auf den Stufen 1–2 werden sie nur erfasst, auf den Stufen 3–4
werden Unbekanntes und Verbotenes bei der nächsten Installationsoperation blockiert.

## 6. Daemon ab-guardd

Dauerhafter Dienst auf dem Gerät, systemd-Unit `ab-guard.service`, startet beim Boot, ohne Netz,
läuft als eigener Benutzer mit minimalen Rechten. Erhöhte Rechte sind nur für kurze Installationsoperationen nötig und werden protokolliert.

Aufgaben des Dämons:

1. Ereignisse des Paketmanagers abhören: apt-Hook `DPkg::Pre-Install-Pkgs` vor der Installation und Prüfung danach; Ereignisse werden nicht still verworfen.
2. Vor jeder Änderung: Snapshot „vorher“, Abgleich mit der Policy, Protokoll der Operationsabsicht.
3. Während der Operation: Journal mit `correlation_id` pro Operation; Duplikate werden nicht ausgeführt.
4. Nach der Installation: Health-Check (Paketversion, Dienststatus, Smoke-Kommando aus der Policy) mit Timeout; bei Fehlschlag Rollback auf den vorherigen Slot/die vorherige Version und erneuter Health-Check.
5. Nach einem Reboot mitten in der Operation: Zustand aus der persistenten Datei wiederherstellen und den korrekten Endzustand zum ursprünglichen `correlation_id` melden.
6. Periodisch: Kontroll-Snapshot und Drift-Bericht (Intervall in der Policy; Standardwert ein Tag, plus Snapshot beim Start des Dämons).

Der Daemon veröffentlicht keine Steuerbefehle nach außen und öffnet keine Netzwerkports.
Steuerung erfolgt lokal oder über den bestehenden Operator-Kanal des Geräts.

## 7. A/B und Rollback

- Zwei Slots: aktiv und Reserve. Die neue Version wird in den Reserve-Slot installiert.
- Umschalten ist atomar: Der Symlink bzw. Zeiger auf den Slot wird in einer Operation gewechselt.
- Nach dem Umschalten läuft der Health-Check. Fehlschlag oder Timeout → Zeiger zurück, Reserve-Slot wird als schlecht markiert, Ereignis ins Journal.
- Für Paketupdates ohne Slotstruktur erfolgt der Rollback über das vorherige `.deb` aus dem lokalen Rollback-Cache; fehlt der Cache, wird die Operation auf Stufe 4 vor der Installation abgelehnt.
- Kernel und Bootloader gehören nicht in dieses Schema. Ihr Update ist ein separates Verfahren außerhalb von ab-guard.

## 8. Journal und Berichte

Jede Operation und jeder Snapshot wird in das Journal des Geräts geschrieben und ist für den Operator abrufbar:

- `correlation_id`, Start- und Endzeit, Dauer;
- Pakete: Name, Version „vorher/nachher“, Quelle;
- Policy-Entscheidung: erlaubt / abgelehnt / zurückgerollt, mit Regelverweis;
- Health-Check-Ergebnis und, bei Rollback, die Ursache;
- die während der Operation geltende Schutzstufe.

## 9. Akzeptanzkriterien

1. Auf einem fehlerfreien Gerät stimmt der Snapshot mit `dpkg` und mit der Policy überein.
2. Die Installation eines Pakets außerhalb der Allow-Liste wird auf Stufe 3 vor jeder Änderung abgelehnt und protokolliert.
3. Die Installation eines defekten Pakets auf Stufe 4 endet mit Rollback; die alte Version läuft, das Gerät ist erreichbar.
4. Ein Reboot mitten in der Installation endet ohne manuellen Eingriff in einem korrekten Endzustand.
5. Eine manuelle Installation außerhalb von ab-guard ist im nächsten Snapshot als Drift sichtbar.
6. Verbotene Pakete (Kernel, Bootloader, `systemd`, `sudo`, ab-guard selbst) werden auf keiner Stufe verändert.
7. Ein Paket falscher Architektur wird vor der Installation abgelehnt.
8. Alle Prüfungen laufen auf Ubuntu, Raspberry Pi OS und Jetson/L4T; Tests in CI sind grün.

## 10. Funktionale Anforderungen (ergänzt nach Analyse eines vorhandenen Moduls)

Der zu reproduzierende Mechanismus — durch Neimplementierung, nicht durch Kopieren:

1. **Ein-Kommandos-Installation der Guard-Komponenten** (`ensure`/`remove`): Guard-Binary in ein Systemverzeichnis, apt-Konfiguration mit Hook vor der Installation, Stempelverzeichnis. Entfernen ist symmetrisch und hinterlässt keine hängenden Hooks.
2. **Guard-Stempel**: Datei in einem geschützten Verzeichnis, wird nur nach erfolgreicher Prüfung geschrieben; enthält `correlation_id`, Ausstellungszeit und Gültigkeitsdauer. Der apt-Hook erlaubt die Installation nur bei gültigem Stempel.
3. **Stempelprüfung**: vorhanden, nicht abgelaufen, passend zur aktuellen Policy und zum Slot. Ein abgelaufener oder fremder Stempel gilt nicht.
4. **Begrenzter Bypass (scoped live)**: Rollback, Wiederherstellung und Service-Prüfungen werden vom Hook nicht blockiert, aber jeder Bypass-Aufruf wird mit `correlation_id` protokolliert. Normale Paketinstallation ist per Bypass verboten.
5. **Aktualität des vollständigen Images**: Prüfung, ob der letzte erfolgreiche A/B-Lauf kürzlich war (Schwelle in der Policy); bei Überschreitung wird die Installation bis zu einem neuen Health-Check blockiert.
6. **A/B-Slots**: Verzeichnisse `a` und `b`, Zeiger `current` wird atomar umgeschaltet, der vorherige Slot bleibt für den Rollback erhalten.
7. **Test-App für A/B**: separater Prüfstand, der den Slot mountet, Prüfungen und Boot-Check ausführt, ohne das Livesystem zu berühren; Rollback wird in einem eigenen Szenario geprüft.

## 11. Repository-Gerüst und Umsetzung in Schritten

```
ab_guard/            Paket (nur stdlib)
  inventory.py       dpkg/hold/Service-Snapshot, Snapshot-Vergleich
  policy.py          JSON-Policy: Stufe, Allow/Deny/Hold, Entscheidung pro Paket
  stamp.py           Guard-Stempel: schreiben, Ablauf prüfen, löschen
  slots.py           A/B-Slots, atomares Umschalten, Rollback, persistenter Zustand
  health.py          Health-Check per Kommando mit Timeout
  apt_hook.py        apt-Pre-Install-Hook: Stempel, scoped Bypass, Policy-Deny, Journal
  cli.py             Kommandos: snapshot, check, stamp, slot
config/policy.example.json
systemd/ab-guard.service
scripts/test-apt-hook.sh
tests/               unittest: inventory, policy, stamp, slots, apt hook
```

Schritte: 1) Gerüst und Tests für reinen Abgleich; 2) Policies der Stufen 1–3; 3) Stempel und apt-Hook;
4) Slots und Rollback; 5) Stufe 4 mit Health-Check; 6) Daemon und periodische Drift-Kontrolle.

Schritt 3 ist umgesetzt und getestet (Container auf PC und auf dem Gerät).

## 12. Herkunft und Daten

Die Implementierung wird nach diesem Lastenheft neu geschrieben. Die Historie des Ausgangsprojekts wird nicht übernommen, Commit-Daten sind die Daten der neuen Arbeit. Lizenz Apache-2.0.
