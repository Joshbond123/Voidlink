#!/usr/bin/env bash
# VOIDLINK v3 — run the complete verification stack.
#
# Usage:
#   bash tests/run_all.sh                  # all local/mock suites + live read-only probe (rc 77 if blocked)
#   bash tests/run_all.sh --with-live      # additionally run opt-in live sandbox lifecycle (auto-pauses on exit)
#   bash tests/run_all.sh --local-only     # skip live OpenHands network probe entirely
#
# Environment:
#   VOIDLINK_TEST_PYTHON=/path/to/python   # Python with pexpect + pyte + pillow for PTY screenshots
#   VOIDLINK_LIVE_OH_KEY_FILE=/path/key    # OpenHands API key file for live probe (never echoed / never in argv)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

WITH_LIVE=0
LOCAL_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --with-live) WITH_LIVE=1 ;;
    --local-only) LOCAL_ONLY=1 ;;
  esac
done

FAILED_SUITES=()
SKIPPED_SUITES=()
PASSED_SUITES=()

run_suite() {
  local name="$1"
  shift
  printf '\n========================================================\n'
  printf '  SUITE: %s\n' "$name"
  printf '========================================================\n'
  local rc=0
  "$@" || rc=$?
  if (( rc == 0 )); then
    PASSED_SUITES+=("$name")
    printf '  >>> %s: OK\n' "$name"
  elif (( rc == 77 )); then
    SKIPPED_SUITES+=("$name")
    printf '  >>> %s: BLOCKED BY ENVIRONMENT (rc=77)\n' "$name"
  else
    FAILED_SUITES+=("$name (rc=$rc)")
    printf '  >>> %s: FAILED (rc=%d)\n' "$name" "$rc"
  fi
}

SYS_PY="$(command -v python3 || true)"
if [[ -z "$SYS_PY" ]]; then
  echo "python3 is required to run the VOIDLINK test stack" >&2
  exit 1
fi

if command -v shellcheck >/dev/null 2>&1; then
  run_suite "ShellCheck (-S warning, all shell sources & tests)" \
    shellcheck -x -P . -P lib -S warning -e SC1090,SC1091 \
    install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh
else
  SKIPPED_SUITES+=("ShellCheck (not installed)")
fi

run_suite "Python py_compile (vl_agent + mock + test suites)" \
  "$SYS_PY" -m py_compile \
  sandbox/vl_agent tests/mock_openhands_server.py tests/test_agent_protocol.py \
  tests/test_integration_pty.py tests/term_screenshot.py

if command -v node >/dev/null 2>&1; then
  run_suite "Node --check lib/ws_client.js" node --check lib/ws_client.js
else
  SKIPPED_SUITES+=("Node --check (node not installed)")
fi

run_suite "Unit tests (core/state/http/auth/cloud/transport/vault/UI)" bash tests/test_unit.sh
run_suite "Agent protocol, binary PTY, WS tunnel, vault & idle semantics" "$SYS_PY" tests/test_agent_protocol.py
run_suite "Cloud v1/org/v0/revocation & watchdog auto-pause (mock)" bash tests/test_cloud_local.sh
run_suite "Termux installer / uninstaller (noexec + CRLF + purge)" bash tests/test_installer.sh
run_suite "Wallpaper asset, Termux:API apply, boot persistence & uninstall" bash tests/test_wallpaper.sh
run_suite "GitHub sandbox persistence (private repo, snapshot, restore, autosave)" bash tests/test_github_persist.sh

PY_BIN="${VOIDLINK_TEST_PYTHON:-}"
if [[ -z "$PY_BIN" ]]; then
  if "$SYS_PY" -c 'import pexpect, pyte, PIL' >/dev/null 2>&1; then
    PY_BIN="$SYS_PY"
  elif [[ -x /tmp/vl_testenv/bin/python ]] && /tmp/vl_testenv/bin/python -c 'import pexpect, pyte, PIL' >/dev/null 2>&1; then
    PY_BIN="/tmp/vl_testenv/bin/python"
  elif [[ -x /tmp/voidlink_testenv/venv/bin/python ]] && /tmp/voidlink_testenv/venv/bin/python -c 'import pexpect, pyte, PIL' >/dev/null 2>&1; then
    PY_BIN="/tmp/voidlink_testenv/venv/bin/python"
  fi
fi

if [[ -n "$PY_BIN" ]]; then
  run_suite "End-to-end CLI lifecycle + real PTY/SSH TUI + screenshots" "$PY_BIN" tests/test_integration_pty.py
else
  SKIPPED_SUITES+=("PTY/SSH end-to-end (python3 -m pip install pexpect pyte pillow)")
fi

if (( LOCAL_ONLY )); then
  SKIPPED_SUITES+=("Live OpenHands (--local-only)")
elif (( WITH_LIVE )); then
  run_suite "Live OpenHands Cloud sandbox lifecycle (auto-pause on exit)" bash tests/test_live_openhands.sh --with-sandbox
else
  run_suite "Live OpenHands Cloud read-only key & status probe" bash tests/test_live_openhands.sh
fi

printf '\n========================================================\n'
printf '  OVERALL: %d passed suite(s), %d failed, %d skipped/blocked\n' \
  "${#PASSED_SUITES[@]}" "${#FAILED_SUITES[@]}" "${#SKIPPED_SUITES[@]}"
if (( ${#FAILED_SUITES[@]} > 0 )); then
  printf '  Failed : %s\n' "${FAILED_SUITES[*]}"
fi
if (( ${#SKIPPED_SUITES[@]} > 0 )); then
  printf '  Skipped/Blocked: %s\n' "${SKIPPED_SUITES[*]}"
fi
printf '========================================================\n'
(( ${#FAILED_SUITES[@]} == 0 ))
