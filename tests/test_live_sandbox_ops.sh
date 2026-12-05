#!/usr/bin/env bash
# VOIDLINK v3 — live sandbox operations proof against the real OpenHands Cloud.
#
# Usage:
#   bash tests/test_live_sandbox_ops.sh                  # connect + exec/root/files/PTY/reconnect
#   bash tests/test_live_sandbox_ops.sh --with-packages  # additionally apt-install `tree` in the sandbox
#
# Connects to the key's EXISTING sandbox and NEVER pauses/deletes it. Every check
# runs real commands through the bridge inside the OpenHands sandbox.
#
# Exit codes: 0 = all checks passed, 77 = blocked (no key / no egress), 1 = failure.
set -uo pipefail
# Never inherit a caller key from the environment: the file is the single source.
unset OPENHANDS_API_KEY VOIDLINK_OH_KEY

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_PACKAGES=0
[[ "${1:-}" == "--with-packages" ]] && WITH_PACKAGES=1

API_BASE="${VOIDLINK_API_BASE:-https://app.all-hands.dev}"
KEY_FILE="${VOIDLINK_LIVE_OH_KEY_FILE:-/tmp/.voidlink_test_oh_key}"
[[ -r "$KEY_FILE" ]] || { echo "  [BLOCKED] no key file at $KEY_FILE"; exit 77; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-liveops.XXXXXXXX")"
chmod 700 "$WORK"
ISO_HOME="$WORK/home"
mkdir -p "$ISO_HOME" "$WORK/tmp"
chmod 700 "$ISO_HOME" "$WORK/tmp"
PASS=0 FAIL=0

check() {
  local name="$1" cond="$2" detail="${3:-}"
  if [[ "$cond" == "1" ]]; then PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$name"
  else FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$name" "$detail" >&2; fi
}

cleanup() {
  # Best-effort: close only the throwaway PTY we created; never pause the sandbox.
  if [[ "${VL_AGENT_READY:-0}" == "1" ]]; then
    vl_bridge_req POST /pty/signal '{"id":"live-ops","signal":"SIGKILL"}' 8 >/dev/null 2>&1 || true
    vl_bridge_req POST /exec '{"cmd":"rm -f /tmp/vl_live_ops_marker","root":false}' 10 >/dev/null 2>&1 || true
  fi
  rm -rf -- "$WORK"
}
trap cleanup EXIT

pre_rc=0
curl -q -sS -o /dev/null -w '%{http_code}' --connect-timeout 8 --max-time 12 "$API_BASE/api/keys/current" \
  > "$WORK/pre_code" 2> "$WORK/pre_err" || pre_rc=$?
if (( pre_rc != 0 )); then
  echo "  [BLOCKED] cannot reach $API_BASE (curl rc=$pre_rc)"
  exit 77
fi

cli() {
  env -i PATH="$PATH" HOME="$ISO_HOME" TMPDIR="$WORK/tmp" USER="${USER:-$(id -un)}" \
    VOIDLINK_HOME="$ISO_HOME/.config/voidlink" \
    VOIDLINK_STATE_DIR="$ISO_HOME/.local/state/voidlink" \
    VOIDLINK_APP_DIR="$REPO_ROOT" VOIDLINK_API_BASE="$API_BASE" \
    VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 LC_ALL=C.UTF-8 \
    "$REPO_ROOT/bin/voidlink" "$@"
}

echo "== Live sandbox ops: authenticate =="
printf '%s\n' "$(tr -d '\r\n' < "$KEY_FILE")" | cli --auth-stdin >"$WORK/auth.out" 2>&1
arc=$?
check "OpenHands API key authenticates (auth-stdin)" "$(( arc == 0 ))" "$(cat "$WORK/auth.out")"
(( arc == 0 )) || { printf '\nLIVE OPS SUMMARY: %d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }

echo "== Live sandbox ops: CLI connect (sandbox discovery) =="
c_json="$(cli connect --json 2>"$WORK/connect.err")"; crc=$?
c_conn="$(jq -r '.connection_status // ""' <<< "$c_json" 2>/dev/null || true)"
c_sbx="$(jq -r '.sandbox_id // ""' <<< "$c_json" 2>/dev/null || true)"
cond=0
(( crc == 0 )) && [[ "$c_conn" == "CONNECTED" ]] && cond=1
check "voidlink connect --json -> CONNECTED (sandbox=${c_sbx:0:12})" \
  "$cond" "crc=$crc json=$c_json err=$(tail -3 "$WORK/connect.err")"

# In-process bootstrap so the bridge helpers below run against the same live sandbox.
export HOME="$ISO_HOME" TMPDIR="$WORK/tmp"
export VOIDLINK_HOME="$ISO_HOME/.config/voidlink"
export VOIDLINK_STATE_DIR="$ISO_HOME/.local/state/voidlink"
export VOIDLINK_APP_DIR="$REPO_ROOT" VOIDLINK_API_BASE="$API_BASE"
export VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 LC_ALL=C.UTF-8
for lib in core ui persist http auth cloud transport vault provision lifecycle dispatch; do
  # shellcheck source=/dev/null
  source "$REPO_ROOT/lib/$lib.sh"
done
vl_init_dirs >/dev/null 2>&1 || true
vl_ui_init
vl_state_init
vl_auth_load_saved || true
lrc=0
vl_connect_computer 1 0 1 >/dev/null 2>&1 || lrc=$?
check "in-process bridge bootstrap (worker $(printf '%s' "${VL_WORKER_NAME:-?}") port ${VL_WORKER_PORT:-?})" \
  "$(( lrc == 0 && VL_AGENT_READY == 1 ))" "rc=$lrc err=$VL_LAST_CONNECT_ERROR"
(( lrc == 0 )) || { printf '\nLIVE OPS SUMMARY: %d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }

check "worker port is a valid non-privileged TCP port (not the WORKER_<n> label)" \
  "$([[ "$VL_WORKER_PORT" =~ ^[0-9]+$ ]] && (( VL_WORKER_PORT >= 1024 && VL_WORKER_PORT <= 65535 )) && echo 1 || echo 0)" \
  "worker=${VL_WORKER_NAME:-?} port=${VL_WORKER_PORT:-?} url=${VL_WORKER_URL:-?}"

echo "== Live sandbox ops: command execution =="
out="$(vl_remote_exec 'printf "uid=%s host=%s\n" "$(id -u)" "$(hostname)"' 0 30 2>/dev/null)"
check "exec runs inside sandbox (uid/hostname returned)" \
  "$([[ "$out" == *"uid="* && "$out" == *"host="* ]] && echo 1 || echo 0)" "out=$out"
telem_host="$(vl_telem_get hostname '?')"
check "exec hostname matches bridge telemetry host ($telem_host)" \
  "$([[ "$out" == *"host=$telem_host"* ]] && echo 1 || echo 0)" "out=$out host=$telem_host"

echo "== Live sandbox ops: root access =="
ruid="$(vl_remote_exec 'id -u' 1 30 2>/dev/null | tr -dc '0-9')"
check "root exec returns uid 0" "$([[ "$ruid" == "0" ]] && echo 1 || echo 0)" "uid=$ruid"
sout="$(vl_remote_exec 'sudo -n id -u' 0 30 2>/dev/null | tr -dc '0-9')"
check "passwordless sudo works without the root flag" "$([[ "$sout" == "0" ]] && echo 1 || echo 0)" "uid=$sout"
who="$(vl_remote_exec 'whoami' 1 30 2>/dev/null | head -1)"
check "root exec reports root user" "$([[ "$who" == "root" ]] && echo 1 || echo 0)" "whoami=$who"
root_mode="$(vl_telem_get root_mode unknown)"
check "bridge reports root capability ($root_mode)" "$([[ "$root_mode" != "none" && "$root_mode" != "unknown" ]] && echo 1 || echo 0)" "root_mode=$root_mode"

echo "== Live sandbox ops: filesystem & file transfer =="
fout="$(vl_remote_exec 'd="$HOME/.voidlink_liveops"; mkdir -p "$d" && printf LIVE_FILE_OK > "$d/f.txt" && cat "$d/f.txt"' 0 30 2>/dev/null)"
check "sandbox file create/write/read" "$([[ "$fout" == *LIVE_FILE_OK* ]] && echo 1 || echo 0)" "out=$fout"
local_file="$WORK/upload.txt"
printf 'VOIDLINK_LIVE_UPLOAD_%s\n' "$$" > "$local_file"
sum_local="$(cksum < "$local_file" | awk '{print $1}')"
remote_file="/tmp/.voidlink_liveops_upload_$$.txt"
if (( VL_SSH_READY )); then
  vl_scp_upload "$local_file" "$remote_file" >/dev/null 2>&1
else
  vl_bridge_upload "$local_file" "$remote_file" 600 >/dev/null 2>&1
fi
urc=$?
rsum="$(vl_remote_exec "cksum '$remote_file' | awk '{print \$1}'" 0 30 2>/dev/null | tr -dc '0-9')"
cond=0
(( urc == 0 )) && [[ "$rsum" == "$sum_local" ]] && cond=1
check "upload to sandbox via $([[ $VL_SSH_READY == 1 ]] && echo SCP || echo HTTPS-PUT) matches checksum" \
  "$cond" "rc=$urc local=$sum_local remote=$rsum"
pull_file="$WORK/download.txt"
if (( VL_SSH_READY )); then
  vl_scp_download "$remote_file" "$pull_file" >/dev/null 2>&1
else
  vl_bridge_download "$remote_file" "$pull_file" >/dev/null 2>&1
fi
drc=$?
cond=0
(( drc == 0 )) && cmp -s "$local_file" "$pull_file" && cond=1
check "download from sandbox round-trips byte-identically" "$cond" "rc=$drc"
vl_remote_exec "rm -f '$remote_file'" 0 20 >/dev/null 2>&1 || true

echo "== Live sandbox ops: packages (privileged install) =="
if (( WITH_PACKAGES )); then
  pout="$(vl_remote_exec 'apt-get update -qq >/dev/null 2>&1; apt-get install -y -qq --no-install-recommends tree >/dev/null 2>&1; tree --version 2>&1 | head -1' 1 600 2>&1)"
  prc=$?
  cond=0
  (( prc == 0 )) && [[ "$pout" == *"tree v"* ]] && cond=1
  check "apt-get install tree as root and run it" "$cond" "rc=$prc out=$pout"
else
  printf '  [SKIP] package install not requested (pass --with-packages)\n'
fi

echo "== Live sandbox ops: PTY init, execution, reattach =="
if vl_pty_selftest; then
  check "PTY self-test: open -> write -> read marker" "1"
else
  check "PTY self-test: open -> write -> read marker" "0" "err=$VL_LAST_HTTP_ERROR"
fi

open_body='{"id":"live-ops","user":"auto","cols":100,"rows":30}'
r1="$(vl_bridge_req POST /pty/open "$open_body" 20 2>/dev/null)"
pid1="$(jq -r '.pid // 0' <<< "$r1" 2>/dev/null)"
b64="$(printf 'printf PTY_REATTACH_OK > /tmp/vl_live_ops_marker\nexec sleep 600\n' | vl_base64_encode)"
vl_bridge_req POST /pty/write "$(jq -nc --arg id live-ops --arg d "$b64" '{id:$id, data:$d}')" 10 >/dev/null 2>&1
for _ in $(seq 1 20); do
  [[ "$(vl_bridge_req GET '/file?path=/tmp/vl_live_ops_marker' '' 10 2>/dev/null || true)" == *PTY_REATTACH_OK* ]] && break
  sleep 0.3
done
mk="$(vl_bridge_req GET '/file?path=/tmp/vl_live_ops_marker' '' 10 2>/dev/null || true)"
check "command typed through the PTY executed in the sandbox" \
  "$([[ "$mk" == *PTY_REATTACH_OK* ]] && echo 1 || echo 0)" "pid=$pid1"

echo "== Live sandbox ops: WebSocket transports (real PTY command execution) =="
# Each available client must authenticate, attach to the sandbox PTY and run a command there.
# This is the path Termux uses: API key -> sandbox -> worker -> wss://.../ws/pty.
for kind in node websocat python; do
  case "$kind" in
    node)
      vl_have node || continue
      nmaj="$(node -p 'parseInt(process.versions.node.split(".")[0],10)' 2>/dev/null || printf 0)"
      [[ "$nmaj" =~ ^[0-9]+$ ]] && (( nmaj >= 22 )) || continue
      ;;
    websocat) vl_have websocat || continue ;;
    python)   vl_have python3 || continue ;;
  esac
  kid="live-ws-$kind"
  kresp="$(vl_bridge_req POST /pty/open "$(jq -nc --arg id "$kid" '{id:$id,user:"auto",cols:100,rows:30}')" 20 2>/dev/null || true)"
  if ! jq -e '.ok == true' <<< "$kresp" >/dev/null 2>&1; then
    check "PTY over $kind executes a command in the sandbox" 0 "pty open failed: $kresp"
    continue
  fi
  kurl="$(vl_ws_url "${VL_WORKER_URL%/}/ws/pty?id=${kid}&replay=1")"
  kargv=()
  mapfile -d '' -t kargv < <(VOIDLINK_TEST_WS_TRANSPORT="$kind" vl_ws_client_argv "$kurl")
  kout="$( { printf 'echo VL_%s_OK; id -u\r' "$kind"; sleep 3; } \
    | VL_WS_BASIC="$VL_BRIDGE_BASIC" VL_WS_CLOSE_ON_EOF=1 timeout 25 "${kargv[@]}" 2>&1 )" || true
  check "PTY over $kind executes a command in the sandbox" \
    "$([[ "$kout" == *"VL_${kind}_OK"* ]] && echo 1 || echo 0)" "tail=$(printf '%s' "$kout" | tr -d '\r' | tail -3 | tr '\n' '|')"
  vl_bridge_req POST /pty/signal "$(jq -nc --arg id "$kid" '{id:$id,signal:"SIGKILL"}')" 8 >/dev/null 2>&1 || true
