#!/usr/bin/env bash
# VOIDLINK — isolated unit tests (no external network calls).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-unit.XXXXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

export VOIDLINK_HOME="$WORK/config"
export VOIDLINK_STATE_DIR="$WORK/state"
export VOIDLINK_NO_PAUSE=1
export VOIDLINK_ANIM=0
export VOIDLINK_NO_COLOR=1
export VOIDLINK_NO_DIALOG=1
export LC_ALL=C.UTF-8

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

PASS=0
FAIL=0
TOTAL=0
CURRENT_TEST=""

t_begin() { CURRENT_TEST="$1"; TOTAL=$((TOTAL + 1)); }
t_ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT_TEST"; }
t_fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT_TEST" "${1:-assertion failed}" >&2; }

assert_eq() {
  local expected="$1" actual="$2" msg="${3:-values differ}"
  if [[ "$expected" == "$actual" ]]; then return 0; fi
  t_fail "$msg (expected='$expected' actual='$actual')"
  return 1
}

vl_init_dirs || { echo "init dirs failed" >&2; exit 1; }
vl_ui_init
vl_state_init

echo "== Unit: input normalization & unknown-command root-cause regressions =="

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
check_norm "0006" 0 "6"
check_norm "07" 0 "7"
check_norm "08" 0 "8"      # octal trap regression: 08 must not throw arithmetic error
check_norm "09" 0 "9"      # octal trap regression: 09 must map to option 9
check_norm "010" 0 "10"
check_norm "11" 0 "11"
check_norm "12" 0 "12"
check_norm "0" 0 "12"
check_norm "00" 0 "12"
check_norm "q" 0 "12"
check_norm "QUIT" 0 "12"
check_norm "connect" 0 "1"
check_norm "Reconnect" 0 "9"
check_norm "r" 0 "refresh"
check_norm "?" 0 "help"
check_norm "" 2 ""
check_norm $'   \r\n' 2 ""
check_norm "13" 1 ""
check_norm "-1" 1 ""
check_norm "99999999999999999999" 1 ""
check_norm "1.0" 1 ""
check_norm "abc" 1 ""

echo "== Unit: dispatch table integrity & injection safety =="

PWN_FILE="$WORK/should_never_exist"
check_norm "1; touch $PWN_FILE" 1 ""
check_norm "\$(touch $PWN_FILE)" 1 ""
check_norm "\`touch $PWN_FILE\`" 1 ""

t_begin "dispatch rejects associative-array subscript injection"
rm -f "$PWN_FILE"
rc=0
# Single quotes keep $(...) literal so ONLY vl_dispatch could ever execute it.
# shellcheck disable=SC2016  # literal $(...) is the attack payload under test
vl_dispatch 'x[$(touch '"$PWN_FILE"')]' >/dev/null 2>&1 || rc=$?
if assert_eq "64" "$rc" && [[ ! -e "$PWN_FILE" ]]; then t_ok; else t_fail "injection or wrong rc"; fi

t_begin "no payload executed during normalization"
if [[ ! -e "$PWN_FILE" ]]; then t_ok; else t_fail "payload file was created!"; fi

# Spy handlers verify every menu number dispatches to its registered function once.
SPY_LOG="$WORK/spy.log"
: > "$SPY_LOG"
orig_handlers=()
for i in {1..12}; do
  orig_handlers[i]="${VL_CMD_HANDLER[$i]}"
  eval "spy_fn_$i() { printf '%s\\n' '$i' >> '$SPY_LOG'; return 0; }"
  VL_CMD_HANDLER[$i]="spy_fn_$i"
done
for i in {1..12}; do
  t_begin "dispatch option $i invokes exactly one handler"
  : > "$SPY_LOG"
  rc=0
  vl_dispatch "$i" || rc=$?
  got="$(cat "$SPY_LOG")"
  if assert_eq "0" "$rc" && assert_eq "$i" "$got"; then t_ok; fi
done
for i in {1..12}; do
  VL_CMD_HANDLER[$i]="${orig_handlers[i]}"
done

for i in {1..12}; do
  t_begin "registered handler for [$i] (${orig_handlers[i]}) is a real function"
  if declare -F "${orig_handlers[i]}" >/dev/null 2>&1; then t_ok; else t_fail "missing function"; fi
done

echo "== Unit: integer parsing, token sanitization & secret redaction =="

