#!/usr/bin/env bash

#//*******************************************************************
#//
#//  Project:          ab Host (ab-guard)
#//
#//  System:           Linux (Debian/Ubuntu, NVIDIA Jetson/L4T)
#//
#//
#//  Copyright:        rd electronic GmbH, Germany, 2026
#//
#//
#//  Module name:      LIB/modules/15-apt/protected_packages.sh
#//
#//  History:
#//    16.11.2026 V1.14.2 Fix     : Seeds/Szenario-Name pruefen — Optionen wie
#//                                     --help nicht mehr als Seed gespeichert (Exit 2)
#//    31.10.2026 V1.13.0 Neu     : ab_protected_auto_scan — vor jedem SU
#//                                     Plattform-Scan (protected_platform.py: L4T/
#//                                     docker/CSV + Basis-OS + Quellpakete)
#//    29.10.2026 V1.12.0 Neu     : Geschuetzte Pakete (Business-Software) —
#//                                     Seeds + Abhaengigkeitsbaum → Liste pkg/Version/via;
#//                                     Seeds aus Szenario (--scenario: apt-Schritte + [protect]);
#//                                     Ablage je Szenario current/baseline, Drift-Check fuer SU
#//
#//  Explanations:
#//    DE: Seeds = Pakete der Business-Software (/etc/ab-guard/protected-packages.seeds).
#//        Scan folgt Depends/Pre-Depends der INSTALLIERTEN Pakete und schreibt
#//        /var/lib/ab-guard/protected-packages.list (pkg <TAB> version <TAB> via).
#//        Basis-OS (Essential, Priority required/important + deren Baum) wird
#//        nicht aufgenommen/verfolgt — sonst waeren libc6/systemd geschuetzt.
#//        Nur lesend (dpkg-query); schreibt nur die Liste.
#//    EN: Seeds = business software packages. Scan follows Depends/Pre-Depends of
#//        INSTALLED packages, writes pkg/version/via. Base OS (Essential, Priority
#//        required/important) is neither listed nor followed. Read-only except list.
#//
#//  Usage:
#//    sudo ./ab-guard.sh protected-pkg-scan [PKG ...]   # Seeds aus Datei + Argumente
#//    sudo ./ab-guard.sh protected-pkg-scan --scenario demo-ai-docker [PKG ...]
#//    sudo ./ab-guard.sh protected-pkg-baseline --scenario demo-ai-docker  # current → baseline
#//    ./ab-guard.sh protected-pkg-list
#//    Ablage: /var/lib/ab-guard/protected/<name>.{current,baseline}
#//    SU: Filter schliesst alle Namen aus; Drift baseline↔jetzt → SU-Abbruch.
#//
#//*******************************************************************

AB_PROTECTED_SEEDS="${AB_PROTECTED_SEEDS:-/etc/ab-guard/protected-packages.seeds}"
AB_PROTECTED_DIR="${AB_PROTECTED_DIR:-/var/lib/ab-guard/protected}"

# DE: Seeds lesen (eine Zeile je Paket, # Kommentar) / EN: read seeds
ab_protected_seeds_read() {
    [[ -r "$AB_PROTECTED_SEEDS" ]] || return 0
    sed -e 's/#.*//' -e 's/[[:space:]]//g' "$AB_PROTECTED_SEEDS" | grep -v '^$' || true
}

