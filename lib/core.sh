# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — core runtime: paths, permissions, atomic I/O, redacted logging, traps.
[[ -n "${_VOIDLINK_CORE_LOADED:-}" ]] && return 0
_VOIDLINK_CORE_LOADED=1

# Note: interactive code deliberately does NOT use `set -e`.
# Expected non-zero statuses (read EOF, Ctrl+C, SSH exit 255, grep misses) must be
# handled explicitly rather than aborting the dashboard mid-session.
# `nounset` IS enabled to surface undefined-variable bugs immediately.
set -u -o pipefail

readonly VOIDLINK_VERSION="2.1.0"
readonly VOIDLINK_API_VERSION="2022-11-28"

: "${HOME:?HOME must be set}"
VOIDLINK_HOME="${VOIDLINK_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/voidlink}"
VOIDLINK_STATE_DIR="${VOIDLINK_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/voidlink}"
VOIDLINK_CRED_DIR="$VOIDLINK_HOME/credentials"
TOKEN_FILE="${VOIDLINK_TOKEN_FILE:-$VOIDLINK_CRED_DIR/token}"
AUTH_FILE="$VOIDLINK_HOME/auth.json"
STATE_FILE="$VOIDLINK_STATE_DIR/state.json"
CACHE_DIR="$VOIDLINK_STATE_DIR/cache"
LOG_DIR="$VOIDLINK_STATE_DIR/logs"
LOG_FILE="$VOIDLINK_STATE_DIR/logs/voidlink.log"

VL_RUNTIME_DIR=""
VL_TOKEN=""
VL_ACTIVE_TOKEN_SOURCE="none"
VL_CLEANED_UP=0
VL_EXIT_CODE=0
VL_SPINNER_PID=""

umask 077

vl_have() { command -v "$1" >/dev/null 2>&1; }

# True only when /dev/tty can actually be opened (existence alone is not enough
# in cron/CI/background shells where /dev/tty exists but has no controlling tty).
vl_has_tty() {
  [[ -e /dev/tty ]] || return 1
  ( : < /dev/tty ) 2>/dev/null
}

vl_now() { date +%s; }
vl_iso8601() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Strip any GitHub token material before text reaches logs or diagnostics.
vl_redact() {
  local s="${1-}"
  if [[ -n "${VL_TOKEN:-}" && "$s" == *"$VL_TOKEN"* ]]; then
    s="${s//"$VL_TOKEN"/[REDACTED]}"
  fi
  if [[ -n "${GH_TOKEN:-}" && "$s" == *"$GH_TOKEN"* ]]; then
    s="${s//"$GH_TOKEN"/[REDACTED]}"
  fi
  if [[ -n "${GITHUB_TOKEN:-}" && "$s" == *"$GITHUB_TOKEN"* ]]; then
    s="${s//"$GITHUB_TOKEN"/[REDACTED]}"
  fi
  if [[ -n "${VOIDLINK_PAT:-}" && "$s" == *"$VOIDLINK_PAT"* ]]; then
    s="${s//"$VOIDLINK_PAT"/[REDACTED]}"
  fi
  printf '%s' "$s" | sed -E \
    -e 's/github_pat_[A-Za-z0-9_]{12,}/github_pat_[REDACTED]/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{12,}/gh_[REDACTED]/g' \
    -e 's/(Authorization:[[:space:]]*(Bearer|token)[[:space:]]+)[^[:space:]"]+/\1[REDACTED]/gI'
}

vl_log() {
  local level="${1:-INFO}"
  shift || true
  local msg
  msg="$(vl_redact "$*")"
  [[ -d "$LOG_DIR" ]] || return 0
  if [[ -f "$LOG_FILE" ]]; then
    local size
    size="$(wc -c < "$LOG_FILE" 2>/dev/null || printf '0')"
    if [[ "${size:-0}" =~ ^[0-9]+$ ]] && (( size > 262144 )); then
      mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
    fi
  fi
  printf '%s [%s] %s\n' "$(vl_iso8601)" "$level" "$msg" >> "$LOG_FILE" 2>/dev/null || true
}

