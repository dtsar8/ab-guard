#!/usr/bin/env bash
#//=============================================================================
#// DE: Live-Gate — blockiert apt live ohne Plan+Gate+Approve.
#// EN: Live gate — blocks apt live without plan+gate+approve.
#//
#// Env:
#//   APT_LIVE_REQUIRE_APPROVAL=auto|true|false  (auto=Jetson)
#//   APT_ALLOW_LIVE=true                        — skip gate
#//   APT_LIVE_APPROVE_DIR                       — durable stamp directory
#//   APT_LIVE_APPROVE_TTL_SEC                   — reuse window (default 3600; 0=no expiry)
#//=============================================================================

export APT_LIVE_REQUIRE_APPROVAL="${APT_LIVE_REQUIRE_APPROVAL:-auto}"
export APT_LIVE_APPROVE_TTL_SEC="${APT_LIVE_APPROVE_TTL_SEC:-3600}"

# DE: Session-lokaler Stamp (Audit-Trail).
# EN: Session-local stamp (audit trail).
ab_apt_live_approval_file() {
    ab_session_file "apt-live-approved.stamp"
}

# DE: Dauerhafter Stamp über CLI-Sessions hinweg (Parent von sessions/).
# EN: Durable stamp across CLI sessions (parent of sessions/).
ab_apt_live_approval_durable_file() {
    local dir state="${TOOL_STATE_DIR:-ab-guard}"
    if [[ -n "${APT_LIVE_APPROVE_DIR:-}" ]]; then
        dir="${APT_LIVE_APPROVE_DIR}"
    elif [[ -n "${AB_LOG_DIR:-}" ]]; then
        # .../sessions/<id> → .../<tool-root>
        dir="$(dirname "$(dirname "$AB_LOG_DIR")")"
    else
        dir="/var/lib/${state}"
    fi
    mkdir -p "$dir" 2>/dev/null || true
    printf '%s\n' "${dir%/}/apt-live-approved.stamp"
}

# DE: Stamp gültig? Reguläre Datei, kein Symlink, innerhalb TTL.
# EN: Stamp valid? Regular file, not symlink, within TTL.
ab_apt_live_stamp_valid() {
    local stamp="$1"
    local ttl now mtime age mode

    [[ -n "$stamp" ]] || return 1
    [[ -e "$stamp" ]] || return 1
    [[ -L "$stamp" ]] && return 1
    [[ -f "$stamp" ]] || return 1

    mode="$(stat -c '%a' "$stamp" 2>/dev/null || stat -f '%OLp' "$stamp" 2>/dev/null || echo 600)"
    # world-writable → refuse
    if (( 8#$mode & 2 )); then
        return 1
    fi

    ttl="${APT_LIVE_APPROVE_TTL_SEC:-3600}"
    if [[ "$ttl" != "0" ]]; then
        now="$(date +%s)"
        mtime="$(stat -c '%Y' "$stamp" 2>/dev/null || stat -f '%m' "$stamp" 2>/dev/null || echo 0)"
        [[ "$mtime" =~ ^[0-9]+$ ]] || return 1
        age=$((now - mtime))
        (( age >= 0 && age <= ttl )) || return 1
    fi
    return 0
}

# DE: Braucht diese Session Live-Freigabe?
# EN: Does this session need live approval?
_ab_apt_live_approval_required() {
    local require="${APT_LIVE_REQUIRE_APPROVAL:-auto}"
    case "$require" in
        false|0|no) return 1 ;;
        true|1|yes) return 0 ;;
        auto)
            # DE/EN: Schutzstufe < 3 → keine Live-Freigabe noetig / level < 3 → no approval.
            if type ab_protect_guard_required &>/dev/null && ! ab_protect_guard_required; then
                return 1
            fi
            if type ab_l4t_is_jetson &>/dev/null && ab_l4t_is_jetson 2>/dev/null; then
                return 0
            fi
            return 1
            ;;
        *) return 0 ;;
    esac
}

