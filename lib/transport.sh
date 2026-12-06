# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — Termux <-> OpenHands sandbox transport.
#   - Agent-Server HTTPS (X-Session-API-Key via curl -K -): bootstrap + platform keepalive
#   - vl_agent HTTPS + RFC6455 WS (Authorization via env, never argv): PTY, exec, files, telemetry
#   - OpenSSH + SFTP/SCP over WS loopback tunnel with pinned Ed25519 host key
[[ -n "${_VOIDLINK_TRANSPORT_LOADED:-}" ]] && return 0
_VOIDLINK_TRANSPORT_LOADED=1

VL_RT_STDOUT=""
VL_RT_STDERR=""
VL_RT_EXIT=""
VL_WS_KIND=""
VL_KNOWN_HOSTS=""
VL_SSH_PORT=""
VL_SSH_HOST_PUB=""
VL_SSH_FINGERPRINT=""
VL_ROOT_SSH=0
VL_LAST_PTY_EXIT=""
VL_CHILD_RUNNING=0
VL_USER_DETACH=0

vl_agent_source_path() {
  if [[ -n "${VOIDLINK_AGENT_SRC:-}" && -f "${VOIDLINK_AGENT_SRC}" ]]; then
    printf '%s' "$VOIDLINK_AGENT_SRC"
    return 0
  fi
  local root="${VOIDLINK_ROOT_DIR:-}"
  if [[ -z "$root" ]]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)"
  fi
  printf '%s/sandbox/vl_agent' "$root"
}

vl_ws_client_js_path() {
  if [[ -n "${VOIDLINK_WS_CLIENT_JS:-}" && -f "${VOIDLINK_WS_CLIENT_JS}" ]]; then
    printf '%s' "$VOIDLINK_WS_CLIENT_JS"
    return 0
  fi
  printf '%s/ws_client.js' "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
}

vl_ws_client_py_path() {
  if [[ -n "${VOIDLINK_WS_CLIENT_PY:-}" && -f "${VOIDLINK_WS_CLIENT_PY}" ]]; then
    printf '%s' "$VOIDLINK_WS_CLIENT_PY"
    return 0
  fi
  printf '%s/ws_client.py' "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
}

# websocat gained --autoreconnect-delay-millis in 1.9; older builds abort on unknown flags.
vl_ws_websocat_has_reconnect() {
  if [[ -z "${VL_WS_WEBSOCAT_RECONNECT:-}" ]]; then
    if websocat --help 2>&1 | grep -q -- '--autoreconnect-delay-millis'; then
      VL_WS_WEBSOCAT_RECONNECT=1
    else
      VL_WS_WEBSOCAT_RECONNECT=0
    fi
  fi
  [[ "$VL_WS_WEBSOCAT_RECONNECT" == "1" ]]
}

# websocat gained --ping-interval/--ping-timeout in 1.8; older builds abort on unknown flags.
vl_ws_websocat_has_ping() {
  if [[ -z "${VL_WS_WEBSOCAT_PING:-}" ]]; then
    if websocat --help 2>&1 | grep -q -- '--ping-interval'; then
      VL_WS_WEBSOCAT_PING=1
    else
      VL_WS_WEBSOCAT_PING=0
    fi
  fi
  [[ "$VL_WS_WEBSOCAT_PING" == "1" ]]
}

vl_sha256_file() {
  if vl_have sha256sum; then
    sha256sum "$1" | awk '{print $1}'
  elif vl_have shasum; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    cksum "$1" | awk '{print $1}'
  fi
}

vl_gen_token() {
  local hex=""
  if [[ -r /dev/urandom ]] && vl_have od; then
    hex="$(head -c 32 /dev/urandom | od -An -v -tx1 | tr -d ' \r\n')"
  fi
  if [[ ! "$hex" =~ ^[0-9a-f]{64}$ ]]; then
    if vl_have openssl; then
      hex="$(openssl rand -hex 32 2>/dev/null || true)"
    fi
  fi
  if [[ ! "$hex" =~ ^[0-9a-f]{64}$ ]]; then
    hex="$(printf '%s:%s:%s:%s' "$(vl_now)" "$$" "$RANDOM" "$(head -c 64 /dev/urandom 2>/dev/null | base64 | tr -d '\n')" | sha256sum | awk '{print $1}')"
  fi
  printf '%s' "$hex"
}

# Optional force=1 rotates the key; callers currently rely on the default.
# shellcheck disable=SC2120
vl_ensure_controller_key() {
  local force="${1:-0}"
  if (( force )); then
    rm -f "$SSH_KEY_PATH" "$SSH_KEY_PATH.pub" 2>/dev/null || true
  fi
  mkdir -p "$VOIDLINK_KEY_DIR" && chmod 700 "$VOIDLINK_KEY_DIR"
  if [[ ! -s "$SSH_KEY_PATH" || ! -s "$SSH_KEY_PATH.pub" ]]; then
    local comment
    comment="voidlink-controller-$(date +%Y%m%d)"
    if ! ssh-keygen -q -t ed25519 -N '' -C "$comment" -f "$SSH_KEY_PATH" >/dev/null 2>&1; then
      vl_log ERROR "ssh-keygen failed to create controller Ed25519 key"
      return 1
    fi
    chmod 600 "$SSH_KEY_PATH" 2>/dev/null || true
    chmod 644 "$SSH_KEY_PATH.pub" 2>/dev/null || true
    vl_log INFO "Generated new local controller Ed25519 keypair"
  fi
  chmod 600 "$SSH_KEY_PATH" 2>/dev/null || true
  ssh-keygen -y -f "$SSH_KEY_PATH" >/dev/null 2>&1 || {
    vl_log ERROR "Controller private key is unreadable/corrupt"
    return 1
  }
  return 0
}

# ---------------------------------------------------------------------------
# Agent-Server direct calls (X-Session-API-Key; refreshes platform idle timer)
# ---------------------------------------------------------------------------

vl_rt_alive() {
  [[ -n "${VL_RUNTIME_URL:-}" ]] || return 1
  vl_http_request runtime GET "$VL_RUNTIME_URL/alive" "" 8 0 >/dev/null 2>&1
}

vl_rt_server_info() {
  [[ -n "${VL_RUNTIME_URL:-}" ]] || return 1
  vl_rt_get "$VL_RUNTIME_URL/server_info" 10 1
}

# Execute a non-interactive command through agent-server /api/bash/execute_bash_command.
# Sets VL_RT_EXIT, VL_RT_STDOUT, VL_RT_STDERR; returns 0 if command exit_code==0.
vl_rt_exec() {
  local cmd="$1" cwd="${2:-}" timeout="${3:-60}"
  [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]] || {
    VL_RT_EXIT=255; VL_RT_STDOUT=""; VL_RT_STDERR="sandbox runtime session not ready"; return 255
  }
  local req resp
  req="$(jq -nc --arg c "$cmd" --arg w "$cwd" --argjson t "$timeout" \
    '{command: $c, timeout: $t} + (if $w != "" then {cwd: $w} else {} end)')"
  resp="$(vl_rt_post "$VL_RUNTIME_URL/api/bash/execute_bash_command" "$req" "$(( timeout + 25 ))" 0)" || {
    VL_RT_EXIT=255; VL_RT_STDOUT=""; VL_RT_STDERR="${VL_LAST_HTTP_ERROR:-agent-server request failed}"
    return 255
  }
  VL_RT_EXIT="$(jq -r 'if .exit_code == null then 124 else .exit_code end' <<< "$resp")"
  VL_RT_STDOUT="$(jq -r '.stdout // ""' <<< "$resp")"
  VL_RT_STDERR="$(jq -r '.stderr // ""' <<< "$resp")"
  vl_is_uint "$VL_RT_EXIT" || [[ "$VL_RT_EXIT" =~ ^-[0-9]+$ ]] || VL_RT_EXIT=1
  (( VL_RT_EXIT == 0 ))
}

vl_rt_upload() {
  local local_file="$1" remote_abs="$2"
  [[ -f "$local_file" ]] || return 1
  local old_mp="${VOIDLINK_HTTP_MULTIPART_FILE:-}"
  VOIDLINK_HTTP_MULTIPART_FILE="$local_file"
  local rc=0
  vl_http_request runtime MULTIPART \
    "$VL_RUNTIME_URL/api/file/upload?path=$(vl_urlencode "$remote_abs")" "" 120 0 >/dev/null || rc=$?
  if [[ -n "$old_mp" ]]; then VOIDLINK_HTTP_MULTIPART_FILE="$old_mp"; else unset VOIDLINK_HTTP_MULTIPART_FILE; fi
  return "$rc"
}