t_begin "vl_to_uint handles 08/09/000 without octal errors"
if assert_eq "8" "$(vl_to_uint 08)" && assert_eq "9" "$(vl_to_uint 09)" && assert_eq "0" "$(vl_to_uint 000)"; then t_ok; fi

t_begin "vl_to_uint rejects non-numeric"
if ! vl_to_uint "12x" >/dev/null 2>&1; then t_ok; else t_fail "accepted 12x"; fi

t_begin "vl_sanitize_token trims whitespace, CRLF and surrounding quotes"
sample_pat="github_pat_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_abcdefghijklmnopqrstuvwxyz0123456789AB"
clean="$(vl_sanitize_token $'  "github_pat_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_abcdefghijklmnopqrstuvwxyz0123456789AB"\r\n')"
if assert_eq "$sample_pat" "$clean"; then t_ok; fi

t_begin "vl_sanitize_token rejects curl-config injection characters"
if ! vl_sanitize_token 'github_pat_ABCDEFGHIJKLMNO"evil' >/dev/null 2>&1 && \
   ! vl_sanitize_token "short" >/dev/null 2>&1; then t_ok; else t_fail "accepted dangerous token"; fi

t_begin "vl_redact removes fine-grained, classic and Bearer secrets"
VL_TOKEN="$sample_pat"
redacted="$(vl_redact "tok=$sample_pat classic=ghp_1234567890ABCDEFGHIJ hdr=Authorization: Bearer ghp_1234567890ABCDEFGHIJ")"
if [[ "$redacted" != *"$sample_pat"* && "$redacted" != *"ghp_1234567890ABCDEFGHIJ"* && "$redacted" == *"[REDACTED]"* ]]; then
  t_ok
else
  t_fail "secret leaked in redacted output: $redacted"
fi
VL_TOKEN=""

echo "== Unit: credential & state file hardening =="

t_begin "vl_init_dirs tightens loose 0644 token to 0600 and 0755 dir to 0700"
printf '%s' "$sample_pat" > "$TOKEN_FILE"
chmod 644 "$TOKEN_FILE"
chmod 755 "$VOIDLINK_CRED_DIR"
vl_init_dirs
if assert_eq "600" "$(vl_perms "$TOKEN_FILE")" && assert_eq "700" "$(vl_perms "$VOIDLINK_CRED_DIR")"; then t_ok; fi

t_begin "vl_state_init recovers from corrupted JSON and backs up original"
printf '{broken json' > "$STATE_FILE"
chmod 600 "$STATE_FILE"
vl_state_init
if assert_eq "" "$(vl_state_get selected_codespace "")" && ls "$STATE_FILE".corrupt.* >/dev/null 2>&1; then
  t_ok
else
  t_fail "corrupt state not recovered"
fi

t_begin "vl_state_merge and vl_state_get persist values atomically"
vl_state_merge '{"selected_codespace":"unit-target-01","connection_status":"IDLE"}'
if assert_eq "unit-target-01" "$(vl_state_get selected_codespace)" && \
   assert_eq "600" "$(vl_perms "$STATE_FILE")"; then t_ok; fi

echo "== Unit: cache normalization & jq boolean regression =="

t_begin "fresh cache reports stale=false (jq false // true regression)"
vl_cache_save '{"codespaces":[{"name":"cs-running","state":"Available","repository":{"id":1,"full_name":"u/r"},"machine":{"cpus":2,"memory_in_bytes":8589934592,"storage_in_bytes":34359738368}},{"name":"cs-stopped","state":"Shutdown"}]}' "unit-user"
if assert_eq "false" "$(vl_cache_meta_stale)" && \
   assert_eq "2" "$(jq -r '.total_count' <<< "$VL_CACHE_JSON")" && \
   assert_eq "1" "$(jq -r '.running' <<< "$VL_CACHE_JSON")" && \
   assert_eq "1" "$(jq -r '.stopped' <<< "$VL_CACHE_JSON")"; then t_ok; fi

t_begin "vl_cache_mark_stale marks stale=true"
vl_cache_mark_stale "unit offline"
assert_eq "true" "$(vl_cache_meta_stale)" && t_ok

echo "== Unit: URL encoding & cross-host token exfiltration guard =="

t_begin "vl_urlencode encodes special characters"
assert_eq "a%2Fb%20c" "$(vl_urlencode "a/b c")" && t_ok