done

echo "== Live sandbox ops: forced reconnect (worker re-resolution) =="
export VL_BRIDGE_BASIC=""
VL_WORKER_URL=""
VL_WORKER_PORT=""
VL_AGENT_READY=0
rrc=0
vl_recover_link_quiet >/dev/null 2>&1 || rrc=$?
cond=0
(( rrc == 0 )) && [[ "$VL_AGENT_READY" == "1" ]] && cond=1
check "reconnect re-discovers the worker and re-probes the bridge" "$cond" "rc=$rrc err=$VL_LAST_HTTP_ERROR"
r2="$(vl_bridge_req POST /pty/open "$open_body" 20 2>/dev/null)"
pid2="$(jq -r '.pid // 0' <<< "$r2" 2>/dev/null)"
exited2="$(jq -r '.exited' <<< "$r2" 2>/dev/null)"
cond=0
if [[ "$pid1" =~ ^[0-9]+$ && "$pid2" =~ ^[0-9]+$ ]] && (( pid1 > 0 && pid1 == pid2 )) && [[ "$exited2" == "false" ]]; then cond=1; fi
check "detached PTY reattaches to the same live pid after reconnect (pid1=$pid1 pid2=$pid2)" \
  "$cond" "pid1=$(printf '%q' "$pid1") pid2=$(printf '%q' "$pid2") exited2=$(printf '%q' "$exited2") r2=$r2"
lst="$(vl_bridge_req POST /pty/list '{}' 10 2>/dev/null)"
check "pty/list exposes the reattachable session" \
  "$([[ "$lst" == *'"id": "live-ops"'* || "$lst" == *'"id":"live-ops"'* ]] && echo 1 || echo 0)" "list=$(printf '%s' "$lst" | head -c 200)"

echo "== Live sandbox ops: post-reconnect exec =="
out2="$(vl_remote_exec 'printf RECONNECT_EXEC_OK' 0 30 2>/dev/null)"
check "exec still works after reconnect" "$([[ "$out2" == *RECONNECT_EXEC_OK* ]] && echo 1 || echo 0)" "out=$out2"

vl_bridge_req POST /pty/signal '{"id":"live-ops","signal":"SIGKILL"}' 10 >/dev/null 2>&1 || true
vl_remote_exec 'rm -f /tmp/vl_live_ops_marker; rm -rf "$HOME/.voidlink_liveops"' 0 20 >/dev/null 2>&1 || true

printf '\nLIVE OPS SUMMARY: %d passed, %d failed (sandbox %s left RUNNING, not paused)\n' \
  "$PASS" "$FAIL" "${c_sbx:0:12}"
(( FAIL == 0 ))
