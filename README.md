# ab-guard

Safe package updates and installations on Linux IoT and AI devices: NVIDIA Jetson (L4T/JetPack), Raspberry Pi OS, other single-board computers, and Ubuntu on x86_64 and arm64.

ab-guard takes a signed inventory of what is installed, enforces a policy of what may and may not change, installs into an inactive A/B slot, runs a health check, and rolls back automatically when an update fails. A systemd daemon (`ab-guard.service`) watches the package manager, records every operation with a correlation id, and reports configuration drift.

Protection levels: 0 off, 1 audit, 2 warn, 3 block, 4 full A/B protection.

Specification: [Deutsch (Hauptfassung)](docs/TZ.de.md) · [English](docs/TZ.en.md). Usage examples: [Deutsch](docs/USAGE.de.md) · [English](docs/USAGE.en.md).

Status: specification phase.

Licence: Apache-2.0.

Included: `reference/ab-guard-module.sh` — an adapted shell module (apt Pre-Invoke gate,
guard stamp, scoped live operations) published under the Apache License 2.0. Identifiers,
paths and comments were cleaned and renamed to the neutral `ab-guard` naming; the
maintained implementation is `bin/ab-guard.sh`.

Licence: Apache-2.0, published with the permission of the owner of rd electronic GmbH. See [PERMISSION.md](PERMISSION.md).