vl_perms() {
  local path="$1" p
  p="$(stat -c '%a' "$path" 2>/dev/null)" && { printf '%s' "$p"; return 0; }
  p="$(stat -f '%Lp' "$path" 2>/dev/null)" && { printf '%s' "$p"; return 0; }
  printf 'unknown'
}

vl_owner_uid() {
  local path="$1" u
  u="$(stat -c '%u' "$path" 2>/dev/null)" && { printf '%s' "$u"; return 0; }
  u="$(stat -f '%u' "$path" 2>/dev/null)" && { printf '%s' "$u"; return 0; }
  printf '%s' "$(id -u)"
}

vl_init_dirs() {
  local d
  for d in "$VOIDLINK_HOME" "$VOIDLINK_CRED_DIR" "$VOIDLINK_STATE_DIR" "$CACHE_DIR" "$LOG_DIR"; do
    if ! mkdir -p "$d" 2>/dev/null; then
      printf 'VOIDLINK: cannot create private directory: %s\n' "$d" >&2
      return 1
    fi
    chmod 700 "$d" 2>/dev/null || true
  done

  if [[ -z "$VL_RUNTIME_DIR" ]]; then
    local tmp_base="${TMPDIR:-}"
    if [[ -z "$tmp_base" && -n "${PREFIX:-}" && -d "${PREFIX}/tmp" ]]; then
      tmp_base="$PREFIX/tmp"
    fi
    : "${tmp_base:=/tmp}"
    VL_RUNTIME_DIR="$(mktemp -d "$tmp_base/voidlink.XXXXXXXX" 2>/dev/null)" || {
      printf 'VOIDLINK: cannot create secure runtime directory under %s\n' "$tmp_base" >&2
      return 1
    }
    chmod 700 "$VL_RUNTIME_DIR" 2>/dev/null || true
  fi

  # Enforce private permissions on any pre-existing credential files.
  if [[ -e "$TOKEN_FILE" ]]; then
    if [[ "$(vl_owner_uid "$TOKEN_FILE")" != "$(id -u)" ]]; then
      vl_log ERROR "Refusing credential file not owned by current UID: $TOKEN_FILE"
      printf 'VOIDLINK: credential file is not owned by current user: %s\n' "$TOKEN_FILE" >&2
      return 1
    fi
    local perms
    perms="$(vl_perms "$TOKEN_FILE")"
    if [[ "$perms" != "600" ]]; then
      vl_log WARN "Tightening token file permissions from $perms to 600"
      chmod 600 "$TOKEN_FILE" 2>/dev/null || true
    fi
  fi
  [[ ! -e "$AUTH_FILE" ]] || chmod 600 "$AUTH_FILE" 2>/dev/null || true
  [[ ! -e "$STATE_FILE" ]] || chmod 600 "$STATE_FILE" 2>/dev/null || true

  # Lock down VOIDLINK v1 credential immediately if upgrading in-place.
  local legacy_pat="$VOIDLINK_HOME/github_pat"
  if [[ "$VOIDLINK_HOME" == "$HOME/.config/voidlink" && -e "$legacy_pat" ]]; then
    if [[ "$(vl_owner_uid "$legacy_pat")" != "$(id -u)" ]]; then
      printf 'VOIDLINK: legacy credential is not owned by current user: %s\n' "$legacy_pat" >&2
      return 1
    fi
    chmod 600 "$legacy_pat" 2>/dev/null || true
  fi
  return 0
}

# Atomic 0600 write from stdin: vl_atomic_write "$file" < input
vl_atomic_write() {
  local dst="$1" dir tmp
  dir="$(dirname "$dst")"
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp="$dir/.tmp.$$.${RANDOM:-0}"
  ( umask 077; cat > "$tmp" ) || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp" 2>/dev/null || true
  if ! mv -f "$tmp" "$dst" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  return 0
}

