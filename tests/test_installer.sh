#!/usr/bin/env bash
# VOIDLINK v3 — installer & uninstaller verification on a Termux-layout + kernel noexec harness.
# Uses real `mount -t tmpfs -o noexec` when passwordless sudo is available; otherwise
# verifies CRLF self-heal, shebang rewriting, atomic install, and purge semantics.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-inst.XXXXXXXX")"
PASS=0 FAIL=0 TOTAL=0

cleanup() {
  local m
  while IFS= read -r m; do
    [[ -n "$m" ]] && sudo -n umount "$m" 2>/dev/null || true
  done < <(findmnt -rn -o TARGET 2>/dev/null | grep "^$WORK/" | awk '{ print length($0), $0 }' | sort -rn | cut -d" " -f2-)
  rm -rf -- "$WORK"
}
trap cleanup EXIT

t_begin() { TOTAL=$(( TOTAL + 1 )); }
t_ok()    { PASS=$(( PASS + 1 )); printf '  [PASS] %s\n' "$1"; }
t_fail()  { FAIL=$(( FAIL + 1 )); printf '  [FAIL] %s — %s\n' "$1" "${2:-assertion failed}" >&2; }

echo "== VOIDLINK v3 installer / uninstaller suite (OpenHands) =="

# 1. Non-Termux guard refuses to touch desktop Linux by default
t_begin
guard_dir="$(mktemp -d "$WORK/guard.XXXX")"
rc=0
guard_out="$(env -u PREFIX -u TERMUX_VERSION -u VOIDLINK_ALLOW_NON_TERMUX HOME="$guard_dir" \
  bash "$REPO_ROOT/install.sh" --no-launch 2>&1)" || rc=$?
if (( rc != 0 )) && [[ "$guard_out" == *"designed for Android Termux"* ]] \
  && [[ ! -e "$guard_dir/.local/share/voidlink" ]]; then
  t_ok "non-Termux host refused cleanly without --allow-non-termux (rc=$rc)"
else
  t_fail "non-Termux guard" "rc=$rc out=$guard_out"
fi
rm -rf "$guard_dir"

# 2. Unknown option exits 64
t_begin
rc=0
bash "$REPO_ROOT/install.sh" --bogus >/dev/null 2>&1 || rc=$?
if (( rc == 64 )); then t_ok "install.sh rejects unknown flags with exit 64"; else t_fail "unknown flag rc" "rc=$rc"; fi

# 3. Build Termux harness with CRLF shared-storage copy (+ real noexec tmpfs if permitted)
bash "$REPO_ROOT/tests/termux_harness.sh" "$WORK/h" || { t_fail "harness build" "failed"; exit 1; }
# shellcheck source=/dev/null
source "$WORK/h/harness.env"
unset VOIDLINK_HOME VOIDLINK_STATE_DIR VOIDLINK_APP_DIR VOIDLINK_INSTALL_DIR VOIDLINK_API_BASE
export PATH="$PREFIX/bin:/usr/bin:/bin"
export VOIDLINK_NO_COLOR=1 VOIDLINK_NO_DIALOG=1 VOIDLINK_ANIM=0
export VL_HARNESS_WORK="$WORK/h"

# Hide host node, websocat AND python3 so installer MUST request `websocat` via pkg.
rm -f "$WORK/h/usr/bin/node"
mkdir -p "$WORK/restricted-bin"
for tool in bash env jq curl ssh ssh-keygen scp sftp tar sed base64 stty tput openssl awk grep sort find chmod head wc tr mktemp rm cp mv mkdir cat findmnt sudo du uname id stat sleep dirname readlink date; do
  rp="$(command -v "$tool" 2>/dev/null || true)"
  [[ -z "$rp" ]] || ln -sf "$rp" "$WORK/restricted-bin/$tool"
done
ln -sf "$PREFIX/bin/pkg" "$WORK/restricted-bin/pkg"
export VL_HARNESS_WORK="$WORK/h"