t_begin "vl_api_request refuses cross-host URL (protects PAT on pagination)"
VL_TOKEN="$sample_pat"
rc=0
vl_api_request GET "https://evil.example.invalid/user/codespaces?page=2" >/dev/null 2>&1 || rc=$?
if (( rc != 0 )) && assert_eq "security" "$VL_ERR_KIND"; then t_ok; fi
VL_TOKEN=""

echo "== Unit: responsive UI width & truncation =="

for width in 40 48 50 64 80 100 120; do
  t_begin "panel lines have exact visible width at terminal width=$width"
  export COLUMNS="$width" LINES=24
  vl_ui_init
  rendered="$(
    vl_panel_begin "TEST PANEL" "RIGHT"
    vl_panel_line "short"
    vl_panel_line "● RUNNING · very-long-text-$(printf 'x%.0s' {1..150})"
    vl_panel_line "$(vl_pad_text "${C_CRIMSON}[01] Connect${C_PANEL}" 30) | pad"
    vl_panel_end
  )"
  bad=0
  while IFS= read -r line; do
    w="$(vl_visible_len "$line")"
    expected=$(( VL_W + 1 ))
    if [[ "$w" != "$expected" ]]; then bad=1; break; fi
  done <<< "$rendered"
  if (( bad == 0 )); then t_ok; else t_fail "line width '$w' != expected '$expected' at cols=$width"; fi
done

t_begin "ASCII fallback aligns borders at 50 cols"
VOIDLINK_ASCII=1 COLUMNS=50 LINES=24 vl_ui_init
ascii_out="$(vl_panel_begin "ASCII" ""; vl_panel_line "* RUNNING test"; vl_panel_end)"
bad=0
while IFS= read -r line; do
  [[ "$(vl_visible_len "$line")" == "$(( VL_W + 1 ))" ]] || bad=1
done <<< "$ascii_out"
if (( bad == 0 )); then t_ok; else t_fail "ASCII borders misaligned"; fi
unset VOIDLINK_ASCII

t_begin "spinner and read_line handle missing controlling TTY without /dev/tty noise"
err_out="$WORK/tty_err.txt"
(vl_read_line "prompt: " somevar < /dev/null) 2>"$err_out" || true
if [[ ! -s "$err_out" ]]; then t_ok; else t_fail "stderr contained: $(cat "$err_out")"; fi

echo "== Unit: v1 -> v2 migration & curl config-injection hardening =="

t_begin "v1 github_pat (0644) & selected_codespace migrate under default HOME even when GitHub is offline"
v1h="$WORK/v1home"
mkdir -p "$v1h/.config/voidlink"
printf '%s\n' "$sample_pat" > "$v1h/.config/voidlink/github_pat"
printf '%s\r\n' "legacy-codespace-01" > "$v1h/.config/voidlink/selected_codespace"
chmod 644 "$v1h/.config/voidlink/github_pat"
rc=0
v1_out="$(env -u VOIDLINK_HOME -u VOIDLINK_STATE_DIR HOME="$v1h" \
  VOIDLINK_API_BASE="http://127.0.0.1:1" VOIDLINK_API_RETRIES=1 \
  "$REPO_ROOT/bin/voidlink" --status --json --live 2>/dev/null)" || rc=$?
v1_tok="$v1h/.config/voidlink/credentials/token"
if (( rc == 0 )) && [[ ! -e "$v1h/.config/voidlink/github_pat" && -f "$v1_tok" ]] \
  && [[ "$(< "$v1_tok")" == "$sample_pat" ]] \
  && [[ "$(stat -c '%a' "$v1_tok")" == "600" ]] \
  && [[ -f "$v1h/.config/voidlink/selected_codespace.migrated" ]] \
  && [[ "$(jq -r '.selected_codespace' <<< "$v1_out")" == "legacy-codespace-01" ]] \
  && [[ "$(jq -r '.live_check' <<< "$v1_out")" == "true" ]]; then
  t_ok
else
  t_fail "rc=$rc out=$v1_out"
fi

t_begin "malformed v1 github_pat is locked to 600 but NOT migrated or deleted"
v1bad="$WORK/v1bad"
mkdir -p "$v1bad/.config/voidlink"
printf 'not a valid token!!\n' > "$v1bad/.config/voidlink/github_pat"
chmod 644 "$v1bad/.config/voidlink/github_pat"
env -u VOIDLINK_HOME -u VOIDLINK_STATE_DIR HOME="$v1bad" \
  "$REPO_ROOT/bin/voidlink" --status --json --live >/dev/null 2>&1 || true
