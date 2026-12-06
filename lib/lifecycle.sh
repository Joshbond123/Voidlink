# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — connect / disconnect / auto-resume / 2h inactivity watchdog / rotation & recovery.
# Invariants:
#   - NEVER report CONNECTED before a real remote round-trip probe succeeds.
#   - NEVER pause/terminate while Termux is active, a PTY/SSH client is attached,
#     a package install / transfer / vault job / foreground command is running.
[[ -n "${_VOIDLINK_LIFECYCLE_LOADED:-}" ]] && return 0
_VOIDLINK_LIFECYCLE_LOADED=1

VL_WAS_ROTATED=0
VL_SSH_STATUS_NOTE=""
VL_LAST_CONNECT_ERROR=""
VL_LAST_KEEPALIVE_EPOCH=0
VL_UI_ACTIVITY_FILE=""

vl_touch_ui_activity() {
  [[ -n "${VL_UI_ACTIVITY_FILE:-}" ]] || VL_UI_ACTIVITY_FILE="$VL_RUNTIME_DIR/ui_activity"
  : > "$VL_UI_ACTIVITY_FILE" 2>/dev/null || true
}

vl_ui_idle_seconds() {
  local f="${VL_UI_ACTIVITY_FILE:-$VL_RUNTIME_DIR/ui_activity}" mt now
  [[ -f "$f" ]] || { printf '0'; return 0; }
  mt="$(stat -c '%Y' "$f" 2>/dev/null || stat -f '%m' "$f" 2>/dev/null || vl_now)"
  now="$(vl_now)"
  (( now >= mt )) && printf '%s' "$(( now - mt ))" || printf '0'
}

