#!/usr/bin/env bash
#//=============================================================================
#// DE: A/B-Pflicht auf Jetson — apt/dpkg live nur nach gruenem A/B-Test.
#//     apt-Hook DPkg::Pre-Invoke → /usr/local/sbin/ab-guard (auch fuer
#//     manuelles `sudo apt install`). Erlaubt: chroot (TESTAPP, Phase 2),
#//     Phase 4 mit gueltigem Stamp (AB_GUARD_LIVE_OK), Notfall AB_GUARD_OVERRIDE=1.
#// EN: A/B mandatory on Jetson — live apt/dpkg only after a green A/B test.
#//     apt hook DPkg::Pre-Invoke → /usr/local/sbin/ab-guard (also for a
#//     manual `sudo apt install`). Allowed: chroot (TESTAPP, phase 2), phase 4
#//     with a valid stamp (AB_GUARD_LIVE_OK), emergency AB_GUARD_OVERRIDE=1.
#//
#// Env:
#//   AB_GUARD_ROOT     — Praefix fuer Tests / prefix for tests (default "")
#//   AB_GUARD_STAMP_MAX_AGE  — Stamp-Gueltigkeit s / stamp validity s (43200)
#//   AB_GUARD_OVERRIDE=1     — Notfall, wird geloggt / emergency, logged
#//=============================================================================

export AB_GUARD_STAMP_MAX_AGE="${AB_GUARD_STAMP_MAX_AGE:-43200}"

# DE: Pfade (Praefix nur fuer Tests).
# EN: Paths (prefix for tests only).
ab_guard_bin()       { echo "${AB_GUARD_ROOT:-}/usr/local/sbin/ab-guard"; }
ab_guard_hook()      { echo "${AB_GUARD_ROOT:-}/etc/apt/apt.conf.d/00-ab-ab-only"; }
ab_guard_stamp_dir() { echo "${AB_GUARD_ROOT:-}/var/lib/ab-guard/green"; }