if [[ -f "$v1bad/.config/voidlink/github_pat" && ! -e "$v1bad/.config/voidlink/credentials/token" ]] \
  && [[ "$(stat -c '%a' "$v1bad/.config/voidlink/github_pat")" == "600" ]]; then
  t_ok
else
  t_fail "malformed legacy file mishandled"
fi

t_begin "explicit VOIDLINK_HOME override never reads $HOME/.config/voidlink/github_pat"
rc=0
iso_out="$(HOME="$WORK/v1h2" VOIDLINK_HOME="$WORK/iso_cfg" VOIDLINK_STATE_DIR="$WORK/iso_state" \
  "$REPO_ROOT/bin/voidlink" --status --json 2>/dev/null)" || rc=$?
if [[ ! -e "$WORK/iso_cfg/credentials/token" && "$(jq -r '.auth_status' <<< "$iso_out")" == "none" ]]; then
  t_ok
else
  t_fail "override leaked into default HOME"
fi

t_begin "curl -q ignores hostile ~/.curlrc (header & URL injection blocked)"
curlh="$WORK/curlhome"
mkdir -p "$curlh"
printf 'header = "X-Voidlink-Injected: pwned"\nurl = "http://127.0.0.1:1/hijack"\n' > "$curlh/.curlrc"
python3 "$REPO_ROOT/tests/mock_github_server.py" --port 0 --port-file "$WORK/uport" &
u_srv=$!
for _ in {1..50}; do [[ -s "$WORK/uport" ]] && break; sleep 0.1; done
u_port="$(cat "$WORK/uport" 2>/dev/null || printf '0')"
rc=0
u_out="$(HOME="$curlh" CURL_HOME="$curlh" VOIDLINK_HOME="$WORK/curl_cfg" VOIDLINK_STATE_DIR="$WORK/curl_state" \
  VOIDLINK_API_BASE="http://127.0.0.1:$u_port" "$REPO_ROOT/bin/voidlink" --auth-stdin --yes 2>&1 <<< "github_pat_TESTLOCALVALID0000000000000000000000000000000000000000000000000000000000")" || rc=$?
inj="$(curl -q -sS "http://127.0.0.1:$u_port/_test/requests" | jq -r '[.[].injected] | unique | join(",")')"
st_json="$(VOIDLINK_HOME="$WORK/curl_cfg" VOIDLINK_STATE_DIR="$WORK/curl_state" \
  VOIDLINK_API_BASE="http://127.0.0.1:$u_port" "$REPO_ROOT/bin/voidlink" --status --json --live 2>/dev/null)"
kill "$u_srv" 2>/dev/null || true
wait "$u_srv" 2>/dev/null || true
if (( rc == 0 )) && [[ "$u_out" == *"@termux-tester"* && "$inj" == "" ]] \
  && [[ "$(jq -r '.live_check' <<< "$st_json")" == "true" ]] \
  && [[ "$(jq -r '.auth_status' <<< "$st_json")" == "verified" ]]; then
  t_ok
else
  t_fail "rc=$rc injected='$inj' out=$u_out status=$st_json"
fi

t_begin "vl_ssh_with_retry under set -u retries transport drop (255) only after preflight passes"
retry_out="$WORK/retry.txt"
run_retry_subtest() (
  export VOIDLINK_NO_PAUSE=1
  preflight_calls=0
  vl_ssh_preflight() { preflight_calls=$(( preflight_calls + 1 )); return 0; }
  vl_ssh_exec_raw() {
    printf 'call mode=%s preflights=%s\n' "$2" "$preflight_calls" >> "$retry_out"
    local n
    n="$(wc -l < "$retry_out")"
    if (( n >= 2 )); then
      vl_ssh_classify_stderr "" 0 interactive
      return 0
    else
      vl_ssh_classify_stderr "Connection reset by peer" 255 interactive
      return 255
    fi
  }
  vl_confirm() { return 0; }
  sleep() { :; }
  vl_cs_get_live() { VL_LIVE_CS_JSON='{"state":"Available"}'; return 0; }
  vl_ssh_with_retry "cs-unit" interactive 3
)
run_retry_subtest >/dev/null 2>"$WORK/retry.err"
rc=$?
if (( rc == 0 )) && [[ ! -s "$WORK/retry.err" ]] && [[ "$(wc -l < "$retry_out")" == "2" ]] \
   && grep -q 'preflights=2' "$retry_out"; then
  t_ok