# Full connect/resume/recover pipeline. Returns 0 ONLY after real remote probes pass.
# Args: [allow_replacement=1] [force_new=0] [auto_restore=1]
vl_connect_computer() {
  local allow_replacement="${1:-1}" force_new="${2:-0}" auto_restore="${3:-1}"
  local rc=0
  VL_LAST_CONNECT_ERROR=""
  vl_require_live_auth || { VL_LAST_CONNECT_ERROR="${VL_LAST_HTTP_ERROR:-authentication required}"; return $?; }
  if ! vl_ws_transport >/dev/null 2>&1; then
    VL_LAST_CONNECT_ERROR="Missing WebSocket transport: run pkg install websocat"
    return 127
  fi
  vl_touch_ui_activity

  vl_state_merge '{"connection_status":"PROVISIONING"}' >/dev/null 2>&1 || true
  if declare -F vl_spinner_start >/dev/null 2>&1; then
    vl_spinner_start "Locating / resuming OpenHands sandbox computer"
  fi
  local had_prev_sbx=0 prev_rec
  [[ -n "${VL_SANDBOX_ID:-}" || -n "$(vl_state_get previous_sandbox_id "")" || "$force_new" == "1" ]] && had_prev_sbx=1
  VL_WAS_ROTATED=0
  VL_REMOTE_HOME=""
  vl_cloud_ensure_running "$allow_replacement" "$force_new" || {
    rc=$?
    vl_http_load_last_status
    VL_LAST_CONNECT_ERROR="${VL_LAST_HTTP_ERROR:-Cloud sandbox resolution failed (rc=$rc, kind=${VL_LAST_HTTP_KIND:-unknown})}"
    vl_state_merge "$(jq -nc --arg e "$(vl_redact "$VL_LAST_CONNECT_ERROR")" --arg k "$VL_LAST_HTTP_KIND" \
      '{connection_status:"ERROR", last_error_kind:$k}')" >/dev/null 2>&1 || true
    declare -F vl_spinner_stop >/dev/null 2>&1 && vl_spinner_stop ""
    return "$rc"
  }
  prev_rec="$(vl_state_get recovery_status NONE)"

  local bridge_ok=0
  declare -F vl_spinner_update >/dev/null 2>&1 && vl_spinner_update "Bootstrapping in-sandbox bridge (vl_agent)"
  if vl_bridge_bootstrap; then
    declare -F vl_spinner_update >/dev/null 2>&1 && vl_spinner_update "Probing sandbox privileges & host telemetry"
    if vl_bridge_probe; then
      bridge_ok=1
    fi
  fi
  if (( ! bridge_ok )); then
    VL_AGENT_READY=0
    VL_SSH_READY=0
    vl_log WARN "Bridge unavailable (${VL_LAST_HTTP_ERROR:-bootstrap failed}); falling back to agent-server transport"
  fi

  # Replacement / fresh sandbox after rotation: restore independent off-sandbox vault first.
  # Vault engines run inside the sandbox via vl_agent; defer honestly if bridge is down.
  local restored="none"
  local disk_reset="${VL_DISK_FRESH:-0}"
  if (( disk_reset )); then
    vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" \
      '{recovery_status:"CONTAINER_REPLACED", last_disk_reset_at:$t}')" >/dev/null 2>&1 || true
    vl_log WARN "Sandbox disk was reset (container replaced); vault restore required for prior installs"
  fi
  if (( ! bridge_ok )) && (( VL_WAS_ROTATED || force_new || disk_reset )) && [[ "${VL_VAULT_MODE:-none}" != "none" ]]; then
    restored="deferred_no_bridge"
    vl_state_merge '{"recovery_status":"RESTORE_PENDING_BRIDGE"}' >/dev/null 2>&1 || true
    vl_log WARN "Vault auto-restore deferred until sandbox worker bridge is reachable"
  elif (( auto_restore && bridge_ok )) && (( VL_WAS_ROTATED || force_new || disk_reset )); then
    if [[ "${VL_VAULT_MODE:-none}" != "none" ]]; then
      if ! vl_vault_has_credentials && vl_has_tty && declare -F vl_spinner_stop >/dev/null 2>&1; then
        vl_spinner_stop ""
        vl_notify INFO "Replacement sandbox provisioned. Enter vault passphrase to restore your environment."
        vl_vault_prompt_password || true
      fi
      if vl_vault_has_credentials; then
        declare -F vl_spinner_update >/dev/null 2>&1 && vl_spinner_update "Restoring encrypted off-sandbox environment"
        # Check whether repo has any snapshot at all (brand-new vault -> nothing to restore).
        if vl_vault_has_snapshots; then
          if vl_vault_restore 1 latest; then
            restored="ok"
          else
            restored="failed"
            vl_log ERROR "Auto-restore into replacement sandbox failed; sandbox remains reachable for manual recovery"
          fi
        else
          restored="empty_vault"
        fi
      else
        restored="no_passphrase"
        vl_state_merge '{"recovery_status":"RESTORE_PENDING_PASSPHRASE"}' >/dev/null 2>&1 || true
      fi
    fi
  fi

  # Ensure optional SSH/SFTP transport (PTY over WS works even if sshd cannot install).
  # Coordinates verified for this same sandbox are re-verified with one live command
  # instead of re-running /ssh/ensure (which may reinstall/restart sshd every connect).
  [[ "$(vl_state_get ssh_sandbox "")" == "${VL_SANDBOX_ID:-}" ]] && VL_SSH_CACHE_OK=1
  declare -F vl_spinner_update >/dev/null 2>&1 && vl_spinner_update "Verifying SSH/SFTP loopback tunnel & host key"
  local want_root_ssh=0
  [[ "${VL_ROOT_MODE:-none}" != "none" ]] && want_root_ssh=1
  if (( bridge_ok )); then
    vl_bridge_ensure_ssh "$want_root_ssh" 1 >/dev/null 2>&1 || true
  fi

  # Final mandatory end-to-end remote command round-trip BEFORE marking CONNECTED.
  local probe=""
  probe="$(vl_remote_exec 'printf VL_PROBE_OK' 0 15 2>/dev/null || true)"
  if [[ "$probe" != *VL_PROBE_OK* ]]; then
    VL_LAST_CONNECT_ERROR="End-to-end remote command probe failed (exit=${VL_LAST_REMOTE_EXIT:-unknown})"
    vl_state_merge '{"connection_status":"PROBE_FAILED"}' >/dev/null 2>&1 || true
    declare -F vl_spinner_stop >/dev/null 2>&1 && vl_spinner_stop ""
    return 1
  fi
  vl_platform_keepalive || true
  VL_LAST_KEEPALIVE_EPOCH="$(vl_now)"

  # GitHub-backed persistence: a fresh disk / new sandbox restores the last snapshot.
  local gh_restored=0
  if vl_gh_enabled; then
    declare -F vl_spinner_update >/dev/null 2>&1 && vl_spinner_update "Restoring sandbox state from GitHub"
    if vl_gh_restore_if_needed; then
      gh_restored=1
    fi
  fi

  local transport="pty-ws"
  (( VL_SSH_READY )) && transport="ssh-over-ws + pty-ws"
  (( bridge_ok )) || transport="agent-server (degraded: no PTY/SSH)"
  local rec_state="NONE"
  if (( gh_restored )); then
    if (( VL_WAS_ROTATED || force_new )); then rec_state="PROVISIONED_FROM_GITHUB"; else rec_state="DISK_RESET_RESTORED"; fi
  elif (( VL_WAS_ROTATED || force_new )); then
    case "$restored" in
      ok) rec_state="REPLACED_AND_RESTORED" ;;
      failed) rec_state="REPLACED_RESTORE_FAILED" ;;
      no_passphrase|deferred_no_bridge) rec_state="REPLACED_RESTORE_PENDING" ;;
      *)
        if (( had_prev_sbx )); then rec_state="REPLACED_NEW"; else rec_state="PROVISIONED_NEW"; fi
        ;;
    esac
  elif (( disk_reset )); then
    case "$restored" in
      ok) rec_state="DISK_RESET_RESTORED" ;;
      failed) rec_state="DISK_RESET_RESTORE_FAILED" ;;
      no_passphrase|deferred_no_bridge) rec_state="DISK_RESET_RESTORE_PENDING" ;;
      *) rec_state="CONTAINER_REPLACED" ;;
    esac
  elif [[ "$restored" == "none" ]]; then
    case "$prev_rec" in
      RESUMING|PAUSED) rec_state="RESUMED_OK" ;;
      # A disk-reset notice is reported once; the next clean connect clears it.
      CONTAINER_REPLACED|DISK_RESET_*) rec_state="NONE" ;;
      *) rec_state="$prev_rec" ;;
    esac
  fi

  vl_state_merge "$(jq -nc \
    --arg tr "$transport" --arg now "$(vl_iso8601)" --arg rec "$rec_state" \
    --argjson ep "$(vl_now)" \
    '{connection_status:"CONNECTED", transport:$tr, link_started_epoch:$ep, last_verified_at:$now,
      last_error_kind:"none", recovery_status:$rec}')" >/dev/null 2>&1 || true
  if vl_gh_enabled; then
    ( vl_gh_autosave_maybe >>"$LOG_FILE" 2>&1 & ) 2>/dev/null || true
  fi
  if (( bridge_ok )); then
    VL_LINK_ESTABLISHED=1
    vl_bridge_probe >/dev/null 2>&1 || true
  fi
  declare -F vl_spinner_stop >/dev/null 2>&1 && vl_spinner_stop ""
  vl_log INFO "Connected to OpenHands sandbox $VL_SANDBOX_ID (root_mode=$VL_ROOT_MODE ssh=$VL_SSH_READY transport=$transport)"
  return 0
}

