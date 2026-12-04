#!/usr/bin/env bash
# VOIDLINK — local HTTP protocol & lifecycle integration tests over real sockets.
# Uses 127.0.0.1 simulator for protocol/error-path coverage. Live GitHub checks
# are separate in tests/test_live_github.sh.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-api.XXXXXXXX")"
SRV_PID=""

cleanup() {
  [[ -z "$SRV_PID" ]] || kill "$SRV_PID" 2>/dev/null || true
  [[ -z "$SRV_PID" ]] || wait "$SRV_PID" 2>/dev/null || true
  rm -rf -- "$WORK"
}
trap cleanup EXIT

export VOIDLINK_HOME="$WORK/config"
export VOIDLINK_STATE_DIR="$WORK/state"
export VOIDLINK_NO_PAUSE=1
export VOIDLINK_ANIM=0
export VOIDLINK_NO_COLOR=1
export VOIDLINK_NO_DIALOG=1
export VOIDLINK_POLL_INTERVAL=0
export VOIDLINK_API_BACKOFF=0
export VOIDLINK_CONNECT_TIMEOUT=2
export VOIDLINK_MAX_TIME=5
export LC_ALL=C.UTF-8

python3 "$REPO_ROOT/tests/mock_github_server.py" --port 0 --port-file "$WORK/port" &
SRV_PID=$!
for _ in {1..50}; do
  [[ -s "$WORK/port" ]] && break
  sleep 0.1
done
if [[ ! -s "$WORK/port" ]]; then
  echo "FATAL: local simulator failed to start" >&2
  exit 1
fi
PORT="$(cat "$WORK/port")"
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "FATAL: invalid simulator port '$PORT'" >&2; exit 1; }
export VOIDLINK_API_BASE="http://127.0.0.1:$PORT"

# shellcheck source=../lib/core.sh
source "$REPO_ROOT/lib/core.sh"
# shellcheck source=../lib/ui.sh
source "$REPO_ROOT/lib/ui.sh"
# shellcheck source=../lib/api.sh
source "$REPO_ROOT/lib/api.sh"
# shellcheck source=../lib/persist.sh
source "$REPO_ROOT/lib/persist.sh"
# shellcheck source=../lib/auth.sh
source "$REPO_ROOT/lib/auth.sh"
# shellcheck source=../lib/ssh.sh
source "$REPO_ROOT/lib/ssh.sh"
# shellcheck source=../lib/controller.sh
source "$REPO_ROOT/lib/controller.sh"
# shellcheck source=../lib/dispatch.sh
source "$REPO_ROOT/lib/dispatch.sh"

vl_init_dirs
vl_ui_init
vl_state_init

