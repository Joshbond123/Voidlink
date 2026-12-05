# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — core runtime: paths, strict permissions, atomic I/O, secret redaction, traps.
# Termux is strictly a remote controller for an OpenHands sandbox computer.
[[ -n "${_VOIDLINK_CORE_LOADED:-}" ]] && return 0
_VOIDLINK_CORE_LOADED=1

# Interactive code deliberately avoids `set -e`: expected non-zero statuses
# (read EOF, Ctrl+C, SSH drop 255, grep misses) are handled explicitly.
set -u -o pipefail

readonly VOIDLINK_VERSION="3.0.0"
readonly VOIDLINK_SCHEMA_VERSION="3"
readonly VOIDLINK_AGENT_VERSION="3.0.0"
readonly VOIDLINK_DEFAULT_API_BASE="https://app.all-hands.dev"
readonly VOIDLINK_IDLE_PAUSE_SECONDS_DEFAULT="7200"   # 2 hours of TRUE inactivity

: "${HOME:?HOME must be set}"
VOIDLINK_HOME="${VOIDLINK_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/voidlink}"
VOIDLINK_STATE_DIR="${VOIDLINK_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/voidlink}"
VOIDLINK_CRED_DIR="$VOIDLINK_HOME/credentials"
VOIDLINK_KEY_DIR="$VOIDLINK_HOME/keys"
KEY_FILE="${VOIDLINK_KEY_FILE:-$VOIDLINK_CRED_DIR/openhands_key}"
AUTH_FILE="$VOIDLINK_HOME/auth.json"
STATE_FILE="$VOIDLINK_STATE_DIR/state.json"
CACHE_DIR="$VOIDLINK_STATE_DIR/cache"
LOG_DIR="$VOIDLINK_STATE_DIR/logs"
LOG_FILE="$VOIDLINK_STATE_DIR/logs/voidlink.log"
SSH_KEY_PATH="${VOIDLINK_SSH_KEY:-$VOIDLINK_KEY_DIR/controller_ed25519}"

if [[ -n "${VOIDLINK_API_BASE:-}" ]]; then VOIDLINK_API_BASE_SET=1; else VOIDLINK_API_BASE_SET=0; fi
VOIDLINK_API_BASE="${VOIDLINK_API_BASE:-$VOIDLINK_DEFAULT_API_BASE}"
VOIDLINK_API_BASE="${VOIDLINK_API_BASE%/}"
VOIDLINK_ORG_ID="${VOIDLINK_ORG_ID:-}"

VL_RUNTIME_DIR=""
VL_OH_KEY=""                 # OpenHands API key (sk-oh-...) — memory only after load
VL_ACTIVE_KEY_SOURCE="none"
VL_ORG_ID=""                 # Optional X-Org-Id (personal org -> omitted unless needed)
VL_SESSION_KEY=""            # Ephemeral sandbox session_api_key — NEVER written to flash
VL_BRIDGE_TOKEN=""           # Ephemeral in-sandbox agent token — NEVER written to flash
VL_BRIDGE_AUTH_PLAIN=""      # "voidlink:<token>" for clients that only accept plain user:pass
VL_CLEANED_UP=0
VL_EXIT_CODE=0
VL_SPINNER_PID=""
VL_WATCHDOG_PID=""
VL_OP_ACTIVE=0