# True when configured vault already holds >=1 restorable snapshot.
vl_vault_has_snapshots() {
  if [[ "${VL_VAULT_MODE:-none}" == "https-archive" ]]; then
    # Probe 1-byte Range GET via sandbox curl (S3 presigned GET & WebDAV compatible).
    local started st
    started="$(vl_bridge_req POST /vault/archive "$(jq -nc \
      --arg url "$VL_VAULT_URL" --arg ah "$VL_VAULT_AUTH_HEADER" \
      '{op:"probe", url:$url, auth_header:$ah}')" 15 2>/dev/null || true)"
    [[ "$(jq -r '.started // false' <<< "$started")" == "true" ]] || return 1
    vl_vault_wait_job "$(jq -r '.id' <<< "$started")" "Vault probe" 1 >/dev/null 2>&1
  elif [[ "${VL_VAULT_MODE:-none}" == "restic" ]]; then
    vl_vault_ensure_restic >/dev/null 2>&1 || return 1
    local out
    out="$(vl_vault_restic_sync 0 snapshots --json --last 1 2>/dev/null)" || return 1
    jq -e 'type == "array" and length > 0' <<< "$out" >/dev/null 2>&1
  else
    return 1
  fi
}

# Quiet re-probe/re-bootstrap used by PTY reconnect & watchdog. Never kills detached PTYs
# when the sandbox itself is still healthy.
vl_recover_link_quiet() {
  local rc=0
  vl_cloud_ensure_running 1 0 >/dev/null 2>&1 || rc=$?
  (( rc == 0 )) || return "$rc"
  if ! vl_bridge_bootstrap >/dev/null 2>&1; then
    return 1
  fi
  vl_bridge_probe >/dev/null 2>&1 || return 1
  if (( ! VL_SSH_READY )); then
    local want_root_ssh=0
    [[ "${VL_ROOT_MODE:-none}" != "none" ]] && want_root_ssh=1
    vl_bridge_ensure_ssh "$want_root_ssh" 1 >/dev/null 2>&1 || true
  fi
  VL_LINK_ESTABLISHED=1
  local n ep
  n="$(vl_state_get reconnect_count 0)"
  vl_is_uint "$n" || n=0
  ep="$(vl_state_get link_started_epoch 0)"
  vl_is_uint "$ep" || ep=0
  (( ep > 0 )) || ep="$(vl_now)"
  vl_state_merge "$(jq -nc --argjson n "$(( n + 1 ))" --arg t "$(vl_iso8601)" \
    --arg tr "$(vl_current_transport_label)" --argjson ep "$ep" \
    '{reconnect_count:$n, last_verified_at:$t, connection_status:"CONNECTED", transport:$tr, link_started_epoch:$ep}')" >/dev/null 2>&1 || true
  return 0
}

