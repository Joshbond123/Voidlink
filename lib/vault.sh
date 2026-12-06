# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — independent off-sandbox encrypted persistence vault.
# OpenHands preserves sandbox disk across pause/resume, NOT guaranteed across ERROR/MISSING
# replacement or deletion. Cloud custom secrets are write-only upstream and are NEVER used
# as a readable backup store. Backups run INSIDE the sandbox and stream directly to the
# user's external repository (zero sandbox files staged on the phone).
[[ -n "${_VOIDLINK_VAULT_LOADED:-}" ]] && return 0
_VOIDLINK_VAULT_LOADED=1

VAULT_META_FILE="$VOIDLINK_HOME/vault.json"
VAULT_CRED_FILE="$VOIDLINK_CRED_DIR/vault_secret.json"

VL_VAULT_MODE="none"          # none | restic | https-archive
VL_VAULT_REPO_HINT=""
VL_VAULT_URL=""               # https-archive full URL (RAM only unless user opts to remember)
VL_VAULT_PASSWORD=""          # RAM only unless user opts to remember in 0600 vault_secret.json
VL_VAULT_AUTH_HEADER=""
VL_VAULT_ENV_JSON='{}'        # RESTIC_* / AWS_* / B2_* / RCLONE_* env map (RAM)
VL_VAULT_LAST_SNAPSHOT=""
VL_VAULT_AUTO_ON_PAUSE=1
VL_VAULT_INCLUDE_SYSTEM=1
VL_VAULT_VERIFIED_AT=""
VL_VAULT_JOB_ACTIVE=0

# Strip userinfo and sensitive query parameters before displaying or persisting a repo URL.
vl_vault_redact_url() {
  local u="${1-}"
  # Remove user:pass@ in authority.
  u="$(sed -E 's#(://)[^/@[:space:]]+:[^/@[:space:]]+@#\1[REDACTED]@#' <<< "$u")"
  # Mask common signed URL / token query params.
  u="$(sed -E 's/((X-Amz-Signature|X-Goog-Signature|sig|signature|token|access_token|password|X-Amz-Security-Token)=)[^&[:space:]]+/\1[REDACTED]/gI' <<< "$u")"
  vl_redact "$u"
}

vl_vault_load() {
  if [[ -s "$VAULT_META_FILE" ]] && jq -e 'type == "object"' "$VAULT_META_FILE" >/dev/null 2>&1; then
    VL_VAULT_MODE="$(jq -r '.mode // "none"' "$VAULT_META_FILE")"
    VL_VAULT_REPO_HINT="$(jq -r '.repo_hint // ""' "$VAULT_META_FILE")"
    VL_VAULT_LAST_SNAPSHOT="$(jq -r '.last_snapshot_id // ""' "$VAULT_META_FILE")"
    [[ "$(jq -r '.auto_on_pause // true' "$VAULT_META_FILE")" == "false" ]] && VL_VAULT_AUTO_ON_PAUSE=0 || VL_VAULT_AUTO_ON_PAUSE=1
    [[ "$(jq -r '.include_system // true' "$VAULT_META_FILE")" == "false" ]] && VL_VAULT_INCLUDE_SYSTEM=0 || VL_VAULT_INCLUDE_SYSTEM=1
    VL_VAULT_VERIFIED_AT="$(jq -r '.last_verified_at // ""' "$VAULT_META_FILE")"
  fi
  if [[ -s "$VAULT_CRED_FILE" ]] && jq -e 'type == "object"' "$VAULT_CRED_FILE" >/dev/null 2>&1; then
    chmod 600 "$VAULT_CRED_FILE" 2>/dev/null || true
    VL_VAULT_PASSWORD="$(jq -r '.password // ""' "$VAULT_CRED_FILE")"
    VL_VAULT_URL="$(jq -r '.url // ""' "$VAULT_CRED_FILE")"
    VL_VAULT_AUTH_HEADER="$(jq -r '.auth_header // ""' "$VAULT_CRED_FILE")"
    VL_VAULT_ENV_JSON="$(jq -c '.env // {}' "$VAULT_CRED_FILE")"
  fi
}