# Parsed Cloud/runtime coordinates for the current sandbox (memory only).
VL_API_GEN="v1"              # "v1" or "v0"
VL_SANDBOX_ID=""
VL_CONVERSATION_ID=""
VL_SANDBOX_STATUS="UNKNOWN"
VL_RUNTIME_URL=""            # AGENT_SERVER exposed URL (no trailing slash)
VL_WORKER_URL=""             # WORKER_* exposed URL used by vl_agent (no trailing slash)
VL_WORKER_NAME=""            # WORKER_<n> ingress name (a URL label, NOT a TCP port)
VL_WORKER_PORT=""            # in-sandbox listen port; empty until resolved from a trusted source
VL_WORKER_CANDIDATES=""      # newline list: name|url|declared_port for every WORKER_* ingress
VL_EXPOSED_URLS_JSON="[]"    # raw exposed_urls from the last sandbox inspection
VL_AGENT_READY=0
VL_BRIDGE_OK_EPOCH=0       # epoch of last successful /telemetry probe (dashboard/diagnostics)
VL_BRIDGE_LATENCY_MS=0     # last measured end-to-end bridge latency
VL_LAST_HTTP_MS=0          # best-effort timing for the last vl_bridge_req (direct calls only)
VL_TERM_SESSIONS=""        # cached /pty/list TSV rows (refreshed by the dashboard, never per-frame)
VL_TERM_CACHE_TS=0
VL_TERM_CACHE_NOTE=""
VL_SSH_READY=0
VL_LINK_ESTABLISHED=0      # 1 only while this session intentionally holds an active RUNNING uplink
VL_LAST_RECOVER_ATTEMPT=0
VL_LAST_SSH_HEAL_ATTEMPT=0
VL_SSH_USER=""
VL_ROOT_MODE="unknown"       # root | sudo | none | unknown
VL_LAST_HTTP_CODE="000"
VL_LAST_HTTP_KIND="none"
VL_LAST_HTTP_ERROR=""
VL_LAST_REMOTE_EXIT=""

umask 077

vl_have() { command -v "$1" >/dev/null 2>&1; }

vl_has_tty() {
  [[ -e /dev/tty ]] || return 1
  ( : < /dev/tty ) 2>/dev/null
}

