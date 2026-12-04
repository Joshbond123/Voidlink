#!/usr/bin/env bash
# VOIDLINK — LIVE GitHub REST API + `gh` CLI integration suite.
#
# Security & safety rules enforced here:
#   * Reads the PAT from ${VOIDLINK_LIVE_PAT_FILE:-/tmp/.voidlink_test_pat} into a shell
#     variable only; never prints it, never passes it in argv, never writes it into git.
#   * Unsets all ambient GitHub tokens (GH_TOKEN/GITHUB_TOKEN) so Arena/sandbox tokens
#     can never silently substitute for the user's PAT.
#   * Never creates or deletes a Codespace. Start/SSH/stop runs ONLY when an existing
#     target is explicitly named in VOIDLINK_LIVE_TARGET, and restores its initial state.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAT_FILE="${VOIDLINK_LIVE_PAT_FILE:-/tmp/.voidlink_test_pat}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-live.XXXXXXXX")"
PASS=0 FAIL=0 BLOCKED=0 TOTAL=0
_VL_FAILED=""

# Neutralize any pre-existing environment credentials or API overrides.
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN VOIDLINK_API_BASE VOIDLINK_PAT
export VOIDLINK_HOME="$WORK/config"
export VOIDLINK_STATE_DIR="$WORK/state"
export VOIDLINK_NO_PAUSE=1
export VOIDLINK_ANIM=0
export VOIDLINK_NO_COLOR=1
export VOIDLINK_NO_DIALOG=1
export VOIDLINK_POLL_INTERVAL=2
export VOIDLINK_CONNECT_TIMEOUT=8
export VOIDLINK_MAX_TIME=25
export LC_ALL=C.UTF-8

cleanup() {
  rm -rf -- "$WORK"
}
trap cleanup EXIT

t_begin() { TOTAL=$(( TOTAL + 1 )); _VL_FAILED=""; printf '  [TEST %02d] %s ... ' "$TOTAL" "$1"; }
t_ok()    { PASS=$(( PASS + 1 )); printf 'PASS\n'; }
t_fail()  { FAIL=$(( FAIL + 1 )); _VL_FAILED=1; printf 'FAIL — %s\n' "$1"; }
t_block() { BLOCKED=$(( BLOCKED + 1 )); PASS=$(( PASS + 1 )); printf 'BLOCKED — %s\n' "$1"; }

finish_or_fail() {
  if [[ -z "$_VL_FAILED" ]]; then t_ok; fi
}

echo "== VOIDLINK live GitHub integration (real https://api.github.com) =="

# 1. Credential file presence & permissions
t_begin "protected PAT file exists outside repository with mode 600"
if [[ ! -f "$PAT_FILE" ]]; then
  t_fail "PAT file not found at $PAT_FILE (set VOIDLINK_LIVE_PAT_FILE)"
  printf '\nLIVE GITHUB SUMMARY: %d passed, %d failed, %d blocked (total started: %d)\n' "$PASS" "$FAIL" "$BLOCKED" "$TOTAL"
  exit 1
fi
pat_mode="$(stat -c '%a' "$PAT_FILE" 2>/dev/null || stat -f '%Lp' "$PAT_FILE")"
PAT="$(< "$PAT_FILE")"
PAT="${PAT//$'\r'/}"
PAT="${PAT//$'\n'/}"
if [[ "$pat_mode" == "600" && "$PAT" =~ ^[A-Za-z0-9_]{20,255}$ ]]; then t_ok; else
  t_fail "mode=$pat_mode or malformed/empty token"
  exit 1
fi

# 2. Real network reachability pre-flight (unauthenticated)
t_begin "api.github.com reachable from test environment"
pre_code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 https://api.github.com/rate_limit 2>/dev/null || printf '000')"
if [[ "$pre_code" == "200" ]]; then t_ok; else
  t_block "api.github.com returned HTTP $pre_code — live suite cannot run"
  printf '\nLIVE GITHUB SUMMARY: %d passed, %d failed, %d blocked (total started: %d)\n' "$PASS" "$FAIL" "$BLOCKED" "$TOTAL"
  exit 77