vl_rt_download() {
  local remote_abs="$1" local_file="$2"
  local old_acc="${VOIDLINK_HTTP_ACCEPT:-}"
  VOIDLINK_HTTP_ACCEPT="application/octet-stream"
  local rc=0
  vl_http_request runtime GET \
    "$VL_RUNTIME_URL/api/file/download?path=$(vl_urlencode "$remote_abs")" "" 120 0 >/dev/null || rc=$?
  if [[ -n "$old_acc" ]]; then VOIDLINK_HTTP_ACCEPT="$old_acc"; else unset VOIDLINK_HTTP_ACCEPT; fi
  if (( rc == 0 )); then
    cat "$VL_HTTP_BODY_FILE" > "$local_file" && chmod 600 "$local_file" 2>/dev/null || true
  fi
  return "$rc"
}

# Platform keepalive: agent-server only resets its in-memory idle timer on real /api calls.
vl_platform_keepalive() {
  [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]] || return 1
  vl_rt_exec "true" "" 5 >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Bridge (vl_agent) calls & bootstrap
# ---------------------------------------------------------------------------

vl_bridge_req() {
  local method="$1" path="$2" body="${3:-}" timeout="${4:-30}"
  [[ -n "${VL_WORKER_URL:-}" && -n "${VL_BRIDGE_BASIC:-}" ]] || {
    VL_LAST_HTTP_KIND="no_bridge"; VL_LAST_HTTP_ERROR="Sandbox bridge not initialized"; return 96
  }
  local t0 t1 rc=0
  t0="$(date +%s%3N 2>/dev/null || printf '0')"
  vl_http_request bridge "$method" "${VL_WORKER_URL%/}${path}" "$body" "$timeout" 0 || rc=$?
  t1="$(date +%s%3N 2>/dev/null || printf '0')"
  if [[ "$t0" =~ ^[0-9]+$ && "$t1" =~ ^[0-9]+$ ]] && (( t1 >= t0 )); then
    VL_LAST_HTTP_MS=$(( t1 - t0 ))
  else
    VL_LAST_HTTP_MS=0
  fi
  (( rc == 0 )) && cat "$VL_HTTP_BODY_FILE"
  return "$rc"
}

# Real PTY round-trip: open a throwaway session, run a command through it, read the
# result back over /file. Proves PTY init + command execution without needing a TTY.
vl_pty_selftest() {
  local id="diag-$$" marker resp b64 i out=""
  marker="/tmp/.voidlink-pty-$id"
  resp="$(vl_bridge_req POST /pty/open "$(jq -nc --arg id "$id" \
    '{id:$id, user:"auto", cols:80, rows:24}')" 20)" || return 1
  [[ "$(jq -r '.id // ""' <<< "$resp")" == "$id" ]] || return 1
  b64="$(printf 'printf PTY_OK > %s\nexit\n' "$marker" | vl_base64_encode)"
  vl_bridge_req POST /pty/write "$(jq -nc --arg id "$id" --arg d "$b64" '{id:$id, data:$d}')" 10 >/dev/null 2>&1 || return 1
  for i in 1 2 3 4 5 6 7 8 9 10; do
    out="$(vl_bridge_req GET "/file?path=$(vl_urlencode "$marker")" "" 10 2>/dev/null || true)"
    if [[ "$out" == *PTY_OK* ]]; then
      vl_bridge_req POST /exec '{"command":"rm -f '"$marker"'","root":false}' 10 >/dev/null 2>&1 || true
      return 0
    fi
    sleep 0.3
  done
  return 1
}

vl_bridge_download() {
  local remote_abs="$1" local_file="$2"
  local old_acc="${VOIDLINK_HTTP_ACCEPT:-}"
  VOIDLINK_HTTP_ACCEPT="application/octet-stream"
  local rc=0
  vl_http_request bridge GET "${VL_WORKER_URL%/}/file?path=$(vl_urlencode "$remote_abs")" "" 600 0 >/dev/null || rc=$?
  if [[ -n "$old_acc" ]]; then VOIDLINK_HTTP_ACCEPT="$old_acc"; else unset VOIDLINK_HTTP_ACCEPT; fi
  if (( rc == 0 )); then
    cat "$VL_HTTP_BODY_FILE" > "$local_file" || rc=1
  fi
  return "$rc"
}

vl_bridge_upload() {
  local local_file="$1" remote_abs="$2" mode="${3:-600}"
  [[ -f "$local_file" ]] || return 1
  local size rc=0 cfg hdr out
  size="$(wc -c < "$local_file" | tr -d ' ')"
  hdr="$(vl_tmpfile up_hdr)" || return 1
  out="$(vl_tmpfile up_out)" || return 1
  cfg="silent
show-error
request \"PUT\"
url = \"${VL_WORKER_URL%/}/file?path=$(vl_urlencode "$remote_abs")&mode=${mode}\"
header = \"Authorization: Basic ${VL_BRIDGE_BASIC}\"
header = \"Content-Type: application/octet-stream\"
header = \"Content-Length: ${size}\"
connect-timeout 10
max-time 600
data-binary \"@${local_file}\"
dump-header \"${hdr}\"
output \"${out}\"
write-out \"%{http_code}\""
  local code
  code="$(printf '%s\n' "$cfg" | curl -q -K - 2>/dev/null)" || rc=$?
  if (( rc == 0 )) && [[ "$code" == "200" ]]; then
    cat "$out"
    return 0
  fi
  VL_LAST_HTTP_CODE="$code"
  VL_LAST_HTTP_ERROR="$(vl_http_extract_error "$out")"
  return "${rc:-1}"
}


# Resolve the REMOTE sandbox user's $HOME (never confuse Termux's $HOME with /home/<sandbox_user>).
vl_remote_home() {
  if [[ -n "${VL_REMOTE_HOME:-}" ]]; then
    printf '%s' "$VL_REMOTE_HOME"
    return 0
  fi
  local rh="" rc=0
  if [[ "${VL_AGENT_READY:-0}" == "1" && -n "${VL_BRIDGE_BASIC:-}" ]]; then
    rh="$(vl_telem_get home "")"
  fi
  if [[ ! "$rh" =~ ^/[A-Za-z0-9._/+@-]+$ ]]; then
    vl_rt_exec 'printf %s "$HOME"' "" 10 || rc=$?
    (( rc == 0 )) || return 1
    rh="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n')"
  fi
  [[ "$rh" =~ ^/[A-Za-z0-9._/+@-]+$ ]] || {
    VL_LAST_HTTP_ERROR="Could not determine remote sandbox HOME"
    return 1
  }
  VL_REMOTE_HOME="${rh%/}"
  [[ -n "$VL_REMOTE_HOME" ]] || VL_REMOTE_HOME="/"
  printf '%s' "$VL_REMOTE_HOME"
}

# ---------------------------------------------------------------------------
# Worker ingress discovery: resolve a *real* listen port before binding
# ---------------------------------------------------------------------------

# Port the currently running in-sandbox vl_agent listens on (empty when unknown).
vl_worker_running_port() {
  vl_rt_exec 'cat /dev/shm/voidlink-agent-$(id -u)/agent.port /tmp/voidlink-agent-$(id -u)/agent.port 2>/dev/null | head -n1' "" 10 >/dev/null 2>&1 || true
  local p
  p="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n ')"
  vl_port_valid "$p" && printf '%s' "$p"
}

vl_worker_running_pid() {
  vl_rt_exec 'cat /dev/shm/voidlink-agent-$(id -u)/agent.pid /tmp/voidlink-agent-$(id -u)/agent.pid 2>/dev/null | head -n1' "" 10 >/dev/null 2>&1 || true
  local p
  p="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n ')"
  [[ "$p" =~ ^[0-9]+$ ]] && printf '%s' "$p"
}

vl_worker_agent_alive() {
  local pid="${1:-}"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  vl_rt_exec "kill -0 '$pid' 2>/dev/null && grep -qa vl_agent '/proc/$pid/cmdline' 2>/dev/null" "" 10 >/dev/null 2>&1
}

