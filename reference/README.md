# Reference module

`ab-guard-module.sh` is an adapted copy of an internal shell module, published with permission
under Apache-2.0. All identifiers, paths and variable names were renamed to the neutral
`ab-guard` naming and comments were cleaned; the functional behaviour is unchanged.

Differences from the maintained implementation in `bin/ab-guard.sh`:
- apt hook is `DPkg::Pre-Invoke` (runs before every apt invocation) instead of `Pre-Install-Pkgs`;
- stamp validity defaults to 43200 s (12 h);
- phases: chroot test application, phase 4 with a valid stamp, logged emergency override.

Dates: this copy was committed with the source file's last-change date (2026-11-25).
Licence: Apache-2.0, published with the permission of the owner of rd electronic GmbH.

Modules: `ab-guard-module.sh` (apt Pre-Invoke gate and stamp), `modules/apt_live_gate.sh`
(live approval gate with durable stamp), `modules/protect_level.sh` (levels 0-5),
`modules/protected_packages.sh` (seeds scan and drift), `modules/protected_platform.py`
(platform scan). The first three reference files share helpers from the maintained
implementation in `bin/ab-guard.sh`; they are kept as adapted reference code.