# DE: Seeds aus Szenario: [package.*] manager=apt → name=, plus [protect] packages=
#     (Pakete aus shell-Schritten, z. B. docker-ce, nvidia-container-toolkit).
# EN: Seeds from scenario: apt steps' name= plus [protect] packages=.
ab_protected_seeds_from_scenario() {
    local id="$1" ini
    if [[ -z "${_ab_protected_scenario_ini_override:-}" ]] && type ab_scenario_normalize_id &>/dev/null; then
        id="$(ab_scenario_normalize_id "$id" 2>/dev/null || echo "$id")"
    fi
    ini="${_ab_protected_scenario_ini_override:-${CONFIG_DIR}/scenarios/${id}/scenario.ini}"
    if [[ ! -r "$ini" ]]; then
        ab_log_error "protected-pkg-scan: Szenario nicht gefunden: ${ini}"
        return 1
    fi
    awk '
        /^[[:space:]]*\[/ { sec=$0; gsub(/[][[:space:]]/, "", sec); mgr=""; nm=""; next }
        /^[[:space:]]*[#;]/ { next }
        sec ~ /^package\./ && /^[[:space:]]*manager[[:space:]]*=/ { v=$0; sub(/^[^=]*=/, "", v); gsub(/[[:space:]]/, "", v); mgr=v
            if (mgr == "apt" && nm != "") print nm; next }
        sec ~ /^package\./ && /^[[:space:]]*name[[:space:]]*=/ { v=$0; sub(/^[^=]*=/, "", v); gsub(/[[:space:]]/, "", v); nm=v
            if (mgr == "apt") print nm; next }
        sec == "protect" && /^[[:space:]]*packages[[:space:]]*=/ { v=$0; sub(/^[^=]*=/, "", v); gsub(/,/, " ", v)
            n=split(v, a, /[[:space:]]+/); for (i=1; i<=n; i++) if (a[i] != "") print a[i] }
    ' "$ini"
}

# DE: Baum scannen → ${AB_PROTECTED_DIR}/<name>.current (Seeds im Kopf).
#     name = Szenario-ID (--scenario) oder "manual".
# EN: Scan tree → <dir>/<name>.current (seeds stored in header).
ab_protected_scan() {
    local out_name="manual"
    local -a seeds=()
    local -A ver=() prio=() ess=() deps=() prov=() via=()
    local pkg v p e d1 d2 pr name chosen
    local -a queue=() alts=()
    local stopped=0 missing=0

    mapfile -t seeds < <(ab_protected_seeds_read)
    if [[ "${1:-}" == "--scenario" ]]; then
        local -a sc=()
        if [[ ! "${2:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
            ab_log_error "protected-pkg-scan: ungueltiger Szenario-Name: ${2:-}"
            return 2
        fi
        mapfile -t sc < <(ab_protected_seeds_from_scenario "${2:-}") || return 1
        (( ${#sc[@]} > 0 )) || { ab_log_error "protected-pkg-scan: keine Pakete im Szenario ${2:-}"; return 1; }
        seeds+=("${sc[@]}")
        out_name="$2"
        shift 2
    fi
    # DE: Nur Debian-Paketnamen als Seed — "--help" o.ae. wurde frueher gespeichert.
    # EN: Only Debian package names as seeds — "--help" etc. used to be stored.
    for pkg in "$@"; do
        if [[ ! "$pkg" =~ ^[a-z0-9][a-z0-9+.-]*$ ]]; then
            ab_log_error "protected-pkg-scan: ungueltiger Paketname/Option: ${pkg}"
            return 2
        fi
    done
    seeds+=("$@")
    if (( ${#seeds[@]} == 0 )); then
        ab_log_error "protected-pkg-scan: keine Seeds (${AB_PROTECTED_SEEDS} oder Argumente)"
        return 1
    fi

    # DE: Ein dpkg-query fuer alle installierten Pakete.
    # EN: One dpkg-query for all installed packages.
    while IFS=$'\t' read -r pkg v p e d1 d2 pr; do
        ver[$pkg]="$v"; prio[$pkg]="$p"; ess[$pkg]="$e"
        deps[$pkg]="${d1}${d1:+${d2:+, }}${d2}"
        if [[ -n "$pr" ]]; then
            IFS=',' read -ra alts <<<"$pr"
            for name in "${alts[@]}"; do
                name="${name%%(*}"; name="${name// /}"
                [[ -n "$name" && -z "${prov[$name]+x}" ]] && prov[$name]="$pkg"
            done
        fi
    done < <(dpkg-query -W -f='${Package}\t${Version}\t${Priority}\t${Essential}\t${Depends}\t${Pre-Depends}\t${Provides}\t${db:Status-Abbrev}\n' 2>/dev/null \
        | awk -F'\t' '$8 ~ /^.i/ { NF=7; print }' OFS='\t')

    # DE: Dependency-Aufloesung (Alternativen "a | b" → erste installierte, auch via
    #     Provides) — gemeinsam fuer Basis- und Seed-Baum.
    # EN: Resolve one dependency field to installed package names.
    _ab_protected_resolve() {
        local -a _d=() _c=()
        local _x _n _ch
        IFS=',' read -ra _d <<<"${deps[$1]}"
        for _x in "${_d[@]}"; do
            _ch=""
            IFS='|' read -ra _c <<<"$_x"
            for _n in "${_c[@]}"; do
                _n="${_n%%(*}"; _n="${_n// /}"; _n="${_n%%:*}"
                [[ -n "$_n" ]] || continue
                if [[ -n "${ver[$_n]+x}" ]]; then _ch="$_n"; break; fi
                if [[ -n "${prov[$_n]+x}" ]]; then _ch="${prov[$_n]}"; break; fi
            done
            [[ -n "$_ch" ]] && echo "$_ch"
        done
    }

    # DE: Basis-OS = Essential/required/important + deren gesamter Baum
    #     (libc6 ist auf neueren Releases "optional", haengt aber an coreutils).
    # EN: Base OS = Essential/required/important + their whole dependency tree.
    local -A base=()
    for pkg in "${!ver[@]}"; do
        if [[ "${ess[$pkg]}" == "yes" || "${prio[$pkg]}" == "required" || "${prio[$pkg]}" == "important" ]]; then
            base[$pkg]=1; queue+=("$pkg")
        fi
    done
    while (( ${#queue[@]} > 0 )); do
        pkg="${queue[0]}"; queue=("${queue[@]:1}")
        while read -r chosen; do
            [[ -z "${base[$chosen]+x}" ]] || continue
            base[$chosen]=1; queue+=("$chosen")
        done < <(_ab_protected_resolve "$pkg")
    done

    for pkg in "${seeds[@]}"; do
        if [[ -z "${ver[$pkg]+x}" ]]; then
            ab_log_warn "protected-pkg-scan: Seed nicht installiert: ${pkg}"
            ((missing++)) || true
            continue
        fi
        [[ -n "${via[$pkg]+x}" ]] && continue
        via[$pkg]="seed"
        queue+=("$pkg")
    done

    while (( ${#queue[@]} > 0 )); do
        pkg="${queue[0]}"; queue=("${queue[@]:1}")
        while read -r chosen; do
            [[ -z "${via[$chosen]+x}" ]] || continue
            if [[ -n "${base[$chosen]+x}" ]]; then
                via[$chosen]="BASE"
                ((stopped++)) || true
                continue
            fi
            via[$chosen]="$pkg"
            queue+=("$chosen")
        done < <(_ab_protected_resolve "$pkg")
    done

    local tmp out="${AB_PROTECTED_DIR}/${out_name}.current"
    mkdir -p "$AB_PROTECTED_DIR" || return 1
    tmp="$(mktemp "${out}.XXXXXX")" || return 1
    {
        echo "# protected packages $(date -Iseconds) name=${out_name} base_skipped=${stopped}"
        echo "# seeds: ${seeds[*]}"
        echo "# pkg<TAB>version<TAB>via"
        for pkg in "${!via[@]}"; do
            [[ "${via[$pkg]}" == "BASE" ]] && continue
            printf '%s\t%s\t%s\n' "$pkg" "${ver[$pkg]}" "${via[$pkg]}"
        done | sort
    } >"$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$out" || return 1
    ab_log_info "protected-pkg-scan: $(grep -vc '^#' "$out") Pakete → ${out} (Basis-OS uebersprungen: ${stopped}, Seeds fehlen: ${missing})"
    return 0
}

# DE: Eintrag-Name aus Liste (ohne Kopf) / EN: package names of a list
ab_protected_names() {
    [[ -r "$1" ]] || return 0
    awk -F'\t' '!/^#/ && NF >= 2 { print $1 }' "$1"
}

# DE: Eichen: <name>.current → <name>.baseline (Stand, auf dem Business-Software
#     getestet ist). Nur explizit (CLI) oder nach Szenario-Installation.
# EN: Freeze current scan as baseline. Explicit only.
ab_protected_baseline_set() {
    local name="${1:-manual}" cur base
    cur="${AB_PROTECTED_DIR}/${name}.current"
    base="${AB_PROTECTED_DIR}/${name}.baseline"
    if [[ ! -s "$cur" ]]; then
        ab_log_error "protected-pkg-baseline: kein Scan ${cur}"
        return 1
    fi
    [[ -f "$base" ]] && cp -f "$base" "${base}.prev-$(date +%Y%m%d%H%M%S)"
    cp -f "$cur" "$base" && chmod 0644 "$base" || return 1
    ab_log_info "protected-pkg-baseline: ${base} ($(grep -vc '^#' "$base") Pakete)"
}

# DE: Alle geschuetzten Namen (baseline + current, alle Szenarien) — fuer SU-Filter.
# EN: All protected names (baseline + current of all scenarios) for SU filter.
ab_protected_all_names() {
    local f
    for f in "${AB_PROTECTED_DIR}"/*.baseline "${AB_PROTECTED_DIR}"/*.current; do
        [[ -f "$f" ]] && ab_protected_names "$f"
    done | sort -u
}

# DE: Drift vor SU: jede baseline neu scannen (Seeds aus Kopf) und Versionen
#     vergleichen. Abweichung → rc 1 (Board ausserhalb Szenario geaendert).
# EN: Drift check before SU: rescan every baseline, compare versions.
ab_protected_drift_check() {
    local base name seeds_line diff_out rc=0
    local -a seeds=()
    for base in "${AB_PROTECTED_DIR}"/*.baseline; do
        [[ -f "$base" ]] || continue
        name="$(basename "$base" .baseline)"
        seeds_line="$(sed -n 's/^# seeds: //p' "$base" | head -1)"
        read -ra seeds <<<"$seeds_line"
        (( ${#seeds[@]} > 0 )) || continue
        AB_PROTECTED_SEEDS=/dev/null _ab_protected_scan_named "$name" "${seeds[@]}" >/dev/null || { rc=1; continue; }
        diff_out="$(join -t $'\t' -a 1 -e MISSING -o 1.1,1.2,2.2 \
            <(grep -v '^#' "$base" | cut -f1,2 | sort) \
            <(grep -v '^#' "${AB_PROTECTED_DIR}/${name}.current" | cut -f1,2 | sort) \
            | awk -F'\t' '$2 != $3')"
        if [[ -n "$diff_out" ]]; then
            ab_log_error "protected drift (${name}): baseline → jetzt:"$'\n'"${diff_out}"
            rc=1
        fi
    done
    return "$rc"
}

# DE: Scan mit festem Ausgabenamen (Drift) / EN: scan with fixed output name.
_ab_protected_scan_named() {
    local name="$1"; shift
    local f="${AB_PROTECTED_DIR}/.scan-$$.ini"
    mkdir -p "$AB_PROTECTED_DIR" || return 1
    {
        echo "[protect]"
        echo "packages=$*"
    } >"$f"
    _ab_protected_scenario_ini_override="$f" ab_protected_scan --scenario "$name"
    local rc=$?
    rm -f "$f"
    return "$rc"
}

# DE: Plattform-Scan vor SU (ohne KI, nur lesend): L4T/JetPack/docker per Muster
#     (config/protect-seeds.conf) + nvidia-container CSV + Seeds-Datei, Abschluss
#     inkl. Basis-OS + ganze Quellpakete → ${AB_PROTECTED_DIR}/platform.current.
#     Unabhaengig von einer Installation (ab-guard kann nur kopiert sein).
#     rc 1 = keine Seeds gefunden.
# EN: Platform scan before SU (no AI, read-only) → platform.current. rc 1 = no seeds.
ab_protected_auto_scan() {
    local here
    [[ "${AB_PROTECTED_AUTO_SCAN:-true}" == "true" ]] || return 0
    here="$(dirname "${BASH_SOURCE[0]}")"
    mkdir -p "$AB_PROTECTED_DIR" || return 1
    python3 "${here}/protected_platform.py" \
        "${AB_PROTECT_PATTERNS:-${CONFIG_DIR}/protect-seeds.conf}" \
        "$AB_PROTECTED_SEEDS" \
        "${AB_PROTECT_CSV_DIR:-/etc/nvidia-container-runtime/host-files-for-container.d}" \
        "${AB_PROTECTED_DIR}/platform.current" >/dev/null || return 1
    ab_log_info "protected platform-scan: $(grep -vc '^#' "${AB_PROTECTED_DIR}/platform.current") Pakete geschuetzt"
}
