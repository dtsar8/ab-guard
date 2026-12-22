#!/usr/bin/env bash
# ab-guard: safe package updates for Linux IoT devices (prototype).
# Commands: inventory | check | stamp | slot | update | resume | hook
set -u

ROOT="${AB_GUARD_ROOT:-/var/lib/ab-guard}"
STAMP_DIR="${AB_GUARD_STAMP_DIR:-$ROOT}"
POLICY="${AB_GUARD_POLICY:-/etc/ab-guard/policy.conf}"
HOST_ARCH="${AB_GUARD_HOST_ARCH:-$(dpkg --print-architecture 2>/dev/null || uname -m)}"
SLOT_ROOT="${AB_GUARD_SLOTS:-$ROOT/slots}"
SCOPED="${AB_GUARD_SCOPED:-}"

die() { echo "ab-guard: $*" >&2; exit 1; }

# ---------- inventory ----------
cmd_inventory() {
  dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\t${Status}\n' 2>/dev/null | LC_ALL=C sort
  echo "HOLDS:"
  apt-mark showhold 2>/dev/null | LC_ALL=C sort
}

# ---------- policy ----------
# Format: level=N ; allow: name=version|* ; deny: name name ; hold: name name
policy_get() { grep -E "^$1=" "$POLICY" 2>/dev/null | tail -1 | cut -d= -f2-; }
policy_list() { grep -E "^$1:" "$POLICY" 2>/dev/null | sed 's/^[^:]*://'; }

cmd_check() { # name version arch [source]
  local name="$1" version="$2" arch="$3" level
  level=$(policy_get level); level=${level:-1}
  case " $(policy_list deny) $(policy_list hold) " in *" $name "*) 
    if [ "$level" -ge 3 ]; then echo "block: deny/hold list"; return 1; else echo "warn: deny/hold list"; return 0; fi ;;
  esac
  if [ "$arch" != "all" ] && [ "$arch" != "$HOST_ARCH" ]; then
    if [ "$level" -ge 3 ]; then echo "block: architecture mismatch"; return 1; else echo "warn: architecture mismatch"; return 0; fi
  fi
  local rule
  rule=$(policy_list allow | tr ' ' '\n' | grep -E "^$name=" | head -1)
  if [ -z "$rule" ]; then
    if [ "$level" -ge 3 ]; then echo "block: not in allow-list"; return 1; else echo "warn: not in allow-list"; return 0; fi
  fi
  local want="${rule#*=}"
  if [ "$want" != "*" ] && [ "$want" != "$version" ]; then
    if [ "$level" -ge 3 ]; then echo "block: version not allowed"; return 1; else echo "warn: version not allowed"; return 0; fi
  fi
  echo "allow: in allow-list"; return 0
}

# ---------- stamp ----------
stamp_file() { echo "$STAMP_DIR/guard-stamp"; }
cmd_stamp() {
  case "${1:-}" in
    write) # correlation slot ttl
      mkdir -p "$STAMP_DIR"
      local exp=$(( $(date +%s) + ${4:-900} ))
      printf 'correlation_id=%s\nslot=%s\nexpires=%s\n' "${2:-}" "${3:-a}" "$exp" > "$(stamp_file).tmp"
      mv "$(stamp_file).tmp" "$(stamp_file)" ;;
    validate) stamp_validate ;;
    clear) rm -f "$(stamp_file)" ;;
    *) die "stamp: write|validate|clear" ;;
  esac
}
stamp_validate() {
  local f; f=$(stamp_file); [ -f "$f" ] || { echo "no stamp"; return 1; }
  local exp; exp=$(sed -n 's/^expires=//p' "$f")
  [ -n "$exp" ] || { echo "bad stamp"; return 1; }
  [ "$(date +%s)" -lt "$exp" ] && { echo "valid"; return 0; }
  echo "stamp expired"; return 1
}

# ---------- slots ----------
slot_init() { mkdir -p "$SLOT_ROOT/a" "$SLOT_ROOT/b"; [ -e "$SLOT_ROOT/current" ] || ln -s a "$SLOT_ROOT/current"; }
slot_current() { basename "$(readlink "$SLOT_ROOT/current")"; }
slot_other() { [ "$(slot_current)" = a ] && echo b || echo a; }
slot_switch() { # target
  local tmp="$SLOT_ROOT/.current.tmp"
  rm -f "$tmp"; ln -s "$1" "$tmp"; mv -Tf "$tmp" "$SLOT_ROOT/current"   # atomic rename
}
state_file() { echo "$SLOT_ROOT/operation.state"; }
state_set() { printf '%s=%s\n' "$1" "$2" > "$(state_file).tmp"; mv "$(state_file).tmp" "$(state_file)"; }
state_get() { sed -n "s/^$1=//p" "$(state_file)" 2>/dev/null; }