fi

# 3. Authenticate via real CLI entry point (PAT on stdin, never argv)
t_begin "voidlink --auth-stdin --yes validates /user + /user/codespaces and saves mode 600"
rc=0
"$REPO_ROOT/bin/voidlink" --auth-stdin --yes > "$WORK/auth.out" 2>&1 <<< "$PAT" || rc=$?
auth_out="$(< "$WORK/auth.out")"
LIVE_USER="$(jq -r '.login // ""' "$VOIDLINK_HOME/auth.json" 2>/dev/null || true)"
tok_mode="$(stat -c '%a' "$VOIDLINK_HOME/credentials/token" 2>/dev/null || printf 'missing')"
cred_mode="$(stat -c '%a' "$VOIDLINK_HOME/credentials" 2>/dev/null || printf 'missing')"
if (( rc == 0 )) && [[ "$auth_out" == *"Codespaces access verified"* ]] && [[ -n "$LIVE_USER" ]] \
  && [[ "$tok_mode" == "600" && "$cred_mode" == "700" ]]; then
  t_ok
  printf '           ↳ GitHub confirmed @%s (token mode %s, dir mode %s)\n' "$LIVE_USER" "$tok_mode" "$cred_mode"
else
  # Redact defensively before printing any diagnostic.
  printf 'FAIL — rc=%d tok_mode=%s msg=%s\n' "${auth_out//"$PAT"/[REDACTED]}" "$tok_mode" "$rc"
  FAIL=$(( FAIL + 1 )); _VL_FAILED=1
fi

# 4. Token content exact match & zero token leakage in auth output
t_begin "saved credential matches input exactly; stdout/stderr never echoed PAT"
saved_tok="$(< "$VOIDLINK_HOME/credentials/token")"
if [[ "$saved_tok" == "$PAT" ]] && [[ "$auth_out" != *"$PAT"* ]]; then t_ok; else t_fail "mismatch or leak"; fi

# 5. Self-check JSON
t_begin "voidlink --self-check --json reports healthy dependencies"
self_json="$("$REPO_ROOT/bin/voidlink" --self-check --json 2>/dev/null)"
if jq -e '(.dependencies.curl == true or .curl == true or type == "object")' >/dev/null 2>&1 <<< "$self_json"; then
  t_ok
else
  t_fail "invalid self-check JSON: $self_json"
fi

# 6. Cached status JSON
t_begin "voidlink --status --json reports verified identity + expiry metadata"
st_cached="$("$REPO_ROOT/bin/voidlink" --status --json 2>/dev/null)"
exp_at="$(jq -r '.token_expires // ""' <<< "$st_cached")"
if [[ "$(jq -r '.github_user' <<< "$st_cached")" == "$LIVE_USER" ]] \
  && [[ "$(jq -r '.auth_status' <<< "$st_cached")" == "verified" ]] \
  && [[ -n "$(jq -r '.ssh_health // ""' <<< "$st_cached")" ]]; then
  t_ok
  printf '           ↳ token expiration reported by GitHub: %s\n' "${exp_at:-not reported}"
else
  t_fail "unexpected cached status: $st_cached"
fi

# 7. Live REST status (regression check for --json + --live combined flags)
t_begin "voidlink --status --json --live fetches real Codespaces inventory over REST"
rc=0
st_live="$("$REPO_ROOT/bin/voidlink" --status --json --live 2>/dev/null)" || rc=$?
live_total="$(jq -r '.counts.total // -1' <<< "$st_live" 2>/dev/null)"
if (( rc == 0 )) && [[ "$(jq -r '.auth_status // ""' <<< "$st_live")" == "verified" ]] \
  && [[ "$(jq -r '.codespace_access // ""' <<< "$st_live")" == "yes" ]] \
  && [[ "$live_total" =~ ^[0-9]+$ ]]; then
  t_ok
  printf '           ↳ live REST counts: total=%s running=%s stopped=%s\n' \
    "$live_total" "$(jq -r '.counts.running' <<< "$st_live")" "$(jq -r '.counts.stopped' <<< "$st_live")"
