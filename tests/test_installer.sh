#!/usr/bin/env bash
# VOIDLINK — installer & uninstaller verification on a Termux-layout + kernel noexec harness.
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
  done < <(findmnt -rn -o TARGET | grep "^$WORK/" | awk '{ print length($0), $0 }' | sort -rn | cut -d" " -f2-)
  rm -rf -- "$WORK"
}
trap cleanup EXIT

t_begin() { TOTAL=$(( TOTAL + 1 )); }
t_ok()    { PASS=$(( PASS + 1 )); printf '  [PASS] %s\n' "$1"; }
t_fail()  { FAIL=$(( FAIL + 1 )); printf '  [FAIL] %s — %s\n' "$1" "${2:-assertion failed}" >&2; }

echo "== VOIDLINK installer / uninstaller suite =="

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
unset VOIDLINK_HOME VOIDLINK_STATE_DIR VOIDLINK_APP_DIR VOIDLINK_INSTALL_DIR
export PATH="$PREFIX/bin:/usr/bin:/bin"
export VOIDLINK_NO_COLOR=1 VOIDLINK_NO_DIALOG=1 VOIDLINK_ANIM=0

noexec_active=0
findmnt -no OPTIONS "$WORK/h/shared" 2>/dev/null | tr ',' '\n' | grep -qx noexec && noexec_active=1

t_begin
if (( noexec_active )); then
  rc=0
  (cd "$WORK/h/shared/VOIDLINK" && ./install.sh --no-launch) >/dev/null 2>&1 || rc=$?
  if (( rc == 126 )); then
    t_ok "real kernel noexec mount blocks ./install.sh with exit 126 (Android shared-storage behavior)"
  else
    t_fail "./install.sh on noexec" "expected rc=126 got rc=$rc"
  fi
else
  # Count as pass-with-note only if noexec mount genuinely unavailable; flag in output.
  if sudo -n true 2>/dev/null; then
    t_fail "noexec mount" "sudo available but noexec mount not active"
  else
    t_ok "SKIP-NOTE: kernel noexec mount unavailable (no passwordless sudo); CRLF/no-exec-bit path still tested"
  fi
fi

# 4. bash install.sh --no-launch from CRLF + 0644 shared dir
t_begin
rc=0
inst_out="$(cd "$WORK/h/shared/VOIDLINK" && bash install.sh --no-launch 2>&1)" || rc=$?
app="$HOME/.local/share/voidlink"
cr_count="$(grep -rlI $'\r' "$app" 2>/dev/null | wc -l)"
shebang_ok=1
for f in "$app/bin/voidlink" "$app/uninstall.sh" "$PREFIX/bin/voidlink"; do
  [[ "$(head -n 1 "$f")" == "#!$PREFIX/bin/bash" ]] || shebang_ok=0
done
if (( rc == 0 && cr_count == 0 && shebang_ok == 1 )) \
  && VOIDLINK_ALLOW_NON_TERMUX=1 "$PREFIX/bin/voidlink" --self-check >/dev/null 2>&1; then
  t_ok "bash install.sh from CRLF/0644 shared dir: LF-normalized, \$PREFIX shebangs, --self-check PASS"
else
  t_fail "install from shared dir" "rc=$rc cr_files=$cr_count shebang_ok=$shebang_ok out=$inst_out"
fi

# 5. pkg shim invoked for optional dialog when absent
t_begin
if grep -q '^install -y dialog' "$WORK/h/pkg_calls.log" 2>/dev/null || [[ -e "$PREFIX/bin/dialog" ]]; then
  t_ok "installer requested optional 'dialog' package via Termux pkg manager"
else
  t_fail "pkg dialog call" "missing from pkg_calls.log"
fi

# 6. Uninstall without --purge preserves user credentials & state
t_begin
mkdir -p "$HOME/.config/voidlink/credentials" "$HOME/.local/state/voidlink"
printf 'TESTLOCAL_DUMMY_CREDENTIAL_000000000000\n' > "$HOME/.config/voidlink/credentials/token"
printf '{"schema_version":2}\n' > "$HOME/.local/state/voidlink/state.json"
chmod 600 "$HOME/.config/voidlink/credentials/token"
rc=0
bash "$app/uninstall.sh" --yes > "$WORK/uninst1.out" 2>&1 || rc=$?
if (( rc == 0 )) && [[ ! -e "$app" && ! -e "$PREFIX/bin/voidlink" ]] \
  && [[ -f "$HOME/.config/voidlink/credentials/token" ]]; then
  t_ok "uninstall --yes removes app + global launcher but preserves credentials/state"
else
  t_fail "uninstall keep credentials" "rc=$rc out=$(cat "$WORK/uninst1.out")"
fi

# 7. Re-install into custom dir, then uninstall --purge from installed copy in a fresh env
t_begin
custom_app="$HOME/custom-voidlink"
rc=0
(cd "$WORK/h/shared/VOIDLINK" && VOIDLINK_INSTALL_DIR="$custom_app" bash install.sh --no-launch >/dev/null 2>&1) || rc=$?
uninst_rc=0
# Run without VOIDLINK_INSTALL_DIR/VOIDLINK_APP_DIR set: baked-in paths must be used.
bash "$custom_app/uninstall.sh" --yes --purge > "$WORK/uninst2.out" 2>&1 || uninst_rc=$?
if (( rc == 0 && uninst_rc == 0 )) && [[ ! -e "$custom_app" && ! -e "$PREFIX/bin/voidlink" ]] \
  && [[ ! -e "$HOME/.config/voidlink" && ! -e "$HOME/.local/state/voidlink" ]]; then
  t_ok "custom-dir install + uninstall --yes --purge removes app, launcher, credentials & state"
else
  t_fail "uninstall --purge" "inst_rc=$rc uninst_rc=$uninst_rc out=$(cat "$WORK/uninst2.out")"
fi

printf '\nINSTALLER SUMMARY: %d passed, %d failed (total started: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 && TOTAL == PASS ))
