#!/usr/bin/env bash
#//=============================================================================
#// DE: Schutzstufe AB_PROTECT_LEVEL 0..5 — Zonen, Ziele, Plan, Anzeige,
#//     Erklaerung je Paket (explain). S1: nur lesend, keine apt-mark-Aenderung.
#//     0 frei · 1 L4T-Kern · 2 +L4T/JetPack (Entwickler) · 3 +KI/Container
#//     (A/B-Guard an) · 4 +kuratierte ABI-Pakete (Prod-Default) · 5 +ganzer Baum.
#// EN: Protection level 0..5 — zones, targets, plan, show, per-package explain.
#//     S1: read-only, never changes apt-mark.
#//
#// Env:
#//   AB_PROTECT_PATTERNS — Muster mit [level1..5] (default config/protect-seeds.conf)
#//   AB_PROTECTED_DIR    — platform.current, held-by-ab.list
#//   AB_DEVICE_DATA_ENV  — Ablage AB_PROTECT_LEVEL (via board_env.sh)
#//
#// History:
#//   09.12.2026 V1.4.3 Change: Vorpruefung im operator-Modus — Tabelle ins Log, am Terminal eine Zeile (Fehler weiter voll)
#//   07.12.2026 V1.4.2 Fix: Liste root-eigen auch fuer Nicht-root (show) vertrauen — vorher ab_holds=0
#//   25.11.2026 V1.4.1 Fix: Muster-Datei im Kit (Bediener-Eigentum) wie Code vertrauen
#//   25.11.2026 V1.4.0 Neu: ab_protect_preflight (ab-install: Tabelle, rc 3 bei Hold-Blockade)
#//   25.11.2026 V1.3.0 Sicherh.: Stufe 5 (Baum), 4 kuratiert; [0-9]-Muster;
#//                                   apply: Lock vor Plan, Batch, veraltete Eintraege,
#//                                   Guard nur bei Erfolg, Senken mit --yes; set:
#//                                   Rueckabwicklung bei env-Fehler; pin ohne Zone = 3
#//   25.11.2026 V1.2.0 Neu: S3 — set/apply (Holds je Stufe, nur eigene unhold),
#//                              Guard/Live-Gate nach Stufe, Listen-Schreiber
#//   25.11.2026 V1.1.2 Sicherh.: Liste/Muster/Verzeichnis root-eigen pruefen,
#//                                   Namen validieren, flock, apt-mark-rc, Ausgabe
#//                                   ohne Steuerzeichen
#//   25.11.2026 V1.1.1 Change: explain zeigt apt-Fehlergrund, "unresolved" statt "current"
#//   25.11.2026 V1.1.0 Neu: migrate (S2) — vorhandene Holds klassifizieren,
#//                              held-by-ab.list schreiben, Holds unveraendert
#//   25.11.2026 V1.0.1 Sicherh.: explain fail-closed (apt-Fehler/keine Aktion),
#//                                   Zonen in einem awk-Lauf, LC_ALL=C, exakter Name
#//                                   = niedrigste Stufe, strengere Paketnamen
#//   25.11.2026 V1.0.0 Neu: Schutzstufe S1 (get/seeds/zone/targets/plan/show/explain)
#//=============================================================================

# DE/EN: interne Zielstufe nie aus der Umgebung uebernehmen / never inherit from environment.
unset AB_PROTECT_LEVEL_EFFECTIVE _AB_PROTECT_TARGET AB_PROTECT_LEVEL_DEFAULT AB_PROTECT_GUARD_FROM 2>/dev/null || true
readonly AB_PROTECT_LEVEL_DEFAULT=4 AB_PROTECT_GUARD_FROM=3 2>/dev/null || true

# DE/EN: Guard-Pflicht nach Stufe (>=3) — fuer ab_guard/live_gate. / guard needed by level.
ab_protect_guard_required() {
    local n
    type ab_device_data_get &>/dev/null || return 0
    n="$(ab_protect_level_get 2>/dev/null)"
    (( n >= AB_PROTECT_GUARD_FROM ))
}
# DE/EN: Paketname (optional :arch); kein fuehrendes/abschliessendes '-', kein '=', kein '/'.
AB_PROTECT_PKG_RE='^[a-z0-9][a-z0-9.+-]*[a-z0-9+](:[a-z0-9]+)?$'

_ab_protect_patterns_file() {
    printf '%s\n' "${AB_PROTECT_PATTERNS:-${CONFIG_DIR:-/etc/ab-guard}/protect-seeds.conf}"
}
_ab_protect_dir() { printf '%s\n' "${AB_PROTECTED_DIR:-/var/lib/ab-guard/protected}"; }
_ab_protect_valid_level() { [[ "${1:-}" =~ ^[0-5]$ ]]; }
_ab_protect_sort() { LC_ALL=C sort -u; }

# DE: Stufe lesen; fehlt/ungueltig → 4 (fail-closed) + Warnung auf stderr.
# EN: Read level; missing/invalid → 4 (fail-closed) + warning on stderr.
ab_protect_level_get() {
    local v=""
    # DE/EN: waehrend set/apply gilt die Zielstufe (nur intern gesetzt) / target level during apply.
    if _ab_protect_valid_level "${_AB_PROTECT_TARGET:-}"; then printf '%s\n' "$_AB_PROTECT_TARGET"; return 0; fi
    if type ab_device_data_get &>/dev/null; then
        v="$(ab_device_data_get AB_PROTECT_LEVEL 2>/dev/null || true)"
    fi
    if _ab_protect_valid_level "$v"; then
        printf '%s\n' "$v"
        return 0
    fi
    printf 'ab-protect: AB_PROTECT_LEVEL %q fehlt/ungueltig / missing/invalid → %s\n' \
        "${v:0:32}" "$AB_PROTECT_LEVEL_DEFAULT" >&2
    printf '%s\n' "$AB_PROTECT_LEVEL_DEFAULT"
}