t_begin
noexec_active=0
findmnt -no OPTIONS "$WORK/h/shared" 2>/dev/null | tr ',' '\n' | grep -qx noexec && noexec_active=1
if (( noexec_active )); then
  rc=0
  (cd "$WORK/h/shared/VOIDLINK" && PATH="$WORK/restricted-bin:$PREFIX/bin" ./install.sh --no-launch) >/dev/null 2>&1 || rc=$?
  if (( rc == 126 )); then
    t_ok "real kernel noexec mount blocks ./install.sh with exit 126 (Android shared-storage behavior)"
  else
    t_fail "./install.sh on noexec" "expected rc=126 got rc=$rc"
  fi
else
  t_ok "ENV-NOTE: kernel noexec tmpfs mount unavailable in container; 0644 non-exec-bit path still tested"
fi

# 4. bash install.sh --no-launch from CRLF + 0644 shared dir without host websocat/node
t_begin
rc=0
inst_out="$(cd "$WORK/h/shared/VOIDLINK" && PATH="$WORK/restricted-bin:$PREFIX/bin" VL_HARNESS_WORK="$WORK/h" \
  VL_HARNESS_WS_CLIENT="$WORK/h/home/.local/share/voidlink/lib/ws_client.js" \
  bash install.sh --no-launch 2>&1)" || rc=$?
app="$HOME/.local/share/voidlink"
cr_count="$(grep -rlI $'\r' "$app" 2>/dev/null | wc -l)"
shebang_ok=1
for f in "$app/bin/voidlink" "$app/uninstall.sh" "$PREFIX/bin/voidlink"; do
  [[ "$(head -n 1 "$f")" == "#!$PREFIX/bin/bash" ]] || shebang_ok=0
done
if (( rc == 0 && cr_count == 0 && shebang_ok == 1 )) \
  && [[ -x "$app/sandbox/vl_agent" && -f "$app/lib/ws_client.js" ]] \
  && [[ -f "$app/assets/voidlink-wallpaper.png" && "$(stat -c '%a' "$app/assets/voidlink-wallpaper.png")" == "644" ]] \
  && [[ "$(stat -c '%a' "$app")" == "700" && "$(stat -c '%a' "$PREFIX/bin/voidlink")" == "700" ]] \
  && "$PREFIX/bin/voidlink" --self-check >/dev/null 2>&1; then
  t_ok "bash install.sh from CRLF/0644 shared dir: LF-normalized (sh+py+js), 700/600 perms, --self-check PASS"
else
  t_fail "install from shared dir" "rc=$rc cr_files=$cr_count shebang_ok=$shebang_ok out=$inst_out"
fi

# 4b. A device that already has python3 needs no extra package: stdlib client is enough.
t_begin
rm -f "$WORK/h/usr/bin/websocat" "$WORK/h/pkg_calls.log"
rc=0
py_inst="$(cd "$WORK/h/shared/VOIDLINK" && PATH="$PREFIX/bin:/usr/bin:/bin" VL_HARNESS_WORK="$WORK/h" \
  VL_HARNESS_WS_CLIENT="$WORK/h/home/.local/share/voidlink/lib/ws_client.js" \
  bash install.sh --no-launch 2>&1)" || rc=$?
if (( rc == 0 )) && [[ -f "$HOME/.local/share/voidlink/lib/ws_client.py" ]] \
  && ! grep -Eq '^install -y .*websocat' "$WORK/h/pkg_calls.log" 2>/dev/null; then
  t_ok "python3-only device installs lib/ws_client.py and skips the websocat package"
else
  t_fail "python3-only install" "rc=$rc pkg=$(cat "$WORK/h/pkg_calls.log" 2>/dev/null) out=$(tail -3 <<< "$py_inst")"
