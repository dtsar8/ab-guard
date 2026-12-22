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