# DE: Inhalt des Guard-Skripts (POSIX sh, ohne ab-guard lauffaehig).
# EN: Guard script content (POSIX sh, runs without ab-guard).
ab_guard_script() {
    cat <<EOF
#!/bin/sh
# DE: ab-guard A/B-Guard — apt DPkg::Pre-Invoke. Nicht manuell aendern.
# EN: ab-guard A/B guard — apt DPkg::Pre-Invoke. Do not edit manually.
STAMP_DIR="$(ab_guard_stamp_dir)"
MAX_AGE="${AB_GUARD_STAMP_MAX_AGE}"

# DE: chroot (TESTAPP, Phase 2) → erlaubt. / EN: chroot → allowed.
r_self=\$(stat -c %d:%i / 2>/dev/null)
r_init=\$(stat -Lc %d:%i "\${AB_AB_GUARD_PROC1:-/proc/1/root}/." 2>/dev/null)
[ -z "\$r_init" ] && exit 0
[ "\$r_self" != "\$r_init" ] && exit 0

# DE: Notfall, geloggt. / EN: emergency, logged.
if [ "\${AB_GUARD_OVERRIDE:-0}" = "1" ]; then
    logger -t ab-guard "OVERRIDE: live apt/dpkg allowed (uid \$(id -u))" 2>/dev/null
    echo "ab-guard: OVERRIDE — live apt/dpkg ohne A/B / without A/B (logged)" >&2
    exit 0
fi

# DE: Phase 4 nach gruenem A/B. / EN: phase 4 after green A/B.
s="\${AB_GUARD_LIVE_OK:-}"
case "\$s" in
    "\$STAMP_DIR"/*)
        if [ -f "\$s" ]; then
            age=\$(( \$(date +%s) - \$(stat -c %Y "\$s") ))
            [ "\$age" -le "\$MAX_AGE" ] && exit 0
        fi
        ;;
esac

echo "ab-guard: live apt/dpkg auf Jetson verweigert / refused on Jetson." >&2
echo "ab-guard: nur ueber A/B / only via A/B: sudo ./ab-guard.sh scenario run-ab <id> | ab-install <ini>" >&2
echo "ab-guard: Notfall / emergency: sudo AB_GUARD_OVERRIDE=1 apt ... (wird geloggt / logged)" >&2
exit 1
EOF
}

# DE: Hook-Inhalt. / EN: hook content.
ab_guard_hook_content() {
    printf '%s\n' "// ab-guard: A/B-Pflicht auf Jetson / A/B mandatory on Jetson" \
        "DPkg::Pre-Invoke { \"$(ab_guard_bin | sed "s|^${AB_GUARD_ROOT:-}||")\"; };"
}

# DE: Datei nur schreiben, wenn Inhalt abweicht. Rueckgabe 0 = unveraendert/geschrieben.
# EN: Write file only if content differs. Return 0 = unchanged/written.
_ab_guard_write() {
    local path="$1" mode="$2" content="$3"
    if [[ -f "$path" ]] && [[ "$(cat "$path")" == "$content" ]]; then
        return 0
    fi
    mkdir -p "$(dirname "$path")" || return 1
    printf '%s\n' "$content" >"${path}.tmp" || return 1
    chmod "$mode" "${path}.tmp" || return 1
    mv -f "${path}.tmp" "$path" || return 1
    ab_log_info "ab-guard: geschrieben / written: $path"
}

# DE: Guard sicherstellen (jede ab-guard-Sitzung, Installer, Init). Nur root + Jetson.
# EN: Ensure guard (every ab-guard session, installer, init). Root + Jetson only.
ab_guard_ensure() {
    [[ "${L4T_IS_JETSON:-0}" -eq 1 ]] || return 0
    [[ -n "${AB_GUARD_ROOT:-}" || "${EUID:-$(id -u)}" -eq 0 ]] || return 0
    # DE: Schutzstufe < 3 → Guard entfernen (Entwickler). / EN: level < 3 → remove guard.
    if type ab_protect_guard_required &>/dev/null && ! ab_protect_guard_required; then
        ab_guard_remove
        return
    fi
    _ab_guard_write "$(ab_guard_bin)" 0755 "$(ab_guard_script)" || {
        ab_log_error "ab-guard: Guard-Skript nicht geschrieben / guard script not written"
        return 1
    }
    _ab_guard_write "$(ab_guard_hook)" 0644 "$(ab_guard_hook_content)" || {
        ab_log_error "ab-guard: apt-Hook nicht geschrieben / apt hook not written"
        return 1
    }
    return 0
}

# DE: Guard entfernen (nur ueber Schutzstufe < 3), geloggt.
# EN: remove guard (only via protection level < 3), logged.
ab_guard_remove() {
    local f removed=0
    for f in "$(ab_guard_hook)" "$(ab_guard_bin)"; do
        [[ -e "$f" || -L "$f" ]] || continue
        rm -f "$f" || { ab_log_error "ab-guard: nicht entfernt / not removed: $f"; return 1; }
        removed=1
    done
    if (( removed )); then
        ab_log_warn "ab-guard: entfernt (Schutzstufe < 3) / removed (protection level < 3)"
        logger -t ab-guard "REMOVED (protect level < 3, uid $(id -u))" 2>/dev/null || true
    fi
    return 0
}

# DE: Stamp nach gruenem chroot-Test schreiben und fuer Phase 4 exportieren.
# EN: Write stamp after green chroot test and export it for phase 4.
ab_green_stamp_write() {
    local tag="${1:-ab}" dir f
    dir="$(ab_guard_stamp_dir)"
    mkdir -p "$dir" || return 1
    f="${dir}/$(date +%Y%m%d_%H%M%S)_$$_${tag//[^A-Za-z0-9_.-]/_}"
    printf 'tag=%s\nsession=%s\n' "$tag" "${AB_LOG_DIR:-}" >"$f" || return 1
    export AB_GUARD_LIVE_OK="$f"
    [[ "${2:-}" == "quiet" ]] || ab_log_info "ab-guard: A/B gruen, Live freigegeben / A/B green, live allowed: $f"
}

# DE: Gueltiger Stamp aktiv? / EN: valid stamp active?
ab_stamp_valid() {
    local s="${AB_GUARD_LIVE_OK:-}" age
    [[ -n "$s" && "$s" == "$(ab_guard_stamp_dir)"/* && -f "$s" ]] || return 1
    age=$(( $(date +%s) - $(stat -c %Y "$s") ))
    (( age <= AB_GUARD_STAMP_MAX_AGE ))
}

# DE: Befehl mit befristeter Live-Freigabe ausfuehren — nur fuer Rollback,
#     Restore und ab-guard-Dienstinstallationen (nicht fuer Bediener-apt).
#     Grund wird geloggt (ab-log + syslog). Vorhandener Stamp (Phase 4)
#     bleibt unveraendert. Rueckgabe = Rueckgabe des Befehls.
# EN: Run a command with a temporary live permit — only for rollback,
#     restore and ab-guard service installs (not for operator apt). Reason is
#     logged (ab log + syslog). An existing stamp (phase 4) is kept.
#     Returns the command's return code.
# Usage: ab_live_scoped <rollback|restore|service> <cmd> [args...]
ab_live_scoped() {
    local reason="$1" rc=0
    shift
    if [[ "${L4T_IS_JETSON:-0}" -ne 1 ]] || ab_stamp_valid; then
        "$@" || rc=$?
        return "$rc"
    fi
    case "$reason" in
        rollback|restore|service) ;;
        *) ab_log_error "ab-guard: unbekannter Grund / unknown reason: $reason"; return 2 ;;
    esac
    if ! ab_green_stamp_write "${reason}" quiet; then
        ab_log_error "ab-guard: Stamp nicht geschrieben / stamp not written (${reason})"
        return 1
    fi
    ab_log_warn "ab-guard: Live-Freigabe ohne A/B (${reason}) / live permit without A/B: $1"
    logger -t ab-guard "SCOPED ${reason}: $1 (uid $(id -u))" 2>/dev/null || true
    "$@" || rc=$?
    ab_green_stamp_clear
    return "$rc"
}

# DE: Stamp nach Phase 4 entfernen. / EN: remove stamp after phase 4.
ab_green_stamp_clear() {
    [[ -n "${AB_GUARD_LIVE_OK:-}" ]] && rm -f "$AB_GUARD_LIVE_OK"
    unset AB_GUARD_LIVE_OK
    return 0
}

# DE: Voll-Abbild (backup-image) juenger als AB_GUARD_OVERRIDE_IMAGE_MAX_AGE (86400 s)?
# EN: Full image (backup-image) younger than AB_GUARD_OVERRIDE_IMAGE_MAX_AGE (86400 s)?
ab_full_image_recent() {
    local dir f age max="${AB_GUARD_OVERRIDE_IMAGE_MAX_AGE:-86400}"
    type ab_backup_storage_path &>/dev/null || return 1
    dir="$(ab_backup_storage_path)/images"
    [[ -d "$dir" ]] || return 1
    f="$(find "$dir" -maxdepth 1 -type f \( -name '*.partclone*' -o -name '*.rootfs.tar.gz' \) -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)"
    [[ -n "$f" ]] || return 1
    age=$(( $(date +%s) - $(stat -c %Y "$f") ))
    (( age <= max ))
}

# DE: Live-Installation erlaubt? Nicht-Jetson immer; Jetson nur mit gueltigem
#     Stamp oder AB_GUARD_OVERRIDE=1 (gleiche Regeln wie ab-guard).
# EN: Live install allowed? Non-Jetson always; Jetson only with valid stamp or
#     AB_GUARD_OVERRIDE=1 (same rules as ab-guard).
ab_live_allowed() {
    [[ "${L4T_IS_JETSON:-0}" -eq 1 ]] || return 0
    # DE/EN: Schutzstufe < 3 → kein A/B-Zwang / level < 3 → no A/B requirement.
    if type ab_protect_guard_required &>/dev/null && ! ab_protect_guard_required; then
        return 0
    fi
    if [[ "${AB_GUARD_OVERRIDE:-0}" == "1" ]]; then
        # DE: ohne A/B kein TESTAPP-Klon → globaler Rollback nur aus vollem Abbild.
        # EN: without A/B no TESTAPP clone → global rollback only from a full image.
        ab_full_image_recent || {
            ab_log_error "ab-guard: AB_GUARD_OVERRIDE braucht frisches Voll-Abbild / needs a fresh full image: sudo ./ab-guard.sh backup-image"
            return 1
        }
        ab_log_warn "ab-guard: AB_GUARD_OVERRIDE=1 — Live ohne A/B / live without A/B"
        return 0
    fi
    ab_stamp_valid && return 0
    ab_log_error "ab-guard: Live-Installation auf Jetson nur nach gruenem A/B / live install on Jetson only after green A/B"
    ab_log_error "ab-guard: sudo ./ab-guard.sh scenario run-ab <id>  |  ab-install <ini>"
    return 1
}