# DE: Muster-Datei → Zeilen "<level><TAB><muster>". Ohne Sektionen: alles level3.
# EN: Pattern file → "<level><TAB><pattern>". Without sections: all level3.
_ab_protect_pattern_table() {
    local f
    f="$(_ab_protect_patterns_file)"
    [[ -r "$f" ]] || return 0
    awk '
        { sub(/#.*/, ""); gsub(/[[:space:]]/, "") }
        $0 == "" { next }
        /^\[level[1-5]\]$/ { lvl = substr($0, 7, 1); sec = 1; next }
        /^\[/ { lvl = ""; next }
        /^@/ { next }
        { if (!sec) print 3 "\t" $0; else if (lvl != "") print lvl "\t" $0 }
    ' "$f"
}

# DE: Kumulative Muster bis Stufe N. / EN: cumulative patterns up to level N.
ab_protect_seeds_for_level() {
    local n="${1:-}"
    _ab_protect_valid_level "$n" || { echo "ab-protect: Stufe 0..5 / level 0..5" >&2; return 2; }
    _ab_protect_pattern_table | awk -F'\t' -v n="$n" '$1 <= n { print $2 }'
}

# DE: Zonen fuer Paketliste (stdin) in EINEM awk-Lauf → "pkg<TAB>zone<TAB>root".
#     zone: niedrigste passende Sektion (exakter Name: niedrigster exakter Eintrag
#     vor Muster), sonst 4 bei Eintrag in platform.current, sonst "-".
#     root: Wurzel der via-Kette (seed|csv|<pkg>) oder "-".
# EN: zones for a package list (stdin) in ONE awk pass.
_ab_protect_zones() {
    local tree
    tree="$(_ab_protect_dir)/platform.current"
    [[ -r "$tree" ]] || tree=/dev/null
    awk -F'\t' -v pt=<(_ab_protect_pattern_table) -v tree="$tree" '
        function g2re(p,   r, i, c, j, cls) {
            r = "^"
            for (i = 1; i <= length(p); i++) {
                c = substr(p, i, 1)
                if (c == "*") r = r ".*"
                else if (c == "?") r = r "."
                else if (c == "[" && (j = index(substr(p, i + 1), "]")) > 0) {
                    # DE/EN: Klammerausdruck [0-9] uebernehmen, [!x] → [^x] / copy bracket class
                    cls = substr(p, i + 1, j - 1); sub(/^!/, "^", cls)
                    gsub(/\\/, "", cls); r = r "[" cls "]"; i += j
                }
                else if (c ~ /[.+^$(){}|\\\[\]]/) r = r "\\" c
                else r = r c
            }
            return r "$"
        }
        BEGIN {
            while ((getline line < pt) > 0) {
                split(line, a, "\t")
                if (a[2] ~ /[*?\[]/) { n++; plvl[n] = a[1]; pre[n] = g2re(a[2]) }
                else if (!(a[2] in exact) || a[1] < exact[a[2]]) exact[a[2]] = a[1]
            }
            while ((getline line < tree) > 0) {
                if (line ~ /^#/) continue
                split(line, b, "\t"); via[b[1]] = b[3]
            }
        }
        {
            p = $1; z = ""
            if (p in exact) z = exact[p]
            else for (i = 1; i <= n; i++) if (p ~ pre[i] && (z == "" || plvl[i] < z)) z = plvl[i]
            root = "-"
            if (z == "" && (p in via)) {
                z = 5; cur = p
                for (k = 0; k < 64; k++) {
                    v = via[cur]
                    if (v == "seed" || v == "csv" || v == "") { root = (cur == p ? v : cur); break }
                    sub(/^src:/, "", v)
                    if (!(v in via) || v == cur) { root = v; break }
                    cur = v
                }
            }
            if (z == "") z = "-"
            print p "\t" z "\t" root
        }'
}

# DE: Zone eines Pakets. / EN: zone of one package.
ab_protect_zone_of() {
    [[ -n "${1:-}" ]] || return 2
    printf '%s\n' "$1" | _ab_protect_zones | cut -f2
}

_ab_protect_installed() {
    dpkg-query -W -f='${Package}\t${db:Status-Abbrev}\n' 2>/dev/null \
        | awk -F'\t' '$2 ~ /^(ii|hi)/ { print $1 }'
}
# DE: Holds; rc != 0 wenn apt-mark scheitert (kein stilles "keine Holds").
# EN: holds; rc != 0 if apt-mark fails.
_ab_protect_held() {
    local out
    out="$(apt-mark showhold 2>/dev/null)" || { echo "ab-protect: apt-mark showhold fehlgeschlagen / failed" >&2; return 1; }
    [[ -z "$out" ]] || printf '%s\n' "$out" | _ab_protect_sort
}

# DE: Datei vertrauenswuerdig? regulaer, kein Symlink, Eigentuemer = EUID, nicht g/o-schreibbar.
# EN: file trustworthy? regular, no symlink, owner = EUID, not g/o-writable.
_ab_protect_secure_file() {
    local f="$1" mode
    [[ -f "$f" && ! -L "$f" ]] || return 1
    # DE/EN: Eigentuemer = EUID oder root (Nicht-root-show liest root-Listen) / owner EUID or root.
    local u; u="$(stat -c %u "$f")"
    [[ "$u" == "${EUID:-$(id -u)}" || "$u" == 0 ]] || return 1
    mode="$(stat -c %a "$f")"
    (( (8#$mode & 8#022) == 0 ))
}

# DE: Muster-Datei liegt im Kit (~/ab-guard, Eigentuemer = Bediener, wie der Code,
#     den root ausfuehrt). Vertraut wie der Code: Eigentuemer root, EUID oder
#     Eigentuemer dieses Moduls; Datei + Verzeichnis nicht g/o-schreibbar; kein Symlink.
# EN: pattern file lives in the kit (operator-owned like the code root runs):
#     owner root/EUID/module owner; file and dir not g/o-writable; no symlink.
_AB_PROTECT_MODULE_FILE="${BASH_SOURCE[0]}"
_ab_protect_secure_patterns() {
    local f="$1" d uid mode own
    [[ -f "$f" && ! -L "$f" ]] || return 1
    uid="$(stat -c %u "$f")"
    own="$(stat -c %u "$_AB_PROTECT_MODULE_FILE" 2>/dev/null)" || own=0
    [[ "$uid" == 0 || "$uid" == "${EUID:-$(id -u)}" || "$uid" == "$own" ]] || return 1
    mode="$(stat -c %a "$f")"; (( (8#$mode & 8#022) == 0 )) || return 1
    d="$(dirname "$f")"
    [[ ! -L "$d" ]] || return 1
    mode="$(stat -c %a "$d")"; (( (8#$mode & 8#022) == 0 ))
}

# DE: Eigene Holds aus held-by-ab.list → "pkg<TAB>zone<TAB>ts<TAB>src".
#     Unsichere Datei → leer + Warnung (fail-safe: nichts gilt als eigen).
#     Ungueltige Namen werden verworfen.
# EN: own holds; insecure file → empty (nothing counts as own); invalid names dropped.
_ab_protect_ab_entries() {
    local f
    f="$(_ab_protect_dir)/held-by-ab.list"
    [[ -e "$f" ]] || return 0
    _ab_protect_secure_file "$f" || { echo "ab-protect: ${f} unsicher (Eigentuemer/Rechte/Symlink) — ignoriert / ignored" >&2; return 0; }
    awk -F'\t' -v re="$AB_PROTECT_PKG_RE" '
        /^#/ || NF < 1 { next }
        $1 ~ re { print; next }
        { bad++ }
        END { if (bad) printf "ab-protect: %d ungueltige Eintraege verworfen / invalid entries dropped\n", bad > "/dev/stderr" }' "$f"
}
_ab_protect_ab_list() { _ab_protect_ab_entries | cut -f1 | _ab_protect_sort; }

# DE: Installierte Pakete mit Zone <= N (Zone 5 = Baum nur bei N=5).
# EN: Installed packages with zone <= N (zone 5 = tree only for N=5).
ab_protect_targets() {
    local n="${1:-}"
    _ab_protect_valid_level "$n" || { echo "ab-protect: Stufe 0..5 / level 0..5" >&2; return 2; }
    (( n > 0 )) || return 0
    _ab_protect_installed | _ab_protect_zones \
        | awk -F'\t' -v n="$n" '$2 != "-" && $2 <= n { print $1 }' | _ab_protect_sort
}

# DE: Plan "hold/unhold<TAB>pkg"; unhold nur eigene (held-by-ab.list).
# EN: Plan "hold/unhold<TAB>pkg"; unhold only own holds.
ab_protect_plan() {
    local n="${1:-}" targets held own
    _ab_protect_valid_level "$n" || { echo "ab-protect: Stufe 0..5 / level 0..5" >&2; return 2; }
    targets="$(ab_protect_targets "$n")"
    held="$(_ab_protect_held)" || return 1
    own="$(_ab_protect_ab_list)"
    LC_ALL=C comm -23 <(printf '%s\n' "$targets" | sed '/^$/d') <(printf '%s\n' "$held" | sed '/^$/d') \
        | sed 's/^/hold\t/'
    LC_ALL=C comm -12 <(printf '%s\n' "$held" | sed '/^$/d') <(printf '%s\n' "$own" | sed '/^$/d') \
        | LC_ALL=C comm -23 - <(printf '%s\n' "$targets" | sed '/^$/d') \
        | sed 's/^/unhold\t/'
}

ab_protect_level_show() {
    local n held own ab_n foreign_n guard="off"
    n="$(ab_protect_level_get)"
    held="$(_ab_protect_held)" || return 1
    own="$(_ab_protect_ab_list)"
    ab_n="$(LC_ALL=C comm -12 <(printf '%s\n' "$held" | sed '/^$/d') <(printf '%s\n' "$own" | sed '/^$/d') | wc -l)"
    foreign_n="$(LC_ALL=C comm -23 <(printf '%s\n' "$held" | sed '/^$/d') <(printf '%s\n' "$own" | sed '/^$/d') | wc -l)"
    (( n >= AB_PROTECT_GUARD_FROM )) && guard="on"
    printf 'level=%s\nab_holds=%s\nforeign_holds=%s\nguard=%s\n' "$n" "$ab_n" "$foreign_n" "$guard"
}

# DE: apt-get -s install → "pkg<TAB>action"; rc von apt-get wird weitergegeben.
# EN: simulated install → "pkg<TAB>action"; apt-get rc is propagated.
_ab_protect_sim_actions() {
    local out rc=0
    out="$(cd / && LC_ALL=C apt-get -s install "$@" 2>&1)" || rc=$?
    awk '
        /^Inst / {
            pkg = $2; old = ""; new = ""
            if ($3 ~ /^\[/) { old = $3; gsub(/[\[\]]/, "", old); new = $4 } else { new = $3 }
            gsub(/\(/, "", new)
            print pkg "\t" (old == "" ? "NEW" : old "->" new)
        }
        /^Remv / { print $2 "\tREMOVE" }
        { gsub(/[\001-\010\013-\037\177]/, "") }
        / : Depends: / { if (d++ < 5) { sub(/^[[:space:]]+/, ""); print "#APT\t" $0 } }
        /^E: / { if (e++ < 3) print "#APT\t" $0 }' <<<"$out"
    return "$rc"
}

# DE: Erklaerung je Paket inkl. Abhaengigkeiten; --tsv maschinenlesbar.
#     Fail-closed: apt-Fehler → SUMMARY status=error free_up_to=-1, rc 1.
#     Angefragte Pakete ohne Aktion (schon aktuell) werden mit "current" gelistet.
# EN: per-package explanation; fail-closed on apt error; requested packages
#     without action are listed as "current".
ab_protect_explain() {
    local tsv=0 level held own pkg action z root hold origin max=0 ab_n=0 foreign_n=0
    local free noab rows="" acts sim_rc=0 status=ok apt_err="" unres=""
    local -A is_held=() is_own=() seen=()
    [[ "${1:-}" == "--tsv" ]] && { tsv=1; shift; }
    [[ $# -gt 0 ]] || { echo "ab-protect: explain <paket…> / <package…>" >&2; return 2; }
    for pkg in "$@"; do
        [[ "$pkg" =~ $AB_PROTECT_PKG_RE ]] || { printf 'ab-protect: ungueltiger Paketname / invalid package: %q\n' "$pkg" >&2; return 2; }
    done
    level="$(ab_protect_level_get 2>/dev/null)"
    held="$(_ab_protect_held)" || status=error
    own="$(_ab_protect_ab_list)"
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && is_held[$pkg]=1; done <<<"$held"
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && is_own[$pkg]=1; done <<<"$own"

    acts="$(_ab_protect_sim_actions "$@")" || sim_rc=$?
    apt_err="$(grep $'^#APT\t' <<<"$acts" | cut -f2- || true)"
    acts="$(grep -v $'^#APT\t' <<<"$acts" || true)"
    [[ $sim_rc -eq 0 ]] || unres="unresolved"
    for pkg in "$@"; do
        awk -F'\t' -v p="${pkg%%:*}" '$1 == p { f = 1 } END { exit !f }' <<<"$acts" \
            || acts+=$'\n'"${pkg%%:*}"$'\t'"${unres:-current}"
    done
    [[ $sim_rc -eq 0 ]] || status=error

    while IFS=$'\t' read -r pkg z root; do
        [[ -n "$pkg" && -z "${seen[$pkg]:-}" ]] || continue
        seen[$pkg]=1
        action="$(awk -F'\t' -v p="$pkg" '$1 == p { print $2; exit }' <<<"$acts")"
        hold="-"
        if [[ -n "${is_held[$pkg]:-}" ]]; then
            if [[ -n "${is_own[$pkg]:-}" ]]; then hold="ab"; ab_n=$((ab_n + 1)); else hold="foreign"; foreign_n=$((foreign_n + 1)); fi
        fi
        if declare -p L4T_PINNED &>/dev/null && [[ -n "${L4T_PINNED[$pkg]+x}" ]]; then
            origin="pinned"
        elif [[ "$z" =~ ^[1-4]$ ]]; then
            origin="seed:L${z}"
        elif [[ "$z" == 5 && ( "$root" == seed || "$root" == csv ) ]]; then
            origin="${root}-file"
        elif [[ "$z" == 5 && "$root" != "-" ]]; then
            origin="tree:${root}"
        else
            origin="-"
        fi
        [[ "$z" != "-" ]] && (( z > max )) && max="$z"
        rows+="${pkg}"$'\t'"${action}"$'\t'"${z}"$'\t'"${hold}"$'\t'"${origin}"$'\n'
    done < <(cut -f1 <<<"$acts" | sed '/^$/d' | _ab_protect_zones)

    if [[ "$status" == error ]]; then
        free=-1; noab=-1
    elif (( max == 0 )); then
        free=5; noab=2
    else
        free=$((max - 1)); noab=$(( free < 2 ? free : 2 ))
    fi
    if (( tsv )); then
        printf '%s' "$rows"
        [[ -z "$apt_err" ]] || awk '{ print "APT\t" $0 }' <<<"$apt_err"
        printf 'SUMMARY\tstatus=%s\tlevel=%s\tmax_zone=%s\tfree_up_to=%s\tno_ab_up_to=%s\tab_held=%s\tforeign_held=%s\n' \
            "$status" "$level" "$max" "$free" "$noab" "$ab_n" "$foreign_n"
        [[ "$status" == ok ]]
        return
    fi
    printf '=== Schutz / Protection: %s  (Stufe/level %s) ===\n' "$*" "$level"
    printf '%-32s %-40s %-5s %-8s %s\n' "Paket/package" "Aktion/action" "Zone" "Hold" "Herkunft/origin"
    while IFS=$'\t' read -r pkg action z hold origin; do
        [[ -n "$pkg" ]] || continue
        [[ "$z" != "-" ]] && z="L${z}"
        printf '%-32s %-40s %-5s %-8s %s\n' "$pkg" "$action" "$z" "$hold" "$origin"
    done <<<"$rows"
    if [[ "$status" == error ]]; then
        echo "FEHLER / ERROR: apt-Simulation fehlgeschlagen (rc=${sim_rc}) — keine Freigabe / no clearance" >&2
        [[ -z "$apt_err" ]] || awk '{ print "  apt: " $0 }' <<<"$apt_err" >&2
        return 1
    fi
    printf 'Max. Zone: %s · frei bis Stufe / free up to level: %s · ohne A/B bis / without A/B up to: %s\n' \
        "$( (( max )) && echo "L${max}" || echo "-")" "$free" "$noab"
    printf 'Holds im Plan / in plan: ab %s · fremd/foreign %s\n' "$ab_n" "$foreign_n"
    if (( max > 0 && level >= max )); then
        printf 'Blockiert auf Stufe %s → Optionen: protect-level set %s | A/B (scenario run-ab) | AB_AB_OVERRIDE=1 (geloggt)\n' "$level" "$noab"
    fi
}

# DE: Verzeichnis sicher? Kein Symlink, Eigentuemer = EUID, nicht g/o-schreibbar.
# EN: directory safe? no symlink, owner = EUID, not group/world-writable.
_ab_protect_secure_dir() {
    local d="$1" owner mode
    [[ -d "$d" && ! -L "$d" ]] || return 1
    owner="$(stat -c %u "$d")" mode="$(stat -c %a "$d")"
    [[ "$owner" == "${EUID:-$(id -u)}" ]] || return 1
    (( (8#$mode & 8#022) == 0 ))
}

# DE: Migration (S2): jeden vorhandenen Hold klassifizieren —
#       pinned  = L4T-Profil [packages.pinned] (von ab gesetzt)
#       adopt   = in Schutzzone 1..5, Herkunft unbekannt → wird ab-eigen
#       foreign = ausserhalb aller Zonen (Vendor/NVIDIA) → bleibt fremd
#     Schreibt held-by-ab.list (pinned+adopt; bestehende Eintraege nur, solange
#     gehalten und weiterhin pinned/adopt), aendert KEINE Holds. --dry-run: nur Bericht.
#     Root: Muster-Datei, Verzeichnis und Liste muessen root-eigen und nicht
#     g/o-schreibbar sein (Schutz gegen Env-Umleitung der Pfade).
# EN: migration: classify existing holds, write own-list, never change holds.
ab_protect_migrate() {
    local dry=0 dir list tmp ts pkg z root cls n_p=0 n_a=0 n_f=0 report="" held lock_fd
    local -A old=() cur=()
    (( $# <= 1 )) || { echo "ab-protect: migrate [--dry-run]" >&2; return 2; }
    case "${1:-}" in
        --dry-run) dry=1 ;;
        "") ;;
        *) echo "ab-protect: migrate [--dry-run]" >&2; return 2 ;;
    esac
    dir="$(_ab_protect_dir)"
    list="${dir}/held-by-ab.list"
    if (( ! dry )); then
        mkdir -p "$dir" || return 1
        _ab_protect_secure_dir "$dir" || { echo "ab-protect: ${dir} unsicher (Eigentuemer/Rechte/Symlink) / unsafe" >&2; return 1; }
        _ab_protect_secure_patterns "$(_ab_protect_patterns_file)" \
            || { echo "ab-protect: Muster-Datei unsicher / pattern file unsafe: $(_ab_protect_patterns_file)" >&2; return 1; }
        [[ ! -e "$list" ]] || _ab_protect_secure_file "$list" \
            || { echo "ab-protect: ${list} unsicher (Eigentuemer/Rechte/Symlink) / unsafe" >&2; return 1; }
        exec {lock_fd}>"${dir}/.protect.lock" || return 1
        flock -w 30 "$lock_fd" || { echo "ab-protect: Lock belegt / lock busy" >&2; exec {lock_fd}>&-; return 1; }
    fi
    [[ -r "$(_ab_protect_dir)/platform.current" ]] \
        || echo "ab-protect: platform.current fehlt — Zone 5 unvollstaendig / missing, zone 5 incomplete" >&2
    while IFS=$'\t' read -r pkg z root; do
        [[ -n "$pkg" ]] && old[$pkg]="${z}"$'\t'"${root}"
    done < <(_ab_protect_ab_entries | cut -f1,2,3)

    held="$(_ab_protect_held)" || { [[ -n "${lock_fd:-}" ]] && exec {lock_fd}>&-; return 1; }
    while IFS=$'\t' read -r pkg z root; do
        [[ -n "$pkg" ]] || continue
        if declare -p L4T_PINNED &>/dev/null && [[ -n "${L4T_PINNED[$pkg]+x}" ]]; then
            cls=pinned; n_p=$((n_p + 1))
        elif [[ "$z" != "-" ]]; then
            cls=adopt; n_a=$((n_a + 1))
        else
            cls=foreign; n_f=$((n_f + 1))
        fi
        report+="${pkg}"$'\t'"${z}"$'\t'"${cls}"$'\n'
        [[ "$cls" == foreign ]] || cur[$pkg]="${z}"$'\t'"${cls}"
    done < <(printf '%s\n' "$held" | sed '/^$/d' | _ab_protect_zones)

    printf '%-40s %-5s %s\n' "Paket/package" "Zone" "Klasse/class"
    while IFS=$'\t' read -r pkg z cls; do
        [[ -n "$pkg" ]] && printf '%-40s %-5s %s\n' "$pkg" "$z" "$cls"
    done <<<"$report"
    printf 'migrate: pinned=%s adopt=%s foreign=%s (Holds unveraendert / holds unchanged)\n' "$n_p" "$n_a" "$n_f"
    (( dry )) && return 0

    ts="$(date +%Y-%m-%dT%H:%M:%S)"
    tmp="$(mktemp "${dir}/.held-by-ab.XXXXXX")" || { exec {lock_fd}>&-; return 1; }
    # shellcheck disable=SC2064  # DE/EN: Pfad jetzt einsetzen / expand now
    trap "rm -f '${tmp}'" EXIT INT TERM
    {
        printf '# pkg\tzone\tts\tsrc — ab-guard protect-level (nicht manuell aendern / do not edit)\n'
        {
            for pkg in "${!cur[@]}"; do
                z="${cur[$pkg]%%$'\t'*}" cls="${cur[$pkg]#*$'\t'}"
                if [[ -n "${old[$pkg]+x}" ]]; then
                    # DE/EN: alter Zeitstempel bleibt, Zone/Klasse aktuell / keep old ts
                    printf '%s\t%s\t%s\t%s\n' "$pkg" "$z" "${old[$pkg]#*$'\t'}" "$cls"
                else
                    printf '%s\t%s\t%s\t%s\n' "$pkg" "$z" "$ts" "$cls"
                fi
            done
        } | LC_ALL=C sort -u
    } >"$tmp"
    if ! chmod 0644 "$tmp" || ! mv -fT "$tmp" "$list"; then
        rm -f "$tmp"; trap - EXIT INT TERM; exec {lock_fd}>&-; return 1
    fi
    trap - EXIT INT TERM
    exec {lock_fd}>&-
    type ab_log_info &>/dev/null && ab_log_info "protect-level migrate: ${#cur[@]} eigene Holds in ${list}"
    command -v logger >/dev/null && logger -t ab-protect \
        "migrate by ${SUDO_USER:-$(id -un)}: pinned=${n_p} adopt=${n_a} foreign=${n_f}" 2>/dev/null
    return 0
}

# DE: Eigene Liste atomar schreiben (stdin: "pkg<TAB>zone<TAB>ts<TAB>src"). Aufrufer haelt Lock.
# EN: write own list atomically (stdin lines). Caller holds the lock.
_ab_protect_list_write() {
    local dir list tmp
    dir="$(_ab_protect_dir)"
    list="${dir}/held-by-ab.list"
    tmp="$(mktemp "${dir}/.held-by-ab.XXXXXX")" || return 1
    {
        printf '# pkg\tzone\tts\tsrc — ab-guard protect-level (nicht manuell aendern / do not edit)\n'
        awk -F'\t' -v re="$AB_PROTECT_PKG_RE" 'NF >= 4 && $1 ~ re' | LC_ALL=C sort -u -t$'\t' -k1,1
    } >"$tmp" || { rm -f "$tmp"; return 1; }
    if ! chmod 0644 "$tmp" || ! mv -fT "$tmp" "$list"; then rm -f "$tmp"; return 1; fi
}

# DE: Sicherheitspruefungen + Lock fuer schreibende Operationen; setzt Variable lock_fd im Aufrufer.
# EN: safety checks + lock for writers; sets caller variable lock_fd.
_ab_protect_writer_open() {
    local dir list
    dir="$(_ab_protect_dir)"
    list="${dir}/held-by-ab.list"
    mkdir -p "$dir" || return 1
    _ab_protect_secure_dir "$dir" || { echo "ab-protect: ${dir} unsicher / unsafe" >&2; return 1; }
    _ab_protect_secure_patterns "$(_ab_protect_patterns_file)" \
        || { echo "ab-protect: Muster-Datei unsicher / pattern file unsafe" >&2; return 1; }
    [[ ! -e "$list" ]] || _ab_protect_secure_file "$list" || { echo "ab-protect: ${list} unsicher / unsafe" >&2; return 1; }
    exec {lock_fd}>"${dir}/.protect.lock" || return 1
    flock -w 30 "$lock_fd" || { echo "ab-protect: Lock belegt / lock busy" >&2; exec {lock_fd}>&-; return 1; }
}

# DE: A/B-Guard und Live-Gate an Stufe anpassen (>=3 an, sonst aus).
# EN: sync A/B guard to level (>=3 on, else off).
ab_protect_guard_sync() {
    local n="${1:-}"
    _ab_protect_valid_level "$n" || return 2
    type ab_guard_ensure &>/dev/null || return 0
    ab_guard_ensure
}

# DE: apt-mark fuer mehrere Pakete (Blöcke à 200, bei Fehler einzeln); stdout = erfolgreiche Pakete.
# EN: apt-mark in batches of 200, fallback per package; stdout = succeeded packages.
_ab_protect_mark() {
    local op="$1" p
    shift
    local -a all=("$@") chunk
    local i
    for (( i = 0; i < ${#all[@]}; i += 200 )); do
        chunk=("${all[@]:i:200}")
        if apt-mark "$op" "${chunk[@]}" >/dev/null 2>&1; then
            printf '%s\n' "${chunk[@]}"
        else
            for p in "${chunk[@]}"; do
                if apt-mark "$op" "$p" >/dev/null 2>&1; then printf '%s\n' "$p"
                else echo "ab-protect: apt-mark ${op} ${p} fehlgeschlagen / failed" >&2; fi
            done
        fi
    done
}

# DE: Stufe N anwenden: Holds setzen (Ziel), eigene Holds ausserhalb Ziel entfernen,
#     fremde nie; veraltete Eintraege (nicht mehr gehalten) verwerfen. Lock vor Plan.
#     level.applied + Guard nur bei Erfolg. Senken unter env-Stufe braucht --yes.
#     DRY_RUN=true → nur Anzeige.
# EN: apply level N (lock before plan; guard/level.applied only on success).
ab_protect_apply() {
    local n="" yes=0 a lock_fd="" plan pkg z ts src rc=0 n_h=0 n_u=0 held cur
    local -a want_h=() want_u=()
    local -A ent=() zone=() is_held=()
    for a in "$@"; do
        case "$a" in
            --yes) yes=1 ;;
            [0-5]) [[ -z "$n" ]] || { echo "ab-protect: apply [0-5] [--yes]" >&2; return 2; }; n="$a" ;;
            *) echo "ab-protect: apply [0-5] [--yes]" >&2; return 2 ;;
        esac
    done
    cur="$(ab_protect_level_get 2>/dev/null)"
    [[ -n "$n" ]] || n="$cur"
    _ab_protect_valid_level "$n" || { echo "ab-protect: Stufe 0..5 / level 0..5" >&2; return 2; }
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        ab_protect_plan "$n" | sed '/^$/d;s/^/DRY-RUN apt-mark /'
        return 0
    fi
    if (( n < cur && ! yes )) && [[ "${_AB_PROTECT_TARGET:-}" != "$n" ]]; then
        echo "ab-protect: apply ${n} < Stufe ${cur} braucht --yes / below level needs --yes" >&2
        return 3
    fi
    if type ab_pkg_wait_lock &>/dev/null; then ab_pkg_wait_lock || return 1; fi
    _ab_protect_writer_open || return 1
    plan="$(ab_protect_plan "$n")" || { exec {lock_fd}>&-; return 1; }
    held="$(_ab_protect_held)" || { exec {lock_fd}>&-; return 1; }
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && is_held[$pkg]=1; done <<<"$held"
    while IFS=$'\t' read -r pkg z ts src; do
        # DE/EN: nur Eintraege, die noch gehalten sind / drop stale entries
        [[ -n "$pkg" && -n "${is_held[$pkg]:-}" ]] && ent[$pkg]="${z}"$'\t'"${ts}"$'\t'"${src}"
    done < <(_ab_protect_ab_entries)
    while IFS=$'\t' read -r pkg z _; do
        [[ -n "$pkg" ]] && zone[$pkg]="$z"
    done < <(printf '%s\n' "$plan" | cut -f2 | sed '/^$/d' | _ab_protect_zones)
    while IFS=$'\t' read -r a pkg; do
        [[ -n "$pkg" && "$pkg" =~ $AB_PROTECT_PKG_RE ]] || continue
        case "$a" in
            hold) want_h+=("$pkg") ;;
            unhold) [[ -n "${ent[$pkg]+x}" ]] && want_u+=("$pkg") ;;   # DE/EN: nur eigene / own only
        esac
    done <<<"$plan"
    ts="$(date +%Y-%m-%dT%H:%M:%S)"
    if (( ${#want_h[@]} )); then
        while IFS= read -r pkg; do
            [[ -n "$pkg" ]] || continue
            ent[$pkg]="${zone[$pkg]:--}"$'\t'"${ts}"$'\t'"ab"; n_h=$((n_h + 1))
        done < <(_ab_protect_mark hold "${want_h[@]}")
        (( n_h == ${#want_h[@]} )) || rc=1
    fi
    if (( ${#want_u[@]} )); then
        while IFS= read -r pkg; do
            [[ -n "$pkg" ]] || continue
            unset "ent[$pkg]"; n_u=$((n_u + 1))
        done < <(_ab_protect_mark unhold "${want_u[@]}")
        (( n_u == ${#want_u[@]} )) || rc=1
    fi
    for pkg in "${!ent[@]}"; do printf '%s\t%s\n' "$pkg" "${ent[$pkg]}"; done | _ab_protect_list_write || rc=1
    if (( rc == 0 )); then
        printf '%s\n' "$n" >"$(_ab_protect_dir)/level.applied" 2>/dev/null || rc=1
    fi
    exec {lock_fd}>&-
    if (( rc == 0 )); then
        _AB_PROTECT_TARGET="$n"
        ab_protect_guard_sync "$n" || rc=1
        unset _AB_PROTECT_TARGET
    fi
    type ab_log_info &>/dev/null && ab_log_info "protect-level apply ${n}: hold=${n_h} unhold=${n_u} rc=${rc}"
    command -v logger >/dev/null && logger -t ab-protect \
        "apply level=${n}$( (( n < cur )) && echo ' LOWER') hold=${n_h} unhold=${n_u} rc=${rc} by ${SUDO_USER:-$(id -un)}" 2>/dev/null
    printf 'apply: Stufe/level %s · hold %s · unhold %s · rc %s\n' "$n" "$n_h" "$n_u" "$rc"
    return "$rc"
}

# DE: Stufe setzen: Senken nur mit --yes; erst apply, dann DEVICE_DATA.env (zuletzt).
#     env-Schreibfehler → Rueckabwicklung auf alte Stufe (fail-closed), geloggt.
# EN: set level: lowering needs --yes; apply first, env last; env write error → roll back.
# DE: Nach Rueckabwicklung: Eintraege, die vorher existierten, mit altem
#     zone/ts/src (pinned|adopt) zurueckschreiben. EN: restore original entries.
_ab_protect_list_restore_src() {
    local prev="$1" lock_fd cur
    [[ -n "$prev" ]] || return 0
    _ab_protect_writer_open || return 1
    cur="$(_ab_protect_ab_entries)"
    awk -F'\t' 'NR == FNR { if (NF >= 4) old[$1] = $0; next }
                 { print (($1 in old) ? old[$1] : $0) }' <(printf '%s\n' "$prev") <(printf '%s\n' "$cur") \
        | _ab_protect_list_write || { exec {lock_fd}>&-; return 1; }
    exec {lock_fd}>&-
}

ab_protect_level_set() {
    local n="" yes=0 dry=0 cur a rc=0 lower="" prev=""
    for a in "$@"; do
        case "$a" in
            --yes) yes=1 ;;
            --dry-run) dry=1 ;;
            [0-5]) [[ -z "$n" ]] || { echo "ab-protect: set <0-5> [--dry-run] [--yes]" >&2; return 2; }; n="$a" ;;
            *) echo "ab-protect: set <0-5> [--dry-run] [--yes]" >&2; return 2 ;;
        esac
    done
    _ab_protect_valid_level "$n" || { echo "ab-protect: set <0-5> [--dry-run] [--yes]" >&2; return 2; }
    cur="$(ab_protect_level_get 2>/dev/null)"
    if (( dry )); then
        printf 'set %s → %s (dry-run)\n' "$cur" "$n"
        ab_protect_plan "$n" | awk -F'\t' '{ c[$1]++; print "  " $1 " " $2 } END { printf "  summe/total: hold=%d unhold=%d\n", c["hold"], c["unhold"] }'
        printf '  A/B-Guard: %s\n' "$( (( n >= AB_PROTECT_GUARD_FROM )) && echo an/on || echo aus/off)"
        return 0
    fi
    if (( n < cur && ! yes )); then
        echo "ab-protect: Senken ${cur} → ${n} braucht --yes (Schutz wird reduziert) / lowering needs --yes" >&2
        return 3
    fi
    (( n < cur )) && lower=" LOWER"
    prev="$(_ab_protect_ab_entries 2>/dev/null)"
    _AB_PROTECT_TARGET="$n"
    ab_protect_apply "$n" --yes || rc=$?
    unset _AB_PROTECT_TARGET
    if (( rc != 0 )); then
        echo "ab-protect: apply fehlgeschlagen (rc=${rc}) — Stufe in DEVICE_DATA.env bleibt ${cur}; 'protect-level apply' pruefen / apply failed" >&2
        logger -t ab-protect "SET ${cur}->${n}${lower} FAILED apply rc=${rc} by ${SUDO_USER:-$(id -un)}" 2>/dev/null || true
        return 1
    fi
    if ! ab_device_data_set AB_PROTECT_LEVEL "$n"; then
        echo "ab-protect: DEVICE_DATA.env nicht geschrieben — Rueckabwicklung auf ${cur} / env write failed, rolling back" >&2
        logger -t ab-protect "SET ${cur}->${n}${lower} FAILED env write, rollback to ${cur}" 2>/dev/null || true
        _AB_PROTECT_TARGET="$cur"; ab_protect_apply "$cur" --yes >/dev/null || true; unset _AB_PROTECT_TARGET
        _ab_protect_list_restore_src "$prev" || true
        return 1
    fi
    logger -t ab-protect "SET ${cur}->${n}${lower} OK by ${SUDO_USER:-$(id -un)}" 2>/dev/null || true
    printf 'protect-level: %s → %s\n' "$cur" "$n"
}

# DE: L4T-Pins (Profil) nach Stufe: hold wenn installiert und Zone <= Stufe; Eintrag src=pinned.
#     Pin ohne Zone → wie Stufe 3 (KI) behandeln + Warnung. Liste/Lock nicht verfuegbar →
#     trotzdem halten (Schutz vor Buchfuehrung), laut loggen, rc 1.
# EN: L4T pins by level; zone-less pin treated as level 3 (warn); list unavailable →
#     still hold (protection first), log error, rc 1.
ab_protect_pin_apply() {
    local n lock_fd="" pkg z ts rc=0 held=0 skipped=0 inst listed=1
    local -a pins=()
    local -A ent=() is_inst=() zone=()
    n="$(ab_protect_level_get 2>/dev/null)"
    inst="$(_ab_protect_installed)"
    while IFS= read -r pkg; do [[ -n "$pkg" ]] && is_inst[$pkg]=1; done <<<"$inst"
    while IFS=$'\t' read -r pkg z _; do
        [[ -n "${is_inst[$pkg]:-}" && "$pkg" =~ $AB_PROTECT_PKG_RE ]] || continue
        if [[ "$z" == "-" ]]; then
            type ab_log_warn &>/dev/null && ab_log_warn "L4T pin ${pkg}: keine Zone in protect-seeds.conf — als Stufe 3 behandelt / no zone, treated as 3"
            z=3
        fi
        if (( z > n )); then skipped=$((skipped + 1)); continue; fi
        pins+=("$pkg"); zone[$pkg]="$z"
    done < <(printf '%s\n' "$@" | _ab_protect_zones)
    if ! _ab_protect_writer_open; then
        listed=0; rc=1
        type ab_log_error &>/dev/null && ab_log_error "L4T pin: held-by-ab.list nicht verfuegbar — Holds trotzdem gesetzt, nicht als eigen erfasst / list unavailable"
    else
        while IFS=$'\t' read -r pkg z ts src; do [[ -n "$pkg" ]] && ent[$pkg]="${z}"$'\t'"${ts}"$'\t'"${src}"; done < <(_ab_protect_ab_entries)
    fi
    ts="$(date +%Y-%m-%dT%H:%M:%S)"
    if (( ${#pins[@]} )); then
        while IFS= read -r pkg; do
            [[ -n "$pkg" ]] || continue
            [[ -n "${ent[$pkg]+x}" ]] || ent[$pkg]="${zone[$pkg]}"$'\t'"${ts}"$'\t'"pinned"
            held=$((held + 1))
        done < <(_ab_protect_mark hold "${pins[@]}")
        (( held == ${#pins[@]} )) || rc=1
    fi
    if (( listed )); then
        for pkg in "${!ent[@]}"; do printf '%s\t%s\n' "$pkg" "${ent[$pkg]}"; done | _ab_protect_list_write || rc=1
        exec {lock_fd}>&-
    fi
    type ab_log_info &>/dev/null && ab_log_info "L4T pin (Stufe ${n}): ${held} gehalten, ${skipped} wegen Stufe frei, rc=${rc}"
    return "$rc"
}

# DE: L4T-Pins loesen — nur eigene Holds. / EN: release pins — own holds only.
ab_protect_pin_unhold() {
    local lock_fd="" pkg z ts src rc=0
    local -A ent=() want=()
    for pkg in "$@"; do want[$pkg]=1; done
    _ab_protect_writer_open || return 1
    while IFS=$'\t' read -r pkg z ts src; do [[ -n "$pkg" ]] && ent[$pkg]="${z}"$'\t'"${ts}"$'\t'"${src}"; done < <(_ab_protect_ab_entries)
    for pkg in "${!want[@]}"; do
        if [[ -z "${ent[$pkg]+x}" ]]; then
            type ab_log_warn &>/dev/null && ab_log_warn "unpin: ${pkg} kein eigener Hold — bleibt / not own, kept"
            continue
        fi
        if apt-mark unhold "$pkg" >/dev/null 2>&1; then unset "ent[$pkg]"; else rc=1; fi
    done
    for pkg in "${!ent[@]}"; do printf '%s\t%s\n' "$pkg" "${ent[$pkg]}"; done | _ab_protect_list_write || rc=1
    exec {lock_fd}>&-
    return "$rc"
}

#fin

# DE: Vorpruefung vor ab-install/Installation: zeigt Zonen-Tabelle (explain) auf
#     stderr; blockieren Holds den Plan (apt-Simulation scheitert) → rc 3 mit
#     Optionen. Dateien (.deb/.ini) und ungueltige Namen werden uebersprungen.
#     Kein Hold wird geaendert (kein automatisches unhold).
# EN: Pre-check before ab-install: show zone table on stderr; rc 3 when holds
#     block the plan. Files are skipped. Never changes holds.
# DE: operator: Tabelle nur ins Log, am Terminal eine Zeile (Stufe · Zone · Weg);
#     bei Fehler (rc≠0) immer die volle Tabelle. engineer: volle Tabelle wie bisher.
# EN: operator: table to log, one terminal line; on error always the full table.
_ab_protect_preflight_show() {
    local out="$1" rc="$2" level zone way
    if (( rc != 0 )) || ! { type ab_ui_is_operator &>/dev/null && ab_ui_is_operator \
                             && _ab_ui_stderr_is_tty; }; then
        printf '%s\n' "$out" >&2
        return 0
    fi
    [[ -n "${AB_SESSION_LOG:-}" ]] && printf '%s\n' "$out" >>"$AB_SESSION_LOG"
    level="$(sed -n 's/.*(Stufe\/level \([0-9]\)).*/\1/p' <<<"$out" | head -1)"
    zone="$(sed -n 's/^Max\. Zone: \([^ ]*\).*/\1/p' <<<"$out" | head -1)"
    way="frei / free"
    grep -q '^Blockiert auf Stufe' <<<"$out" && way="nur ueber A/B / A/B only"
    ab_ui_step "schutz" "OK" "Stufe ${level:-?} · Zone ${zone:--} · ${way}"
}

ab_protect_preflight() {
    local a out rc=0
    local -a pkgs=()
    for a in "$@"; do
        [[ -e "$a" || "$a" == *.deb || "$a" == *.ini || "$a" == */* ]] && continue
        [[ "$a" =~ $AB_PROTECT_PKG_RE ]] && pkgs+=("$a")
    done
    (( ${#pkgs[@]} > 0 )) || return 0
    out="$(ab_protect_explain "${pkgs[@]}" 2>&1)" || rc=$?
    _ab_protect_preflight_show "$out" "$rc"
    (( rc == 0 )) && return 0
    logger -t ab-protect "PREFLIGHT blocked: ${pkgs[*]} (uid ${EUID})" 2>/dev/null || true
    return 3
}
