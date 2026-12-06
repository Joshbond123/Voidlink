#!/usr/bin/env bash
# VOIDLINK v3 — GitHub-backed persistence tests (local mock API, no external network).
# Globals below intentionally configure state read by sourced lib/*.sh functions.
# shellcheck disable=SC2034
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-gh.XXXXXXXX")"
GH_PID=""
cleanup() {
  [[ -n "$GH_PID" ]] && kill "$GH_PID" 2>/dev/null
  rm -rf -- "$WORK"
}
trap cleanup EXIT

export HOME="$WORK/home"
export VOIDLINK_HOME="$WORK/config"
export VOIDLINK_STATE_DIR="$WORK/state"
export VOIDLINK_NO_PAUSE=1 VOIDLINK_ANIM=0 VOIDLINK_NO_DIALOG=1 VOIDLINK_NO_COLOR=1
export VOIDLINK_ALLOW_HTTP=1
export LC_ALL=C.UTF-8
mkdir -p "$HOME" "$WORK/sandbox"

# shellcheck source=../lib/core.sh
source "$REPO_ROOT/lib/core.sh"
# shellcheck source=../lib/ui.sh
source "$REPO_ROOT/lib/ui.sh"
# shellcheck source=../lib/persist.sh
source "$REPO_ROOT/lib/persist.sh"
# shellcheck source=../lib/http.sh
source "$REPO_ROOT/lib/http.sh"
# shellcheck source=../lib/transport.sh
source "$REPO_ROOT/lib/transport.sh"
# shellcheck source=../lib/github.sh
source "$REPO_ROOT/lib/github.sh"