vl_atomic_write_str() {
  local dst="$1" val="${2-}"
  printf '%s' "$val" | vl_atomic_write "$dst"
}

vl_urlencode() {
  jq -rn --arg v "${1-}" '$v | @uri'
}

vl_is_uint() {
  [[ "${1-}" =~ ^[0-9]+$ ]]
}

# Safe base-10 integer conversion without octal pitfalls (08, 09).
vl_to_uint() {
  local n="${1-}"
  if [[ "$n" =~ ^0*([0-9]+)$ ]]; then
    n="${BASH_REMATCH[1]}"
  fi
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$((10#$n))"
}

vl_stop_spinner() {
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    if declare -F vl_spinner_stop >/dev/null 2>&1; then
      vl_spinner_stop "" >/dev/null 2>&1 || true
    else
      kill "$VL_SPINNER_PID" 2>/dev/null || true
      wait "$VL_SPINNER_PID" 2>/dev/null || true
    fi
    VL_SPINNER_PID=""
  fi
}

vl_restore_terminal() {
  if vl_has_tty; then
    printf '\033[0m\033[?25h' > /dev/tty 2>/dev/null || true
    stty sane < /dev/tty >/dev/null 2>&1 || true
  fi
}

vl_cleanup() {
  local rc=$?
  [[ "${VL_CLEANED_UP:-0}" == "1" ]] && return 0
  VL_CLEANED_UP=1
  vl_stop_spinner
  if [[ -n "${VL_RUNTIME_DIR:-}" && "$VL_RUNTIME_DIR" == */voidlink.* && -d "$VL_RUNTIME_DIR" ]]; then
    rm -rf -- "$VL_RUNTIME_DIR" 2>/dev/null || true
  fi
  if [[ "${VL_INTERACTIVE_STARTED:-0}" == "1" ]]; then
    vl_restore_terminal
  fi
  return "$rc"
}

vl_on_signal() {
  local sig="$1" code="$2"
  vl_log INFO "Received signal $sig — shutting down cleanly"
  VL_CLEANED_UP=0
  vl_cleanup
  exit "$code"
}

vl_on_winch() {
  VL_REDRAW=1
}

vl_install_traps() {
  trap vl_cleanup EXIT
  trap 'vl_on_signal TERM 143' TERM
  trap 'vl_on_signal HUP 129' HUP
  trap 'vl_on_winch' WINCH
  if [[ "${VL_CHILD_RUNNING:-0}" != "1" ]]; then
    trap 'vl_on_signal INT 130' INT
  fi
}

vl_check_deps() {
  local missing=() bin
  for bin in curl jq gh; do
    vl_have "$bin" || missing+=("$bin")
  done
  if ! vl_have ssh || ! vl_have ssh-keygen; then
    missing+=("openssh")
  fi
  if (( ${#missing[@]} > 0 )); then
    printf 'VOIDLINK: missing required dependencies: %s\n' "${missing[*]}" >&2
    printf 'Install in Termux with: pkg install curl jq gh openssh\n' >&2
    return 1
  fi
  # Bash 4+ required for associative-array dispatch and BASH_REMATCH handling.
  if (( BASH_VERSINFO[0] < 4 )); then
    printf 'VOIDLINK: Bash 4.0+ required (found %s)\n' "$BASH_VERSION" >&2
    return 1
  fi
  return 0
}

vl_is_termux() {
  [[ "${TERMUX_VERSION:-}" != "" ]] && return 0
  [[ "${PREFIX:-}" == */com.termux/* ]] && return 0
  [[ -f "${PREFIX:-/nonexistent}/etc/termux/termux.properties" ]] && return 0
  [[ "${ANDROID_ROOT:-}" == "/system" && -n "${PREFIX:-}" && "${PREFIX}" != "/usr" ]] && return 0
  return 1
}