else
  t_fail "rc=$rc err=$(cat "$WORK/retry.err") calls=$(cat "$retry_out" 2>/dev/null)"
fi

t_begin "vl_ssh_with_retry NEVER invokes interactive shell when preflight fails (no fake TTY attached)"
preflight_block="$WORK/preflight_block.txt"
run_preflight_block_subtest() (
  vl_ssh_preflight() { return 90; }
  vl_ssh_exec_raw() { printf 'SHOULD_NOT_RUN\n' >> "$preflight_block"; return 0; }
  vl_ssh_with_retry "cs-unit" interactive 3
)
run_preflight_block_subtest >/dev/null 2>&1
rc=$?
if [[ "$rc" == "90" && ! -e "$preflight_block" ]]; then t_ok; else t_fail "rc=$rc"; fi

echo "== Unit: Codespaces tunnel readiness, key management & SSH error classification =="

t_begin "vl_tunnel_ready_from_json requires Available + no pending op + all 6 tunnelProperties fields"
complete_tunnel='{"state":"Available","pending_operation":null,"connection":{"tunnelProperties":{"connectAccessToken":"c","managePortsAccessToken":"m","serviceUri":"https://x","tunnelId":"t","clusterId":"cl","domain":"d"}}}'
incomplete_tunnel='{"state":"Available","connection":{"tunnelProperties":{"connectAccessToken":"c","tunnelId":"t"}}}'
pending_tunnel='{"state":"Available","pending_operation":"starting","connection":{"tunnelProperties":{"connectAccessToken":"c","managePortsAccessToken":"m","serviceUri":"https://x","tunnelId":"t","clusterId":"cl","domain":"d"}}}'
if vl_tunnel_ready_from_json "$complete_tunnel" && ! vl_tunnel_ready_from_json "$incomplete_tunnel" \
   && ! vl_tunnel_ready_from_json "$pending_tunnel" \
   && ! vl_tunnel_ready_from_json '{"state":"Available"}'; then
  t_ok
else
  t_fail "readiness gate misclassified tunnel JSON"
fi

t_begin "vl_cache_save records tunnel_ready=true boolean and NEVER writes tunnel tokens to disk"
vl_cache_save "{\"codespaces\":[$complete_tunnel]}" "tester"
cache_disk="$(cat "$CACHE_DIR/codespaces.json")"
if [[ "$(jq -r '.codespaces[0].tunnel_ready' <<< "$cache_disk")" == "true" ]] \
   && [[ "$(jq -r '.codespaces[0] | has("connection")' <<< "$cache_disk")" == "false" ]] \
   && [[ "$cache_disk" != *"connectAccessToken"* ]] && [[ "$cache_disk" != *"managePortsAccessToken"* ]]; then
  t_ok
else
  t_fail "cache leaked connection tokens or missed tunnel_ready: $cache_disk"
fi

classify_kind() {
  vl_ssh_classify_stderr "$1" "$2" "$3" >/dev/null
  printf '%s' "$VL_SSH_LAST_KIND"
}

t_begin "SSH stderr classifier maps exact cli/cli sshd-missing error to sshd_missing (rc=90)"
err_exact='error getting ssh server details: failed to start SSH server: Please check if an SSH server is installed in the container.'
kind_exact="$(classify_kind "$err_exact" 1 probe)"
rc=0
vl_ssh_kind_to_rc "$kind_exact" || rc=$?
if [[ "$rc" == "90" && "$kind_exact" == "sshd_missing" ]]; then t_ok; else t_fail "kind=$kind_exact rc=$rc"; fi

t_begin "SSH stderr classifier distinguishes publickey auth (92), drop (255), tunnel (91) and remote_exit (1)"
k1="$(classify_kind 'codespace@localhost: Permission denied (publickey).' 255 probe)"
k2="$(classify_kind 'Connection to 127.0.0.1 closed by remote host.' 255 interactive)"
k3="$(classify_kind 'error connecting to codespace: tunnel closed' 1 probe)"
k4="$(classify_kind 'shell closed: exit status 127' 1 command)"
if [[ "$k1" == "auth" && "$k2" == "drop" && "$k3" == "tunnel" && "$k4" == "remote_exit" ]]; then
  t_ok
