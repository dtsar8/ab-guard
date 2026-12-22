# ab-watchdog (template)

Systemd watchdog template for services protected by ab-guard policies.

- `ab-watchdog.sh` — checks a heartbeat file (mtime against a max age) and,
  optionally, whether a service is active; then sends a watchdog notification.
- `ab-watchdog.service.example` — `Type=notify` unit with `WatchdogSec=30s`,
  running as the dedicated `ab-guard` user with filesystem sandboxing.

Configure via environment: `WATCHDOG_HEARTBEAT_FILE`, `WATCHDOG_SERVICE`,
`WATCHDOG_MAX_AGE_S`. The protected service updates the heartbeat file on
every successful work cycle; stale heartbeat or inactive service makes the
watchdog fail, and systemd restarts it per the unit configuration.
Notification itself does not repair anything — restart and rollback remain
the job of the service manager and ab-guard.

## Deutsch (Kurzfassung)

Gleiche Funktion: Der Watchdog prüft Heartbeat-Datei und optional einen Dienst
und meldet den Zustand an systemd. Bei Überschreitung der maximalen Heartbeat-Alterung
oder inaktivem Dienst endet er mit einem Fehler; systemd startet den Dienst neu.