# Disconnect local controller streams without pausing the remote computer.
vl_disconnect_local() {
  VL_LINK_ESTABLISHED=0
  vl_stop_watchdog
  vl_state_merge '{"connection_status":"IDLE (computer left running)", "transport":"none", "link_started_epoch":0}' >/dev/null 2>&1 || true
  vl_log INFO "Local controller disconnected; OpenHands sandbox left running"
  return 0
}

# Safety gate + pause. Args: [reason=manual] [force=0]
# Returns: 0 paused, 75 refused because active work is in progress, other = error.
vl_pause_computer_safe() {
  local reason="${1:-manual}" force="${2:-0}"
  [[ -n "${VL_SANDBOX_ID:-}" ]] || { VL_LAST_HTTP_ERROR="No sandbox to pause"; return 94; }

  if (( force == 0 )); then
    local telem="" clients=0 sshc=0 busy="false" reasons=""
    if [[ "${VL_AGENT_READY:-0}" == "1" || -n "${VL_BRIDGE_BASIC:-}" ]]; then
      telem="$(vl_bridge_req GET /telemetry "" 12 2>/dev/null || true)"
      if [[ -n "$telem" ]] && jq -e '.active_clients != null' <<< "$telem" >/dev/null 2>&1; then
        clients="$(jq -r '.active_clients // 0' <<< "$telem")"
        sshc="$(jq -r '.active_ssh // 0' <<< "$telem")"
        busy="$(jq -r '.busy // false' <<< "$telem")"
        reasons="$(jq -r '(.busy_reasons // []) | join(", ")' <<< "$telem")"
      fi
    fi
    if (( VL_VAULT_JOB_ACTIVE )) || (( VL_OP_ACTIVE )); then
      VL_LAST_HTTP_KIND="active_local_op"
      VL_LAST_HTTP_ERROR="A controller command or vault job is currently running"
      return 75
    fi
    if (( clients > 0 || sshc > 0 )) || [[ "$busy" == "true" ]]; then
      VL_LAST_HTTP_KIND="active_work"
      VL_LAST_HTTP_ERROR="Refusing to pause active computer: ws_clients=$clients ssh_sessions=$sshc busy=[$reasons]"
      vl_log INFO "Pause blocked ($reason): $VL_LAST_HTTP_ERROR"
      return 75
    fi
  fi

  vl_stop_watchdog
  # Persist the sandbox to GitHub before it is parked so the next container can restore it.
  if vl_gh_enabled; then
    vl_log INFO "Taking pre-pause GitHub snapshot (reason=$reason)"
    vl_gh_snapshot_create "Pre-pause ${reason}" >/dev/null 2>&1 || \
      vl_log WARN "Pre-pause GitHub snapshot failed: ${VL_LAST_HTTP_ERROR}"
  fi
  if [[ "${VL_VAULT_AUTO_ON_PAUSE:-0}" == "1" ]] && vl_vault_has_credentials; then
    vl_log INFO "Taking pre-pause off-sandbox snapshot (reason=$reason)"
    if ! vl_vault_backup "pre-pause-${reason}" 1; then
      vl_log WARN "Pre-pause vault snapshot failed; sandbox disk is still preserved across pause/resume"
    fi
  fi
  vl_cloud_pause_sandbox "$reason"
}