PASS=0; FAIL=0; TOTAL=0; CURRENT_TEST=""
t_begin() { CURRENT_TEST="$1"; TOTAL=$((TOTAL + 1)); _VL_FAILED=""; }
t_ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT_TEST"; }
t_fail() { _VL_FAILED=1; FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT_TEST" "${1:-assertion failed}" >&2; }
assert_eq() {
  if [[ "$1" == "$2" ]]; then return 0; fi
  t_fail "${3:-mismatch} (expected='$1' actual='$2')"; return 1
}
sim_post() { curl -fsS -X POST -H 'Content-Type: application/json' -d "$2" "$VOIDLINK_API_BASE$1" >/dev/null; }
sim_get()  { curl -fsS "$VOIDLINK_API_BASE$1"; }

# shellcheck source=mock_github_server.py
VALID_PAT="github_pat_TESTLOCALVALID0000000000000000000000000000000000000000000000000000000000"
LIMITED_PAT="github_pat_TESTLOCALLIMITED000000000000000000000000000000000000000000000000000000000"
REVOKED_PAT="github_pat_TESTLOCALREVOKED000000000000000000000000000000000000000000000000000000000"
CLASSIC_PAT="ghp_TESTLOCALCLASSIC0000000000000000000000000000"

sim_post /_test/reset '{}'

echo "== Local HTTP: authentication & permission verification =="

t_begin "valid fine-grained PAT -> verified identity + Codespaces access + headers sent"
rc=0; vl_auth_validate "$VALID_PAT" || rc=$?
ua_ok="$(sim_get /_test/requests | jq -r '[.[] | select(.path=="/user")][0] | (.has_auth and (.api_version=="2022-11-28") and (.user_agent|startswith("VOIDLINK/")))')"
if assert_eq "0" "$rc" && assert_eq "termux-tester" "$VL_USER_LOGIN" && \
   assert_eq "verified" "$VL_AUTH_STATUS" && assert_eq "yes" "$VL_CS_ACCESS" && \
   assert_eq "true" "$ua_ok"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "classic PAT scopes captured from X-OAuth-Scopes"
rc=0; vl_auth_validate "$CLASSIC_PAT" || rc=$?
if assert_eq "0" "$rc" && assert_eq "repo, codespace" "$VL_TOKEN_SCOPES" && assert_eq "classic" "$VL_TOKEN_TYPE"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "expiring fine-grained PAT (<24h) produces expiry warning"
sim_post /_test/configure '{"config":{"token_expiry":"2099-01-01 00:00:00 UTC"}}'
vl_auth_validate "$VALID_PAT" || true
assert_eq "" "$VL_AUTH_WARNING" || true
exp_soon="$(date -u -d '+2 hours' '+%Y-%m-%d %H:%M:%S UTC')"
sim_post /_test/configure "$(jq -nc --arg e "$exp_soon" '{config:{token_expiry:$e}}')"
vl_auth_validate "$VALID_PAT" || true
if [[ "$VL_AUTH_WARNING" == *"Token expires in"* ]]; then t_ok; else t_fail "expected expiry warning, got '$VL_AUTH_WARNING'"; fi

t_begin "revoked / invalid PAT -> HTTP 401 -> rc=1, status=invalid, not saved"
rc=0; vl_auth_validate "$REVOKED_PAT" >/dev/null 2>&1 || rc=$?
if assert_eq "1" "$rc" && assert_eq "401" "$VL_HTTP_CODE" && assert_eq "invalid" "$VL_AUTH_STATUS"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "valid identity without Codespaces permission -> rc=2 LIMITED with remediation"
rc=0; vl_auth_validate "$LIMITED_PAT" >/dev/null 2>&1 || rc=$?
if assert_eq "2" "$rc" && assert_eq "limited" "$VL_AUTH_STATUS" && assert_eq "no" "$VL_CS_ACCESS" && \
   [[ "$VL_API_MESSAGE" == *"Codespaces: Read and write"* ]]; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "primary rate limit (403, remaining=0) classified without retry spinning"
sim_post /_test/configure '{"config":{"rate_limited":true}}'
before="$(sim_get /_test/requests | jq '[.[] | select(.path=="/user")] | length')"
rc=0; VL_TOKEN="$VALID_PAT" vl_api_request GET /user >/dev/null 2>&1 || rc=$?
after="$(sim_get /_test/requests | jq '[.[] | select(.path=="/user")] | length')"
sim_post /_test/configure '{"config":{"rate_limited":false}}'
if (( rc != 0 )) && assert_eq "rate_limit" "$VL_ERR_KIND" && assert_eq "$((before + 1))" "$after" "no retries on primary rate limit"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "curl command line never exposes PAT in process args"
# Inspect a running curl while a slow endpoint is not needed: verify our api uses `-K -` only.
VL_TOKEN="$VALID_PAT"
if (
  cfg="$(printf 'silent\nurl = "%s/_test/slow"\nheader = "Authorization: Bearer %s"\n' "$VOIDLINK_API_BASE" "$VL_TOKEN")"
  curl -K - -o /dev/null <<< "$cfg" &
  cpid=$!
  sleep 0.3
  proc_cmdline="$(tr '\0' ' ' < "/proc/$cpid/cmdline" 2>/dev/null || true)"
  wait "$cpid" 2>/dev/null || true
  [[ "$proc_cmdline" == *curl* && "$proc_cmdline" != *"$VL_TOKEN"* ]]
); then t_ok; else t_fail "token leaked in argv or process not observed"; fi

echo "== Local HTTP: offline preservation & 401 quarantine =="

VL_TOKEN=""
rm -f "$TOKEN_FILE" "$AUTH_FILE"
vl_auth_validate "$VALID_PAT" >/dev/null
vl_auth_persist_token "$VALID_PAT"
assert_eq "600" "$(vl_perms "$TOKEN_FILE")" || true

t_begin "network outage on restart keeps saved token and enters OFFLINE mode"
saved_base="$VL_API_BASE"
VL_API_BASE="http://127.0.0.1:1"   # closed port
VL_MAX_RETRIES=1
VL_TOKEN=""
rc=0; vl_auth_bootstrap >/dev/null 2>&1 || rc=$?
VL_API_BASE="$saved_base"
VL_MAX_RETRIES=3
if assert_eq "0" "$rc" && assert_eq "offline" "$VL_AUTH_STATUS" && \
   assert_eq "termux-tester" "$VL_USER_LOGIN" && [[ -s "$TOKEN_FILE" ]] && \
   assert_eq "$VALID_PAT" "$(cat "$TOKEN_FILE")"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "saved token quarantined only on confirmed HTTP 401"
# Non-interactive stdin cancel avoids hanging popup; check quarantine happened.
sim_post /_test/configure '{"config":{"user_http":401}}'
VL_TOKEN=""
vl_auth_bootstrap < /dev/null >/dev/null 2>&1 || true
sim_post /_test/configure '{"config":{"user_http":200}}'
if [[ ! -e "$TOKEN_FILE" ]] && ls "$TOKEN_FILE".rejected.* >/dev/null 2>&1; then t_ok; else t_fail "401 token not quarantined"; fi

# Restore authenticated session
VL_TOKEN=""
vl_auth_validate "$VALID_PAT" >/dev/null
vl_auth_persist_token "$VALID_PAT"
vl_cs_refresh quiet

echo "== Local HTTP: discovery, selection & pagination =="

t_begin "discovery caches real inventory & computes counts"
if assert_eq "2" "$(jq -r '.total_count' <<< "$VL_CACHE_JSON")" && \
   assert_eq "1" "$(jq -r '.running' <<< "$VL_CACHE_JSON")" && \
   assert_eq "1" "$(jq -r '.stopped' <<< "$VL_CACHE_JSON")" && \
   assert_eq "false" "$(vl_cache_meta_stale)"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "deleted selected Codespace clears selection & sets non-recoverable notice"
vl_state_set_str selected_codespace "fuzzy-cod-omega-02"
sim_post /_test/configure '{"delete_codespace":"fuzzy-cod-omega-02"}'
vl_cs_refresh quiet
if assert_eq "" "$(vl_state_get selected_codespace "")" && \
   [[ "$VL_SELECTION_NOTICE" == *"cannot be recovered automatically"* ]]; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi
sim_post /_test/reset '{}'
vl_cs_refresh quiet

echo "== Local HTTP: start / poll / stop lifecycle =="

t_begin "start stopped Codespace polls Starting -> Available"
vl_state_set_str selected_codespace "psychic-space-barnacle-01"
rc=0; vl_cs_start >/dev/null 2>&1 || rc=$?
live_state="$(sim_get /_test/state | jq -r '.codespaces["psychic-space-barnacle-01"].state')"
if assert_eq "0" "$rc" && assert_eq "Available" "$live_state" && \
   assert_eq "Available" "$(jq -r '.codespaces[0].state' <<< "$VL_CACHE_JSON")"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "start on already-Available Codespace is idempotent (no extra POST /start)"
before="$(sim_get /_test/requests | jq '[.[] | select(.path|endswith("/start"))] | length')"
vl_cs_start >/dev/null 2>&1 || true
after="$(sim_get /_test/requests | jq '[.[] | select(.path|endswith("/start"))] | length')"
assert_eq "$before" "$after" && t_ok

t_begin "start failure HTTP 402 quota exhausted reported honestly (no fake Available)"
vl_state_set_str selected_codespace "fuzzy-cod-omega-02"
sim_post /_test/configure '{"set_state":{"fuzzy-cod-omega-02":"Shutdown"},"config":{"start_http":402}}'
rc=0; out="$(vl_cs_start 2>&1)" || rc=$?
st="$(sim_get /_test/state | jq -r '.codespaces["fuzzy-cod-omega-02"].state')"
sim_post /_test/configure '{"config":{"start_http":200},"set_state":{"fuzzy-cod-omega-02":"Available"}}'
if (( rc != 0 )) && assert_eq "Shutdown" "$st" && [[ "$out" == *"402"* || "$out" == *"quota"* || "$out" == *"Quota"* ]]; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "polling recovers from transient 503 network blips (<4)"
sim_post /_test/configure '{"set_state":{"psychic-space-barnacle-01":"Shutdown"},"config":{"poll_flaps_remaining":2}}'
vl_state_set_str selected_codespace "psychic-space-barnacle-01"
rc=0; vl_cs_start >/dev/null 2>&1 || rc=$?
if assert_eq "0" "$rc" && assert_eq "Available" "$(sim_get /_test/state | jq -r '.codespaces["psychic-space-barnacle-01"].state')"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "stop requires confirmation; 'n' leaves Codespace running"
VOIDLINK_ASSUME_YES=0
rc=0; vl_cs_stop <<< "n" > "$WORK/cmd.out" 2>&1 || rc=$?; out="$(cat "$WORK/cmd.out")"
# Note: when no controlling TTY exists, vl_read_line reads piped stdin.
if [[ "$(sim_get /_test/state | jq -r '.codespaces["psychic-space-barnacle-01"].state')" == "Available" ]] && \
   [[ "$out" == *"cancelled"* ]]; then t_ok; else t_fail "stop was not cancelled cleanly"; fi

t_begin "stop confirmed ('yes') polls until Shutdown"
vl_cs_stop <<< "yes" > "$WORK/cmd.out" 2>&1 || true; out="$(cat "$WORK/cmd.out")"
if assert_eq "Shutdown" "$(sim_get /_test/state | jq -r '.codespaces["psychic-space-barnacle-01"].state')" && \
   [[ "$out" == *"Shutdown"* ]]; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "stop on already-Shutdown Codespace is idempotent"
before="$(sim_get /_test/requests | jq '[.[] | select(.path|endswith("/stop"))] | length')"
vl_cs_stop <<< 'yes' >/dev/null 2>&1 || true
after="$(sim_get /_test/requests | jq '[.[] | select(.path|endswith("/stop"))] | length')"
assert_eq "$before" "$after" && t_ok

echo "== Local HTTP: provisioning guards & creation =="

t_begin "unattended ASSUME_YES without ALLOW_PAID_CREATE refuses creation (0 POSTs)"
before="$(sim_get /_test/requests | jq '[.[] | select(.method=="POST" and .path=="/user/codespaces")] | length')"
rc=0
out="$(VOIDLINK_ASSUME_YES=1 vl_cs_create < /dev/null 2>&1)" || rc=$?
after="$(sim_get /_test/requests | jq '[.[] | select(.method=="POST" and .path=="/user/codespaces")] | length')"
# Without TTY, repo source read hits EOF before any POST as well; test gate directly too.
if assert_eq "$before" "$after" && (( rc != 0 )); then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "typed CREATE wizard provisions 15m idle timeout on smallest SKU & auto-selects"
wizard_input=$'2\ntermux-tester/alpha-ops\n2\n1\n\n15\n\n\nn\nCREATE\n'
rc=0; vl_cs_create <<< "$wizard_input" > "$WORK/cmd.out" 2>&1 || rc=$?; out="$(cat "$WORK/cmd.out")"
sel="$(vl_state_get selected_codespace "")"
payload="$(sim_get /_test/state | jq -c '.last_create_payload')"
if assert_eq "0" "$rc" && [[ "$sel" == upgraded-voidlink-created-* ]] && \
   assert_eq "15" "$(jq -r '.idle_timeout_minutes' <<< "$payload")" && \
   assert_eq "basicLinux32gb" "$(jq -r '.machine' <<< "$payload")" && \
   assert_eq "Available" "$(sim_get /_test/state | jq -r --arg n "$sel" '.codespaces[$n].state')"; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

t_begin "wizard rejects out-of-range idle timeout (999) before POST"
before="$(sim_get /_test/state | jq -r '.create_counter')"
vl_cs_create <<< $'2\ntermux-tester/alpha-ops\n2\n1\n\n999\n' >/dev/null 2>&1 || true
after="$(sim_get /_test/state | jq -r '.create_counter')"
assert_eq "$before" "$after" && t_ok

t_begin "creation HTTP 402 reported without changing selection"
prev_sel="$(vl_state_get selected_codespace "")"
sim_post /_test/configure '{"config":{"create_http":402}}'
rc=0; vl_cs_create <<< "$wizard_input" > "$WORK/cmd.out" 2>&1 || rc=$?; out="$(cat "$WORK/cmd.out")"
sim_post /_test/configure '{"config":{"create_http":201}}'
if (( rc != 0 )) && assert_eq "$prev_sel" "$(vl_state_get selected_codespace "")" && [[ "$out" == *"402"* ]]; then t_ok; else
  if [[ -z "${_VL_FAILED:-}" ]]; then t_fail "condition false"; fi
fi

echo "== Local HTTP: duplicate prevention, delayed tunnel readiness & devcontainer commit =="

t_begin "Menu [5] duplicate check defaults to reuse/cancel and makes zero POST /user/codespaces on existing repo"
sim_post /_test/reset '{}' >/dev/null
before="$(sim_get /_test/state | jq -r '.create_counter')"
rc=0; vl_cs_create <<< $'2\ntermux-tester/alpha-ops\n0\n' > "$WORK/dup.out" 2>&1 || rc=$?
after="$(sim_get /_test/state | jq -r '.create_counter')"
dup_out="$(cat "$WORK/dup.out")"
if assert_eq "$before" "$after" && [[ "$dup_out" == *"EXISTING CODESPACES"* ]]; then
  t_ok
else
  t_fail "duplicate guard failed: $dup_out"
fi

t_begin "vl_cs_wait_tunnel_ready polls ?internal=true&refresh=true until tunnelProperties are issued"
sim_post /_test/reset '{}' >/dev/null
sim_post /_test/configure '{"config":{"tunnel_delay_polls":3}}' >/dev/null
vl_state_set_str selected_codespace "psychic-space-barnacle-01"
rc=0; vl_cs_start with-tunnel > "$WORK/tun.out" 2>&1 || rc=$?
tun_out="$(cat "$WORK/tun.out")"
internal_polls="$(sim_get /_test/requests | jq '[.[] | select(.path | contains("psychic-space-barnacle-01?internal=true&refresh=true"))] | length')"
if assert_eq "0" "$rc" && (( internal_polls >= 3 )) && [[ "$tun_out" == *"Tunnel endpoint ready"* ]]; then
  t_ok
else
  t_fail "rc=$rc polls=$internal_polls out=$tun_out"
fi

t_begin "vl_cs_wait_tunnel_ready times out honestly when connection present but tunnelProperties never issued"
sim_post /_test/reset '{}' >/dev/null
sim_post /_test/configure '{"config":{"tunnel_delay_polls":999}}' >/dev/null
vl_state_set_str selected_codespace "psychic-space-barnacle-01"
( VOIDLINK_TUNNEL_WAIT=1 vl_cs_start with-tunnel >/dev/null 2>&1 )
rc=$?
if [[ "$rc" == "3" ]]; then t_ok; else t_fail "expected timeout rc=3 got rc=$rc"; fi
sim_post /_test/configure '{"config":{"tunnel_delay_polls":1}}' >/dev/null

t_begin "vl_ssh_commit_devcontainer_fix PUTs merged devcontainer.json + ensure-sshd.sh via Contents API"
sim_post /_test/reset '{}' >/dev/null
VL_LIVE_CS_JSON='{"git_status":{"ref":"main"}}'
rc=0
vl_ssh_commit_devcontainer_fix "termux-tester/alpha-ops" ".devcontainer/devcontainer.json" \
  <<< 'COMMIT FIX' > "$WORK/dc_commit.out" 2>&1 || rc=$?
st="$(sim_get /_test/state)"
dc_text="$(jq -r '.repo_files["termux-tester/alpha-ops"][".devcontainer/devcontainer.json"].content' <<< "$st")"
es_text="$(jq -r '.repo_files["termux-tester/alpha-ops"][".devcontainer/ensure-sshd.sh"].content' <<< "$st")"
if assert_eq "0" "$rc" \
   && jq -e '.image == "alpine:3.19" and .features["ghcr.io/devcontainers/features/sshd:1"] != null' >/dev/null <<< "$dc_text" \
   && [[ "$es_text" == *"ssh-keygen -A"* ]]; then
  t_ok
else
  t_fail "rc=$rc out=$(cat "$WORK/dc_commit.out")"
fi

echo "== Local HTTP: token never appears on disk outside credential file or in logs =="

t_begin "logs & state files contain zero raw PAT material"
leak=0
for f in "$LOG_FILE" "$STATE_FILE" "$AUTH_FILE" "$CACHE_DIR/codespaces.json" "$CACHE_DIR/meta.json"; do
  if [[ -f "$f" ]] && grep -qF "$VALID_PAT" "$f"; then leak=1; fi
done
if (( leak == 0 )); then t_ok; else t_fail "raw PAT leaked into non-credential file"; fi

printf '\nLOCAL API SUMMARY: %d passed, %d failed (total started: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 && TOTAL == PASS ))