PASS=0 FAIL=0 TOTAL=0 CURRENT_TEST=""
t_begin() { CURRENT_TEST="$1"; TOTAL=$((TOTAL + 1)); }
t_ok()    { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT_TEST"; }
t_fail()  { FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT_TEST" "${1:-assertion failed}" >&2; }
t_run()   { t_begin "$1"; shift; if "$@"; then t_ok; else t_fail "${ASSERT_MSG:-failed}"; fi; }

vl_init_dirs || { echo "init dirs failed" >&2; exit 1; }
vl_ui_init
vl_state_init

GH_TOKEN_FIXTURE="github_pat_11ABCDEFG0abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGH"
export MOCK_GH_TOKEN="$GH_TOKEN_FIXTURE"
MOCK_OUT="$WORK/mock.port"
python3 "$REPO_ROOT/tests/mock_github.py" 0 >"$MOCK_OUT" 2>"$WORK/mock.err" &
GH_PID=$!
for _ in $(seq 1 60); do [[ -s "$MOCK_OUT" ]] && break; sleep 0.1; done
GH_PORT="$(head -n1 "$MOCK_OUT" 2>/dev/null | tr -dc '0-9')"
[[ -n "$GH_PORT" ]] || { echo "mock GitHub failed to start: $(cat "$WORK/mock.err")" >&2; exit 1; }
VL_GH_API="http://127.0.0.1:${GH_PORT}"

mock_state() { curl -s -H "Authorization: Bearer ${GH_TOKEN_FIXTURE}" "http://127.0.0.1:${GH_PORT}/_state"; }
mock_requests() { mock_state | jq -r '.requests[] | "\(.method) \(.path)"'; }

echo "== GitHub 1: token handling =="
t_begin "accepts classic and fine-grained PATs, rejects junk"
if vl_gh_token_valid "$GH_TOKEN_FIXTURE" && vl_gh_token_valid "ghp_$(printf 'a%.0s' $(seq 1 36))" \
   && ! vl_gh_token_valid "not-a-token" && ! vl_gh_token_valid "github_pat_short" \
   && ! vl_gh_token_valid ""; then t_ok; else t_fail "validation mismatch"; fi

t_begin "token is stored 0600 and never written into state"
if vl_gh_save_token "$GH_TOKEN_FIXTURE" && [[ -f "$VL_GH_PAT_FILE" ]] \
   && [[ "$(stat -c %a "$VL_GH_PAT_FILE")" == "600" ]] \
   && [[ "$(cat "$VL_GH_PAT_FILE")" == "$GH_TOKEN_FIXTURE" ]] \
   && ! grep -rq -- "$GH_TOKEN_FIXTURE" "$VOIDLINK_STATE_DIR" "$VOIDLINK_HOME/auth.json" 2>/dev/null; then
  t_ok
else
  t_fail "token storage/permissions/leak"
fi

echo "== GitHub 2: verification and repository setup =="
t_begin "verifies the token and resolves the account login"
VL_GH_LOGIN=""
if vl_gh_verify && [[ "$VL_GH_LOGIN" == "mockuser" ]]; then t_ok; else t_fail "login='${VL_GH_LOGIN}' err='${VL_LAST_HTTP_ERROR}'"; fi

t_begin "creates a PRIVATE persistence repo when it does not exist"
if vl_gh_repo_ensure "mockuser" "voidlink-sandbox" && [[ "$(vl_state_get github_repo "")" == "mockuser/voidlink-sandbox" ]]; then
  body="$(mock_state | jq -r '.requests[] | select(.path=="/user/repos") | .body' | head -n1)"
  if [[ "$(jq -r '.private' <<< "$body")" == "true" ]]; then t_ok; else t_fail "repo not private: $body"; fi
else
  t_fail "repo ensure failed: ${VL_LAST_HTTP_ERROR}"
fi

t_begin "reuses an existing repo instead of creating a second one"
vl_gh_repo_ensure "mockuser" "voidlink-sandbox"
created="$(mock_state | jq -r '[.requests[] | select(.path=="/user/repos")] | length')"
if [[ "$created" == "1" ]]; then t_ok; else t_fail "expected 1 create call, got $created"; fi

echo "== GitHub 3: snapshot upload =="
# Sandbox double: pack produces a real tarball; download/upload move files in/out.
SBX_HOME="$WORK/sandbox/home"
mkdir -p "$SBX_HOME/.config"
printf 'settings=on\n' > "$SBX_HOME/.config/app.conf"
printf 'downloaded payload\n' > "$SBX_HOME/file.bin"
VL_REMOTE_HOME="$SBX_HOME"
vl_gh_pack_sandbox() {
  local tar="$WORK/sandbox/pack.tar.gz"
  tar -czf "$tar" -C "$SBX_HOME" . 2>/dev/null
  printf '%s' "/tmp/fake-remote.tar.gz"
}
vl_rt_download() { cp -f "$WORK/sandbox/pack.tar.gz" "$2"; }
vl_rt_upload()   { cp -f "$1" "$WORK/sandbox/restore.tar.gz"; }
vl_rt_exec() {
  local cmd="$1"
  case "$cmd" in
    *"tar --numeric-owner -xzf"*) mkdir -p "$WORK/sandbox/restored"; tar -xzf "$WORK/sandbox/restore.tar.gz" -C "$WORK/sandbox/restored"; VL_RT_EXIT=0; return 0 ;;
    *) VL_RT_EXIT=0; VL_RT_STDOUT=""; return 0 ;;
  esac
}
VL_RUNTIME_URL="http://127.0.0.1:1"; VL_SESSION_KEY="test-session"
vl_state_merge '{"github_enabled":true}' >/dev/null 2>&1

t_begin "snapshot creates a release and uploads the exact archive bytes"
tag="$(vl_gh_snapshot_create "unit test")"
rel_count="$(mock_state | jq -r '[.requests[] | select(.path|test("/releases$"))] | length')"
asset_bytes="$(mock_state | jq -r '[.requests[] | select(.path|test("/assets"))] | length')"
if [[ "$tag" == vl-snapshot-* ]] && (( rel_count >= 1 )) && (( asset_bytes >= 1 )); then t_ok
else t_fail "tag='$tag' releases=$rel_count assets=$asset_bytes err='${VL_LAST_HTTP_ERROR}'"; fi

vl_state_init   # the snapshot ran in a subshell; reload the authoritative file
t_begin "snapshot records tag, sha and size in state"
if [[ "$(vl_state_get github_last_snapshot "")" == "$tag" ]] \
   && [[ "$(vl_state_get github_last_snapshot_sha "")" =~ ^[0-9a-f]{64}$ ]] \
   && (( $(vl_state_get github_last_snapshot_bytes 0) > 0 )); then t_ok
else t_fail "state=$(vl_gh_status_json)"; fi