vl_now() { date +%s; }
vl_iso8601() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Strip all credential material before text reaches logs, diagnostics, or UI.
vl_redact() {
  local s="${1-}" secret
  for secret in "${VL_OH_KEY:-}" "${VL_SESSION_KEY:-}" "${VL_BRIDGE_TOKEN:-}" "${OPENHANDS_API_KEY:-}" \
    "${VOIDLINK_OH_KEY:-}" "${VL_VAULT_PASSWORD:-}" "${RESTIC_PASSWORD:-}" "${AWS_SECRET_ACCESS_KEY:-}"; do
    if [[ -n "$secret" && ${#secret} -ge 6 && "$s" == *"$secret"* ]]; then
      s="${s//"$secret"/[REDACTED]}"
    fi
  done
  if [[ -n "${VL_BRIDGE_BASIC:-}" && "$s" == *"$VL_BRIDGE_BASIC"* ]]; then
    s="${s//"$VL_BRIDGE_BASIC"/[REDACTED]}"
  fi
  printf '%s' "$s" | sed -E \
    -e 's/sk-oh-[A-Za-z0-9_-]{6,}/sk-oh-[REDACTED]/g' \
    -e 's/github_pat_[A-Za-z0-9_]{12,}/github_pat_[REDACTED]/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{12,}/gh_[REDACTED]/g' \
    -e 's/(Authorization:[[:space:]]*(Bearer|Basic|token)[[:space:]]+)[^[:space:]"]+/\1[REDACTED]/gI' \
    -e 's/(X-Session-API-Key:[[:space:]]*)[^[:space:]"]+/\1[REDACTED]/gI' \
    -e 's/(X-Voidlink-Token:[[:space:]]*)[^[:space:]"]+/\1[REDACTED]/gI' \
    -e 's/("session_api_key"[[:space:]]*:[[:space:]]*")[^"]+"/\1[REDACTED]"/g' \
    -e 's/("value"[[:space:]]*:[[:space:]]*")[^"]+"/\1[REDACTED]"/g'
}

vl_log() {
  local level="${1:-INFO}"
  shift || true
  local msg size
  msg="$(vl_redact "$*")"
  [[ -d "$LOG_DIR" ]] || return 0
  if [[ -f "$LOG_FILE" ]]; then
    size="$(wc -c < "$LOG_FILE" 2>/dev/null || printf '0')"
    if [[ "${size:-0}" =~ ^[0-9]+$ ]] && (( size > 131072 )); then
      mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
      chmod 600 "$LOG_FILE.1" 2>/dev/null || true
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

# Completely removes legacy GitHub Codespaces / PAT artifacts from v1/v2 installs.
# Never touches files outside VOIDLINK's own config/state directories.
vl_purge_legacy_codespaces() {
  local removed=0 f
  local -a legacy_files=(
    "$VOIDLINK_HOME/github_pat"
    "$VOIDLINK_HOME/github_pat.rejected."*
    "$VOIDLINK_HOME/selected_codespace"
    "$VOIDLINK_HOME/selected_codespace.migrated"
    "$VOIDLINK_CRED_DIR/token"
    "$VOIDLINK_CRED_DIR/token.rejected."*
    "$CACHE_DIR/codespaces.json"
  )
  for f in "${legacy_files[@]}"; do
    if [[ -f "$f" ]]; then
      rm -f -- "$f" 2>/dev/null && removed=1
    fi
  done
  # Drop legacy Codespaces keys from an existing state.json (replaced by schema v3 anyway).
  if [[ -f "$STATE_FILE" ]] && jq -e 'has("selected_codespace") or has("codespaces")' "$STATE_FILE" >/dev/null 2>&1; then
    local cleaned
    cleaned="$(jq -c 'del(.selected_codespace, .selected_repo, .selected_machine, .selected_devcontainer,
      .selected_tunnel_ready, .selected_retention, .selected_pending, .last_session_codespace, .ssh_health)' "$STATE_FILE" 2>/dev/null)" \
      && vl_atomic_write_str "$STATE_FILE" "$cleaned" && removed=1
  fi
  if (( removed )); then
    VL_LEGACY_PURGED=1
    vl_log INFO "Purged legacy GitHub Codespaces / PAT local artifacts (v3 OpenHands migration)"
  else
    VL_LEGACY_PURGED=0
  fi
  return 0
}

vl_init_dirs() {
  local d
  for d in "$VOIDLINK_HOME" "$VOIDLINK_CRED_DIR" "$VOIDLINK_KEY_DIR" "$VOIDLINK_STATE_DIR" "$CACHE_DIR" "$LOG_DIR"; do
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

  if [[ -e "$KEY_FILE" ]]; then
    if [[ "$(vl_owner_uid "$KEY_FILE")" != "$(id -u)" ]]; then
      vl_log ERROR "Refusing OpenHands key file not owned by current UID: $KEY_FILE"
      printf 'VOIDLINK: credential file is not owned by current user: %s\n' "$KEY_FILE" >&2
      return 1
    fi
    local perms
    perms="$(vl_perms "$KEY_FILE")"
    if [[ "$perms" != "600" ]]; then
      vl_log WARN "Tightening OpenHands key permissions from $perms to 600"
      chmod 600 "$KEY_FILE" 2>/dev/null || true
    fi
  fi
  if [[ -e "$SSH_KEY_PATH" ]]; then
    chmod 600 "$SSH_KEY_PATH" 2>/dev/null || true
    [[ ! -e "$SSH_KEY_PATH.pub" ]] || chmod 644 "$SSH_KEY_PATH.pub" 2>/dev/null || true
  fi
  [[ ! -e "$AUTH_FILE" ]] || chmod 600 "$AUTH_FILE" 2>/dev/null || true
  [[ ! -e "$STATE_FILE" ]] || chmod 600 "$STATE_FILE" 2>/dev/null || true

  vl_purge_legacy_codespaces
  return 0
}

# Atomic 0600 write from stdin: vl_atomic_write "$file" < input
vl_atomic_write() {
  local dst="$1" dir tmp
  dir="$(dirname "$dst")"
  mkdir -p "$dir" 2>/dev/null || return 1
  chmod 700 "$dir" 2>/dev/null || true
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

# Allocate a private 0600 scratch file inside the ephemeral runtime tmpfs.
# Never used for long-term storage; wiped on every exit.
vl_tmpfile() {
  local prefix="${1:-scratch}" f
  f="$(mktemp "$VL_RUNTIME_DIR/${prefix}.XXXXXXXX" 2>/dev/null)" || return 1
  chmod 600 "$f" 2>/dev/null || true
  printf '%s' "$f"
}

vl_urlencode() {
  jq -rn --arg v "${1-}" '$v | @uri'
}

vl_base64_encode() {
  if base64 --help 2>&1 | grep -q -- '-w'; then
    base64 -w0
  else
    base64 | tr -d '\r\n'
  fi
}

vl_is_uint() {
  [[ "${1-}" =~ ^[0-9]+$ ]]
}

# Ports VOIDLINK may bind inside a sandbox. Privileged ports (<1024) are rejected:
# a WORKER_<n> URL *label* is not a listen port, and binding TCP/1 only hides the
# real ingress port behind a service that the Worker proxy can never reach.
vl_port_valid() {
  local p="${1-}"
  [[ "$p" =~ ^[0-9]{1,5}$ ]] || return 1
  (( 10#$p >= 1024 && 10#$p <= 65535 ))
}

vl_to_uint() {
  local n="${1-}"
  if [[ "$n" =~ ^0*([0-9]+)$ ]]; then
    n="${BASH_REMATCH[1]}"
  fi
  [[ "$n" =~ ^[0-9]{1,9}$ ]] || return 1
  printf '%s' "$((10#$n))"
}

vl_fmt_duration() {
  local s="${1:-0}"
  vl_is_uint "$s" || { printf -- '-'; return 0; }
  if (( s < 60 )); then
    printf '%ds' "$s"
  elif (( s < 3600 )); then
    printf '%dm %02ds' "$(( s / 60 ))" "$(( s % 60 ))"
  else
    printf '%dh %02dm' "$(( s / 3600 ))" "$(( (s % 3600) / 60 ))"
  fi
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

vl_stop_watchdog() {
  if [[ -n "${VL_WATCHDOG_PID:-}" ]]; then
    local wpid="$VL_WATCHDOG_PID" i
    VL_WATCHDOG_PID=""
    kill "$wpid" 2>/dev/null || true
    # Interrupt any in-flight child sleep/HTTP probe so bash runs its TERM trap immediately.
    if vl_have pkill; then pkill -TERM -P "$wpid" 2>/dev/null || true; fi
    for i in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$wpid" 2>/dev/null || break
      sleep 0.05 2>/dev/null || true
    done
    if kill -0 "$wpid" 2>/dev/null; then kill -KILL "$wpid" 2>/dev/null || true; fi
    wait "$wpid" 2>/dev/null || true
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
  vl_stop_watchdog
  if [[ -n "${VL_RUNTIME_DIR:-}" && "$VL_RUNTIME_DIR" == */voidlink.* && -d "$VL_RUNTIME_DIR" ]]; then
    rm -rf -- "$VL_RUNTIME_DIR" 2>/dev/null || true
  fi
  VL_SESSION_KEY=""
  VL_BRIDGE_TOKEN=""
  VL_BRIDGE_BASIC=""
  VL_BRIDGE_AUTH_PLAIN=""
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

# Active WebSocket transport: node >=22 (no argv secrets) -> websocat -> python3 (stdlib).
# websocat is last-resort for credential handling: it only accepts `user:password` on argv.
vl_ws_transport() {
  if [[ -n "${VOIDLINK_TEST_WS_TRANSPORT:-}" ]]; then
    printf '%s' "$VOIDLINK_TEST_WS_TRANSPORT"
    return 0
  fi
  if vl_have node; then
    local major
    major="$(node -p 'parseInt(process.versions.node.split(".")[0],10)' 2>/dev/null || printf '0')"
    if [[ "$major" =~ ^[0-9]+$ ]] && (( major >= 22 )); then
      printf 'node'
      return 0
    fi
  fi
  if vl_have websocat; then
    printf 'websocat'
    return 0
  fi
  if vl_have python3; then
    printf 'python'
    return 0
  fi
  return 1
}

vl_check_deps() {
  local missing=() bin
  for bin in curl jq ssh ssh-keygen base64 tar; do
    vl_have "$bin" || missing+=("$bin")
  done
  if ! vl_ws_transport >/dev/null 2>&1; then
    missing+=("websocat")   # or nodejs-lts >=22 / python3; websocat is the smallest install
  fi
  if (( ${#missing[@]} > 0 )); then
    printf 'VOIDLINK: missing required dependencies: %s\n' "${missing[*]}" >&2
    printf 'Install in Termux with: pkg install curl jq openssh websocat coreutils tar\n' >&2
    return 1
  fi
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