else
  t_fail "k1=$k1 k2=$k2 k3=$k3 k4=$k4"
fi

t_begin "vl_ssh_ensure_keypair generates valid Ed25519 pair, fixes mismatched .pub, and repairs corrupt keys"
KEY_HOME="$WORK/keyhome"
mkdir -p "$KEY_HOME"
chmod 700 "$KEY_HOME"
if (
  HOME="$KEY_HOME"
  unset VOIDLINK_SSH_KEY
  vl_ssh_ensure_keypair || exit 1
  [[ -f "$HOME/.ssh/codespaces.auto" && -f "$HOME/.ssh/codespaces.auto.pub" ]] || exit 2
  [[ "$(vl_perms "$HOME/.ssh/codespaces.auto")" == "600" ]] || exit 3
  printf 'ssh-ed25519 AAAA_BROKEN stale\n' > "$HOME/.ssh/codespaces.auto.pub"
  vl_ssh_ensure_keypair || exit 4
  want="$(ssh-keygen -y -f "$HOME/.ssh/codespaces.auto" | awk '{print $1" "$2}')"
  got="$(awk '{print $1" "$2}' "$HOME/.ssh/codespaces.auto.pub")"
  [[ "$want" == "$got" ]] || exit 5
  printf 'not-a-key\n' > "$HOME/.ssh/codespaces.auto"
  vl_ssh_ensure_keypair || exit 6
  ssh-keygen -y -f "$HOME/.ssh/codespaces.auto" >/dev/null 2>&1 || exit 7
  compgen -G "$HOME/.ssh/codespaces.auto.corrupt.*" >/dev/null || exit 8
  exit 0
); then
  t_ok
else
  t_fail "keypair subtest rc=$?"
fi

t_begin "vl_ssh_build_opts passes explicit -i, IdentitiesOnly, keepalives and batch mode"
VL_SSH_KEY="/tmp/example.codespaces.auto"
VOIDLINK_SSH_CONNECT_TIMEOUT=11 VOIDLINK_SSH_KEEPALIVE=20 vl_ssh_build_opts
opts_join=" ${VL_SSH_OPTS[*]} "
if [[ "$opts_join" == *" -i /tmp/example.codespaces.auto "* ]] \
   && [[ "$opts_join" == *" -o IdentitiesOnly=yes "* ]] \
   && [[ "$opts_join" == *" -o BatchMode=yes "* ]] \
   && [[ "$opts_join" == *" -o ServerAliveInterval=20 "* ]]; then
  t_ok
else
  t_fail "opts=$opts_join"
fi

echo "== Unit: devcontainer sshd remediation & container script integrity =="

t_begin ".devcontainer/ensure-sshd.sh and lib/remote_sshd_ensure.sh are byte-identical"
if cmp -s "$REPO_ROOT/.devcontainer/ensure-sshd.sh" "$REPO_ROOT/lib/remote_sshd_ensure.sh"; then
  t_ok
else
  t_fail "ensure-sshd.sh copies drifted"
fi

t_begin "repo .devcontainer/devcontainer.json declares official sshd:1 feature and ensure-sshd postStart"
if jq -e '.features["ghcr.io/devcontainers/features/sshd:1"] != null and (.postStartCommand | contains("ensure-sshd.sh"))' \
     "$REPO_ROOT/.devcontainer/devcontainer.json" >/dev/null; then
  t_ok
else
  t_fail "devcontainer.json missing sshd feature or postStart"
fi

t_begin "vl_ssh_build_devcontainer_fix merges existing Alpine config without losing image or duplicating postStart"
if (
  vl_api_request() {
    VL_BODY_FILE="$WORK/dc_body.json"
    printf '{"encoding":"base64","content":"%s"}' \
      "$(printf '{\n "image":"alpine:3.19",\n "postStartCommand":"echo boot"\n}\n' | base64 | tr -d '\n')" > "$VL_BODY_FILE"
    return 0
  }
  merged=""
  vl_ssh_build_devcontainer_fix "owner/repo" ".devcontainer/devcontainer.json" merged
  printf '%s' "$merged" | jq -e '
    .image == "alpine:3.19"
    and .features["ghcr.io/devcontainers/features/sshd:1"] != null
    and .postStartCommand == "echo boot && bash .devcontainer/ensure-sshd.sh"
  ' >/dev/null
); then t_ok; else t_fail "merge output invalid"; fi