# Rotate to a brand-new OpenHands sandbox and restore the latest off-sandbox environment.
vl_rotate_computer() {
  local do_backup="${1:-1}" old_sbx="${VL_SANDBOX_ID:-$(vl_state_get sandbox_id "")}" rc=0
  if (( do_backup )) && [[ -n "${VL_SANDBOX_ID:-}" ]] && [[ "${VL_AGENT_READY:-0}" == "1" ]]; then
    if vl_vault_has_credentials; then
      vl_vault_backup pre-rotation 0 || {
        vl_confirm "Pre-rotation backup FAILED. Provision replacement WITHOUT a fresh backup?" "yes" || return 1
      }
    else
      vl_notify WARN "No off-sandbox vault armed: files/packages on the old sandbox CANNOT be carried over!"
      vl_confirm "Continue with a clean replacement sandbox (old files not migrated)?" "yes" || return 1
    fi
  fi
  vl_stop_watchdog
  VL_AGENT_READY=0
  VL_SSH_READY=0
  VL_SESSION_KEY=""
  VL_BRIDGE_TOKEN=""
  VL_BRIDGE_BASIC=""
  VL_BRIDGE_AUTH_PLAIN=""
  vl_connect_computer 1 1 1 || rc=$?
  if (( rc == 0 )) && [[ -n "$old_sbx" && "$old_sbx" != "${VL_SANDBOX_ID:-}" ]]; then
    vl_log INFO "Pausing replaced sandbox $old_sbx to stop compute billing (disk retained)"
    vl_cloud_pause_raw "$old_sbx" >/dev/null 2>&1 || vl_log WARN "Could not auto-pause old sandbox $old_sbx"
  fi
  return "$rc"
}

# ---------------------------------------------------------------------------
# Background watchdog: live telemetry refresh + platform keepalive + 2h idle auto-pause
# ---------------------------------------------------------------------------

vl_watchdog_running() {
  [[ -n "${VL_WATCHDOG_PID:-}" ]] || return 1
  kill -0 "$VL_WATCHDOG_PID" 2>/dev/null
}