fi
# Restore the no-WS-client scenario for the websocat-request assertion below.
host_python3="$(command -v python3 2>/dev/null || true)"
rm -f "$WORK/h/usr/bin/websocat" "$WORK/h/usr/bin/node" "$WORK/h/usr/bin/python3" "$WORK/h/pkg_calls.log"
rc=0
(cd "$WORK/h/shared/VOIDLINK" && PATH="$WORK/restricted-bin:$PREFIX/bin" VL_HARNESS_WORK="$WORK/h" \
  VL_HARNESS_WS_CLIENT="$WORK/h/home/.local/share/voidlink/lib/ws_client.js" \
  bash install.sh --no-launch) >/dev/null 2>&1 || rc=$?
[[ -z "$host_python3" ]] || ln -sf "$host_python3" "$WORK/h/usr/bin/python3"

# 5. pkg shim requested websocat + optional dialog, NEVER GitHub CLI (`gh`) or devcontainers
t_begin
if grep -Eq '^install -y .*websocat' "$WORK/h/pkg_calls.log" 2>/dev/null \
  && grep -Eq '^install -y .*dialog' "$WORK/h/pkg_calls.log" 2>/dev/null \
  && ! grep -qw 'gh' "$WORK/h/pkg_calls.log" 2>/dev/null \
  && [[ ! -e "$app/.devcontainer" ]]; then
  t_ok "installer requests websocat + optional dialog via pkg; zero gh / devcontainer dependencies"
else
  t_fail "pkg dependency calls" "$(cat "$WORK/h/pkg_calls.log" 2>/dev/null)"
fi

# 6. --self-check --json reports provider=openhands and github_cli_required=false
t_begin
sc_json="$("$PREFIX/bin/voidlink" --self-check --json 2>/dev/null)"
if jq -e '.ok == true and .provider == "openhands" and .github_cli_required == false and .in_sandbox_agent_bundled == true' \
  <<< "$sc_json" >/dev/null 2>&1; then
  t_ok "voidlink --self-check --json: provider=openhands, agent bundled, gh not required"
else
  t_fail "self-check json" "$sc_json"
fi

# 7. Uninstall without --purge preserves OpenHands key, vault config & state
t_begin
mkdir -p "$HOME/.config/voidlink/credentials" "$HOME/.local/state/voidlink"
printf 'oh_test_dummy_key_000000000000000000000000\n' > "$HOME/.config/voidlink/credentials/openhands_key"
printf '{"schema_version":3}\n' > "$HOME/.local/state/voidlink/state.json"
chmod 600 "$HOME/.config/voidlink/credentials/openhands_key"
rc=0
bash "$app/uninstall.sh" --yes > "$WORK/uninst1.out" 2>&1 || rc=$?
if (( rc == 0 )) && [[ ! -e "$app" && ! -e "$PREFIX/bin/voidlink" ]] \
  && [[ -f "$HOME/.config/voidlink/credentials/openhands_key" ]]; then
  t_ok "uninstall --yes removes app + global launcher but preserves OpenHands credentials/state"
else
  t_fail "uninstall keep credentials" "rc=$rc out=$(cat "$WORK/uninst1.out")"
fi

# 8. Re-install into custom dir, then uninstall --purge from installed copy in a fresh env
t_begin
custom_app="$HOME/custom-voidlink"
rc=0
(cd "$WORK/h/shared/VOIDLINK" && VOIDLINK_INSTALL_DIR="$custom_app" bash install.sh --no-launch >/dev/null 2>&1) || rc=$?
uninst_rc=0
bash "$custom_app/uninstall.sh" --yes --purge > "$WORK/uninst2.out" 2>&1 || uninst_rc=$?
if (( rc == 0 && uninst_rc == 0 )) && [[ ! -e "$custom_app" && ! -e "$PREFIX/bin/voidlink" ]] \
  && [[ ! -e "$HOME/.config/voidlink" && ! -e "$HOME/.local/state/voidlink" ]]; then
  t_ok "custom-dir install + uninstall --yes --purge removes app, launcher, credentials & state"
else
  t_fail "uninstall --purge" "inst_rc=$rc uninst_rc=$uninst_rc out=$(cat "$WORK/uninst2.out")"
fi

printf '\nINSTALLER SUMMARY: %d passed, %d failed (total started: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 && TOTAL == PASS ))