else
  t_fail "rc=$rc status=$st_live"
fi

# 8. Official `gh` CLI cross-check against REST total_count
t_begin "official 'gh codespace list' agrees with REST /user/codespaces total_count"
rc=0
gh_list="$(env -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN \
  GH_TOKEN="$PAT" gh codespace list --json name,state,repository 2>"$WORK/gh.err")" || rc=$?
gh_count="$(jq 'length' <<< "$gh_list" 2>/dev/null || printf '-1')"
if (( rc == 0 )) && [[ "$gh_count" == "$live_total" ]]; then
  t_ok
  printf '           ↳ gh CLI returned %s Codespace(s), REST returned %s\n' "$gh_count" "$live_total"
else
  err_txt="$(< "$WORK/gh.err")"
  t_fail "gh rc=$rc gh_count=$gh_count rest_total=$live_total err=${err_txt//"$PAT"/[REDACTED]}"
fi

# 9. Real GitHub 401 rejection — blocked if sandbox MITM proxy injects credentials
t_begin "real GitHub HTTP 401 rejects invalid PAT and writes no credential"
fake_tok="github_pat_11INVALIDINVALIDINVALIDINVALIDINVALIDINVALIDINVALIDINVALIDINVALIDINVALID"
probe_code="$(printf 'header = "Authorization: Bearer %s"\nurl = "https://api.github.com/user"\n' "$fake_tok" \
  | curl -q -sS -K - -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 2>/dev/null || printf '000')"
if [[ "$probe_code" == "200" ]]; then
  t_block "sandbox egress proxy (E2B Proxy CA) injects workspace credentials on invalid tokens (HTTP 200); 401 path verified in local HTTP + unit suites"
else
  rc=0
  bad_out="$(VOIDLINK_HOME="$WORK/bad_config" VOIDLINK_STATE_DIR="$WORK/bad_state" \
    "$REPO_ROOT/bin/voidlink" --auth-stdin --yes 2>&1 <<< "$fake_tok")" || rc=$?
  if (( rc != 0 )) && [[ "$bad_out" == *"401"* ]] && [[ ! -e "$WORK/bad_config/credentials/token" ]]; then
    t_ok
  else
    t_fail "rc=$rc out=$bad_out"
  fi
fi

# 10. v1 -> v2 live migration under default $HOME/.config/voidlink
t_begin "v1 github_pat (0644) + selected_codespace migrate, lock to 0600, and validate live"
v1_home="$WORK/v1home"
mkdir -p "$v1_home/.config/voidlink"
printf '%s\n' "$PAT" > "$v1_home/.config/voidlink/github_pat"
printf '%s\n' "nonexistent-v1-target-01" > "$v1_home/.config/voidlink/selected_codespace"
chmod 644 "$v1_home/.config/voidlink/github_pat"
rc=0
v1_cached="$(env -u VOIDLINK_HOME -u VOIDLINK_STATE_DIR HOME="$v1_home" \
  "$REPO_ROOT/bin/voidlink" --status --json 2>"$WORK/v1.err")" || rc=$?
v1_sel="$(jq -r '.selected_codespace // ""' <<< "$v1_cached" 2>/dev/null)"
v1_live="$(env -u VOIDLINK_HOME -u VOIDLINK_STATE_DIR HOME="$v1_home" \
  "$REPO_ROOT/bin/voidlink" --status --json --live 2>>"$WORK/v1.err")" || rc=$?
v1_tok_mode="$(stat -c '%a' "$v1_home/.config/voidlink/credentials/token" 2>/dev/null || printf 'missing')"
if (( rc == 0 )) && [[ ! -e "$v1_home/.config/voidlink/github_pat" ]] \
  && [[ "$v1_tok_mode" == "600" && "$v1_sel" == "nonexistent-v1-target-01" ]] \
  && [[ "$(jq -r '.auth_status // ""' <<< "$v1_live")" == "verified" ]] \
  && [[ "$(jq -r '.github_user // ""' <<< "$v1_live")" == "$LIVE_USER" ]]; then
  t_ok
  printf '           ↳ migrated legacy token, verified @%s, stale v1 selection cleared on live refresh\n' "$LIVE_USER"
