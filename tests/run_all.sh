#!/usr/bin/env bash
# VOIDLINK — run the complete verification stack.
# Usage: bash tests/run_all.sh [--with-live]
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

WITH_LIVE=0
[[ "${1:-}" == "--with-live" ]] && WITH_LIVE=1

FAILED_SUITES=()
SKIPPED_SUITES=()

run_suite() {
  local name="$1"
  shift
  printf '\n========================================================\n'
  printf '  SUITE: %s\n' "$name"
  printf '========================================================\n'
  local rc=0
  "$@" || rc=$?
  if (( rc == 0 )); then
    printf '  >>> %s: OK\n' "$name"
  elif (( rc == 77 )); then
    SKIPPED_SUITES+=("$name")
    printf '  >>> %s: BLOCKED BY ENVIRONMENT (rc=77)\n' "$name"
  else
    FAILED_SUITES+=("$name (rc=$rc)")
    printf '  >>> %s: FAILED (rc=%d)\n' "$name" "$rc"
  fi
}

if command -v shellcheck >/dev/null 2>&1; then
  run_suite "ShellCheck (-S style)" shellcheck -x -P . -P lib -S style -e SC1090,SC1091 \
    install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh
else
  SKIPPED_SUITES+=("ShellCheck (not installed)")
fi

run_suite "Unit tests" bash tests/test_unit.sh
run_suite "Local HTTP API & lifecycle integration" bash tests/test_api_local.sh
run_suite "Termux installer / uninstaller (noexec + CRLF)" bash tests/test_installer.sh

PY_BIN="${VOIDLINK_TEST_PYTHON:-}"
if [[ -z "$PY_BIN" ]]; then
  if python3 -c 'import pexpect, pyte, PIL' >/dev/null 2>&1; then
    PY_BIN="$(command -v python3)"
  elif [[ -x /tmp/voidlink_testenv/venv/bin/python ]]; then
    PY_BIN="/tmp/voidlink_testenv/venv/bin/python"
  fi
fi

if [[ -n "$PY_BIN" ]]; then
  run_suite "Real PTY + real OpenSSH + dialog end-to-end" "$PY_BIN" tests/test_integration_pty.py
else
  SKIPPED_SUITES+=("PTY/SSH end-to-end (pip install pexpect pyte pillow)")
fi

if (( WITH_LIVE )); then
  run_suite "Live GitHub REST + gh CLI (read-only by default)" bash tests/test_live_github.sh
else
  SKIPPED_SUITES+=("Live GitHub (pass --with-live; requires VOIDLINK_LIVE_PAT_FILE)")
fi

printf '\n========================================================\n'
printf '  OVERALL: %d failed suite(s), %d skipped/blocked\n' "${#FAILED_SUITES[@]}" "${#SKIPPED_SUITES[@]}"
if (( ${#FAILED_SUITES[@]} > 0 )); then
  printf '  Failed : %s\n' "${FAILED_SUITES[*]}"
fi
if (( ${#SKIPPED_SUITES[@]} > 0 )); then
  printf '  Skipped: %s\n' "${SKIPPED_SUITES[*]}"
fi
printf '========================================================\n'
(( ${#FAILED_SUITES[@]} == 0 ))
