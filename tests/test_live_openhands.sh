#!/usr/bin/env bash
# VOIDLINK v3 — live OpenHands Cloud verification against https://app.all-hands.dev.
#
# Usage:
#   bash tests/test_live_openhands.sh                 # read-only: key scope + existing computers (creates NOTHING)
#   bash tests/test_live_openhands.sh --with-sandbox  # full lifecycle in isolated HOME; ALWAYS pauses sandbox on exit
#
# Key source (never echoed, never placed in argv):
#   VOIDLINK_LIVE_OH_KEY_FILE=/path/to/key  (default: /tmp/.voidlink_test_oh_key, fallback ~/.config/voidlink/credentials/openhands_key)
#
# Exit codes:
#   0  = all requested live checks passed
#   77 = BLOCKED by environment (no key available, or TCP/TLS egress to app.all-hands.dev blocked)
#   1+ = genuine failure (e.g. HTTP 401 invalid key, unexpected response, lifecycle assertion failed)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_SANDBOX=0
[[ "${1:-}" == "--with-sandbox" ]] && WITH_SANDBOX=1

API_BASE="${VOIDLINK_API_BASE:-https://app.all-hands.dev}"
KEY_FILE="${VOIDLINK_LIVE_OH_KEY_FILE:-/tmp/.voidlink_test_oh_key}"
if [[ ! -r "$KEY_FILE" && -r "${HOME:-}/.config/voidlink/credentials/openhands_key" ]]; then
  KEY_FILE="${HOME}/.config/voidlink/credentials/openhands_key"
fi

blocked() {
  printf '  [BLOCKED] %s\n' "$1"
  printf 'LIVE OPENHANDS SUMMARY: BLOCKED BY ENVIRONMENT (exit 77) — %s\n' "$1"
  exit 77
}

PASS=0 FAIL=0
check() {
  local name="$1" cond="$2" detail="${3:-}"
  if [[ "$cond" == "1" ]]; then
    PASS=$((PASS + 1))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf '  [FAIL] %s — %s\n' "$name" "$detail" >&2
  fi
}

if [[ ! -r "$KEY_FILE" ]]; then
  blocked "no OpenHands API key file at $KEY_FILE (set VOIDLINK_LIVE_OH_KEY_FILE)"
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-live.XXXXXXXX")"
chmod 700 "$WORK"
ISO_HOME="$WORK/home"
mkdir -p "$ISO_HOME" "$WORK/tmp"
chmod 700 "$ISO_HOME" "$WORK/tmp"
CONNECTED=0

cleanup() {
  local rc=$?
  # Never leave a billable sandbox running after --with-sandbox: always pause on exit.
  if (( WITH_SANDBOX && CONNECTED )); then
    env -i PATH="$PATH" HOME="$ISO_HOME" TMPDIR="$WORK/tmp" USER="${USER:-$(id -un)}" \
      VOIDLINK_HOME="$ISO_HOME/.config/voidlink" \
      VOIDLINK_STATE_DIR="$ISO_HOME/.local/state/voidlink" \
      VOIDLINK_APP_DIR="$REPO_ROOT" \
      VOIDLINK_API_BASE="$API_BASE" \
      VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 LC_ALL=C.UTF-8 \
      "$REPO_ROOT/bin/voidlink" pause --force >/dev/null 2>&1 || \
      printf '  [WARN] best-effort final pause failed; check OpenHands console for idle sandbox\n' >&2
  fi
  rm -rf -- "$WORK"
  return "$rc"
}
trap cleanup EXIT

# Pre-flight TCP/TLS reachability probe WITHOUT credentials so Arena/sandbox egress blocks
# are reported honestly as exit 77 rather than conflated with auth failures.
pre_rc=0
curl -q -sS -o /dev/null -w '%{http_code}' --connect-timeout 8 --max-time 12 "$API_BASE/api/keys/current" \
  > "$WORK/pre_code" 2> "$WORK/pre_err" || pre_rc=$?
if (( pre_rc != 0 )); then
  case "$pre_rc" in
    6|7|28|35|52|56|60)
      blocked "cannot establish TCP/TLS to $API_BASE (curl rc=$pre_rc: $(tr '\r\n' ' ' < "$WORK/pre_err" | cut -c1-160))"
      ;;
  esac
fi

LIVE_KEY="$(tr -d '\r\n' < "$KEY_FILE")"
[[ -n "$LIVE_KEY" ]] || blocked "key file $KEY_FILE is empty"