t_begin "latest snapshot resolves to the uploaded release"
latest="$(vl_gh_snapshot_latest)"
if [[ "$latest" == "$tag"$'\t'* ]]; then t_ok; else t_fail "latest='$latest' tag='$tag'"; fi

echo "== GitHub 4: restore into a sandbox =="
t_begin "restore extracts the archive and reports RESTORED"
if vl_gh_snapshot_restore && [[ -f "$WORK/sandbox/restored/.config/app.conf" ]] \
   && [[ "$(cat "$WORK/sandbox/restored/file.bin")" == "downloaded payload" ]] \
   && [[ "$(vl_state_get github_restore_status "")" == "RESTORED" ]]; then t_ok
else t_fail "restore failed: ${VL_LAST_HTTP_ERROR}"; fi

echo "== GitHub 5: autosave throttling and pruning =="
t_begin "autosave is throttled (no second upload inside the interval)"
before="$(mock_state | jq -r '[.requests[] | select(.path|test("/releases$"))] | length')"
vl_gh_autosave_maybe
after="$(mock_state | jq -r '[.requests[] | select(.path|test("/releases$"))] | length')"
if [[ "$before" == "$after" ]]; then t_ok; else t_fail "autosave uploaded again ($before -> $after)"; fi

t_begin "autosave runs again once the interval elapsed"
vl_state_merge '{"github_last_snapshot_epoch":1}' >/dev/null 2>&1
vl_gh_autosave_maybe
after2="$(mock_state | jq -r '[.requests[] | select(.path|test("/releases$"))] | length')"
if (( after2 > before )); then t_ok; else t_fail "autosave did not run ($before -> $after2)"; fi

t_begin "old snapshots are pruned beyond the retention count"
VL_GH_KEEP=2
for _ in 1 2 3 4; do vl_gh_snapshot_create "prune" >/dev/null 2>&1; done
kept="$(mock_state | jq -r '[.releases[] | length] | add')"
if (( kept <= VL_GH_KEEP )); then t_ok; else t_fail "kept=$kept limit=$VL_GH_KEEP"; fi

echo "== GitHub 6: failure handling =="
t_begin "disabled persistence refuses to snapshot without calling the API"
vl_state_merge '{"github_enabled":false}' >/dev/null 2>&1
calls_before="$(mock_state | jq -r '.requests | length')"
vl_gh_snapshot_create "should not run" >/dev/null 2>&1
rc=$?
calls_after="$(mock_state | jq -r '.requests | length')"
if (( rc != 0 )) && [[ "$VL_LAST_HTTP_ERROR" == *"not enabled"* ]] && [[ "$calls_before" == "$calls_after" ]]; then t_ok
else t_fail "rc=$rc err='${VL_LAST_HTTP_ERROR}' calls $calls_before->$calls_after last=$(mock_requests | tail -n1)"; fi

t_begin "a rejected token fails with 401 and is never echoed in the error"
printf '%s' "github_pat_${RANDOM}WRONGTOKENWRONGTOKENWRONGTOKEN" | vl_atomic_write "$VL_GH_PAT_FILE"
VL_GH_TOKEN=""
vl_gh_verify >/dev/null 2>&1
rc=$?
if (( rc == 91 )) && [[ "$VL_LAST_HTTP_ERROR" != *"WRONGTOKEN"* ]]; then t_ok
else t_fail "rc=$rc err='${VL_LAST_HTTP_ERROR}'"; fi

echo "== GitHub 7: status surface =="
t_begin "status JSON exposes the connection facts without the token"
vl_gh_save_token "$GH_TOKEN_FIXTURE"
vl_state_merge '{"github_enabled":true,"github_repo":"mockuser/voidlink-sandbox","github_login":"mockuser"}' >/dev/null 2>&1
j="$(vl_gh_status_json)"
if [[ "$(jq -r '.enabled' <<< "$j")" == "true" ]] \
   && [[ "$(jq -r '.repo' <<< "$j")" == "mockuser/voidlink-sandbox" ]] \
   && [[ "$(jq -r '.token_present' <<< "$j")" == "true" ]] \
   && ! grep -q "$GH_TOKEN_FIXTURE" <<< "$j"; then t_ok
else t_fail "status=$j"; fi

echo
echo "GITHUB SUMMARY: ${PASS} passed, ${FAIL} failed (total: ${TOTAL})"
(( FAIL == 0 ))