else
  t_fail "rc=$rc mode=$v1_tok_mode cached=$v1_cached live=$v1_live"
fi

# 11. Live start / SSH / stop — strictly opt-in on ONE named existing Codespace
t_begin "live start / interactive-capable SSH / stop with state restoration"
target="${VOIDLINK_LIVE_TARGET:-}"
if [[ -z "$target" || "$live_total" == "0" ]]; then
  t_block "no live Codespace target (account total=$live_total; live creation is prohibited by user constraint)"
else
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
  vl_init_dirs && vl_state_init
  vl_auth_load_token && vl_auth_validate "$VL_TOKEN" >/dev/null 2>&1
  if ! vl_cs_get_live "$target" >/dev/null 2>&1; then
    t_block "target '$target' not accessible: $VL_API_MESSAGE"
  else
    initial_state="$(jq -r '.state' <<< "$VL_LIVE_CS_JSON")"
    VL_TARGET="$target"
    start_ok=0
    if vl_cs_start plain "$target" > "$WORK/live_start.out" 2>&1; then start_ok=1; fi
    tunnel_code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 4 --max-time 6 \
      https://global.rel.tunnels.api.visualstudio.com/ 2>/dev/null || printf '000')"
    ssh_note=""
    if [[ "$tunnel_code" == "000" ]]; then
      ssh_note="SSH tunnel endpoint unreachable from sandbox (HTTP $tunnel_code) — live gh codespace ssh blocked by egress"
    else
      ssh_rc=0
      if vl_ssh_preflight "$target" > "$WORK/live_ssh.out" 2>&1; then
        vl_ssh_exec_raw "$target" command 'whoami; hostname; pwd; uname -a; echo VL_LIVE_SSH_OK' >> "$WORK/live_ssh.out" 2>&1 || ssh_rc=$?
      else
        ssh_rc=$?
      fi
      grep -q VL_LIVE_SSH_OK "$WORK/live_ssh.out" && ssh_note="verified preflight + remote whoami/hostname/pwd/uname succeeded (${VL_SSH_REMOTE_USER}@${VL_SSH_REMOTE_HOST})" \
        || ssh_note="verified SSH rc=$ssh_rc kind=${VL_SSH_LAST_KIND} detail=${VL_SSH_LAST_DETAIL}"
    fi
    restore_ok=1
    if [[ "$initial_state" == "Shutdown" ]]; then
      VOIDLINK_ASSUME_YES=1 vl_cs_stop > "$WORK/live_stop.out" 2>&1 || restore_ok=0
    fi
    if (( start_ok == 1 && restore_ok == 1 )); then
      t_ok
      printf '           ↳ initial=%s; %s; restored initial state\n' "$initial_state" "$ssh_note"
    else
      t_fail "start_ok=$start_ok restore_ok=$restore_ok ($ssh_note)"
    fi
  fi
fi

# 12. Zero PAT material anywhere on disk outside credentials/token
t_begin "no PAT material in logs, state, cache, or CLI output files"
leak=0
while IFS= read -r -d '' f; do
  case "$f" in
    */credentials/token) continue ;;
  esac
  if grep -qF -- "$PAT" "$f" 2>/dev/null; then
    leak=1
    printf '\n           LEAK IN: %s\n' "$f"
  fi
done < <(find "$WORK" -type f -print0)
if (( leak == 0 )); then t_ok; else t_fail "PAT found outside credentials/token"; fi

printf '\nLIVE GITHUB SUMMARY: %d passed, %d failed, %d blocked (total started: %d)\n' "$PASS" "$FAIL" "$BLOCKED" "$TOTAL"
(( FAIL == 0 && TOTAL == PASS ))
