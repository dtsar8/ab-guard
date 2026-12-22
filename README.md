# ab-guard

Safe package updates and installations on Linux IoT and AI devices: NVIDIA Jetson (L4T/JetPack), Raspberry Pi OS, other single-board computers, and Ubuntu on x86_64 and arm64.

ab-guard takes a signed inventory of what is installed, enforces a policy of what may and may not change, installs into an inactive A/B slot, runs a health check, and rolls back automatically when an update fails. A systemd daemon (`ab-guard.service`) watches the package manager, records every operation with a correlation id, and reports configuration drift.

Protection levels: 0 free, 1 L4T core, 2 +L4T/JetPack, 3 +AI/container (guard mandatory), 4 +curated ABI packages (production default), 5 +whole dependency tree.

Achieved results (prototype, verified 2026-12-22): 14 shell unit tests pass; the apt-hook
container test passes all four scenarios (refusal without stamp, policy block, stamped
install, scoped bypass) on a PC and on Jetson; protection levels 0-5 implemented in policy.

Specification: [Deutsch (Hauptfassung)](docs/TZ.de.md) · [English](docs/TZ.en.md). Usage examples: [Deutsch](docs/USAGE.de.md) · [English](docs/USAGE.en.md).

Status: prototype (bash implementation, shell tests, apt-hook container test verified on PC and Jetson).

Licence: Apache-2.0.

Included: `reference/ab-guard-module.sh` — an adapted shell module (apt Pre-Invoke gate,
guard stamp, scoped live operations) published under the Apache License 2.0. Identifiers,
paths and comments were cleaned and renamed to the neutral `ab-guard` naming; the
maintained implementation is `bin/ab-guard.sh`.

Licence: Apache-2.0, published with the permission of the owner of rd electronic GmbH. See [PERMISSION.md](PERMISSION.md).