# Stop a vl_agent started by a previous controller session (wrong port, stale build, or
# shutdown) so it cannot keep shadowing the port the Worker ingress actually routes to.
vl_worker_stop_agent() {
  vl_rt_exec '
    pids=""
    for d in "/dev/shm/voidlink-agent-$(id -u)" "/tmp/voidlink-agent-$(id -u)"; do
      if [ -f "$d/agent.pid" ]; then
        old=$(cat "$d/agent.pid" 2>/dev/null || true)
        case "$old" in (*[!0-9]*|"") ;; (*) kill "$old" 2>/dev/null || true; pids="$pids $old" ;; esac
      fi
    done
    i=0
    while [ "$i" -lt 20 ]; do
      alive=0
      for p in $pids; do
        if kill -0 "$p" 2>/dev/null; then alive=1; fi
      done
      [ "$alive" -eq 0 ] && break
      sleep 0.25
      i=$((i + 1))
    done
  ' "" 15 >/dev/null 2>&1 || true
}

# Resolve the in-sandbox listen port for one WORKER_<n> ingress from a trusted source.
# Priority: explicit VOIDLINK_WORKER_PORT override -> exposed_urls.port -> sandbox env WORKER_<n>.
# The WORKER_<n> label suffix is NEVER used: WORKER_1 routes to e.g. 12000, not TCP/1.
vl_worker_resolve_port() {
  local name="${1:-}" declared="${2:-}" p=""
  if vl_port_valid "${VOIDLINK_WORKER_PORT:-}"; then
    printf '%s' "$VOIDLINK_WORKER_PORT"
    return 0
  fi
  if vl_port_valid "$declared"; then
    printf '%s' "$declared"
    return 0
  fi
  if [[ "$name" =~ ^[A-Z][A-Z0-9_]{0,63}$ ]]; then
    vl_rt_exec "printf '%s' \"\${$name:-}\"" "" 10 >/dev/null 2>&1 || true
    p="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n ')"
    if vl_port_valid "$p"; then
      printf '%s' "$p"
      return 0
    fi
  fi
  return 1
}