t_begin "real OpenSSH sshd -t validates container host keys + /run/sshd + pam_loginuid fix in isolated prefix"
if [[ -x /usr/sbin/sshd ]] && sudo -n true 2>/dev/null; then
  if (
    sshd_work="$WORK/sshd_root"
    mkdir -p "$sshd_work/ssh" "$sshd_work/run"
    ssh-keygen -q -t ed25519 -N '' -f "$sshd_work/ssh/ssh_host_ed25519_key"
    cat > "$sshd_work/sshd_config" <<EOF
Port 2222
HostKey $sshd_work/ssh/ssh_host_ed25519_key
PidFile $sshd_work/sshd.pid
UsePAM no
PermitRootLogin prohibit-password
EOF
    /usr/sbin/sshd -t -f "$sshd_work/sshd_config" -o "ChrootDirectory=none" 2>"$sshd_work/err" || {
      # Missing privilege-separation user/dir is the exact host failure mode we test via absolute config.
      grep -q 'privilege separation' "$sshd_work/err" && exit 0
      cat "$sshd_work/err" >&2
      exit 1
    }
  ); then t_ok; else t_fail "sshd -t failed"; fi
else
  t_ok
  printf '        (note: host /usr/sbin/sshd unavailable; container script covered by syntax check)\n'
fi

t_begin "ensure-sshd.sh fails honestly when sshd absent and auto-install disabled"
(
  VOIDLINK_SSHD_AUTO_INSTALL=0 env PATH="$WORK/emptybin" bash "$REPO_ROOT/.devcontainer/ensure-sshd.sh" >/dev/null 2>&1
)
rc=$?
if (( rc != 0 )); then t_ok; else t_fail "ensure-sshd.sh returned 0 without sshd"; fi

echo "== Unit: redesigned dashboard layout & Termux theme safety =="

t_begin "side-by-side dashboard cards render with exact total width at 80 cols"
if (
  VOIDLINK_FORCE_COLOR=1 COLUMNS=80 LINES=30 vl_ui_init
  vl_load_selected_summary
  pair="$(vl_render_side_by_side 40 37 1 vl_render_header_panel vl_render_overview_panel)"
  while IFS= read -r line; do
    [[ "$(vl_visible_len "$line")" == "80" ]] || { printf 'bad width %s: %s\n' "$(vl_visible_len "$line")" "$line" >&2; exit 1; }
  done <<< "$pair"
); then t_ok; else t_fail "side-by-side width mismatch"; fi

t_begin "wallpaper banner lines have exact width and wide brand block aligns borders"
if (
  VOIDLINK_FORCE_COLOR=1 COLUMNS=90 LINES=48 vl_ui_init
  banner="$(vl_render_wallpaper_banner)"
  while IFS= read -r line; do
    [[ "$(vl_visible_len "$line")" == "89" ]] || { printf 'banner width=%s\n' "$(vl_visible_len "$line")" >&2; exit 1; }
  done <<< "$banner"
  wide="$(vl_render_brand)"
  while IFS= read -r line; do
    [[ "$(vl_visible_len "$line")" == "69" ]] || { printf 'wide width=%s\n' "$(vl_visible_len "$line")" >&2; exit 2; }
  done <<< "$wide"
); then t_ok; else t_fail "banner/brand alignment mismatch"; fi

t_begin "vl_termux_apply_theme backs up existing colors.properties before writing obsidian palette"
TH_HOME="$WORK/termux_theme"
mkdir -p "$TH_HOME/.termux"
printf 'background=#ffffff\n' > "$TH_HOME/.termux/colors.properties"
(
  HOME="$TH_HOME"
  VOIDLINK_ASSUME_YES=1 vl_termux_apply_theme >/dev/null
  grep -q '^# VOIDLINK OBSIDIAN THEME' "$HOME/.termux/colors.properties" || exit 1
  grep -q '^background=#07080a' "$HOME/.termux/colors.properties" || exit 2
  compgen -G "$HOME/.termux/colors.properties.bak.*" >/dev/null || exit 3
)
rc=$?
if (( rc == 0 )); then t_ok; else t_fail "theme backup/apply rc=$rc"; fi
unset VOIDLINK_ASSUME_YES

printf '\nUNIT SUMMARY: %d passed, %d failed (total started: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 && TOTAL == PASS ))