vl_live_cli() {
  env -i PATH="$PATH" HOME="$ISO_HOME" TMPDIR="$WORK/tmp" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-${USER:-$(id -un)}}" \
    VOIDLINK_HOME="$ISO_HOME/.config/voidlink" \
    VOIDLINK_STATE_DIR="$ISO_HOME/.local/state/voidlink" \
    VOIDLINK_APP_DIR="$REPO_ROOT" \
    VOIDLINK_API_BASE="$API_BASE" \
    VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 LC_ALL=C.UTF-8 \
    "$REPO_ROOT/bin/voidlink" "$@"
}

echo "== Live OpenHands: key verification against $API_BASE =="
auth_out="$(printf '%s\n' "$LIVE_KEY" | vl_live_cli --auth-stdin 2>&1)" && arc=0 || arc=$?
# Guarantee raw key never appears in output, state.json, or logs.
leak=0
[[ "$auth_out" == *"$LIVE_KEY"* ]] && leak=1
if grep -rqF "$LIVE_KEY" "$ISO_HOME/.local/state/voidlink/state.json" "$ISO_HOME/.local/state/voidlink/logs/" 2>/dev/null; then leak=1; fi
check "live key verified & saved 0600 (fingerprint only, zero raw-key leakage)" \
  "$(( arc == 0 && leak == 0 ))" "arc=$arc leak=$leak out=$auth_out"
(( arc == 0 )) || { printf '\nLIVE OPENHANDS SUMMARY: %d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }

st_json="$(vl_live_cli --status --json --live 2>/dev/null)" && src=0 || src=$?
st_auth="$(jq -r '.auth_status // ""' <<< "$st_json")"
st_sbx="$(jq -r '.sandbox_status // ""' <<< "$st_json")"
check "--status --live reaches Cloud and reports verified auth + honest sandbox state" \
  "$(( src == 0 ))" "src=$src json=$st_json"
check "live auth_status is verified (sandbox_status=$st_sbx)" \
  "$([[ "$st_auth" == "verified" ]] && echo 1 || echo 0)" "$st_json"

if (( WITH_SANDBOX )); then
  echo "== Live OpenHands: opt-in sandbox lifecycle (auto-paused on exit) =="
  c_json="$(vl_live_cli connect --json 2>"$WORK/connect.err")" && crc=0 || crc=$?
  c_conn="$(jq -r '.connection_status // ""' <<< "$c_json" 2>/dev/null || true)"
  (( crc == 0 )) && [[ "$c_conn" == "CONNECTED" ]] && CONNECTED=1
  check "connect --json -> CONNECTED after real in-sandbox probe (transport=$(jq -r '.transport // "?"' <<< "$c_json" 2>/dev/null))" \
    "$CONNECTED" "crc=$crc json=$c_json err=$(cat "$WORK/connect.err")"
  if (( CONNECTED )); then
    ex_out="$(vl_live_cli exec -- 'id -u; uname -sr; printf LIVE_MARKER_42 > "$HOME/.vl_live_marker"' 2>&1)" && erc=0 || erc=$?
    check "remote exec runs uname/id inside real OpenHands sandbox" \
      "$(( erc == 0 ))" "erc=$erc out=$ex_out"

    vl_live_cli pause >/dev/null 2>&1 && prc=0 || prc=$?
    CONNECTED=0
    check "pause -> Cloud PAUSED (stops compute billing)" "$(( prc == 0 ))" "prc=$prc"

    r_json="$(vl_live_cli resume --json 2>/dev/null)" && rrc=0 || rrc=$?
    r_rec="$(jq -r '.recovery_status // ""' <<< "$r_json" 2>/dev/null || true)"
    (( rrc == 0 )) && CONNECTED=1
    check "resume wakes paused sandbox (RESUMED_OK)" \
      "$(( rrc == 0 && ${#r_rec} > 0 ))" "rrc=$rrc rec=$r_rec json=$r_json"
    [[ "$r_rec" == "RESUMED_OK" ]] || check "resume recovery_status is RESUMED_OK" "0" "got $r_rec"
    [[ "$r_rec" == "RESUMED_OK" ]] && check "resume recovery_status is RESUMED_OK" "1"

    mk="$(vl_live_cli exec -- 'cat "$HOME/.vl_live_marker"' 2>/dev/null || true)"
    check "disk marker survives real Cloud PAUSE -> RESUME cycle" \
      "$([[ "$mk" == *LIVE_MARKER_42* ]] && echo 1 || echo 0)" "marker=$mk"
  fi
else
  printf '  [INFO] read-only mode complete (pass --with-sandbox to test provision/pause/resume; creates nothing here).\n'
fi

printf '\nLIVE OPENHANDS SUMMARY: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