# Classify what answers on a loopback port: CLOSED, VOIDLINK (our agent) or FOREIGN:<server>.
# /dev/tcp is a bashism and the sandbox exec shell is /bin/sh, so probe in Python instead.
vl_worker_local_probe() {
  local port="$1" py="${2:-python3}" out=""
  vl_rt_exec "\"$py\" -c 'import socket,sys,urllib.request,urllib.error
p=int(sys.argv[1]); s=socket.socket(); s.settimeout(0.5)
if s.connect_ex((\"127.0.0.1\",p))!=0:
    print(\"CLOSED\"); sys.exit(0)
try:
    urllib.request.urlopen(\"http://127.0.0.1:%d/health\"%p,timeout=1); print(\"VOIDLINK\"); sys.exit(0)
except urllib.error.HTTPError as e:
    srv=e.headers.get(\"Server\",\"\")
    print(\"VOIDLINK\" if srv.startswith(\"VOIDLINK-Agent\") else \"FOREIGN:\"+srv); sys.exit(0)
except Exception:
    print(\"FOREIGN:unreachable\"); sys.exit(0)' '$port'" "" 12 >/dev/null 2>&1 || true
  out="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n')"
  printf '%s' "${out:-UNKNOWN}"
}

# Launch vl_agent on a validated port and wait for a *VOIDLINK* listener.
# Sets VL_LAUNCH_STATE to started|reused|foreign|failed and returns 0 for started/reused.
# A foreign service on the port is reported, never mistaken for our agent (and never killed).
vl_worker_launch_agent() {
  local port="$1" remote_dir="$2" py_bin="$3" state
  VL_LAUNCH_STATE="failed"
  state="$(vl_worker_local_probe "$port" "$py_bin")"
  if [[ "$state" == "VOIDLINK" ]]; then
    VL_LAUNCH_STATE="reused"
    return 0
  fi
  if [[ "$state" == FOREIGN:* ]]; then
    VL_LAUNCH_STATE="foreign"
    VL_LAUNCH_FOREIGN="${state#FOREIGN:}"
    return 1
  fi

  local launch_cmd
  launch_cmd="$(cat <<EOF
set -u
U=\$(id -u)
if [ -d /dev/shm ] && [ -w /dev/shm ]; then SD="/dev/shm/voidlink-agent-\$U"; else SD="/tmp/voidlink-agent-\$U"; fi
umask 077
mkdir -p "\$SD" && chmod 700 "\$SD"
cp "$remote_dir/bridge_token" "\$SD/token" && chmod 600 "\$SD/token"
setsid nohup "$py_bin" "$remote_dir/vl_agent" serve --bind 0.0.0.0 --port "$port" --token-file "\$SD/token" --state-dir "\$SD" >>"\$SD/agent.log" 2>&1 </dev/null &
echo VL_LAUNCHED
exit 0
EOF
)"
  vl_rt_exec "$launch_cmd" "" 20 >/dev/null 2>&1 || true

  local i=0
  while (( i < 24 )); do
    i=$(( i + 1 ))
    state="$(vl_worker_local_probe "$port" "$py_bin")"
    case "$state" in
      VOIDLINK) VL_LAUNCH_STATE="started"; return 0 ;;
      FOREIGN:*)
        VL_LAUNCH_STATE="foreign"
        VL_LAUNCH_FOREIGN="${state#FOREIGN:}"
        return 1
        ;;
    esac
    sleep 0.25
  done

  vl_rt_exec 'SD=/dev/shm/voidlink-agent-$(id -u); [ -d "$SD" ] || SD=/tmp/voidlink-agent-$(id -u); tail -n 3 "$SD/agent.log" 2>/dev/null' "" 10 >/dev/null 2>&1 || true
  VL_LAUNCH_STATE="failed"
  return 1
}

vl_worker_wait_health() {
  local i=0 health=""
  while (( i < 8 )); do
    i=$(( i + 1 ))
    health="$(vl_bridge_req GET /health "" 10 2>/dev/null || true)"
    if jq -e --arg v "$VOIDLINK_AGENT_VERSION" '.ok == true and .version == $v' <<< "$health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# Remember the verified agent coordinates so the next launch can skip provisioning.
vl_bridge_cache_save() {
  local sha="$1"
  [[ -n "${VL_SANDBOX_ID:-}" && -n "${VL_WORKER_URL:-}" ]] || return 0
  vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg a "$sha" --arg n "${VL_WORKER_NAME:-WORKER_1}" \
    --argjson p "${VL_WORKER_PORT:-0}" --arg u "${VL_WORKER_URL%/}" \
    '{cache_sandbox:$s, agent_sha:$a, worker_name:$n, worker_port:$p, worker_url:$u}')" >/dev/null 2>&1 || true
}

# One exec + one HTTP round-trip: reuse the agent verified for this exact sandbox.
# Returns non-zero so the caller falls through to full bootstrap.
vl_bridge_fast_resume() {
  local sha="$1" tok name port url
  [[ -n "${VL_SANDBOX_ID:-}" ]] || return 1
  [[ "$(vl_state_get cache_sandbox "")" == "$VL_SANDBOX_ID" ]] || return 1
  [[ "$(vl_state_get agent_sha "")" == "$sha" ]] || return 1
  name="$(vl_state_get worker_name WORKER_1)"
  port="$(vl_state_get worker_port "")"
  url="$(vl_state_get worker_url "")"
  vl_port_valid "$port" || return 1
  [[ -n "$url" ]] || return 1
  VL_WORKER_NAME="$name"
  VL_WORKER_PORT="$port"
  VL_WORKER_URL="${url%/}"
  vl_rt_exec 'printf "%s\n%s\n" "$(cat "$HOME/.local/state/voidlink/bridge_token" 2>/dev/null || true)" "$(cat "$HOME/.local/state/voidlink/disk_id" 2>/dev/null || true)"' "" 10 >/dev/null 2>&1 || true
  tok="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 1p | tr -d '\r\n')"
  local cur_disk saved_disk
  cur_disk="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 2p | tr -d '\r\n ')"
  saved_disk="$(vl_state_get disk_id "")"
  if [[ -n "$saved_disk" && "$cur_disk" != "$saved_disk" ]]; then
    VL_DISK_FRESH=1
    vl_log WARN "Sandbox container was replaced by the platform: previous disk is gone"
    return 1
  fi
  if [[ -z "$cur_disk" ]]; then
    cur_disk="$(openssl rand -hex 16 2>/dev/null || printf '%s-%s' "$(vl_now)" "$$")"
    vl_rt_exec "umask 077; printf '%s' '$cur_disk' > \"\$HOME/.local/state/voidlink/disk_id\"" "" 10 >/dev/null 2>&1 || true
  fi
  [[ "$cur_disk" == "$saved_disk" ]] || vl_state_merge "$(jq -nc --arg d "$cur_disk" '{disk_id:$d}')" >/dev/null 2>&1 || true
  [[ "$tok" =~ ^[0-9a-f]{64}$ ]] || return 1
  VL_BRIDGE_TOKEN="$tok"
  VL_BRIDGE_BASIC="$(printf 'voidlink:%s' "$tok" | vl_base64_encode)"
  VL_BRIDGE_AUTH_PLAIN="voidlink:$tok"
  vl_worker_wait_health || return 1
  vl_log INFO "Reused healthy vl_agent on ${VL_WORKER_NAME}:${VL_WORKER_PORT} (no provisioning)"
  return 0
}

# Bootstrap/upgrade vl_agent inside the running sandbox via agent-server.
# Token is written inside the sandbox (0600) and passed via --token-file (never argv).
# Reuses an already-running compatible agent so detached PTYs and sshd survive Termux restarts.
vl_bridge_bootstrap() {
  local src local_sha py_bin remote_dir
  src="$(vl_agent_source_path)"
  [[ -f "$src" ]] || { VL_LAST_HTTP_ERROR="vl_agent source missing at $src"; return 1; }
  local_sha="$(vl_sha256_file "$src")"

  if vl_bridge_fast_resume "$local_sha"; then
    return 0
  fi

  # Candidate ingresses: explicit override first, then every WORKER_* from exposed_urls.
  local -a candidates=()
  if [[ -n "${VOIDLINK_WORKER_URL:-}" ]]; then
    candidates+=("${VL_WORKER_NAME:-WORKER_1}|${VOIDLINK_WORKER_URL%/}|${VOIDLINK_WORKER_PORT:-}")
  fi
  local c_name c_url c_port
  while IFS='|' read -r c_name c_url c_port; do
    [[ -n "$c_url" ]] || continue
    candidates+=("${c_name:-WORKER_1}|${c_url%/}|${c_port:-}")
  done <<< "${VL_WORKER_CANDIDATES:-}"
  if [[ -n "${VL_WORKER_URL:-}" ]]; then
    candidates+=("${VL_WORKER_NAME:-WORKER_1}|${VL_WORKER_URL%/}|${VL_WORKER_PORT:-}")
  fi
  if (( ${#candidates[@]} == 0 )); then
    VL_LAST_HTTP_KIND="no_worker_port"
    VL_LAST_HTTP_ERROR="OpenHands sandbox exposed no WORKER_* ingress; set VOIDLINK_WORKER_URL (and VOIDLINK_WORKER_PORT) for self-hosted runtimes."
    return 1
  fi

  # One round-trip for python, home, state dir and the installed agent hash.
  vl_rt_exec 'P=$(command -v python3 || command -v python || true); printf "%s\n%s\n%s\n%s\n" "$P" "$HOME" "$(cat "$HOME/.local/state/voidlink/vl_agent.sha256" 2>/dev/null || true)" "$(cat "$HOME/.local/state/voidlink/disk_id" 2>/dev/null || true)"; umask 077; mkdir -p "$HOME/.local/state/voidlink"; chmod 700 "$HOME/.local/state/voidlink"' "" 15 >/dev/null 2>&1 || true
  py_bin="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 1p | tr -d '\r\n ')"
  VL_REMOTE_HOME="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 2p | tr -d '\r\n ')"
  VL_AGENT_INSTALLED_SHA="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 3p | tr -d '\r\n ')"
  local cur_disk saved_disk
  cur_disk="$(printf '%s\n' "$VL_RT_STDOUT" | sed -n 4p | tr -d '\r\n ')"
  saved_disk="$(vl_state_get disk_id "")"
  if [[ -z "$cur_disk" ]]; then
    # Marker absent: either a first-ever bootstrap or a wiped writable layer.
    cur_disk="$(openssl rand -hex 16 2>/dev/null || printf '%s-%s' "$(vl_now)" "$$")"
    vl_rt_exec "umask 077; printf '%s' '$cur_disk' > \"\$HOME/.local/state/voidlink/disk_id\"" "" 10 >/dev/null 2>&1 || true
    if [[ -n "$saved_disk" ]]; then
      VL_DISK_FRESH=1
      vl_log WARN "Sandbox disk marker vanished: writable layer was reset (packages, files lost)"
    fi
  elif [[ -n "$saved_disk" && "$cur_disk" != "$saved_disk" ]]; then
    # Same sandbox id, different writable layer: the platform replaced the container.
    VL_DISK_FRESH=1
    vl_log WARN "Sandbox container was replaced by the platform: previous disk (packages, files) is gone"
  fi
  if [[ -n "$cur_disk" && "$cur_disk" != "$saved_disk" ]]; then
    vl_state_merge "$(jq -nc --arg d "$cur_disk" '{disk_id:$d}')" >/dev/null 2>&1 || true
  fi
  if [[ -z "$py_bin" ]]; then
    VL_LAST_HTTP_KIND="no_python"
    VL_LAST_HTTP_ERROR="Sandbox has no python3 binary required by vl_agent"
    return 1
  fi

  local remote_home="${VL_REMOTE_HOME:-}"
  if [[ ! "$remote_home" =~ ^/[A-Za-z0-9._/+@-]+$ ]]; then
    remote_home="$(vl_remote_home)" || return 1
  fi
  remote_dir="${remote_home%/}/.local/state/voidlink"
  [[ "$remote_dir" == /* ]] || remote_dir="/.local/state/voidlink"

  # Install/upgrade the agent binary when its hash differs.
  local need_install=0
  [[ "${VL_AGENT_INSTALLED_SHA:-}" == "$local_sha" ]] || need_install=1
  if (( need_install )); then
    local staged="$remote_dir/vl_agent.new"
    vl_rt_upload "$src" "$staged" || {
      VL_LAST_HTTP_ERROR="Failed to upload vl_agent via agent-server: ${VL_LAST_HTTP_ERROR}"
      return 1
    }
    if ! vl_rt_exec "umask 077; chmod 700 '$remote_dir/vl_agent.new' && mv -f '$remote_dir/vl_agent.new' '$remote_dir/vl_agent' && printf '%s' '$local_sha' > '$remote_dir/vl_agent.sha256'" "" 15; then
      VL_LAST_HTTP_ERROR="Failed to install vl_agent inside sandbox"
      return 1
    fi
    vl_log INFO "Installed vl_agent ($local_sha) inside sandbox"
  fi

  # Reuse the sandbox-side token when present; otherwise mint a fresh 256-bit token.
  local tok_remote=""
  vl_rt_exec 'cat "$HOME/.local/state/voidlink/bridge_token" 2>/dev/null || true' "" 10 >/dev/null 2>&1 || true
  tok_remote="$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n')"
  if [[ ! "$tok_remote" =~ ^[0-9a-f]{64}$ ]]; then
    tok_remote="$(vl_gen_token)"
    local tok_stage
    tok_stage="$(vl_tmpfile bridge_tok)" || return 1
    printf '%s' "$tok_remote" > "$tok_stage"
    chmod 600 "$tok_stage"
    vl_rt_upload "$tok_stage" "$remote_dir/bridge_token" || {
      VL_LAST_HTTP_ERROR="Failed to provision sandbox bridge token"
      return 1
    }
    vl_rt_exec "chmod 600 '$remote_dir/bridge_token'" "" 10 >/dev/null 2>&1 || true
  fi

  VL_BRIDGE_TOKEN="$tok_remote"
  VL_BRIDGE_BASIC="$(printf 'voidlink:%s' "$VL_BRIDGE_TOKEN" | vl_base64_encode)"
  VL_BRIDGE_AUTH_PLAIN="voidlink:$VL_BRIDGE_TOKEN"

  # Probe every ingress candidate until one answers /health through the public URL.
  local entry port last_error="" started_here
  for entry in "${candidates[@]}"; do
    IFS='|' read -r c_name c_url c_port <<< "$entry"
    VL_WORKER_NAME="$c_name"
    VL_WORKER_URL="$c_url"
    if ! port="$(vl_worker_resolve_port "$c_name" "$c_port")"; then
      last_error="${c_name:-WORKER}: no non-privileged listen port (exposed_urls.port='${c_port:-none}', sandbox \$${c_name:-WORKER} unset)"
      vl_log WARN "$last_error"
      continue
    fi
    VL_WORKER_PORT="$port"

    # Reuse a healthy agent already listening on the resolved port.
    local cur_port cur_pid
    cur_port="$(vl_worker_running_port)"
    cur_pid="$(vl_worker_running_pid)"
    if [[ "$cur_port" == "$port" ]] && vl_worker_agent_alive "$cur_pid" && vl_worker_wait_health; then
      vl_log INFO "Reused running vl_agent on sandbox port $port via ${VL_WORKER_URL}"
      vl_bridge_cache_save "$local_sha"
      return 0
    fi

    # A stale agent on a different port (or a failed build) must not keep running.
    if [[ -n "$cur_pid" ]] && vl_worker_agent_alive "$cur_pid"; then
      vl_log INFO "Stopping stale vl_agent pid=$cur_pid (port=${cur_port:-unknown}) before binding $port"
      vl_worker_stop_agent
    fi

    started_here=0
    local retried=0
    while :; do
      if vl_worker_launch_agent "$port" "$remote_dir" "$py_bin"; then
        [[ "$VL_LAUNCH_STATE" == "started" ]] && started_here=1
        break
      fi
      if [[ "$VL_LAUNCH_STATE" == "foreign" ]]; then
        last_error="sandbox port ${port} (${c_name:-WORKER}) is already served by a non-VOIDLINK process (${VL_LAUNCH_FOREIGN:-unknown}); stop it or map another WORKER_* ingress to a free port"
        vl_log WARN "$last_error"
        break
      fi
      last_error="vl_agent failed to start on sandbox port ${port} (${c_name:-WORKER}): $(printf '%s' "$VL_RT_STDOUT$VL_RT_STDERR" | tail -n 3 | tr '\n' ' ')"
      vl_log WARN "$last_error"
      vl_worker_stop_agent
      break
    done
    [[ "$VL_LAUNCH_STATE" == "foreign" ]] && continue

    if vl_worker_wait_health; then
      vl_log INFO "Verified vl_agent over ${VL_WORKER_URL} on sandbox port $port"
      vl_bridge_cache_save "$local_sha"
      return 0
    fi
    # A healthy agent left over from another controller may hold a different bridge token.
    # Restart it once with the sandbox-side token we just read instead of giving up.
    if (( started_here == 0 && retried == 0 )) && [[ -n "$(vl_worker_running_pid)" ]]; then
      retried=1
      vl_log INFO "Running vl_agent on port $port rejected the bridge token; restarting it"
      vl_worker_stop_agent
      if vl_worker_launch_agent "$port" "$remote_dir" "$py_bin" && vl_worker_wait_health; then
        vl_log INFO "Verified restarted vl_agent over ${VL_WORKER_URL} on sandbox port $port"
        vl_bridge_cache_save "$local_sha"
        return 0
      fi
    fi
    last_error="${c_name:-WORKER} on sandbox port ${port} failed external HTTPS probe via ${VL_WORKER_URL}: ${VL_LAST_HTTP_ERROR:-no response}"
    vl_log WARN "$last_error"
    if (( started_here )); then
      vl_worker_stop_agent
    fi
  done

  VL_LAST_HTTP_KIND="bridge_unreachable"
  VL_LAST_HTTP_ERROR="vl_agent did not answer through any WORKER_* ingress. ${last_error}"
  return 1
}

# Fetch real telemetry from vl_agent; ONLY success sets VL_AGENT_READY=1.
vl_bridge_probe() {
  local telem t0 t1
  t0="$(date +%s%3N 2>/dev/null || printf '0')"
  telem="$(vl_bridge_req GET /telemetry "" 12)" || {
    vl_http_load_last_status
    VL_AGENT_READY=0
    vl_telem_mark_stale "${VL_LAST_HTTP_ERROR:-bridge probe failed}" || true
    return 1
  }
  if ! jq -e '.agent_version != null and .uid != null and .root_mode != null' <<< "$telem" >/dev/null 2>&1; then
    VL_AGENT_READY=0
    VL_LAST_HTTP_ERROR="Malformed telemetry payload from sandbox bridge"
    return 1
  fi
  VL_AGENT_READY=1
  VL_ROOT_MODE="$(jq -r '.root_mode // "unknown"' <<< "$telem")"
  VL_BRIDGE_OK_EPOCH="$(vl_now)"
  t1="$(date +%s%3N 2>/dev/null || printf '0')"
  if [[ "$t0" =~ ^[0-9]+$ && "$t1" =~ ^[0-9]+$ ]] && (( t1 >= t0 )); then
    VL_BRIDGE_LATENCY_MS=$(( t1 - t0 ))
  else
    VL_BRIDGE_LATENCY_MS=0
  fi
  vl_telem_save "$telem" "${VL_KEY_ID:-}" "${VL_SANDBOX_ID:-}" || true
  return 0
}

# Write the WS ProxyCommand helper + pinned known_hosts from the current VL_SSH_* values.
vl_ssh_write_transport() {
  local auth_file="$VL_RUNTIME_DIR/ws_auth" proxy="$VL_RUNTIME_DIR/ws_proxy.sh"
  [[ -n "${VL_SSH_HOST_PUB:-}" ]] || return 1
  VL_KNOWN_HOSTS="$VL_RUNTIME_DIR/known_hosts"
  printf 'voidlink-sandbox %s\n' "$VL_SSH_HOST_PUB" | vl_atomic_write "$VL_KNOWN_HOSTS" || return 1
  printf '%s' "${VL_BRIDGE_AUTH_PLAIN:-voidlink:$VL_BRIDGE_TOKEN}" | vl_atomic_write "$auth_file" || return 1
  local ws_kind js py tunnel_url
  ws_kind="$(vl_ws_transport)" || return 1
  js="$(vl_ws_client_js_path)"
  py="$(vl_ws_client_py_path)"
  tunnel_url="$(vl_ws_url "${VL_WORKER_URL%/}/ws/tunnel?port=${VL_SSH_PORT}")"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -u\n'
    printf 'IFS= read -r VL_AUTH < %q\n' "$auth_file"
    printf 'VL_WS_BASIC="$(printf %%s "$VL_AUTH" | base64 | tr -d "\\r\\n")"\n'
    printf 'export VL_WS_BASIC\n'
    case "$ws_kind" in
      websocat)
        printf 'exec websocat -b -E -q'
        vl_ws_websocat_has_ping && printf ' --ping-interval=20 --ping-timeout=45'
        vl_ws_websocat_has_reconnect && printf ' --autoreconnect-delay-millis=250'
        printf ' --basic-auth "$VL_AUTH" %q\n' "$tunnel_url"
        ;;
      python) printf 'exec python3 %q %q\n' "$py" "$tunnel_url" ;;
      *)      printf 'exec node %q %q\n' "$js" "$tunnel_url" ;;
    esac
  } > "$proxy"
  chmod 700 "$proxy"
  VL_PROXY_SCRIPT="$proxy"
  return 0
}

# Reuse the SSH coordinates verified for this same sandbox and re-verify them with one
# real command. Avoids the /ssh/ensure POST (which can install/restart sshd) on every
# reconnect while still proving the tunnel actually works.
vl_ssh_try_cached() {
  local want_root="${1:-0}"
  [[ "$(vl_state_get ssh_sandbox "")" == "${VL_SANDBOX_ID:-}" ]] || return 1
  [[ -n "${VL_SANDBOX_ID:-}" ]] || return 1
  local port user fp host_pub root_ssh
  port="$(vl_state_get ssh_port "")"
  user="$(vl_state_get ssh_user "")"
  fp="$(vl_state_get ssh_fingerprint "")"
  host_pub="$(vl_state_get ssh_host_pub "")"
  root_ssh="$(vl_state_get ssh_root 0)"
  vl_port_valid "$port" || return 1
  [[ -n "$user" && "$host_pub" =~ ^ssh-ed25519[[:space:]] ]] || return 1
  [[ "$want_root" == "1" && "$root_ssh" != "1" ]] && return 1
  VL_SSH_PORT="$port"
  VL_SSH_USER="$user"
  VL_SSH_FINGERPRINT="$fp"
  VL_SSH_HOST_PUB="$host_pub"
  VL_ROOT_SSH="$root_ssh"
  vl_ssh_write_transport || return 1
  local out
  out="$(vl_ssh_exec "$VL_SSH_USER" 'printf VL_SSH_OK; id -u' 12 2>/dev/null || true)"
  [[ "$out" == VL_SSH_OK* ]] || return 1
  VL_SSH_READY=1
  VL_SSH_STATUS_NOTE=""
  vl_log INFO "Reused verified SSH tunnel (user=$VL_SSH_USER port=$VL_SSH_PORT)"
  return 0
}

vl_ssh_cache_save() {
  [[ -n "${VL_SANDBOX_ID:-}" && -n "${VL_SSH_HOST_PUB:-}" ]] || return 0
  vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg p "$VL_SSH_PORT" --arg u "$VL_SSH_USER" \
    --arg f "$VL_SSH_FINGERPRINT" --arg h "$VL_SSH_HOST_PUB" --arg r "${VL_ROOT_SSH:-0}" \
    '{ssh_sandbox:$s, ssh_port:$p, ssh_user:$u, ssh_fingerprint:$f, ssh_host_pub:$h, ssh_root:$r}')" >/dev/null 2>&1 || true
}

# Provision loopback sshd inside sandbox + pin its REAL host key into tmpfs known_hosts.
vl_bridge_ensure_ssh() {
  local want_root="${1:-0}" auto_install="${2:-1}" resp pubkey rb rr
  vl_ensure_controller_key || return 1
  # Fast path: coordinates from a previous session on the same sandbox, re-verified live.
  if [[ "${VL_SSH_CACHE_OK:-0}" == "1" ]] && vl_ssh_try_cached "$want_root"; then
    return 0
  fi
  pubkey="$(cat "$SSH_KEY_PATH.pub")"
  rb="false"; rr="false"
  (( auto_install )) && rb="true"
  [[ "$want_root" == "1" || "$want_root" == "true" ]] && rr="true"
  resp="$(vl_bridge_req POST /ssh/ensure \
    "$(jq -nc --arg pk "$pubkey" --argjson root "$rr" --argjson inst "$rb" \
      '{pubkey:$pk, root:$root, install:$inst}')" 480)" || {
    VL_SSH_READY=0
    return 1
  }
  if [[ "$(jq -r '.enabled // false' <<< "$resp")" != "true" ]]; then
    VL_SSH_READY=0
    VL_SSH_STATUS_NOTE="$(jq -r '.reason // .error // "sshd unavailable"' <<< "$resp")"
    vl_log INFO "SSH transport unavailable: $VL_SSH_STATUS_NOTE"
    return 1
  fi
  VL_SSH_PORT="$(jq -r '.port // 2222' <<< "$resp")"
  VL_SSH_USER="$(jq -r '.user // "openhands"' <<< "$resp")"
  VL_SSH_FINGERPRINT="$(jq -r '.fingerprint // ""' <<< "$resp")"
  VL_SSH_HOST_PUB="$(jq -r '.host_pubkey // ""' <<< "$resp")"
  [[ "$(jq -r '.root_ssh // false' <<< "$resp")" == "true" ]] && VL_ROOT_SSH=1 || VL_ROOT_SSH=0
  if [[ ! "$VL_SSH_HOST_PUB" =~ ^ssh-ed25519[[:space:]]+[A-Za-z0-9+/=]+ ]]; then
    VL_SSH_READY=0
    VL_SSH_STATUS_NOTE="Sandbox sshd did not return an Ed25519 host public key"
    return 1
  fi
  vl_ssh_write_transport || return 1

  # Real end-to-end SSH probe through the WS tunnel before reporting SSH ready.
  local probe_out try
  probe_out=""
  for try in 1 2; do
    probe_out="$(vl_ssh_exec "$VL_SSH_USER" 'printf VL_SSH_OK; id -u' 20 2>/dev/null || true)"
    [[ "$probe_out" == VL_SSH_OK* ]] && break
    # Freshly spawned sshd can drop the very first tunnel while still initializing; retry once.
    (( try == 1 )) && sleep 1
  done
  if [[ "$probe_out" == VL_SSH_OK* ]]; then
    VL_SSH_READY=1
    vl_ssh_cache_save
    vl_log INFO "Verified end-to-end SSH over WS tunnel (user=$VL_SSH_USER port=$VL_SSH_PORT fp=$VL_SSH_FINGERPRINT)"
    return 0
  fi
  VL_SSH_READY=0
  VL_SSH_STATUS_NOTE="sshd listening but end-to-end key auth probe failed"
  vl_log WARN "$VL_SSH_STATUS_NOTE"
  return 1
}

# ---------------------------------------------------------------------------
# WebSocket & OpenSSH client wrappers (zero secrets in argv / ps)
# ---------------------------------------------------------------------------

vl_ws_url() {
  local u="$1"
  case "$u" in
    https://*) printf 'wss://%s' "${u#https://}" ;;
    http://*)  printf 'ws://%s' "${u#http://}" ;;
    wss://*|ws://*) printf '%s' "$u" ;;
    *) return 1 ;;
  esac
}

# Client argv for the active transport. websocat is the only client that cannot take the
# credential through the environment: its --basic-auth flag wants plain `user:password`
# (websocat base64-encodes it itself) and there is no WEBSOCAT_* env hook for it.
vl_ws_client_argv() {
  local ws_url="$1" kind
  kind="$(vl_ws_transport)" || return 127
  VL_WS_KIND="$kind"
  case "$kind" in
    websocat)
      [[ -n "${VL_BRIDGE_AUTH_PLAIN:-}" ]] || { printf 'VOIDLINK: bridge credentials not loaded\n' >&2; return 96; }
      local -a f=(-b -E)
      [[ "${VL_WS_DEBUG:-0}" == "1" ]] && f+=(-v) || f+=(-q)
      vl_ws_websocat_has_ping && f+=(--ping-interval=20 --ping-timeout=45)
      vl_ws_websocat_has_reconnect && f+=(--autoreconnect-delay-millis=250)
      printf '%s\0' websocat "${f[@]}" --basic-auth "$VL_BRIDGE_AUTH_PLAIN" "$ws_url"
      ;;
    node)
      printf '%s\0' node "$(vl_ws_client_js_path)" "$ws_url"
      ;;
    python)
      printf '%s\0' python3 "$(vl_ws_client_py_path)" "$ws_url"
      ;;
    *) return 127 ;;
  esac
}

vl_ws_run() {
  local ws_url="$1"
  local -a argv=()
  mapfile -d '' -t argv < <(vl_ws_client_argv "$ws_url") || return 127
  (( ${#argv[@]} > 0 )) || return 127
  export VL_WS_BASIC="${VL_BRIDGE_BASIC:-}"
  exec "${argv[@]}"
}

# Explain a WebSocket failure in terms the operator can act on (never prints credentials).
vl_ws_failure_hint() {
  local rc="${1:-1}" kind="${VL_WS_KIND:-$(vl_ws_transport 2>/dev/null || printf '?')}"
  if vl_bridge_probe >/dev/null 2>&1; then
    printf 'bridge reachable over HTTPS, but the %s WebSocket client failed (rc=%s)' "$kind" "$rc"
    case "$kind" in
      websocat) printf '; try VOIDLINK_TEST_WS_TRANSPORT=python (or node) to isolate the client' ;;
      *)        printf '; try VOIDLINK_WS_DEBUG=1 for the handshake trace' ;;
    esac
  else
    printf 'bridge HTTPS probe failed: %s' "${VL_LAST_HTTP_ERROR:-${VL_LAST_HTTP_KIND:-unknown}}"
    if [[ "${VL_LAST_HTTP_KIND:-}" == "http_401" || "${VL_LAST_HTTP_ERROR:-}" == *401* ]]; then
      printf ' (bridge token rejected — run option [9] Reconnect)'
    fi
  fi
}

# Non-exec variant so callers can inspect exit status / run reconnect loops.
vl_ws_connect_stream() {
  local ws_url="$1"
  local -a argv=()
  mapfile -d '' -t argv < <(vl_ws_client_argv "$ws_url") || return 127
  (( ${#argv[@]} > 0 )) || return 127
  export VL_WS_BASIC="${VL_BRIDGE_BASIC:-}"
  "${argv[@]}"
}

vl_ssh_opts() {
  printf '%s\n' \
    -i "$SSH_KEY_PATH" \
    -o IdentitiesOnly=yes \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=yes \
    -o "UserKnownHostsFile=$VL_KNOWN_HOSTS" \
    -o GlobalKnownHostsFile=/dev/null \
    -o CheckHostIP=no \
    -o ConnectTimeout=20 \
    -o ServerAliveInterval=15 \
    -o ServerAliveCountMax=3 \
    -o TCPKeepAlive=yes \
    -o LogLevel=ERROR \
    -o "ProxyCommand=$VL_PROXY_SCRIPT"
}

vl_ssh_exec() {
  local user="$1" cmd="$2" timeout="${3:-60}"
  [[ -n "${VL_PROXY_SCRIPT:-}" && -f "$VL_PROXY_SCRIPT" ]] || return 96
  local -a opts=()
  mapfile -t opts < <(vl_ssh_opts)
  local attempt rc=0
  for attempt in 1 2; do
    rc=0
    if vl_have timeout; then
      timeout --preserve-status "$timeout" ssh -n "${opts[@]}" "${user}@voidlink-sandbox" -- "$(printf 'bash -lc %q' "$cmd")" || rc=$?
    else
      ssh -n "${opts[@]}" "${user}@voidlink-sandbox" -- "$(printf 'bash -lc %q' "$cmd")" || rc=$?
    fi
    # 255 = ssh transport error (tunnel dropped, ingress blip). Retry once before failing.
    (( rc == 255 && attempt == 1 )) || break
    sleep 1
  done
  return "$rc"
}

# Real interactive SSH over WS tunnel (supports ~. detach, SFTP, port forwards).
vl_ssh_interactive() {
  local user="${1:-$VL_SSH_USER}"
  local -a opts=()
  mapfile -t opts < <(vl_ssh_opts)
  local attempt t0 rc
  VL_CHILD_RUNNING=1
  for attempt in 1 2; do
    t0="$(vl_now)"
    rc=0
    ssh -tt "${opts[@]}" -o EscapeChar='~' "${user}@voidlink-sandbox" || rc=$?
    # Only retry a transport failure that happened before the session could be used.
    (( rc == 255 && attempt == 1 && $(vl_now) - t0 <= 8 )) || break
    printf '\n  %bVOIDLINK%b tunnel dropped — reconnecting (%d/2)…\n' "$C_CRIMSON$C_BOLD" "$C_RESET" "$(( attempt + 1 ))"
    sleep 1
  done
  VL_CHILD_RUNNING=0
  return "$rc"
}

vl_sftp_interactive() {
  local user="${1:-$VL_SSH_USER}"
  local -a opts=()
  mapfile -t opts < <(vl_ssh_opts)
  sftp "${opts[@]}" "${user}@voidlink-sandbox"
}

vl_scp_opts() {
  local -a opts=()
  mapfile -t opts < <(vl_ssh_opts)
  local -a copts=(-i "$SSH_KEY_PATH")
  local idx=0
  while (( idx < ${#opts[@]} )); do
    if [[ "${opts[idx]}" == "-o" ]]; then
      copts+=(-o "${opts[idx+1]}")
      idx=$(( idx + 2 ))
    else
      idx=$(( idx + 1 ))
    fi
  done
  printf '%s\n' "${copts[@]}"
}

# scp args may reference remote paths as voidlink:<path> or voidlink-sandbox:<path>.
vl_scp_transfer() {
  local user="${1:-$VL_SSH_USER}"
  shift
  local -a copts=() norm=() a
  mapfile -t copts < <(vl_scp_opts)
  for a in "$@"; do
    a="${a/voidlink:/${user}@voidlink-sandbox:}"
    norm+=("$a")
  done
  VL_OP_ACTIVE=1
  scp -r "${copts[@]}" "${norm[@]}" </dev/null
  local rc=$?
  VL_OP_ACTIVE=0
  return "$rc"
}

vl_scp_upload() {
  local local_p="$1" remote_p="$2" user="${3:-$VL_SSH_USER}"
  vl_scp_transfer "$user" "$local_p" "voidlink:$remote_p"
}

vl_scp_download() {
  local remote_p="$1" local_p="$2" user="${3:-$VL_SSH_USER}"
  vl_scp_transfer "$user" "voidlink:$remote_p" "$local_p"
}

# ---------------------------------------------------------------------------
# Interactive PTY over WebSocket (works even without openssh-server) with reconnect
# ---------------------------------------------------------------------------

vl_term_size() {
  local sz=""
  if vl_has_tty; then
    sz="$(stty size < /dev/tty 2>/dev/null || true)"
  fi
  if [[ "$sz" =~ ^([0-9]+)[[:space:]]+([0-9]+)$ ]]; then
    VL_TERM_ROWS="${BASH_REMATCH[1]}"
    VL_TERM_COLS="${BASH_REMATCH[2]}"
  else
    VL_TERM_ROWS="${LINES:-24}"
    VL_TERM_COLS="${COLUMNS:-80}"
  fi
  (( VL_TERM_ROWS >= 5 )) || VL_TERM_ROWS=24
  (( VL_TERM_COLS >= 20 )) || VL_TERM_COLS=80
}

# Resize watcher: checks stty size every 2s and on WINCH; pushes /pty/resize only on change.
vl_pty_resize_loop() {
  local pty_id="$1" last="${VL_TERM_COLS}x${VL_TERM_ROWS}"
  trap ':' WINCH
  while :; do
    sleep 2 || break
    vl_term_size
    local cur="${VL_TERM_COLS}x${VL_TERM_ROWS}"
    if [[ "$cur" != "$last" ]]; then
      last="$cur"
      vl_bridge_req POST /pty/resize \
        "$(jq -nc --arg id "$pty_id" --argjson c "$VL_TERM_COLS" --argjson r "$VL_TERM_ROWS" \
          '{id:$id, cols:$c, rows:$r}')" 5 >/dev/null 2>&1 || true
    fi
  done
}

# Open or reattach a PTY over WS. Detached PTYs survive network loss on the sandbox.
# Returns remote shell exit code on clean exit; 130 on user abort; 1 on unrecoverable drop.
# Raw stdin pump for websocat (which has no escape-char option): forwards keystrokes in
# 128-byte raw chunks and intercepts Ctrl-] (0x1d) to detach locally with rc=130.
vl_pty_stdin_pump() {
  local chunk="" rc=0
  while :; do
    chunk=""
    rc=0
    IFS= LC_ALL=C read -r -s -N 128 -t 0.10 chunk < /dev/tty || rc=$?
    if [[ -z "$chunk" ]]; then
      if (( rc > 128 )); then continue; fi
      return 0
    fi
    if [[ "$chunk" == *$'\035'* ]]; then
      printf '%s' "${chunk%%$'\035'*}"
      return 130
    fi
    printf '%s' "$chunk"
  done
}

vl_pty_interactive() {
  local user_req="${1:-auto}" cwd="${2:-}" pty_id="${3:-main}" init_cmd="${4:-}"
  local max_reconnects="${VOIDLINK_PTY_MAX_RECONNECTS:-12}"
  [[ "$user_req" == "root" ]] && pty_id="root" || pty_id="main"
  local attempt=0 saved_stty="" resize_pid="" ws_rc=0 resp="" ws_url=""

  vl_term_size
  resp="$(vl_bridge_req POST /pty/open "$(jq -nc \
    --arg id "$pty_id" --arg u "$user_req" --arg cwd "$cwd" \
    --argjson c "$VL_TERM_COLS" --argjson r "$VL_TERM_ROWS" \
    '{id:$id, user:$u, cwd:$cwd, cols:$c, rows:$r, reattach_exited:false}')" 15)" || {
    vl_notify ERROR "Cannot open sandbox PTY: ${VL_LAST_HTTP_ERROR}"
    return 1
  }
  local actual_uid actual_user
  actual_uid="$(jq -r '.actual_uid // -1' <<< "$resp")"
  actual_user="$(jq -r '.actual_user // "?"' <<< "$resp")"
  if [[ "$user_req" == "root" && "$actual_uid" != "0" ]]; then
    vl_notify WARN "Root shell requested, but sandbox denied elevation — running as ${actual_user} (uid=${actual_uid})."
  fi
  if [[ -n "$init_cmd" && "$(jq -r '.created // false' <<< "$resp")" == "true" ]]; then
    local b64_cmd
    b64_cmd="$(printf '%s\n' "$init_cmd" | vl_base64_encode)"
    vl_bridge_req POST /pty/write "$(jq -nc --arg id "$pty_id" --arg d "$b64_cmd" '{id:$id, data:$d}')" 8 >/dev/null 2>&1 || true
  fi

  if vl_has_tty; then
    saved_stty="$(stty -g < /dev/tty 2>/dev/null || true)"
  fi
  VL_INTERACTIVE_STARTED=1
  VL_CHILD_RUNNING=1
  trap '' INT

  if vl_has_tty; then
    printf '\033[2m[VOIDLINK] PTY "%s" — Ctrl-] detaches (keeps session running); type exit to close.\033[0m\r\n' "$pty_id" > /dev/tty 2>/dev/null || true
  fi
  vl_pty_resize_loop "$pty_id" &
  resize_pid=$!

  ws_url="$(vl_ws_url "${VL_WORKER_URL%/}/ws/pty?id=${pty_id}&replay=1")"

  while :; do
    if [[ -n "$saved_stty" ]] && vl_has_tty; then
      stty "$saved_stty" < /dev/tty 2>/dev/null || true
      stty raw -echo -isig < /dev/tty 2>/dev/null || stty raw -echo < /dev/tty 2>/dev/null || true
    fi
    if [[ "$(vl_state_get connection_status IDLE)" != "CONNECTED" ]]; then
      vl_state_merge "$(jq -nc --arg tr "$(vl_current_transport_label)" '{connection_status:"CONNECTED", transport:$tr, link_started_epoch:'"$(vl_now)"'}')" >/dev/null 2>&1 || true
    fi
    ws_rc=0
    if [[ "$(vl_ws_transport 2>/dev/null)" == "node" ]]; then
      VL_WS_DETACH_KEY=1 vl_ws_connect_stream "$ws_url" < /dev/tty > /dev/tty || ws_rc=$?
    else
      local -a _ps
      vl_pty_stdin_pump | vl_ws_connect_stream "$ws_url" > /dev/tty
      _ps=("${PIPESTATUS[@]}")
      if (( _ps[0] == 130 )); then ws_rc=130; else ws_rc="${_ps[1]}"; fi
    fi

    # Restore cooked terminal immediately after stream ends.
    if [[ -n "$saved_stty" ]] && vl_has_tty; then
      stty "$saved_stty" < /dev/tty 2>/dev/null || true
    fi
    printf '\033[0m\033[?25h' > /dev/tty 2>/dev/null || true

    # Did the remote shell actually exit?
    local st
    st="$(vl_bridge_req POST /pty/open \
      "$(jq -nc --arg id "$pty_id" '{id:$id, attach_only:true, reattach_exited:true}')" 8 2>/dev/null || true)"
    if jq -e '.exited == true' <<< "$st" >/dev/null 2>&1; then
      VL_LAST_PTY_EXIT="$(jq -r '.exit_code // 0' <<< "$st")"
      break
    fi
    if (( ws_rc == 130 )) || [[ "${VL_USER_DETACH:-0}" == "1" ]]; then
      VL_LAST_PTY_EXIT=0
      break
    fi

    if (( ws_rc != 0 && attempt == 0 )); then
      printf '\r\n\033[1;38;2;255;42;77m[VOIDLINK]\033[0m %s\r\n' "$(vl_ws_failure_hint "$ws_rc")" > /dev/tty 2>/dev/null || true
    fi

    attempt=$(( attempt + 1 ))
    if (( attempt > max_reconnects )); then
      printf '\r\n[VOIDLINK] Link lost after %d reconnect attempts. Your remote PTY "%s" is STILL RUNNING on the sandbox.\r\n' "$attempt" "$pty_id" > /dev/tty 2>/dev/null || true
      VL_LAST_PTY_EXIT=1
      break
    fi
    printf '\r\n\033[1;38;2;255;42;77m[VOIDLINK]\033[0m Stream interrupted — reconnecting (%d/%d); remote session preserved...\r\n' \
      "$attempt" "$max_reconnects" > /dev/tty 2>/dev/null || true
    vl_state_merge "$(jq -nc '{connection_status:"RECONNECTING"}')" >/dev/null 2>&1 || true
    sleep 2
    # Refresh sandbox coordinates/session key if Cloud rotated or ingress reset.
    if ! vl_bridge_probe >/dev/null 2>&1; then
      if ! vl_recover_link_quiet >/dev/null 2>&1; then
        continue
      fi
    fi
    vl_bridge_req POST /pty/resize \
      "$(jq -nc --arg id "$pty_id" --argjson c "$VL_TERM_COLS" --argjson r "$VL_TERM_ROWS" \
        '{id:$id, cols:$c, rows:$r}')" 6 >/dev/null 2>&1 || true
    ws_url="$(vl_ws_url "${VL_WORKER_URL%/}/ws/pty?id=${pty_id}&replay=1")"
  done

  if [[ -n "$resize_pid" ]]; then
    kill "$resize_pid" 2>/dev/null || true
    wait "$resize_pid" 2>/dev/null || true
  fi
  VL_CHILD_RUNNING=0
  vl_install_traps
  if [[ -n "$saved_stty" ]] && vl_has_tty; then
    stty "$saved_stty" < /dev/tty 2>/dev/null || true
  fi
  vl_note_shell_closed
  return "${VL_LAST_PTY_EXIT:-0}"
}

# Current uplink transport label (matches vl_connect_computer wording).
vl_current_transport_label() {
  if [[ "${VL_AGENT_READY:-0}" != "1" ]]; then
    if [[ -n "${VL_RUNTIME_URL:-}" ]]; then
      printf 'agent-server (degraded: no PTY/SSH)'
    else
      printf 'none'
    fi
  elif (( ${VL_SSH_READY:-0} )); then
    printf 'ssh-over-ws + pty-ws'
  else
    printf 'pty-ws'
  fi
}

# Closing an interactive shell does NOT tear down the uplink/bridge; keep CONNECTED + link_started_epoch
# whenever the bridge still answers, and only fall back to IDLE if the bridge is genuinely gone.
vl_note_shell_closed() {
  local st="IDLE (shell closed; computer remains running)" tr="none" ep=0
  if [[ "${VL_AGENT_READY:-0}" == "1" ]] && vl_bridge_probe >/dev/null 2>&1; then
    st="CONNECTED"
    tr="$(vl_current_transport_label)"
    ep="$(vl_state_get link_started_epoch 0)"
    vl_is_uint "$ep" || ep=0
  fi
  vl_state_merge "$(jq -nc --arg s "$st" --arg t "$tr" --argjson ep "${ep:-0}" --arg now "$(vl_iso8601)" \
    '{connection_status:$s, transport:$t, link_started_epoch:$ep, last_shell_closed_at:$now}')" >/dev/null 2>&1 || true
}

# Unified remote exec used by CLI & menus: prefers vl_agent /exec (supports root + bounded output),
# falls back to agent-server /api/bash/execute_bash_command if bridge is down.
vl_remote_exec() {
  local cmd="$1" root="${2:-0}" timeout="${3:-120}" cwd="${4:-}"
  VL_OP_ACTIVE=1
  local resp rc=0
  if [[ "${VL_AGENT_READY:-0}" == "1" && -n "${VL_BRIDGE_BASIC:-}" ]]; then
    vl_bridge_req POST /busy "$(jq -nc --argjson t "$(( timeout + 60 ))" '{key:"cli-exec", ttl:$t}')" >/dev/null 2>&1 || true
    local rjson="false"
    [[ "$root" == "1" || "$root" == "true" ]] && rjson="true"
    resp="$(vl_bridge_req POST /exec "$(jq -nc \
      --arg c "$cmd" --arg w "$cwd" --argjson t "$timeout" --argjson r "$rjson" \
      '{cmd:$c, cwd:$w, timeout:$t, root:$r}')" "$(( timeout + 20 ))")" || rc=$?
    if (( rc == 0 )) && jq -e '.exit_code != null' <<< "$resp" >/dev/null 2>&1; then
      VL_LAST_REMOTE_EXIT="$(jq -r '.exit_code' <<< "$resp")"
      local out err
      out="$(jq -r '.stdout // ""' <<< "$resp")"
      err="$(jq -r '.stderr // ""' <<< "$resp")"
      [[ -z "$out" ]] || printf '%s\n' "$out"
      [[ -z "$err" ]] || printf '%s\n' "$err" >&2
      vl_state_set last_remote_exit "$VL_LAST_REMOTE_EXIT" >/dev/null 2>&1 || true
      vl_bridge_req POST /busy '{"key":"cli-exec","clear":true}' >/dev/null 2>&1 || true
      VL_OP_ACTIVE=0
      return "$VL_LAST_REMOTE_EXIT"
    fi
  fi
  if [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]]; then
    if (( root )) && [[ "$VL_ROOT_MODE" == "sudo" ]]; then
      cmd="sudo -n bash -lc $(printf '%q' "$cmd")"
    fi
    if vl_rt_exec "$cmd" "$cwd" "$timeout"; then
      VL_LAST_REMOTE_EXIT=0
    else
      VL_LAST_REMOTE_EXIT="${VL_RT_EXIT:-255}"
    fi
    [[ -z "$VL_RT_STDOUT" ]] || printf '%s\n' "$VL_RT_STDOUT"
    [[ -z "$VL_RT_STDERR" ]] || printf '%s\n' "$VL_RT_STDERR" >&2
    vl_state_set last_remote_exit "$VL_LAST_REMOTE_EXIT" >/dev/null 2>&1 || true
    vl_bridge_req POST /busy '{"key":"cli-exec","clear":true}' >/dev/null 2>&1 || true
    VL_OP_ACTIVE=0
    return "$VL_LAST_REMOTE_EXIT"
  fi
  VL_OP_ACTIVE=0
  printf 'VOIDLINK: no live sandbox connection (run: voidlink connect)\n' >&2
  return 96
}