vl_vault_save_meta() {
  local mode="$1" hint="$2"
  VL_VAULT_MODE="$mode"
  VL_VAULT_REPO_HINT="$(vl_vault_redact_url "$hint")"
  local snap_flag="false" now
  now="$(vl_iso8601)"
  [[ "$mode" != "none" ]] && snap_flag="true"
  [[ -z "${VL_VAULT_VERIFIED_AT:-}" ]] && VL_VAULT_VERIFIED_AT="$now"
  local ab="true" is="true"
  (( VL_VAULT_AUTO_ON_PAUSE )) || ab="false"
  (( VL_VAULT_INCLUDE_SYSTEM )) || is="false"
  local meta
  meta="$(jq -nc \
    --arg mode "$mode" --arg hint "$VL_VAULT_REPO_HINT" --arg sid "$VL_VAULT_LAST_SNAPSHOT" \
    --arg now "$now" --argjson ab "$ab" --argjson is "$is" \
    '{schema_version: 3, mode: $mode, repo_hint: $hint, last_snapshot_id: $sid,
      last_verified_at: $now, auto_on_pause: $ab, include_system: $is}')"
  vl_atomic_write_str "$VAULT_META_FILE" "$meta" || return 1
  vl_state_merge "$(jq -nc --arg k "$mode" --argjson c "$snap_flag" '{snapshot_kind:$k, snapshot_configured:$c}')" || true
  return 0
}

vl_vault_save_secret() {
  local remember="$1"
  if [[ "$remember" != "1" ]]; then
    rm -f "$VAULT_CRED_FILE" 2>/dev/null || true
    return 0
  fi
  local json
  json="$(jq -nc \
    --arg pw "$VL_VAULT_PASSWORD" --arg url "$VL_VAULT_URL" --arg ah "$VL_VAULT_AUTH_HEADER" \
    --argjson env "${VL_VAULT_ENV_JSON:-{\}}" \
    '{password: $pw, url: $url, auth_header: $ah, env: $env}')"
  vl_atomic_write_str "$VAULT_CRED_FILE" "$json"
}

vl_vault_has_credentials() {
  [[ "$VL_VAULT_MODE" != "none" ]] || return 1
  [[ -n "${VL_VAULT_PASSWORD:-}" ]] || return 1
  if [[ "$VL_VAULT_MODE" == "https-archive" ]]; then
    [[ -n "${VL_VAULT_URL:-}" ]]
  else
    [[ -n "$(jq -r '.RESTIC_REPOSITORY // ""' <<< "${VL_VAULT_ENV_JSON:-{\}}")" ]]
  fi
}