vl_watchdog_main() {
    # Isolate child: NEVER run parent vl_cleanup (would delete parent's runtime tmpfs).
    local slp=""
    trap - EXIT WINCH
    trap 'kill "$slp" 2>/dev/null || true; exit 0' TERM HUP INT
    VL_CLEANED_UP=1
    VL_SPINNER_PID=""
    VL_WATCHDOG_PID=""
    VL_OP_ACTIVE=0
    VL_VAULT_JOB_ACTIVE=0
    local interval="${VOIDLINK_WATCHDOG_INTERVAL:-30}"
    vl_is_uint "$interval" || interval=30
    (( interval >= 5 )) || interval=5
    local tick=0 last_keepalive=0

    while :; do
      sleep "$interval" &
      slp=$!
      wait "$slp" || exit 0
      tick=$(( tick + 1 ))
      local enabled pause_after
      enabled="$(vl_state_get auto_pause_enabled true)"
      pause_after="$(vl_state_get idle_pause_seconds 7200)"
      vl_is_uint "$pause_after" || pause_after=7200
      local conn
      conn="$(vl_state_get connection_status IDLE)"

      # If Cloud reports PAUSED/MISSING/ERROR externally, refresh state honestly.
      case "$conn" in
        CONNECTED|IDLE*|RECONNECTING*)
          ;;
        PAUSED|ERROR)
          if [[ "$enabled" == "false" ]]; then exit 0; fi
          continue
          ;;
      esac

      local now telem="" ok_telem=0
      now="$(vl_now)"
      if [[ -n "${VL_BRIDGE_BASIC:-}" && -n "${VL_WORKER_URL:-}" ]]; then
        telem="$(vl_bridge_req GET /telemetry "" 12 2>/dev/null || true)"
        if jq -e '.uid != null and .active_clients != null' <<< "$telem" >/dev/null 2>&1; then
          ok_telem=1
          vl_telem_save "$telem" "${VL_KEY_ID:-}" "${VL_SANDBOX_ID:-}" >/dev/null 2>&1 || true
        else
          vl_telem_mark_stale "watchdog probe failed: ${VL_LAST_HTTP_KIND}" >/dev/null 2>&1 || true
          # Attempt quiet recovery after 3 consecutive failures (~90s) — never pause while unreachable.
          if (( tick % 3 == 0 )); then
            vl_recover_link_quiet >/dev/null 2>&1 || true
          fi
          continue
        fi
      else
        continue
      fi

      local clients sshc busy idle_s ui_idle
      clients="$(jq -r '.active_clients // 0' <<< "$telem")"
      sshc="$(jq -r '.active_ssh // 0' <<< "$telem")"
      busy="$(jq -r '.busy // false' <<< "$telem")"
      idle_s="$(jq -r '.idle_s // 0' <<< "$telem")"
      ui_idle="$(vl_ui_idle_seconds)"
      vl_is_uint "$clients" || clients=0
      vl_is_uint "$sshc" || sshc=0
      vl_is_uint "$idle_s" || idle_s=0
      vl_is_uint "$ui_idle" || ui_idle=0

      local active=0
      if (( clients > 0 || sshc > 0 )) || [[ "$busy" == "true" ]] || (( ui_idle < pause_after )); then
        active=1
      fi

      # Keep OpenHands agent-server's in-memory idle timer refreshed ONLY while active,
      # so Cloud never reaps a computer the user is actively working on.
      if (( active )) && (( now - last_keepalive >= 240 )); then
        if vl_platform_keepalive >/dev/null 2>&1; then
          last_keepalive="$now"
        fi
      fi

      if [[ "$enabled" == "false" ]]; then
        continue
      fi

      # True inactivity requires BOTH sandbox idle_s and Termux UI idle to exceed threshold,
      # AND zero connected clients AND zero busy processes.
      if (( active == 0 && idle_s >= pause_after )); then
        vl_log INFO "Watchdog: true inactivity reached (sandbox_idle=${idle_s}s ui_idle=${ui_idle}s threshold=${pause_after}s) — verifying before auto-pause"
        vl_pause_computer_safe "idle_auto_pause" 0 && {
          vl_log INFO "Watchdog: auto-paused sandbox after ${idle_s}s inactivity"
          continue
        }
      fi
    done
}

vl_watchdog_start() {
  vl_watchdog_running && return 0
  [[ "$(vl_state_get auto_pause_enabled true)" == "false" && "${VOIDLINK_FORCE_WATCHDOG:-0}" != "1" ]] && return 0
  vl_touch_ui_activity
  mkdir -p "$VL_RUNTIME_DIR/wd" 2>/dev/null || true
  vl_watchdog_main </dev/null >/dev/null 2>&1 &
  VL_WATCHDOG_PID=$!
  vl_log INFO "Started lifecycle watchdog pid=$VL_WATCHDOG_PID"
  return 0
}