cmd_slot() {
  slot_init
  case "${1:-}" in
    state) echo "current=$(slot_current) previous=$(slot_other)" ;;
    switch) slot_switch "${2:-$(slot_other)}"; echo "current=$(slot_current)" ;;
    rollback) slot_switch "$(slot_other)"; echo "current=$(slot_current)" ;;
    *) die "slot: state|switch|rollback" ;;
  esac
}

# ---------- update / resume ----------
verify_and_finish() { # health-cmd...
  if timeout 60 "$@" >/dev/null 2>&1; then
    state_set phase "done"
    cmd_stamp write "$(state_get correlation_id)" "$(state_get target_slot)" 900 >/dev/null
    echo "done: slot $(slot_current)"
    return 0
  fi
  slot_switch "$(slot_other)"
  state_set phase rolled_back
  echo "rolled_back: health check failed, back on $(slot_current)" >&2
  return 1
}
cmd_update() { # --correlation-id ID --payload DIR --health "cmd args"
  local corr="" payload="" health=""
  while [ $# -gt 0 ]; do case "$1" in
    --correlation-id) corr="$2"; shift 2;;
    --payload) payload="$2"; shift 2;;
    --health) health="$2"; shift 2;;
    *) die "unknown arg: $1";; esac; done
  slot_init
  local target; target=$(slot_other)
  printf 'correlation_id=%s\ntarget_slot=%s\nphase=installing\n' "$corr" "$target" > "$(state_file)"
  if ! cp -a "$payload"/. "$SLOT_ROOT/$target"/; then
    state_set phase failed; die "install into slot $target failed"
  fi
  state_set phase installed
  slot_switch "$target"
  state_set phase switched
  # shellcheck disable=SC2086
  verify_and_finish $health
}
cmd_resume() { # --health "cmd args"
  local health=""
  while [ $# -gt 0 ]; do case "$1" in --health) health="$2"; shift 2;; *) die "unknown arg: $1";; esac; done
  slot_init
  local phase; phase=$(state_get phase)
  case "$phase" in
    done|failed|rolled_back|"") echo "phase=${phase:-none}"; return 0 ;;
  esac
  [ "$(slot_current)" != "$(state_get target_slot)" ] && slot_switch "$(state_get target_slot)"
  # shellcheck disable=SC2086
  verify_and_finish $health
}

# ---------- apt hook ----------
cmd_hook() {
  local debs=() line
  while IFS= read -r line; do [ -n "$line" ] && debs+=("$line"); done
  mkdir -p "$STAMP_DIR"
  local policy_block="" reason="" allowed=1
  local d name
  for d in "${debs[@]:-}"; do
    [ -n "$d" ] || continue
    name=$(dpkg-deb -f "$d" Package 2>/dev/null || true)
    [ -n "$name" ] || continue
    case " $(policy_list deny) " in *" $name "*) policy_block="$name"; break;; esac
  done
  if [ -n "$policy_block" ]; then
    allowed=1; reason="policy blocks $policy_block: deny list"
  elif [ -n "$SCOPED" ]; then
    case "$SCOPED" in rollback|restore|service) allowed=0; reason="scoped bypass: $SCOPED";; *) allowed=1; reason="unknown scope: $SCOPED";; esac
  elif stamp_validate >/dev/null 2>&1; then
    allowed=0; reason="valid stamp"
  else
    allowed=1; reason="no valid stamp"
  fi
  printf '%s allowed=%s reason=%s scoped=%s debs=%s\n' "$(date -Is)" "$([ $allowed = 0 ] && echo yes || echo no)" "$reason" "$SCOPED" "${debs[*]:-none}" >> "$STAMP_DIR/hook-journal.log"
  if [ "$allowed" = 1 ]; then echo "ab-guard: install refused: $reason" >&2; exit 100; fi
  exit 0
}

case "${1:-}" in
  inventory) cmd_inventory ;;
  check) cmd_check "$2" "$3" "$4" ;;
  stamp) shift; cmd_stamp "$@" ;;
  slot) shift; cmd_slot "$@" ;;
  update) shift; cmd_update "$@" ;;
  resume) shift; cmd_resume "$@" ;;
  hook) cmd_hook ;;
  *) echo "usage: ab-guard.sh inventory|check NAME VER ARCH|stamp write|validate|clear|slot state|switch|rollback|update ...|resume ...|hook" >&2; exit 2 ;;
esac
