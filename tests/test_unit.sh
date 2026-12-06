#!/usr/bin/env bash
# VOIDLINK v3 — isolated unit tests (zero external network calls).
# Globals below intentionally configure state read by sourced lib/*.sh functions.
# shellcheck disable=SC2034
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-unit.XXXXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

export HOME="$WORK/home"
export VOIDLINK_HOME="$WORK/config"
export VOIDLINK_STATE_DIR="$WORK/state"
export VOIDLINK_NO_PAUSE=1
export VOIDLINK_ANIM=0
export VOIDLINK_NO_DIALOG=1
export LC_ALL=C.UTF-8
mkdir -p "$HOME"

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

PASS=0 FAIL=0 TOTAL=0 CURRENT_TEST=""

t_begin() { CURRENT_TEST="$1"; TOTAL=$((TOTAL + 1)); }
t_ok()    { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT_TEST"; }
t_fail()  { FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT_TEST" "${1:-assertion failed}" >&2; }

assert_eq() {
  local expected="$1" actual="$2" msg="${3:-values differ}"
  if [[ "$expected" == "$actual" ]]; then return 0; fi
  t_fail "$msg (expected='$expected' actual='$actual')"
  return 1
}

vl_init_dirs || { echo "init dirs failed" >&2; exit 1; }
vl_ui_init
vl_state_init

echo "== Unit 1: input normalization, injection safety & dispatch guards =="

check_norm() {
  local raw="$1" want_rc="$2" want_cmd="${3-}"
  t_begin "normalize $(printf '%q' "$raw") -> rc=$want_rc cmd='${want_cmd}'"
  local rc=0
  vl_normalize_command "$raw" || rc=$?
  if assert_eq "$want_rc" "$rc" "return code" && assert_eq "$want_cmd" "$VL_NORM_CMD" "normalized command"; then
    t_ok
  fi
}

check_norm "1" 0 "1"
check_norm "01" 0 "1"
check_norm "  02  " 0 "2"
check_norm $'3\r' 0 "3"
check_norm $'\t04\r\n' 0 "4"
check_norm $'\033[200~05\033[201~' 0 "5"
check_norm $'\033[?2004h06\033[?2004l' 0 "6"
check_norm $'\033[1;31m07\033[0m' 0 "7"
check_norm "08" 0 "8"
check_norm "09" 0 "9"
check_norm "010" 0 "10"
check_norm "11" 0 "11"
check_norm "12" 0 "12"
check_norm "0" 0 "12"
check_norm "00" 0 "12"
check_norm "terminal" 0 "2"
check_norm "VAULT" 0 "6"
check_norm "kali" 0 "7"
check_norm "r" 0 "refresh"
check_norm "?" 0 "help"
check_norm "logout" 0 "logout"
check_norm "" 2 ""
check_norm "   " 2 ""
check_norm "13" 1 ""
check_norm "-1" 1 ""
check_norm "99999" 1 ""
check_norm '1;id' 1 ""
check_norm '$(id)' 1 ""
check_norm 'x[$(id)]' 1 ""
check_norm $'\033]0;pwn\0072' 0 "2"

t_begin "vl_dispatch rejects associative-subscript injection without executing code"
canary="$WORK/PWNED_CANARY"
rc=0
vl_dispatch 'x[$(touch '"$canary"')]' >/dev/null 2>&1 || rc=$?
if (( rc == 64 )) && [[ ! -e "$canary" ]]; then t_ok; else t_fail "rc=$rc canary_exists=$([[ -e "$canary" ]] && echo 1 || echo 0)"; fi

t_begin "vl_dispatch rejects out-of-range numeric keys (0, 13, 99) with rc=64"
bad=0
for k in 0 13 99; do
  rc=0; vl_dispatch "$k" >/dev/null 2>&1 || rc=$?
  (( rc == 64 )) || bad=1
done
if (( bad == 0 )); then t_ok; else t_fail "non-64 rc"; fi

echo "== Unit 2b: OpenHands worker port discovery =="

t_begin "vl_port_valid accepts real listen ports and rejects privileged/invalid ones"
bad=0
for p in 1 22 1023 0 65536 99999 abc "" 12x; do
  vl_port_valid "$p" && bad=1
done
for p in 1024 12000 18773 65535; do
  vl_port_valid "$p" || bad=1
done
if (( bad == 0 )); then t_ok; else t_fail "vl_port_valid misclassified a port"; fi

t_begin "production shape: WORKER_1 -> exposed_urls.port 12000 (label is not a port)"
VL_RUNTIME_URL="" VL_WORKER_URL="" VL_WORKER_PORT="" VL_WORKER_NAME="" VL_WORKER_CANDIDATES=""
worker_urls='[{"name":"AGENT_SERVER","url":"https://agent.example","port":60000},{"name":"WORKER_1","url":"https://work-1.example/","port":12000},{"name":"WORKER_2","url":"https://work-2.example/","port":12001}]'
vl_cloud_parse_urls "$worker_urls" ""
if [[ "$VL_WORKER_URL" == "https://work-1.example" && "$VL_WORKER_PORT" == "12000" && "$VL_WORKER_NAME" == "WORKER_1" ]]; then
  t_ok
else
  t_fail "url=$VL_WORKER_URL port=$VL_WORKER_PORT name=$VL_WORKER_NAME"
fi

t_begin "exposed_urls.port=1 never becomes a bind port; resolution defers to sandbox env"
VL_RUNTIME_URL="" VL_WORKER_URL="" VL_WORKER_PORT="" VL_WORKER_NAME="" VL_WORKER_CANDIDATES=""
worker_urls='[{"name":"WORKER_1","url":"https://worker.example","port":1}]'
vl_cloud_parse_urls "$worker_urls" ""
if [[ "$VL_WORKER_URL" == "https://worker.example" && "$VL_WORKER_NAME" == "WORKER_1" && -z "$VL_WORKER_PORT" ]] \
  && [[ "$VL_WORKER_CANDIDATES" == *"WORKER_1|https://worker.example|"* ]]; then
  t_ok
else
  t_fail "url=$VL_WORKER_URL port=$VL_WORKER_PORT name=$VL_WORKER_NAME cand=$VL_WORKER_CANDIDATES"
fi

t_begin "missing exposed_urls.port keeps port empty (no 18773 guess, no label parse)"
VL_RUNTIME_URL="" VL_WORKER_URL="" VL_WORKER_PORT="" VL_WORKER_NAME="" VL_WORKER_CANDIDATES=""
worker_urls='[{"name":"WORKER_1","url":"https://worker.example"}]'
vl_cloud_parse_urls "$worker_urls" ""
if [[ "$VL_WORKER_URL" == "https://worker.example" && -z "$VL_WORKER_PORT" ]]; then t_ok; else t_fail "url=$VL_WORKER_URL port=$VL_WORKER_PORT"; fi

t_begin "preferred worker port is selected from multiple exposed workers"
VL_RUNTIME_URL="" VL_WORKER_URL="" VL_WORKER_PORT="" VL_WORKER_NAME="" VL_WORKER_CANDIDATES=""
worker_urls='[{"name":"WORKER_19001","url":"https://worker-a.example","port":19001},{"name":"WORKER_18773","url":"https://worker-b.example","port":18773}]'
vl_cloud_parse_urls "$worker_urls" "18773"
if [[ "$VL_WORKER_URL" == "https://worker-b.example" && "$VL_WORKER_PORT" == "18773" ]]; then
  t_ok
else
  t_fail "url=$VL_WORKER_URL port=$VL_WORKER_PORT"
fi

t_begin "vl_worker_resolve_port trusts override > exposed_urls.port and rejects privileged values"
VL_RT_STDOUT=""
r1="$(VOIDLINK_WORKER_PORT=13000 vl_worker_resolve_port WORKER_1 12000)"
r2="$(VOIDLINK_WORKER_PORT=22 vl_worker_resolve_port WORKER_1 12000)"
r3="$(VOIDLINK_WORKER_PORT=22 vl_worker_resolve_port WORKER_1 1)"
if [[ "$r1" == "13000" && "$r2" == "12000" && -z "$r3" ]]; then t_ok; else t_fail "r1=$r1 r2=$r2 r3=$r3"; fi

echo "== Unit 2: redaction, key sanitization, URL allowlist & numeric helpers =="

t_begin "vl_redact strips OpenHands key, session key, bridge token, vault & AWS secrets"
VL_OH_KEY="sk-oh-SECRETKEY1234567890"
VL_SESSION_KEY="sess_SUPERSECRET987654321"
VL_BRIDGE_TOKEN="bridge_abcdef0123456789abcdef"
VL_VAULT_PASSWORD="vault-pass-xyz-999"
AWS_SECRET_ACCESS_KEY="aws-secret-abcdefgh123"
leak="key=$VL_OH_KEY sk=$VL_SESSION_KEY bt=$VL_BRIDGE_TOKEN pw=$VL_VAULT_PASSWORD aws=$AWS_SECRET_ACCESS_KEY"
red="$(vl_redact "$leak")"
if [[ "$red" != *SECRETKEY* && "$red" != *SUPERSECRET* && "$red" != *abcdef01* && "$red" != *xyz-999* && "$red" != *aws-secret* ]] \
  && [[ "$red" == *"[REDACTED]"* ]]; then t_ok; else t_fail "$red"; fi
VL_OH_KEY="" VL_SESSION_KEY="" VL_BRIDGE_TOKEN="" VL_VAULT_PASSWORD="" AWS_SECRET_ACCESS_KEY=""

t_begin "vl_sanitize_key trims CR/LF/quotes/whitespace; rejects short or whitespace-embedded keys"
k1="$(vl_sanitize_key $'  "sk-oh-abcdef123456789"\r\n')" || k1=""
rc_short=0; vl_sanitize_key "short" >/dev/null 2>&1 || rc_short=$?
rc_ws=0; vl_sanitize_key "sk-oh-has space-123456" >/dev/null 2>&1 || rc_ws=$?
if [[ "$k1" == "sk-oh-abcdef123456789" ]] && (( rc_short != 0 && rc_ws != 0 )); then t_ok; else t_fail "k1=$k1"; fi

t_begin "vl_key_fingerprint never exposes middle/full key material"
fp="$(vl_key_fingerprint "sk-oh-abcdef1234567890zzzz")"
if [[ "$fp" != *"cdef123456"* && ${#fp} -le 24 ]]; then t_ok; else t_fail "$fp"; fi

t_begin "vl_http_url_allowed permits https/wss & loopback; blocks plain remote http & file://"
ok=1
vl_http_url_allowed "https://app.all-hands.dev/api/v1/sandboxes" || ok=0
vl_http_url_allowed "wss://runtime.example/ws/pty?id=x" || ok=0
vl_http_url_allowed "http://127.0.0.1:18080/api" || ok=0
vl_http_url_allowed "http://evil.example/api" && ok=0
vl_http_url_allowed "file:///etc/passwd" && ok=0
vl_http_url_allowed "ftp://example.com/x" && ok=0
if (( ok == 1 )); then t_ok; else t_fail "allowlist mismatch"; fi

t_begin "vl_is_uint / vl_to_uint / vl_fmt_duration handle octal, overflow & negatives safely"
u_ok=1
vl_is_uint "007" || u_ok=0
vl_is_uint "-5" && u_ok=0
vl_is_uint "3.5" && u_ok=0
[[ "$(vl_to_uint "008")" == "8" ]] || u_ok=0
vl_to_uint "99999999999999999999" >/dev/null 2>&1 && u_ok=0
[[ "$(vl_fmt_duration 0)" == "0s" || -n "$(vl_fmt_duration 0)" ]] || u_ok=0
[[ "$(vl_fmt_duration 7200)" == *"2h"* ]] || u_ok=0
if (( u_ok == 1 )); then t_ok; else t_fail "numeric helper mismatch"; fi

t_begin "vl_base64_encode emits single-line base64 with no wrapping (Basic auth safe)"
b64="$(printf 'voidlink:%s' "$(printf 'a%.0s' {1..96})" | vl_base64_encode)"
if [[ "$(wc -l <<< "$b64" | tr -d ' ')" == "1" && "$(printf '%s' "$b64" | base64 -d 2>/dev/null | wc -c | tr -d ' ')" == "105" ]]; then
  t_ok
else
  t_fail "wrapped or truncated base64"
fi

echo "== Unit 3: persistence schema, secret stripping & telemetry staleness =="

t_begin "state.json is schema 3, mode 0600, and never persists session_api_key/token on merge"
vl_state_merge '{"sandbox_id":"sbx-test","session_api_key":"LEAK_ME","token":"LEAK_ME2","bridge_token":"LEAK_ME3"}'
mode="$(vl_perms "$STATE_FILE")"
if [[ "$mode" == "600" ]] && jq -e '.schema_version == 3 and .sandbox_id == "sbx-test"' "$STATE_FILE" >/dev/null \
  && ! grep -qE 'LEAK_ME|session_api_key' "$STATE_FILE"; then
  t_ok
else
  t_fail "mode=$mode state=$(cat "$STATE_FILE")"
fi

t_begin "vl_state_set_str session_api_key is also stripped defensively"
vl_state_set_str session_api_key "LEAK_VIA_SET" >/dev/null 2>&1 || true
if ! grep -q 'LEAK_VIA_SET' "$STATE_FILE"; then t_ok; else t_fail "leaked via set_str"; fi

t_begin "telemetry cache strips secrets, preserves metrics/home/ssh_port, tracks age & staleness"
vl_telem_save '{"uid":1000,"root_mode":"sudo","home":"/home/openhands","ssh_enabled":true,"ssh_port":2222,"cpu_pct":12.5,"mem_pct":44.1,"disk_pct":8.2,"session_api_key":"NOPE","token":"NOPE2"}' "key1" "sbx-test"
tval="$(vl_telem_get home "")"
sport="$(vl_telem_get ssh_port 0)"
age="$(vl_telem_age)"
if [[ "$tval" == "/home/openhands" && "$sport" == "2222" ]] && (( age >= 0 && age <= 2 )) \
  && ! grep -q 'NOPE' "$CACHE_DIR/telemetry.json"; then
  t_ok
else
  t_fail "home=$tval ssh_port=$sport age=$age"
fi

t_begin "vl_telem_mark_stale marks cached telemetry stale without inventing live metrics"
vl_telem_mark_stale "unit test"
if [[ "$(jq -r '.stale' "$CACHE_DIR/telemetry_meta.json")" == "true" ]]; then t_ok; else t_fail "stale flag not set"; fi

echo "== Unit 4: TUI width invariants (no line overflow on narrow phone screens) =="

t_begin "vl_meter_bar clamps 0..100, renders exact visible width, handles null/NaN"
m_ok=1
for pct in 0 50 100 150 -5 "-" "null"; do
  bar="$(vl_meter_bar "$pct" 12)"
  [[ "$(vl_visible_len "$bar")" == "12" ]] || { m_ok=0; break; }
done
if (( m_ok == 1 )); then t_ok; else t_fail "meter width mismatch for pct=$pct"; fi

t_begin "vl_pad_text & vl_truncate respect CJK/ANSI visible widths at 20..120 cols"
w_ok=1
for w in 20 32 44 60 80 120; do
  s="$(vl_pad_text "${C_CRIMSON}[01]${C_PANEL} 日本語テストコンピューター" "$w")"
  [[ "$(vl_visible_len "$s")" == "$w" ]] || { w_ok=0; break; }
  tr="$(vl_truncate "abcdefghijklmnopqrstuvwxyz0123456789" 10)"
  [[ "$(vl_visible_len "$tr")" == "10" ]] || { w_ok=0; break; }
done
if (( w_ok == 1 )); then t_ok; else t_fail "width=$w got=$(vl_visible_len "$s")"; fi

t_begin "all dashboard cards capture within exact width at 44, 60, 80, 120 columns"
card_ok=1
for cols in 44 60 80 120; do
  w=$(( cols - 1 ))   # 1-col left margin + box width VL_W == terminal columns
  VL_W="$w"
  for fn in vl_render_connection_panel vl_render_header_panel vl_render_metrics_panel vl_render_terminals_panel vl_render_identity_panel vl_render_persistence_panel vl_render_lifecycle_panel vl_render_short_screen_hud vl_render_menu_grid; do
    cap="$(vl_capture_at_width "$w" "$fn")"
    while IFS= read -r ln; do
      vl_len="$(vl_visible_len "$ln")"
      if (( vl_len > cols )); then card_ok=0; t_fail "$fn at $cols cols overflowed ($vl_len > $cols): $ln"; break 2; fi
    done <<< "$cap"
  done
done
if (( card_ok == 1 )); then t_ok; fi

echo "== Unit 5: WebSocket transport detection & lifecycle no-replace guard =="

t_begin "vl_ws_transport: node>=22 first, then websocat, then python3; node<22 rejected"
mkdir -p "$WORK/fakebin"
VOIDLINK_TEST_WS_TRANSPORT=""
cat > "$WORK/fakebin/websocat" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod 755 "$WORK/fakebin/websocat"
ws1="$(PATH="$WORK/fakebin" vl_ws_transport 2>/dev/null || true)"
cat > "$WORK/fakebin/node" <<'EOF'
#!/bin/bash
echo 21
EOF
chmod 755 "$WORK/fakebin/node"
ws2="$(PATH="$WORK/fakebin" vl_ws_transport 2>/dev/null || true)"
sed -i 's/echo 21/echo 22/' "$WORK/fakebin/node"
ws3="$(PATH="$WORK/fakebin" vl_ws_transport 2>/dev/null || true)"
rm -f "$WORK/fakebin/node" "$WORK/fakebin/websocat"
cat > "$WORK/fakebin/python3" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod 755 "$WORK/fakebin/python3"
ws4="$(PATH="$WORK/fakebin" vl_ws_transport 2>/dev/null || true)"
if [[ "$ws1" == "websocat" && "$ws2" == "websocat" && "$ws3" == "node" && "$ws4" == "python" ]]; then
  t_ok
else
  t_fail "websocat_only=$ws1 node21=$ws2 node22=$ws3 python_only=$ws4"
fi

t_begin "websocat argv carries --basic-auth as PLAIN user:token (never the base64 blob, never WEBSOCAT_BASIC_AUTH)"
VL_BRIDGE_TOKEN="unit-token-abc"
VL_BRIDGE_BASIC="$(printf 'voidlink:%s' "$VL_BRIDGE_TOKEN" | vl_base64_encode)"
VL_BRIDGE_AUTH_PLAIN="voidlink:$VL_BRIDGE_TOKEN"
VL_WS_WEBSOCAT_PING=0
argv_out="$(VOIDLINK_TEST_WS_TRANSPORT=websocat vl_ws_client_argv 'wss://example.invalid/ws/pty' | tr '\0' '\n')"
basic_val="$(grep -A1 -x -- '--basic-auth' <<< "$argv_out" | tail -1)"
if [[ "$argv_out" == *"--basic-auth"* ]] \
   && [[ "$basic_val" == "voidlink:unit-token-abc" ]] \
   && [[ "$argv_out" != *"$VL_BRIDGE_BASIC"* ]] \
   && [[ "$argv_out" != *"WEBSOCAT_BASIC_AUTH"* ]]; then
  t_ok
else
  t_fail "argv=$(printf '%q ' $argv_out)"
fi

t_begin "websocat argv adds --autoreconnect-delay-millis when the client advertises it"
VL_WS_WEBSOCAT_RECONNECT=1
VL_WS_WEBSOCAT_PING=0
rc_argv="$(VOIDLINK_TEST_WS_TRANSPORT=websocat vl_ws_client_argv 'wss://example.invalid/ws/pty' | tr '\0' '\n')"
VL_WS_WEBSOCAT_RECONNECT=0
old_argv="$(VOIDLINK_TEST_WS_TRANSPORT=websocat vl_ws_client_argv 'wss://example.invalid/ws/pty' | tr '\0' '\n')"
if [[ "$rc_argv" == *"--autoreconnect-delay-millis=250"* && "$old_argv" != *"--autoreconnect"* ]]; then
  t_ok
else
  t_fail "with=$rc_argv without=$old_argv"
fi

t_begin "spinner animation is opt-in (VOIDLINK_ANIM=1) and never runs on captured stdout"
a_default="$( (unset VOIDLINK_ANIM; if vl_anim_ok; then echo on; else echo off; fi) )"
# Captured stdout (no TTY) must stay silent even when the user opted in.
a_on="$(VOIDLINK_ANIM=1 REPO_ROOT="$REPO_ROOT" bash -c 'source "$REPO_ROOT/lib/core.sh"; source "$REPO_ROOT/lib/ui.sh"; if vl_anim_ok; then echo on; else echo off; fi' > "$WORK/anim_probe.out" 2>&1; cat "$WORK/anim_probe.out")"
if [[ "$a_default" == "off" && "$a_on" == "off" ]]; then
  t_ok
else
  t_fail "default=$a_default forced=$a_on"
fi

t_begin "wolf sigil banner never exceeds the terminal width (36/48/80/100 cols)"
wolf_bad=""
for c in 36 48 80 100; do
  out="$(VOIDLINK_FORCE_COLOR=1 TERM=xterm-256color LC_ALL=C.UTF-8 VL_COLS=$c VL_LINES=30 VL_W=$(( c - 2 )) \
    bash -c 'for l in core ui; do source "$REPO_ROOT/lib/$l.sh"; done; vl_ui_init; VL_COLS='"$c"' VL_LINES=30 VL_W=$(( '"$c"' - 2 )); vl_render_wallpaper_banner')"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    (( $(vl_visible_len "$line") <= c )) || wolf_bad+="[${c}c]$(vl_visible_len "$line") "
  done <<< "$out"
done
if [[ -z "$wolf_bad" ]]; then t_ok; else t_fail "overflow: $wolf_bad"; fi

t_begin "fast resume & cached SSH require state from the SAME sandbox"
VL_SANDBOX_ID="sbx-new"
fast_rc=0; vl_bridge_fast_resume "deadbeef" || fast_rc=$?
ssh_rc=0; vl_ssh_try_cached 0 || ssh_rc=$?
if (( fast_rc != 0 && ssh_rc != 0 )); then t_ok; else t_fail "fast=$fast_rc ssh=$ssh_rc"; fi

t_begin "python3 transport argv runs the bundled stdlib client"
VL_WS_WEBSOCAT_PING=0
py_argv="$(VOIDLINK_TEST_WS_TRANSPORT=python vl_ws_client_argv 'wss://example.invalid/ws/pty' | tr '\0' '\n')"
if [[ "$py_argv" == python3$'\n'*"ws_client.py"$'\n'"wss://example.invalid/ws/pty" ]]; then t_ok; else t_fail "argv=$py_argv"; fi

t_begin "ws_client.py is stdlib-only (no third-party imports) and compiles"
if python3 -m py_compile "$REPO_ROOT/lib/ws_client.py" 2>/dev/null \
   && ! grep -Eq '^\s*(import|from)\s+(websocket|websockets|requests|aiohttp)' "$REPO_ROOT/lib/ws_client.py"; then
  t_ok
else
  t_fail "py_compile or dependency scan failed"
fi

t_begin "vl_ws_failure_hint names a rejected bridge token instead of echoing a raw client error"
vl_bridge_probe() { VL_LAST_HTTP_KIND="http_401"; VL_LAST_HTTP_ERROR="HTTP 401 Unauthorized"; return 1; }
VL_WS_KIND="websocat"
hint_bad="$(vl_ws_failure_hint 1)"
vl_bridge_probe() { return 0; }
hint_ok="$(vl_ws_failure_hint 1)"
if [[ "$hint_bad" == *"401"* && "$hint_bad" == *"token rejected"* ]] \
   && [[ "$hint_ok" == *"reachable over HTTPS"* && "$hint_ok" == *"websocat"* ]]; then
  t_ok
else
  t_fail "bad='$hint_bad' ok='$hint_ok'"
fi
unset -f vl_bridge_probe

t_begin "vl_cloud_ensure_running allow_replacement=0 refuses to replace a MISSING saved sandbox"
VL_API_GEN="v1"
VL_SANDBOX_ID="sbx-dead"
vl_cloud_inspect() { VL_SANDBOX_STATUS="MISSING"; return 94; }
rc=0
vl_cloud_ensure_running 0 0 >/dev/null 2>&1 || rc=$?
if (( rc == 94 )) && [[ "$VL_LAST_HTTP_KIND" == "sandbox_missing" ]]; then t_ok; else t_fail "rc=$rc kind=$VL_LAST_HTTP_KIND"; fi

t_begin "vl_cloud_ensure_running allow_replacement=0 refuses to replace an ERROR saved sandbox"
vl_cloud_inspect() { VL_SANDBOX_STATUS="ERROR"; return 0; }
rc=0
vl_cloud_ensure_running 0 0 >/dev/null 2>&1 || rc=$?
if (( rc != 0 )) && [[ "$VL_LAST_HTTP_KIND" == "sandbox_error" ]]; then t_ok; else t_fail "rc=$rc kind=$VL_LAST_HTTP_KIND"; fi

t_begin "vl_v0_ensure_running allow_replacement=0 refuses to recreate a missing v0 conversation"
VL_API_GEN="v0"
VL_CONVERSATION_ID="v0-dead"
vl_v0_inspect() { VL_SANDBOX_STATUS="MISSING"; return 94; }
rc=0
vl_v0_ensure_running 0 0 >/dev/null 2>&1 || rc=$?
if (( rc == 94 )); then t_ok; else t_fail "rc=$rc"; fi
VL_API_GEN="v1"

echo "== Unit 6: connected-state invariant (never CONNECTED before real remote probe) =="

t_begin "vl_connect_computer refuses CONNECTED when end-to-end probe fails"
VL_OH_KEY="sk-oh-unitdummy1234567890"
VL_AUTH_STATUS="verified"
vl_require_live_auth() { return 0; }
VOIDLINK_TEST_WS_TRANSPORT="websocat"
vl_cloud_ensure_running() { VL_WAS_ROTATED=0; VL_SANDBOX_ID="sbx-x"; return 0; }
vl_bridge_bootstrap() { VL_BRIDGE_BASIC="dW5pdDp0ZXN0"; return 0; }
vl_bridge_probe() { VL_AGENT_READY=1; return 0; }
vl_bridge_ensure_ssh() { return 0; }
vl_remote_exec() { printf 'WRONG_PROBE_RESPONSE'; return 1; }
vl_platform_keepalive() { return 0; }
rc=0
vl_connect_computer 1 0 0 >/dev/null 2>&1 || rc=$?
if (( rc != 0 )) && [[ "$(vl_state_get connection_status NONE)" == "PROBE_FAILED" ]]; then
  t_ok
else
  t_fail "rc=$rc conn=$(vl_state_get connection_status NONE)"
fi
unset VOIDLINK_TEST_WS_TRANSPORT

echo "== Unit 7: v3 session regressions (runtime auth, ssh -n, shell-close & auto-heal) =="

t_begin "vl_rt_alive authenticates /alive with runtime X-Session-API-Key"
VL_RUNTIME_URL="https://rt.example.invalid"
_seen_mode="" _seen_url=""
vl_http_request() { _seen_mode="$1"; _seen_url="$3"; return 0; }
if vl_rt_alive && [[ "$_seen_mode" == "runtime" && "$_seen_url" == "https://rt.example.invalid/alive" ]]; then
  t_ok
else
  t_fail "mode=$_seen_mode url=$_seen_url"
fi

t_begin "vl_ssh_exec forces -n so background subshells never SIGTTIN-stop on /dev/tty"
VL_PROXY_SCRIPT="$WORK/proxy.sh"; : > "$VL_PROXY_SCRIPT"
SSH_KEY_PATH="$WORK/k"; : > "$SSH_KEY_PATH"
VL_KNOWN_HOSTS="$WORK/kh"
_ssh_argv=""
timeout() { shift 2; "$@"; }
ssh() { _ssh_argv="$*"; return 0; }
vl_ssh_exec user 'printf ok' 5 >/dev/null 2>&1
if [[ " $_ssh_argv " == *" -n "* ]]; then t_ok; else t_fail "argv=$_ssh_argv"; fi

t_begin "vl_current_transport_label reports full/degraded transports honestly"
VL_AGENT_READY=1 VL_SSH_READY=1
tr_full="$(vl_current_transport_label)"
VL_SSH_READY=0
tr_pty="$(vl_current_transport_label)"
VL_AGENT_READY=0
tr_deg="$(vl_current_transport_label)"
if [[ "$tr_full" == "ssh-over-ws + pty-ws" && "$tr_pty" == "pty-ws" && "$tr_deg" == "agent-server (degraded: no PTY/SSH)" ]]; then
  t_ok
else
  t_fail "full=$tr_full pty=$tr_pty deg=$tr_deg"
fi

t_begin "vl_note_shell_closed keeps CONNECTED, transport & link_started_epoch while bridge is healthy"
VL_AGENT_READY=1 VL_SSH_READY=1
vl_bridge_probe() { VL_AGENT_READY=1; return 0; }
vl_state_merge '{"connection_status":"CONNECTED","transport":"ssh-over-ws + pty-ws","link_started_epoch":4242}' >/dev/null
vl_note_shell_closed
if [[ "$(vl_state_get connection_status NONE)" == "CONNECTED" \
  && "$(vl_state_get link_started_epoch 0)" == "4242" \
  && "$(vl_state_get transport none)" == "ssh-over-ws + pty-ws" \
  && -n "$(vl_state_get last_shell_closed_at "")" ]]; then
  t_ok
else
  t_fail "state=$(vl_state_dump)"
fi

t_begin "vl_note_shell_closed degrades honestly to IDLE when bridge probe fails"
VL_AGENT_READY=0
vl_bridge_probe() { VL_AGENT_READY=0; return 1; }
vl_note_shell_closed
if [[ "$(vl_state_get connection_status NONE)" == "IDLE (shell closed; computer remains running)" \
  && "$(vl_state_get link_started_epoch 99)" == "0" ]]; then
  t_ok
else
  t_fail "state=$(vl_state_dump)"
fi

t_begin "dashboard refresh self-heals bridge once when uplink is established & throttles repeats"
VL_AUTH_STATUS="verified"
VL_SANDBOX_STATUS="RUNNING"
VL_LINK_ESTABLISHED=1
VL_AGENT_READY=0
VL_BRIDGE_BASIC="dW5pdDp0ZXN0"
VL_OP_ACTIVE=0 VL_CHILD_RUNNING=0 VL_VAULT_JOB_ACTIVE=0
VL_LAST_RECOVER_ATTEMPT=0
_heals=0
vl_recover_link_quiet() { _heals=$((_heals + 1)); VL_AGENT_READY=1; vl_state_merge '{"connection_status":"CONNECTED"}' >/dev/null; return 0; }
vl_bridge_probe() { [[ "${VL_AGENT_READY:-0}" == "1" ]]; }
vl_dashboard_refresh_live 0 >/dev/null 2>&1
vl_dashboard_refresh_live 0 >/dev/null 2>&1
if (( _heals == 1 )) && [[ "$(vl_state_get connection_status NONE)" == "CONNECTED" ]]; then
  t_ok
else
  t_fail "heals=$_heals conn=$(vl_state_get connection_status NONE)"
fi

t_begin "dashboard refresh NEVER auto-heals/resumes when link was disconnected or sandbox is PAUSED"
_heals=0
VL_LINK_ESTABLISHED=0
VL_AGENT_READY=0
VL_SANDBOX_STATUS="RUNNING"
VL_LAST_RECOVER_ATTEMPT=0
vl_dashboard_refresh_live 0 >/dev/null 2>&1
VL_LINK_ESTABLISHED=1
VL_SANDBOX_STATUS="PAUSED"
vl_dashboard_refresh_live 0 >/dev/null 2>&1
if (( _heals == 0 )); then t_ok; else t_fail "unexpected auto-heals=$_heals"; fi

echo "== Unit 8: in-shell auth fallback, org propagation & subshell HTTP status =="

t_begin "vl_auth_validate falls back 404 -> /api/organizations -> /api/user/info (v0) without losing HTTP status"
vl_http_request() {
  VL_HTTP_BODY_FILE="$WORK/fake_resp"
  case "$3" in
    */api/keys/current|*/api/organizations)
      printf '{"detail":"not found"}' > "$VL_HTTP_BODY_FILE"
      VL_LAST_HTTP_CODE="404"; VL_LAST_HTTP_KIND="not_found"; VL_LAST_HTTP_ERROR="HTTP 404 (not_found)"
      return 94 ;;
    */api/user/info)
      printf '{"id":"u-v0","login":"v0user"}' > "$VL_HTTP_BODY_FILE"
      VL_LAST_HTTP_CODE="200"; VL_LAST_HTTP_KIND="ok"; VL_LAST_HTTP_ERROR=""
      return 0 ;;
  esac
  return 70
}
VOIDLINK_ORG_ID=""
rc=0
vl_auth_validate "oh_v0unittestkey_1234567890" keep >/dev/null 2>&1 || rc=$?
if (( rc == 0 )) && [[ "$VL_API_GEN" == "v0" && "$VL_KEY_SCOPE_NOTE" == "v0 cloud" && "$VL_AUTH_STATUS" == "verified" ]]; then
  t_ok
else
  t_fail "rc=$rc gen=$VL_API_GEN scope=$VL_KEY_SCOPE_NOTE"
fi

t_begin "vl_auth_validate & vl_auth_load_saved propagate key org_id into VL_ORG_ID (X-Org-Id)"
vl_http_request() {
  VL_HTTP_BODY_FILE="$WORK/fake_resp"
  printf '{"id":"k-org","name":"org-key","user_id":"u1","org_id":"org-xyz-9"}' > "$VL_HTTP_BODY_FILE"
  VL_LAST_HTTP_CODE="200"; VL_LAST_HTTP_KIND="ok"; VL_LAST_HTTP_ERROR=""
  return 0
}
VOIDLINK_ORG_ID=""
VL_ORG_ID=""
vl_auth_validate "sk-oh-orgunittest_1234567890" keep >/dev/null 2>&1 && vl_auth_save "$VL_OH_KEY" >/dev/null 2>&1
v_org="$VL_ORG_ID"
VL_ORG_ID=""
vl_auth_load_saved >/dev/null 2>&1
if [[ "$v_org" == "org-xyz-9" && "$VL_ORG_ID" == "org-xyz-9" ]]; then
  t_ok
else
  t_fail "validate_org=$v_org loaded_org=$VL_ORG_ID"
fi

t_begin 'vl_http_save_last_status / vl_http_load_last_status recovers status lost inside $(...) subshell'
(
  VL_LAST_HTTP_CODE="403"; VL_LAST_HTTP_KIND="forbidden"; VL_LAST_HTTP_ERROR="X-Org-Id required for org key"
  vl_http_save_last_status
)
VL_LAST_HTTP_CODE="000"; VL_LAST_HTTP_KIND="none"; VL_LAST_HTTP_ERROR=""
vl_http_load_last_status
if [[ "$VL_LAST_HTTP_CODE" == "403" && "$VL_LAST_HTTP_KIND" == "forbidden" && "$VL_LAST_HTTP_ERROR" == "X-Org-Id required for org key" ]]; then
  t_ok
else
  t_fail "code=$VL_LAST_HTTP_CODE kind=$VL_LAST_HTTP_KIND err=$VL_LAST_HTTP_ERROR"
fi

t_begin 'bridge launcher never relies on the bash-only /dev/tcp probe (sandbox exec is /bin/sh)'
if grep -q 'exec 3<>/dev/tcp' "$REPO_ROOT/lib/transport.sh"; then
  t_fail "lib/transport.sh still uses /dev/tcp; /bin/sh cannot execute it so healthy launches look failed"
else
  t_ok
fi

# --- worker launcher: real port-identity classification, executed through /bin/sh ---
python3 -u -m http.server 0 --bind 127.0.0.1 >"$WORK/foreign.out" 2>&1 &
foreign_pid=$!
agent_pid=""
cleanup_ports() { [[ -n "$foreign_pid" ]] && kill "$foreign_pid" 2>/dev/null; [[ -n "$agent_pid" ]] && kill "$agent_pid" 2>/dev/null; return 0; }
trap 'cleanup_ports; rm -rf -- "$WORK"' EXIT
foreign_port=""
for _ in $(seq 1 40); do
  foreign_port="$(sed -n 's/.*port \([0-9]\{2,\}\).*/\1/p' "$WORK/foreign.out" | head -n1)"
  [[ -n "$foreign_port" ]] && break
  sleep 0.1
done
# Stub the remote executor: run the command locally through /bin/sh exactly like agent-server.
vl_rt_exec() { VL_RT_STDOUT="$(/bin/sh -c "$1" 2>/dev/null)"; VL_RT_STDERR=""; return 0; }
vl_rt_upload() { return 0; }

t_begin 'vl_worker_local_probe reports FOREIGN for a non-VOIDLINK listener'
probe_out="$(vl_worker_local_probe "$foreign_port" python3)"
if [[ "$probe_out" == FOREIGN:* ]]; then t_ok; else t_fail "port=$foreign_port probe=$probe_out"; fi

t_begin 'vl_worker_launch_agent refuses to claim a foreign service as vl_agent'
VL_LAUNCH_STATE=""
if vl_worker_launch_agent "$foreign_port" "$WORK" python3; then
  t_fail "launcher reported success on a foreign port (state=$VL_LAUNCH_STATE)"
elif [[ "$VL_LAUNCH_STATE" == "foreign" ]]; then
  t_ok
else
  t_fail "state=$VL_LAUNCH_STATE"
fi

# Free the port before the agent takes it over.
kill "$foreign_pid" 2>/dev/null || true
wait "$foreign_pid" 2>/dev/null || true
foreign_pid=""
sleep 0.3
t_begin 'vl_worker_local_probe recognises a real vl_agent (VOIDLINK) and launch reuses it'
token="$(printf 'a%.0s' $(seq 1 64))"
mkdir -p "$WORK/agentstate"
printf '%s' "$token" > "$WORK/agentstate/token"
python3 "$REPO_ROOT/sandbox/vl_agent" serve --bind 127.0.0.1 --port "$foreign_port" --token-file "$WORK/agentstate/token" --state-dir "$WORK/agentstate" >"$WORK/agent.out" 2>&1 &
agent_pid=$!
agent_up=0
for _ in $(seq 1 60); do
  grep -q 'listening on' "$WORK/agent.out" 2>/dev/null && { agent_up=1; break; }
  sleep 0.1
done
if (( agent_up )); then
  probe_out="$(vl_worker_local_probe "$foreign_port" python3)"
  VL_LAUNCH_STATE=""
  if vl_worker_launch_agent "$foreign_port" "$WORK" python3 && [[ "$VL_LAUNCH_STATE" == "reused" && "$probe_out" == "VOIDLINK" ]]; then
    t_ok
  else
    t_fail "probe=$probe_out state=$VL_LAUNCH_STATE"
  fi
else
  t_fail "vl_agent did not start: $(tail -n2 "$WORK/agent.out" 2>/dev/null)"
fi

printf '\nUNIT SUMMARY: %d passed, %d failed (total: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 ))