# Interactive auto-pause settings panel.
vl_lifecycle_settings_menu() {
  local choice=""
  while true; do
    local enabled pause_after idle_s ui_idle
    enabled="$(vl_state_get auto_pause_enabled true)"
    pause_after="$(vl_state_get idle_pause_seconds 7200)"
    idle_s="$(vl_telem_get idle_s 0)"
    ui_idle="$(vl_ui_idle_seconds)"
    vl_clear
    vl_render_brand
    printf '\n'
    vl_panel_begin "AUTO-PAUSE & RESUME" "LIFECYCLE GUARD"
    vl_kv "AUTO-PAUSE" "$( [[ "$enabled" == "true" ]] && printf '%b%s ENABLED%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" || printf '%bDISABLED%b' "$C_WARN" "$C_PANEL" )"
    vl_kv "THRESHOLD" "$(vl_fmt_duration "$pause_after") of true inactivity"
    vl_kv "WATCHDOG" "$( vl_watchdog_running && printf 'RUNNING (pid %s)' "$VL_WATCHDOG_PID" || printf 'not running (starts on connect)' )"
    vl_kv "SANDBOX IDLE" "${idle_s}s   ${C_MUTED}Termux UI idle: ${ui_idle}s${C_PANEL}"
    vl_kv "ACTIVE GUARDS" "WS clients: $(vl_telem_get active_clients 0) · SSH: $(vl_telem_get active_ssh 0) · busy: $(vl_telem_get busy false)"
    vl_kv "LAST PAUSE" "$(vl_state_get last_pause_at never)  ${C_MUTED}$(vl_state_get last_pause_reason "")${C_PANEL}"
    vl_kv "LAST RESUME" "$(vl_state_get last_resume_at never)"
    vl_panel_line "${C_MUTED}Never pauses while a terminal/SSH session, install, transfer,${C_PANEL}"
    vl_panel_line "${C_MUTED}foreground command, or backup job is running. Active sessions${C_PANEL}"
    vl_panel_line "${C_MUTED}send keepalives so OpenHands' ~20m idle reaper stays reset.${C_PANEL}"
    vl_panel_end
    printf '\n'
    vl_panel_begin "LIFECYCLE CONTROLS" ""
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Toggle 2-hour inactivity auto-pause  [${enabled^^}]"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Set inactivity threshold (minutes, default 120)"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Pause computer now (blocked if work is active)"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Resume / wake computer now"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Replace computer + restore latest vault snapshot"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "\n  ${C_CRIMSON}${C_BOLD}LIFECYCLE${C_RESET} ${C_MUTED}▸${C_RESET} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    case "$choice" in
      0|"") return 0 ;;
      1)
        if [[ "$enabled" == "true" ]]; then
          vl_state_set auto_pause_enabled false || true
          vl_stop_watchdog
          vl_notify WARN "Auto-pause disabled. OpenHands' own platform idle policy still applies when inactive."
        else
          vl_state_set auto_pause_enabled true || true
          vl_watchdog_start || true
          vl_notify OK "2-hour inactivity auto-pause enabled."
        fi
        vl_pause
        ;;
      2)
        local mins=""
        vl_read_line "  Inactivity threshold in minutes [120]: " mins || return 0
        mins="${mins:-120}"
        if vl_is_uint "$mins" && (( mins >= 1 && mins <= 10080 )); then
          vl_state_set idle_pause_seconds "$(( mins * 60 ))" || true
          vl_notify OK "Inactivity pause threshold set to ${mins}m."
        else
          vl_notify ERROR "Enter an integer between 1 and 10080 minutes."
        fi
        vl_pause
        ;;
      3)
        local rc=0
        vl_spinner_start "Checking active sessions & pausing OpenHands sandbox"
        vl_pause_computer_safe manual 0 || rc=$?
        if (( rc == 0 )); then
          vl_spinner_stop OK "Sandbox paused. Disk & processes are preserved by OpenHands for resume."
        elif (( rc == 75 )); then
          vl_spinner_stop ""
          vl_notify WARN "${VL_LAST_HTTP_ERROR}"
          if vl_confirm "Force pause anyway? Active commands WILL be interrupted!" "yes"; then
            vl_pause_computer_safe manual-forced 1 && vl_notify OK "Sandbox force-paused."
          fi
        else
          vl_spinner_stop FAIL "Pause failed: ${VL_LAST_HTTP_ERROR}"
        fi
        vl_pause
        ;;
      4)
        if vl_connect_computer 1 0 1; then
          vl_watchdog_start || true
          vl_notify OK "Computer resumed and verified live."
        else
          vl_notify ERROR "Resume failed: ${VL_LAST_CONNECT_ERROR}"
        fi
        vl_pause
        ;;
      5)
        if vl_confirm "Snapshot, provision a fresh OpenHands computer, and restore your environment?" "yes"; then
          if vl_ensure_connected_ui; then
            if vl_rotate_computer 1; then
              vl_watchdog_start || true
              vl_notify OK "Replacement computer online ($(vl_state_get recovery_status NONE))."
            else
              vl_notify ERROR "Replacement failed: ${VL_LAST_CONNECT_ERROR}"
            fi
          fi
        fi
        vl_pause
        ;;
      *) vl_notify WARN "Choose 0-5."; sleep 1 ;;
    esac
  done
}