# DE: Vor jedem live apt (nicht DRY_RUN). Session- oder Durable-Stamp.
# EN: Before every live apt (not DRY_RUN). Session or durable stamp.
ab_apt_live_gate() {
    local context="${1:-apt}"
    local stamp

    [[ "${DRY_RUN:-false}" == "true" ]] && return 0
    [[ "${APT_ALLOW_LIVE:-false}" == "true" ]] && return 0
    _ab_apt_live_approval_required || return 0

    stamp="$(ab_apt_live_approval_file)"
    if ab_apt_live_stamp_valid "$stamp"; then
        return 0
    fi

    stamp="$(ab_apt_live_approval_durable_file)"
    if ab_apt_live_stamp_valid "$stamp"; then
        return 0
    fi

    ab_log_error "$( _ msg_apt_live_not_approved "$context" )"
    ab_log_error "$( _ msg_apt_live_approve_hint )"
    return 1
}

# DE: Stamp-Inhalt schreiben (session + durable).
# EN: Write stamp payload (session + durable).
_ab_apt_live_write_stamp() {
    local dest="$1" mode="$2"
    local dir
    dir="$(dirname "$dest")"
    mkdir -p "$dir" 2>/dev/null || true
    # DE: umask nur in Subshell — sonst 077 fuer den ganzen Lauf (chroot /run/resolvconf 700 → _apt ohne DNS).
    # EN: umask in subshell only — otherwise 077 for the whole run (chroot /run/resolvconf 700 → _apt no DNS).
    (
        umask 077
        {
            echo "approved_at=$(date -Iseconds)"
            echo "mode=${mode}"
            echo "plan=${AB_APT_PLAN_FILE:-}"
            echo "tree=${AB_APT_PLAN_TREE_FILE:-}"
            echo "session=${AB_SESSION_ID:-}"
        } >"$dest"
    )
    chmod 0600 "$dest" 2>/dev/null || true
}

# DE: Plan + Gate prüfen, Freigabe-Stamp schreiben (Session + Durable).
# EN: Check plan+gate, write approval stamp (session + durable).
ab_apt_live_approve() {
    local mode="${1:-full}" rc=0
    local session_stamp durable_stamp

    ab_apt_safe || return 1

    case "$mode" in
        dist-upgrade|dist|jetpack)
            ab_apt_upgrade_plan_build "upgrade" "upgrade" || rc=1
            ab_apt_upgrade_plan_build "dist-upgrade" "dist-upgrade" || rc=1
            ;;
        security|sec)
            ab_apt_upgrade_plan_build "security" "security" || rc=1
            ;;
        full)
            ab_apt_upgrade_plan_build "upgrade" "upgrade" || rc=1
            ab_apt_upgrade_plan_build "dist-upgrade" "dist-upgrade" || rc=1
            ;;
        upgrade|*)
            ab_apt_upgrade_plan_build "upgrade" "upgrade" || rc=1
            ;;
    esac

    if type ab_l4t_is_jetson &>/dev/null && ab_l4t_is_jetson 2>/dev/null; then
        if type ab_l4t_jp_major_cross_guard &>/dev/null; then
            ab_l4t_jp_major_cross_guard "$mode" "${APT_L4T_PROFILE:-}" || rc=1
        fi
        ab_l4t_load_config "${APT_L4T_PROFILE:-}" 2>/dev/null || ab_l4t_load_config 2>/dev/null || true
        ab_l4t_version_gate_check "${APT_L4T_PROFILE:-}" || rc=1
    elif [[ "${APT_VERSION_GATE:-auto}" == "true" ]]; then
        ab_apt_version_gate_require "upgrade" "upgrade" || rc=1
    fi

    [[ "$rc" -ne 0 ]] && return 1

    session_stamp="$(ab_apt_live_approval_file)"
    durable_stamp="$(ab_apt_live_approval_durable_file)"
    _ab_apt_live_write_stamp "$session_stamp" "$mode"
    _ab_apt_live_write_stamp "$durable_stamp" "$mode"

    ab_log_info "$( _ msg_apt_live_approved "$session_stamp" )"
    echo "Plan:  ${AB_APT_PLAN_FILE:-?}"
    echo "Tree:  ${AB_APT_PLAN_TREE_FILE:-?}"
    echo "Stamp: ${session_stamp}"
    echo "Durable: ${durable_stamp}"
    return 0
}

# DE: Consumer-Modus aktiv? (AB_CONSUMER=1 / update --yes)
# EN: Consumer mode active? (AB_CONSUMER=1 / update --yes)
ab_apt_live_consumer_enabled() {
    case "${AB_CONSUMER:-false}" in
        true|1|yes) return 0 ;;
        *) return 1 ;;
    esac
}
