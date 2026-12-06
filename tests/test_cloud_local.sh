#!/usr/bin/env bash
# VOIDLINK v3 — Cloud protocol & watchdog integration tests against mock_openhands_server.py.
# Uses only bash, curl, jq, OpenSSH, Node>=22, and Python 3 stdlib (no third-party packages).
#
# Covered here (beyond tests/test_integration_pty.py):
#   A. Org-scoped v1 API key (X-Org-Id), delayed start-task polling, non-mutating --status --live
#      on external pause/delete, and mid-session key revocation (401 honesty + zero secret leakage).
#   B. Legacy v0 Cloud fallback (auth -> connect -> exec -> pause -> resume, 0 LLM tokens).
#   C. Real background watchdog loop: busy guard blocks auto-pause; true idle auto-pauses cleanly.
set -uo pipefail
# The caller's real key must never leak into mock runs: env keys win over saved ones.
unset OPENHANDS_API_KEY VOIDLINK_OH_KEY

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-cloud-local.XXXXXXXX")"
chmod 700 "$WORK"
PY="$(command -v python3)"
MOCK_PIDS=()
AGENT_PIDS=()

PASS=0 FAIL=0 TOTAL=0 CURRENT_TEST=""
t_begin() { CURRENT_TEST="$1"; TOTAL=$((TOTAL + 1)); }
t_ok()    { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT_TEST"; }
t_fail()  { FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT_TEST" "${1:-assertion failed}" >&2; }

cleanup() {
  local p
  for p in "${AGENT_PIDS[@]+"${AGENT_PIDS[@]}"}"; do
    kill "$p" 2>/dev/null || true
  done
  for p in "${MOCK_PIDS[@]+"${MOCK_PIDS[@]}"}"; do
    kill "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  # Kill any stray vl_agent/sshd instances whose state-dir lives under this test's $WORK.
  local pid args
  while read -r pid args; do
    [[ -n "$pid" && "$pid" != "$$" ]] || continue
    case "$args" in
      *"$WORK"*) kill "$pid" 2>/dev/null || true ;;
    esac
  done < <(ps -eo pid=,args= 2>/dev/null || true)
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# Start a mock server; sets MOCK_BASE, MOCK_DIR, MOCK_KEY.
start_mock() {
  local name="$1"
  shift
  MOCK_DIR="$WORK/$name"
  mkdir -p "$MOCK_DIR"
  chmod 700 "$MOCK_DIR"
  env VL_MOCK_WORK="$MOCK_DIR" "$@" "$PY" "$REPO_ROOT/tests/mock_openhands_server.py" \
    >"$MOCK_DIR/server.out" 2>"$MOCK_DIR/server.err" &
  local mpid=$!
  MOCK_PIDS+=("$mpid")
  for _ in $(seq 1 50); do
    [[ -s "$MOCK_DIR/port" ]] && break
    kill -0 "$mpid" 2>/dev/null || { cat "$MOCK_DIR/server.err" >&2; return 1; }
    sleep 0.1
  done
  [[ -s "$MOCK_DIR/port" ]] || { echo "mock $name did not start" >&2; return 1; }
  MOCK_BASE="http://127.0.0.1:$(tr -d '\r\n ' < "$MOCK_DIR/port")"
  MOCK_KEY=""
  [[ -f "$MOCK_DIR/default_key" ]] && MOCK_KEY="$(tr -d '\r\n' < "$MOCK_DIR/default_key")"
  export MOCK_BASE MOCK_DIR MOCK_KEY
  return 0
}

# JSON control-plane helper: ctl GET /state | ctl POST /flags '{"worker_down":true}'
ctl() {
  local method="$1" sub="$2" body="${3:-}"
  if [[ "$method" == "GET" ]]; then
    curl -fsS --max-time 10 "$MOCK_BASE/__control$sub"
  else
    curl -fsS --max-time 10 -X "$method" -H 'Content-Type: application/json' \
      --data-binary "$body" "$MOCK_BASE/__control$sub"
  fi
}

# Build an isolated per-scenario controller env (invoked as `run_cli <home> <args...>`).
cli_env() {
  local h="$1"
  shift
  env -i \
    PATH="$PATH" HOME="$h" TMPDIR="$WORK/tmp" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-${USER:-$(id -un)}}" \
    VOIDLINK_HOME="$h/.config/voidlink" \
    VOIDLINK_STATE_DIR="$h/.local/state/voidlink" \
    VOIDLINK_APP_DIR="$REPO_ROOT" \
    VOIDLINK_API_BASE="$MOCK_BASE" \
    VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 \
    LC_ALL=C.UTF-8 TERM=xterm-256color \
    "$REPO_ROOT/bin/voidlink" "$@"
}

jget() { "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }

mkdir -p "$WORK/tmp"
chmod 700 "$WORK/tmp"

# ===========================================================================
# Scenario A: org-scoped v1 key + delayed start-task + status non-mutation + revocation
# ===========================================================================
echo "== Cloud A: org-scoped v1 key, delayed start-task, non-mutating status & key revocation =="
ORG_KEY="sk-oh-orgtestkey1234567890abcdef"
start_mock orgmock VL_MOCK_ORG_ID="org-test-123" VL_MOCK_START_DELAY_POLLS=3 \
  VL_MOCK_KEYS="key-org:$ORG_KEY" || exit 1
HA="$WORK/home-a"; mkdir -p "$HA"; chmod 700 "$HA"

t_begin "org-scoped v1 key validates via /api/keys/current and sends X-Org-Id on Cloud calls"
out="$(printf '%s\n' "$ORG_KEY" | cli_env "$HA" --auth-stdin 2>&1)" && rc=0 || rc=$?
c_out="$(cli_env "$HA" connect --json 2>"$WORK/conn-a.err")" && crc=0 || crc=$?
fails="$(ctl GET /state | jget 'd["auth_failures"]' x)"
sid_a="$(printf '%s' "$c_out" | jget 'd.get("sandbox_id","")' x)"
llm_a="$(ctl GET /state | jget 'd["llm_calls"]' x)"
if (( rc == 0 && crc == 0 )) && [[ "$out" == *scoped* && -n "$sid_a" && "$fails" == "[]" && "$llm_a" == "0" ]]; then
  t_ok
else
  t_fail "rc=$rc crc=$crc out=$out c_out=$c_out fails=$fails llm=$llm_a"
fi

t_begin "delayed start-task polling persisted sandbox identity in schema-3 state.json"
st_sid="$(jq -r '.sandbox_id // ""' "$HA/.local/state/voidlink/state.json" 2>/dev/null || true)"
if [[ "$st_sid" == "$sid_a" && -n "$st_sid" ]]; then t_ok; else t_fail "state sid='$st_sid' expected '$sid_a'"; fi

t_begin "--status --live observes external PAUSE without resuming or creating sandboxes"
ctl POST /sandbox "{\"id\":\"$sid_a\",\"action\":\"pause\"}" >/dev/null
s_json="$(cli_env "$HA" --status --json --live 2>/dev/null)" && src=0 || src=$?
s_sbx="$(printf '%s' "$s_json" | jget 'd.get("sandbox_status","")' x)"
after_cnt="$(ctl GET /state | jget 'len(d["sandboxes"])' x)"
still_paused="$(ctl GET /state | jget 'd["sandboxes"][sys.argv[2]]["status"] if False else list(d["sandboxes"].values())[0]["status"]' x)"
if (( src == 0 )) && [[ "$s_sbx" == "PAUSED" && "$after_cnt" == "1" && "$still_paused" == "PAUSED" ]]; then
  t_ok
else
  t_fail "src=$src sbx=$s_sbx cnt=$after_cnt remote=$still_paused json=$s_json"
fi

t_begin "resume wakes externally paused org sandbox with RESUMED_OK and 0 LLM tokens"
r_json="$(cli_env "$HA" resume --json 2>/dev/null)" && rrc=0 || rrc=$?
r_rec="$(printf '%s' "$r_json" | jget 'd.get("recovery_status","")' x)"
r_conn="$(printf '%s' "$r_json" | jget 'd.get("connection_status","")' x)"
if (( rrc == 0 )) && [[ "$r_rec" == "RESUMED_OK" && "$r_conn" == "CONNECTED" \
  && "$(ctl GET /state | jget 'd["llm_calls"]' x)" == "0" ]]; then
  t_ok
else
  t_fail "rrc=$rrc json=$r_json"
fi

t_begin "external DELETE + --status --live never silently provisions a billable replacement"
ctl POST /sandbox "{\"id\":\"$sid_a\",\"action\":\"delete\"}" >/dev/null
s2_json="$(cli_env "$HA" --status --json --live 2>/dev/null)" && s2rc=0 || s2rc=$?
del_cnt="$(ctl GET /state | jget 'len(d["sandboxes"])' x)"
s2_sbx="$(printf '%s' "$s2_json" | jget 'd.get("sandbox_status","")' x)"
if (( s2rc == 0 )) && [[ "$del_cnt" == "0" && "$s2_sbx" != "RUNNING" && "$s2_sbx" != "STARTING" ]]; then
  t_ok
else
  t_fail "s2rc=$s2rc cnt=$del_cnt sbx=$s2_sbx json=$s2_json"
fi

t_begin "mid-session key revocation (401) fails honestly, never CONNECTED, never leaks raw key"
ctl POST /flags '{"revoke_all":true}' >/dev/null
rv_out="$(cli_env "$HA" --status --json --live 2>&1)" && rvrc=0 || rvrc=$?
rv_auth="$(printf '%s' "$rv_out" | tail -n1 | jget 'd.get("auth_status","")' x 2>/dev/null || printf 'parse_err')"
rv_conn="$(printf '%s' "$rv_out" | tail -n1 | jget 'd.get("connection_status","")' x 2>/dev/null || printf 'parse_err')"
leak=0
if grep -rqF "$ORG_KEY" "$HA/.local/state/voidlink/state.json" "$HA/.local/state/voidlink/logs/" 2>/dev/null; then leak=1; fi
[[ "$rv_out" == *"$ORG_KEY"* ]] && leak=1
if [[ "$rv_auth" != "verified" && "$rv_conn" != "CONNECTED" && "$leak" == "0" ]]; then
  t_ok
else
  t_fail "rvrc=$rvrc auth=$rv_auth conn=$rv_conn leak=$leak out=$rv_out"
fi

# ===========================================================================
# Scenario B: legacy v0 Cloud fallback lifecycle
# ===========================================================================
echo "== Cloud B: v0 Cloud fallback lifecycle =="
start_mock v0mock VL_MOCK_FORCE_V0=1 || exit 1
HB="$WORK/home-b"; mkdir -p "$HB"; chmod 700 "$HB"

t_begin "v0 fallback authenticates when /api/keys/current is unavailable"
b_auth="$(printf '%s\n' "$MOCK_KEY" | cli_env "$HB" --auth-stdin 2>&1)" && brc=0 || brc=$?
if (( brc == 0 )) && [[ "$b_auth" == *"v0 cloud"* ]]; then t_ok; else t_fail "brc=$brc out=$b_auth"; fi

t_begin "v0 connect --json -> CONNECTED and remote exec runs inside sandbox"
b_conn="$(cli_env "$HB" connect --json 2>"$WORK/conn-b.err")" && bcrc=0 || bcrc=$?
b_st="$(printf '%s' "$b_conn" | jget 'd.get("connection_status","")' x 2>/dev/null || true)"
b_exec="$(cli_env "$HB" exec -- 'printf V0_EXEC_OK' 2>/dev/null)" && berc=0 || berc=$?
if (( bcrc == 0 && berc == 0 )) && [[ "$b_st" == "CONNECTED" && "$b_exec" == *V0_EXEC_OK* ]]; then
  t_ok
else
  t_fail "bcrc=$bcrc st=$b_st berc=$berc exec=$b_exec err=$(cat "$WORK/conn-b.err")"
fi

t_begin "v0 pause -> resume preserves disk marker and burns 0 LLM tokens"
cli_env "$HB" exec -- 'printf v0persist > "$HOME/.v0_marker"' >/dev/null 2>&1 || true
cli_env "$HB" pause >/dev/null 2>&1 && bprc=0 || bprc=$?
b_v0_paused="$(ctl GET /state | jget 'list(d["sandboxes"].values())[0]["status"]' x)"
b_res="$(cli_env "$HB" resume --json 2>/dev/null)" && brrc=0 || brrc=$?
b_mark="$(cli_env "$HB" exec -- 'cat "$HOME/.v0_marker"' 2>/dev/null || true)"
b_llm="$(ctl GET /state | jget 'd["llm_calls"]' x)"
b_rec="$(printf '%s' "$b_res" | jget 'd.get("recovery_status","")' _ 2>/dev/null || true)"
if (( bprc == 0 && brrc == 0 )) && [[ "$b_v0_paused" == "PAUSED" && "$b_mark" == *v0persist* && "$b_llm" == "0" && "$b_rec" == "RESUMED_OK" ]]; then
  t_ok
else
  t_fail "bprc=$bprc paused=$b_v0_paused brrc=$brrc mark=$b_mark llm=$b_llm rec=$b_rec"
fi

# ===========================================================================
# Scenario C: real background watchdog loop (busy guard -> true-idle auto-pause)
# ===========================================================================
echo "== Cloud C: background watchdog active-work guard & true-idle auto-pause =="
start_mock wdmock || exit 1
HC="$WORK/home-c"; mkdir -p "$HC"; chmod 700 "$HC"
printf '%s\n' "$MOCK_KEY" | cli_env "$HC" --auth-stdin >/dev/null 2>&1 || { t_fail "wd auth failed"; }

export HOME="$HC" TMPDIR="$WORK/tmp"
export VOIDLINK_HOME="$HC/.config/voidlink"
export VOIDLINK_STATE_DIR="$HC/.local/state/voidlink"
export VOIDLINK_APP_DIR="$REPO_ROOT"
export VOIDLINK_API_BASE="$MOCK_BASE"
export VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1
export LC_ALL=C.UTF-8
export VOIDLINK_WATCHDOG_INTERVAL=5
export VL_UI_ACTIVITY_FILE="$WORK/wd_ui_activity"

# shellcheck source=../lib/core.sh
source "$REPO_ROOT/lib/core.sh"
# shellcheck source=../lib/ui.sh
source "$REPO_ROOT/lib/ui.sh"
# shellcheck source=../lib/persist.sh
source "$REPO_ROOT/lib/persist.sh"
# shellcheck source=../lib/http.sh
source "$REPO_ROOT/lib/http.sh"
# shellcheck source=../lib/auth.sh
source "$REPO_ROOT/lib/auth.sh"
# shellcheck source=../lib/cloud.sh
source "$REPO_ROOT/lib/cloud.sh"
# shellcheck source=../lib/transport.sh
source "$REPO_ROOT/lib/transport.sh"
# shellcheck source=../lib/github.sh
source "$REPO_ROOT/lib/github.sh"
# shellcheck source=../lib/vault.sh
source "$REPO_ROOT/lib/vault.sh"
# shellcheck source=../lib/provision.sh
source "$REPO_ROOT/lib/provision.sh"
# shellcheck source=../lib/lifecycle.sh
source "$REPO_ROOT/lib/lifecycle.sh"
# shellcheck source=../lib/dispatch.sh
source "$REPO_ROOT/lib/dispatch.sh"

vl_init_dirs && vl_ui_init && vl_state_init && vl_auth_load_saved || true
VOIDLINK_NO_PAUSE=1

t_begin "watchdog holds off auto-pause beyond idle threshold while sandbox busy guard is held"
if vl_connect_computer 1 0 1 >/dev/null 2>&1; then
  wd_sid="$VL_SANDBOX_ID"
  # Accelerate threshold to 10s for both sandbox idle & UI idle.
  vl_state_merge '{"idle_pause_seconds":10,"auto_pause_enabled":true}' >/dev/null 2>&1 || true
  vl_touch_ui_activity
  touch -d '90 seconds ago' "$VL_UI_ACTIVITY_FILE" 2>/dev/null || touch -t "$(date -d '90 seconds ago' +%Y%m%d%H%M.%S)" "$VL_UI_ACTIVITY_FILE"
  vl_bridge_req POST /busy '{"key":"cloud-local-test","ttl":120}' >/dev/null 2>&1 || true
  vl_watchdog_start >/dev/null 2>&1 || true
  # Wait 16s so sandbox idle_s >= 10 and at least 2-3 watchdog ticks elapse while busy=true.
  sleep 16
  guarded_st="$(ctl GET /state | "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(d["sandboxes"][sys.argv[1]]["status"])' "$wd_sid")"
  if [[ "$guarded_st" == "RUNNING" ]]; then
    t_ok
  else
    t_fail "sandbox auto-paused during busy guard: status=$guarded_st"
  fi

  t_begin "watchdog auto-pauses on next ticks once busy guard clears & true idle exceeds threshold"
  vl_bridge_req POST /busy '{"key":"cloud-local-test","clear":true}' >/dev/null 2>&1 || true
  touch -d '90 seconds ago' "$VL_UI_ACTIVITY_FILE" 2>/dev/null || true
  final_st="RUNNING"
  for _ in $(seq 1 8); do
    sleep 3
    final_st="$(ctl GET /state | "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(d["sandboxes"][sys.argv[1]]["status"])' "$wd_sid" 2>/dev/null || printf 'ERR')"
    [[ "$final_st" == "PAUSED" ]] && break
  done
  p_reason="$(jq -r '.last_pause_reason // ""' "$VOIDLINK_STATE_DIR/state.json" 2>/dev/null || true)"
  p_conn="$(jq -r '.connection_status // ""' "$VOIDLINK_STATE_DIR/state.json" 2>/dev/null || true)"
  vl_stop_watchdog >/dev/null 2>&1 || true
  if [[ "$final_st" == "PAUSED" && "$p_reason" == "idle_auto_pause" && "$p_conn" == "PAUSED" ]]; then
    t_ok
  else
    t_fail "final=$final_st reason=$p_reason conn=$p_conn"
  fi
else
  t_fail "watchdog scenario connect failed: ${VL_LAST_CONNECT_ERROR:-no error captured} (http=${VL_LAST_HTTP_KIND:-?})"
fi

# ===========================================================================
# Scenario D: WORKER_<n> ingress label with NO exposed_urls.port (production shape)
# The listen port must come from the sandbox WORKER_<n> env var — never from the label.
# ===========================================================================
echo "== Cloud D: worker port resolved from sandbox WORKER_<n> env (no exposed port) =="
start_mock womock VL_MOCK_WORKER_OMIT_PORT=1 VL_MOCK_START_DELAY_POLLS=1 || exit 1
HD="$WORK/home-d"; mkdir -p "$HD"; chmod 700 "$HD"
printf '%s\n' "$MOCK_KEY" | cli_env "$HD" --auth-stdin >/dev/null 2>&1 || { t_fail "D auth failed"; }

t_begin "connect succeeds when WORKER_1 has no exposed_urls.port (env fallback, no TCP/1 bind)"
d_json="$(cli_env "$HD" connect --json 2>"$WORK/conn-d.err")" && drc=0 || drc=$?
d_sid="$(printf '%s' "$d_json" | jget 'd.get("sandbox_id","")' x 2>/dev/null || true)"
d_conn="$(printf '%s' "$d_json" | jget 'd.get("connection_status","")' x 2>/dev/null || true)"
d_wport="$(jq -r '.worker_port // ""' "$HD/.local/state/voidlink/state.json" 2>/dev/null || true)"
d_expect="$(ctl GET /state | "$PY" -c 'import json,sys; d=json.load(sys.stdin); print(list(d["sandboxes"].values())[0]["worker_port"])' 2>/dev/null || true)"
if (( drc == 0 )) && [[ -n "$d_sid" && "$d_conn" == "CONNECTED" && -n "$d_wport" && "$d_wport" == "$d_expect" && "$d_wport" -ge 1024 ]]; then
  t_ok
else
  t_fail "drc=$drc conn=$d_conn wport=$d_wport expect=$d_expect err=$(cat "$WORK/conn-d.err" 2>/dev/null)"
fi

t_begin "exec runs inside the sandbox on the env-resolved worker port"
d_out="$(cli_env "$HD" exec -- 'printf D_ENV_PORT_OK; id -un' 2>/dev/null)" && derc=0 || derc=$?
if (( derc == 0 )) && [[ "$d_out" == *D_ENV_PORT_OK* ]]; then
  t_ok
else
  t_fail "derc=$derc out=$d_out"
fi

printf '\nCLOUD LOCAL SUMMARY: %d passed, %d failed (total: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 ))