vl_vault_prompt_password() {
  [[ -n "${VL_VAULT_PASSWORD:-}" ]] && return 0
  local pw=""
  vl_read_secret "  Vault encryption passphrase: " pw || return 1
  if (( ${#pw} < 8 )); then
    vl_notify ERROR "Vault passphrase must be at least 8 characters."
    return 1
  fi
  VL_VAULT_PASSWORD="$pw"
  return 0
}

# Start a job inside the sandbox; nothing executes on the phone.
vl_vault_start_restic() {
  local use_sudo="$1"
  shift
  local env_map
  env_map="$(jq -c --arg pw "$VL_VAULT_PASSWORD" '. + {RESTIC_PASSWORD: $pw}' <<< "${VL_VAULT_ENV_JSON:-{\}}")"
  local sb="false"
  (( use_sudo )) && sb="true"
  vl_bridge_req POST /vault/start "$(jq -nc \
    --argjson args "$(printf '%s\n' "$@" | jq -R . | jq -sc .)" \
    --argjson env "$env_map" --argjson sudo "$sb" \
    '{tool:"restic", args:$args, env:$env, use_sudo:$sudo}')" 30
}

# Synchronous short restic call (init / snapshots / check) via job + wait (quiet).
vl_vault_restic_sync() {
  local use_sudo="$1"
  shift
  local started
  started="$(vl_vault_start_restic "$use_sudo" "$@")" || return 1
  if [[ "$(jq -r '.started // false' <<< "$started")" != "true" ]]; then
    printf '%s\n' "$(jq -r '.error // "restic start failed"' <<< "$started")" >&2
    return 1
  fi
  local jid seq=0 st
  jid="$(jq -r '.id' <<< "$started")"
  while :; do
    st="$(vl_bridge_req GET "/vault/status?id=${jid}&since=${seq}" "" 15)" || return 1
    seq="$(jq -r '.seq // 0' <<< "$st")"
    [[ "$(jq -r '.running' <<< "$st")" == "true" ]] || break
    sleep 0.5
  done
  local lines rc
  rc="$(jq -r '.exit_code // 1' <<< "$st")"
  lines="$(jq -r '[.lines[]? | .[2]] | join("\n")' <<< "$(vl_bridge_req GET "/vault/status?id=${jid}&since=0" "" 15)")"
  printf '%s' "$lines"
  return "${rc:-1}"
}

# Ensure restic exists inside the sandbox (installed remotely; never on Termux).
vl_vault_ensure_restic() {
  local v
  v="$(vl_vault_start_restic 0 --version 2>/dev/null || true)"
  if [[ "$(jq -r '.started // false' <<< "$v")" == "true" ]]; then
    return 0
  fi
  if [[ "$(jq -r '.missing // ""' <<< "$v")" != "restic" ]]; then
    vl_notify ERROR "Cannot query restic in sandbox: $(jq -r '.error // "unknown"' <<< "$v")"
    return 1
  fi
  vl_spinner_start "Installing restic inside OpenHands sandbox (remote only)"
  local rc=0
  vl_remote_exec 'set -e
    mkdir -p "$HOME/.local/bin"
    if command -v apt-get >/dev/null 2>&1 && { [ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null; }; then
      S=""; [ "$(id -u)" = 0 ] || S="sudo -n"
      $S env DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
      if $S env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq restic >/dev/null 2>&1; then
        command -v restic && exit 0
      fi
    fi
    arch=$(uname -m)
    case "$arch" in x86_64|amd64) ra=amd64 ;; aarch64|arm64) ra=arm64 ;; armv7l) ra=arm ;; *) echo "unsupported arch $arch"; exit 1 ;; esac
    url=$(curl -fsSL https://api.github.com/repos/restic/restic/releases/latest | jq -r ".assets[]?.browser_download_url | select(endswith(\"linux_${ra}.bz2\"))" | head -n1)
    [ -n "$url" ] || { echo "no restic release asset"; exit 1; }
    curl -fsSL "$url" | bunzip2 > "$HOME/.local/bin/restic"
    chmod 700 "$HOME/.local/bin/restic"
    "$HOME/.local/bin/restic" version' 1 240 >/dev/null || rc=$?
  if (( rc != 0 )); then
    vl_spinner_stop FAIL "Failed to install restic inside sandbox (exit=$rc)."
    return 1
  fi
  vl_spinner_stop OK "restic installed inside sandbox."
  return 0
}

# Poll a sandbox vault job, optionally streaming new progress lines to the terminal.
vl_vault_wait_job() {
  local jid="$1" label="${2:-Vault job}" quiet="${3:-0}"
  local seq=0 st line last_lines="" spins=0
  VL_VAULT_JOB_ACTIVE=1
  VL_OP_ACTIVE=1
  vl_bridge_req POST /busy '{"key":"vault-job","ttl":600}' >/dev/null 2>&1 || true
  while :; do
    st="$(vl_bridge_req GET "/vault/status?id=${jid}&since=${seq}" "" 20)" || {
      VL_VAULT_JOB_ACTIVE=0; VL_OP_ACTIVE=0
      vl_notify ERROR "Lost contact with sandbox during $label: ${VL_LAST_HTTP_ERROR}"
      return 1
    }
    seq="$(jq -r '.seq // 0' <<< "$st")"
    while IFS=$'\t' read -r _s _t line; do
      [[ -z "$line" ]] && continue
      line="$(vl_redact "$line")"
      last_lines="${last_lines}${line}"$'\n'
      if [[ ${#last_lines} -gt 4000 ]]; then last_lines="${last_lines: -4000}"; fi
      if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
        (( quiet )) || printf '  %b│%b %s\n' "$C_BORDER" "$C_RESET" "${line:0:140}" >&2
      elif (( quiet == 0 )); then
        printf '  %b│%b %s\n' "$C_BORDER" "$C_RESET" "${line:0:140}"
      elif declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
        vl_spinner_update "$label: ${line:0:60}"
      fi
    done < <(jq -r '.lines[]? | [.[0], .[1], .[2]] | @tsv' <<< "$st")
    if [[ "$(jq -r '.running' <<< "$st")" != "true" ]]; then
      break
    fi
    spins=$(( spins + 1 ))
    if (( spins % 10 == 0 )); then
      vl_bridge_req POST /busy '{"key":"vault-job","ttl":600}' >/dev/null 2>&1 || true
      vl_platform_keepalive || true
    fi
    sleep 1
  done
  VL_VAULT_JOB_ACTIVE=0
  VL_OP_ACTIVE=0
  VL_VAULT_LAST_OUTPUT="$last_lines"
  local rc
  rc="$(jq -r '.exit_code // 1' <<< "$st")"
  vl_is_uint "$rc" || rc=1
  return "$rc"
}

vl_vault_backup() {
  local reason="${1:-manual}" quiet="${2:-0}"
  if ! vl_vault_has_credentials; then
    vl_log INFO "Skipping vault backup ($reason): vault not configured or passphrase not loaded"
    return 2
  fi
  vl_log INFO "Starting off-sandbox vault backup (mode=$VL_VAULT_MODE reason=$reason)"
  local rc=0 snap_id=""
  if [[ "$VL_VAULT_MODE" == "https-archive" ]]; then
    local rb="false"
    (( VL_VAULT_INCLUDE_SYSTEM )) && [[ "${VL_ROOT_MODE:-none}" != "none" ]] && rb="true"
    local started
    local paths_json="null"
    if [[ -n "${VOIDLINK_VAULT_PATHS:-}" ]]; then
      paths_json="$(printf '%s' "${VOIDLINK_VAULT_PATHS//$'\n'/ }" | jq -Rc 'split(" ") | map(select(startswith("/") and length > 0))')"
      [[ "$paths_json" != "[]" && -n "$paths_json" ]] || paths_json="null"
    fi
    started="$(vl_bridge_req POST /vault/archive "$(jq -nc \
      --arg url "$VL_VAULT_URL" --arg pw "$VL_VAULT_PASSWORD" --arg ah "$VL_VAULT_AUTH_HEADER" \
      --argjson root "$rb" --argjson paths "$paths_json" \
      '{op:"backup", url:$url, password:$pw, auth_header:$ah, root:$root}
       + (if $paths != null then {paths:$paths} else {} end)')" 30)" || return 1
    if [[ "$(jq -r '.started // false' <<< "$started")" != "true" ]]; then
      vl_notify ERROR "Archive backup could not start: $(jq -r '.error // "unknown"' <<< "$started")"
      return 1
    fi
    vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Encrypted archive backup ($reason)" "$quiet" || rc=$?
    if (( rc == 0 )); then
      snap_id="archive-$(date -u +%Y%m%dT%H%M%SZ)"
    fi
  elif [[ "$VL_VAULT_MODE" == "restic" ]]; then
    vl_vault_ensure_restic || return 1
    local rb=0
    (( VL_VAULT_INCLUDE_SYSTEM )) && [[ "${VL_ROOT_MODE:-none}" != "none" ]] && rb=1
    # Probe repository; initialize on first use.
    local probe
    probe="$(vl_vault_restic_sync 0 snapshots --json --last 1 2>&1)" || {
      if grep -qiE 'Is there a repository|unable to open config|does not exist|no key' <<< "$probe"; then
        vl_vault_restic_sync 0 init >/dev/null 2>&1 || {
          vl_notify ERROR "Failed to initialize/access restic repo: $(tail -n 2 <<< "$probe" | tr '\n' ' ')"
          return 1
        }
      else
        vl_notify ERROR "Restic repository unreachable: $(tail -n 2 <<< "$probe" | tr '\n' ' ')"
        return 1
      fi
    }
    local -a paths=(/home /workspace /etc /usr/local /opt /var/spool/cron /root)
    local -a existing=() p
    local present
    present="$(vl_remote_exec 'for p in /home /workspace /etc /usr/local /opt /var/spool/cron /root; do [ -e "$p" ] && printf "%s\n" "$p"; done' 0 15 2>/dev/null || true)"
    for p in "${paths[@]}"; do
      grep -qx "$p" <<< "$present" && existing+=("$p")
    done
    if (( ${#existing[@]} == 0 )); then
      local rhome
      rhome="$(vl_remote_home 2>/dev/null || true)"
      [[ -n "$rhome" ]] || rhome="/home"
      existing=("$rhome")
    fi
    local -a args=(backup --one-file-system --json --tag voidlink --tag "reason:${reason}"
      --exclude='home/*/.cache/pip' --exclude='home/*/.cache/uv' --exclude='home/*/.npm/_cacache'
      --exclude='home/*/.local/share/Trash' --exclude='opt/voidlink/kali/rootfs/var/cache')
    local started
    started="$(vl_vault_start_restic "$rb" "${args[@]}" "${existing[@]}")" || return 1
    if [[ "$(jq -r '.started // false' <<< "$started")" != "true" ]]; then
      vl_notify ERROR "Restic backup could not start: $(jq -r '.error // "unknown"' <<< "$started")"
      return 1
    fi
    vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Restic encrypted backup ($reason)" "$quiet" || rc=$?
    if (( rc == 0 )); then
      snap_id="$(jq -r 'select(.message_type == "summary") | .snapshot_id // empty' <<< "${VL_VAULT_LAST_OUTPUT:-}" 2>/dev/null | tail -n1)"
      # Independent read-back verification from the remote repository before marking success.
      local verify
      verify="$(vl_vault_restic_sync 0 snapshots --json --last 1 2>/dev/null || true)"
      local latest
      latest="$(jq -r '.[-1].short_id // .[-1].id // empty' <<< "$verify" 2>/dev/null || true)"
      if [[ -n "$latest" ]]; then
        snap_id="$latest"
      else
        vl_notify WARN "Backup exited 0 but remote snapshot listing could not be confirmed."
        rc=1
      fi
    fi
  fi

  if (( rc == 0 )); then
    VL_VAULT_LAST_SNAPSHOT="${snap_id:-latest}"
    VL_VAULT_VERIFIED_AT="$(vl_iso8601)"
    vl_vault_save_meta "$VL_VAULT_MODE" "${VL_VAULT_REPO_HINT}" || true
    vl_state_merge "$(jq -nc --arg t "$VL_VAULT_VERIFIED_AT" '{last_snapshot_at:$t}')" || true
    vl_log INFO "Off-sandbox backup verified: snapshot=${VL_VAULT_LAST_SNAPSHOT:0:16}"
    (( quiet )) || vl_notify OK "Encrypted off-sandbox backup verified (${VL_VAULT_LAST_SNAPSHOT:0:16})."
    return 0
  fi
  vl_log ERROR "Off-sandbox backup failed rc=$rc"
  (( quiet )) || vl_notify ERROR "Off-sandbox backup FAILED (exit=$rc). Sandbox left untouched."
  return "$rc"
}

# Restore latest encrypted snapshot into the current (possibly replacement) sandbox.
# After file extraction, re-applies package inventory & user restore hooks.
vl_vault_restore() {
  local quiet="${1:-0}" snap="${2:-latest}"
  if ! vl_vault_has_credentials; then
    vl_log WARN "Restore requested but vault credentials are not available"
    vl_state_merge '{"last_restore_status":"SKIPPED_NO_VAULT","last_restore_detail":"No off-sandbox vault configured"}' || true
    return 2
  fi
  vl_state_merge '{"last_restore_status":"RUNNING","recovery_status":"RESTORING"}' || true
  vl_log INFO "Restoring off-sandbox vault (mode=$VL_VAULT_MODE snap=$snap)"
  local rc=0
  if [[ "$VL_VAULT_MODE" == "https-archive" ]]; then
    local rb="false"
    (( VL_VAULT_INCLUDE_SYSTEM )) && [[ "${VL_ROOT_MODE:-none}" != "none" ]] && rb="true"
    local started
    local vtarget="${VOIDLINK_VAULT_TARGET:-/}"
    [[ "$vtarget" == /* ]] || vtarget="/"
    started="$(vl_bridge_req POST /vault/archive "$(jq -nc \
      --arg url "$VL_VAULT_URL" --arg pw "$VL_VAULT_PASSWORD" --arg ah "$VL_VAULT_AUTH_HEADER" \
      --argjson root "$rb" --arg tgt "$vtarget" \
      '{op:"restore", url:$url, password:$pw, auth_header:$ah, target:$tgt, root:$root}')" 30)" || rc=$?
    if (( rc == 0 )); then
      if [[ "$(jq -r '.started // false' <<< "$started")" != "true" ]]; then
        vl_notify ERROR "Archive restore could not start: $(jq -r '.error // "unknown"' <<< "$started")"
        rc=1
      else
        vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Encrypted archive restore" "$quiet" || rc=$?
      fi
    fi
  elif [[ "$VL_VAULT_MODE" == "restic" ]]; then
    vl_vault_ensure_restic || rc=1
    if (( rc == 0 )); then
      local rb=0
      (( VL_VAULT_INCLUDE_SYSTEM )) && [[ "${VL_ROOT_MODE:-none}" != "none" ]] && rb=1
      local started
      started="$(vl_vault_start_restic "$rb" restore "$snap" --target / --verify 2>/dev/null)" || rc=$?
      # Older restic versions don't support --verify on restore; retry without --verify + explicit check.
      if (( rc == 0 )) && [[ "$(jq -r '.started // false' <<< "$started")" != "true" ]]; then
        started="$(vl_vault_start_restic "$rb" restore "$snap" --target /)" || rc=$?
      fi
      if (( rc == 0 )) && [[ "$(jq -r '.started // false' <<< "$started")" == "true" ]]; then
        vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Restic restore ($snap)" "$quiet" || rc=$?
        if (( rc != 0 )) && grep -qi 'unknown flag: --verify' <<< "${VL_VAULT_LAST_OUTPUT:-}"; then
          started="$(vl_vault_start_restic "$rb" restore "$snap" --target /)" && \
            vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Restic restore ($snap)" "$quiet" && rc=0 || rc=$?
        fi
      else
        rc=1
      fi
    fi
  fi

  if (( rc != 0 )); then
    local detail
    detail="$(vl_redact "$(tail -n 2 <<< "${VL_VAULT_LAST_OUTPUT:-}" | tr '\n' ' ')")"
    vl_state_merge "$(jq -nc --arg d "$detail" '{last_restore_status:"FAILED", last_restore_detail:$d, recovery_status:"RESTORE_FAILED"}')" || true
    (( quiet )) || vl_notify ERROR "Off-sandbox restore FAILED (exit=$rc): ${detail:0:160}"
    return "$rc"
  fi

  # Re-apply package manifests / user hooks (runs remotely, reports honest status).
  local prov_note="files restored"
  if declare -F vl_provision_after_restore >/dev/null 2>&1; then
    if vl_provision_after_restore "$quiet"; then
      prov_note="files + package inventory + hooks restored"
    else
      prov_note="files restored; package/hook reapply had warnings (see log)"
    fi
  fi
  vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" --arg d "$prov_note" \
    '{last_restore_status:"OK", last_restore_at:$t, last_restore_detail:$d, recovery_status:"RESTORED"}')" || true
  # Refresh controller authorized_keys & bridge in case /home was overwritten by restore.
  vl_bridge_ensure_ssh 1 0 >/dev/null 2>&1 || true
  vl_log INFO "Off-sandbox restore completed: $prov_note"
  (( quiet )) || vl_notify OK "Restore complete: $prov_note."
  return 0
}

# Interactive vault configuration & recovery hub.
vl_vault_menu() {
  local choice="" status_line=""
  vl_vault_load
  while true; do
    if [[ "$VL_VAULT_MODE" == "none" ]]; then
      status_line="${C_WARN}NOT CONFIGURED — pause/resume keeps disk; replacement/deletion will LOSE files${C_PANEL}"
    elif vl_vault_has_credentials; then
      status_line="${C_OK}${G_DOT_ON} ARMED (${VL_VAULT_MODE}) — credentials loaded${C_PANEL}"
    else
      status_line="${C_WARN}CONFIGURED (${VL_VAULT_MODE}) — passphrase required this session${C_PANEL}"
    fi
    vl_clear
    vl_render_brand
    printf '\n'
    vl_panel_begin "PERSISTENT VAULT & RECOVERY" "OFF-SANDBOX"
    vl_panel_line "$status_line"
    vl_kv "ENGINE" "${VL_VAULT_MODE}"
    vl_kv "TARGET" "${C_CYAN}$(vl_truncate "${VL_VAULT_REPO_HINT:-not set}" $(( VL_W - 15 )))${C_PANEL}"
    vl_kv "SNAPSHOT" "${VL_VAULT_LAST_SNAPSHOT:0:20}  ${C_MUTED}verified:${VL_VAULT_VERIFIED_AT:-never}${C_PANEL}"
    vl_kv "AUTO SNAP" "$( (( VL_VAULT_AUTO_ON_PAUSE )) && printf 'ON (before idle/manual pause & rotation)' || printf 'OFF' )"
    vl_kv "RESTORE" "$(vl_state_get last_restore_status NONE)  ${C_MUTED}$(vl_state_get last_restore_at "")${C_PANEL}"
    if vl_gh_enabled; then
      vl_kv "GITHUB" "${C_OK}${G_DOT_ON} $(vl_state_get github_repo "-")${C_PANEL} ${C_MUTED}snap:$(vl_state_get github_last_snapshot_at never | cut -c1-16)${C_PANEL}"
    else
      vl_kv "GITHUB" "${C_WARN}off${C_PANEL} ${C_MUTED}zero-config persistence via a private repo${C_PANEL}"
    fi
    vl_panel_line "${C_MUTED}Data streams directly sandbox ↔ vault. Nothing is stored on this phone.${C_PANEL}"
    vl_panel_end
    printf '\n'
    vl_panel_begin "VAULT ACTIONS" ""
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Configure restic vault (S3 / B2 / SFTP / WebDAV / rclone / GDrive)"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Configure HTTPS archive vault (WebDAV / Nextcloud / S3 presigned URL)"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Backup now (encrypted snapshot + read-back verify)"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Restore latest snapshot into this computer"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Toggle auto-backup before pause/rotation  [$( (( VL_VAULT_AUTO_ON_PAUSE )) && printf 'ON' || printf 'OFF' )]"
    vl_panel_line "  ${C_CRIMSON}[6]${C_PANEL} Forget saved vault passphrase on this phone"
    vl_panel_line "  ${C_CRIMSON}[7]${C_PANEL} Disable vault (pause/resume persistence only)"
    vl_panel_line "  ${C_CRIMSON}[8]${C_PANEL} GitHub persistence (private repo, auto-restore on new sandbox)"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "\n  ${C_CRIMSON}${C_BOLD}VAULT${C_RESET} ${C_MUTED}▸${C_RESET} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    case "$choice" in
      0|"") return 0 ;;
      8) vl_menu_github ;;
      1) vl_vault_setup_restic; vl_pause ;;
      2) vl_vault_setup_archive; vl_pause ;;
      3)
        if vl_ensure_connected_ui; then
          vl_vault_prompt_password && vl_vault_backup manual 0
        fi
        vl_pause
        ;;
      4)
        if vl_confirm "Overwrite files in this sandbox from the latest off-sandbox snapshot?" "yes"; then
          if vl_ensure_connected_ui; then
            vl_vault_prompt_password && vl_vault_restore 0 latest
          fi
        fi
        vl_pause
        ;;
      5)
        (( VL_VAULT_AUTO_ON_PAUSE )) && VL_VAULT_AUTO_ON_PAUSE=0 || VL_VAULT_AUTO_ON_PAUSE=1
        vl_vault_save_meta "$VL_VAULT_MODE" "$VL_VAULT_REPO_HINT" || true
        ;;
      6)
        rm -f "$VAULT_CRED_FILE" 2>/dev/null || true
        VL_VAULT_PASSWORD=""
        vl_notify OK "Saved vault passphrase removed from this phone."
        vl_pause
        ;;
      7)
        if vl_confirm "Disable off-sandbox vault? Remote backups are NOT deleted." "yes"; then
          VL_VAULT_MODE="none"
          vl_vault_save_meta none ""
          vl_notify WARN "Vault disabled. Pause/resume still preserves disk; deletion/replacement will NOT."
          vl_pause
        fi
        ;;
      *) vl_notify WARN "Choose 0-7."; sleep 1 ;;
    esac
  done
}

vl_vault_setup_restic() {
  local repo="" pw1="" pw2="" remember=""
  vl_panel_begin "RESTIC ENCRYPTED VAULT" "SANDBOX → REPO"
  vl_panel_line "${C_TEXT}Examples:${C_PANEL}"
  vl_panel_line "  s3:s3.amazonaws.com/bucket/voidlink        ${C_MUTED}(AWS_ACCESS_KEY_ID / SECRET)${C_PANEL}"
  vl_panel_line "  b2:bucket:path                            ${C_MUTED}(B2_ACCOUNT_ID / B2_ACCOUNT_KEY)${C_PANEL}"
  vl_panel_line "  sftp:user@host:/backups/voidlink          ${C_MUTED}(uses in-sandbox ssh)${C_PANEL}"
  vl_panel_line "  rest:https://user:pass@dav.example/vl/     ${C_MUTED}(REST server / WebDAV)${C_PANEL}"
  vl_panel_line "  rclone:gdrive:voidlink-vault              ${C_MUTED}(rclone remote in sandbox)${C_PANEL}"
  vl_panel_line "  ${C_MUTED}Or loopback/local path for self-hosted testing: /path/repo${C_PANEL}"
  vl_panel_end
  vl_read_line "  RESTIC_REPOSITORY: " repo || return 1
  [[ -n "$repo" ]] || return 1
  vl_read_secret "  New vault passphrase (min 8 chars): " pw1 || return 1
  vl_read_secret "  Confirm passphrase: " pw2 || return 1
  if (( ${#pw1} < 8 )) || [[ "$pw1" != "$pw2" ]]; then
    vl_notify ERROR "Passphrases must match and be at least 8 characters."
    return 1
  fi
  VL_VAULT_ENV_JSON="$(jq -nc --arg r "$repo" '{RESTIC_REPOSITORY: $r}')"
  local k v v2
  case "$repo" in
    s3:*)
      vl_read_line "  AWS_ACCESS_KEY_ID (blank if instance role/public): " v || true
      [[ -z "$v" ]] || VL_VAULT_ENV_JSON="$(jq -c --arg v "$v" '. + {AWS_ACCESS_KEY_ID:$v}' <<< "$VL_VAULT_ENV_JSON")"
      vl_read_secret "  AWS_SECRET_ACCESS_KEY: " v || true
      [[ -z "$v" ]] || VL_VAULT_ENV_JSON="$(jq -c --arg v "$v" '. + {AWS_SECRET_ACCESS_KEY:$v}' <<< "$VL_VAULT_ENV_JSON")"
      ;;
    b2:*)
      vl_read_line "  B2_ACCOUNT_ID: " v || true
      vl_read_secret "  B2_ACCOUNT_KEY: " v2 || true
      VL_VAULT_ENV_JSON="$(jq -c --arg k "$v" --arg s "${v2:-}" '. + {B2_ACCOUNT_ID:$k, B2_ACCOUNT_KEY:$s}' <<< "$VL_VAULT_ENV_JSON")"
      ;;
  esac
  VL_VAULT_PASSWORD="$pw1"
  VL_VAULT_URL=""
  VL_VAULT_AUTH_HEADER=""
  vl_vault_save_meta restic "$repo" || return 1
  vl_read_line "  Remember vault credentials on this phone (0600 file)? [y/N]: " remember || remember="n"
  if [[ "${remember,,}" == "y" || "${remember,,}" == "yes" ]]; then
    vl_vault_save_secret 1 || vl_notify WARN "Could not persist vault credentials"
  else
    vl_vault_save_secret 0
  fi
  if vl_ensure_connected_ui; then
    vl_vault_backup initial-setup 0 && \
      vl_notify OK "Vault configured and initial encrypted backup verified off-sandbox!"
  fi
}

vl_vault_setup_archive() {
  local url="" pw1="" pw2="" auth="" remember=""
  vl_panel_begin "HTTPS ARCHIVE VAULT" "ZERO-INSTALL AES-256 + HMAC"
  vl_panel_line "${C_TEXT}Streams an encrypted full-machine archive directly via HTTPS PUT/GET.${C_PANEL}"
  vl_panel_line "${C_MUTED}Works with Nextcloud/ownCloud WebDAV file URLs, presigned S3 PUT/GET URLs,${C_PANEL}"
  vl_panel_line "${C_MUTED}or any HTTPS endpoint accepting PUT and serving GET at the same URL.${C_PANEL}"
  vl_panel_line "${C_WARN}Each backup overwrites the single archive object (use restic for history).${C_PANEL}"
  vl_panel_end
  vl_read_line "  HTTPS object URL: " url || return 1
  if ! vl_http_url_allowed "$url"; then
    vl_notify ERROR "Only https:// URLs (or loopback test URLs) are accepted."
    return 1
  fi
  vl_read_secret "  HTTP Authorization header value (optional, e.g. Basic … / Bearer …): " auth || auth=""
  vl_read_secret "  New vault passphrase (min 8 chars): " pw1 || return 1
  vl_read_secret "  Confirm passphrase: " pw2 || return 1
  if (( ${#pw1} < 8 )) || [[ "$pw1" != "$pw2" ]]; then
    vl_notify ERROR "Passphrases must match and be at least 8 characters."
    return 1
  fi
  VL_VAULT_URL="$url"
  VL_VAULT_AUTH_HEADER="$auth"
  VL_VAULT_PASSWORD="$pw1"
  VL_VAULT_ENV_JSON='{}'
  vl_vault_save_meta https-archive "$url" || return 1
  vl_read_line "  Remember vault URL/passphrase on this phone (0600 file)? [y/N]: " remember || remember="n"
  if [[ "${remember,,}" == "y" || "${remember,,}" == "yes" ]]; then
    vl_vault_save_secret 1 || true
  else
    vl_vault_save_secret 0
  fi
  if vl_ensure_connected_ui; then
    vl_vault_backup initial-setup 0 && \
      vl_notify OK "HTTPS archive vault configured and initial backup uploaded!"
  fi
}
