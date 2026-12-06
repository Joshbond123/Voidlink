# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — cyberpunk OpenHands computer dashboard & strict, injection-safe dispatch.
[[ -n "${_VOIDLINK_DISPATCH_LOADED:-}" ]] && return 0
_VOIDLINK_DISPATCH_LOADED=1

declare -A VL_CMD_HANDLER=(
  [1]="vl_menu_connect"
  [2]="vl_menu_terminal"
  [3]="vl_menu_exec"
  [4]="vl_menu_disconnect"
  [5]="vl_lifecycle_settings_menu"
  [6]="vl_vault_menu"
  [7]="vl_menu_ops"
  [8]="vl_menu_replace"
  [9]="vl_menu_reconnect"
  [10]="vl_menu_diagnostics"
  [11]="vl_menu_security"
  [12]="vl_cmd_exit"
)

declare -A VL_CMD_LABEL=(
  [1]="Connect / resume computer"
  [2]="Interactive terminal & files"
  [3]="Run remote command"
  [4]="Disconnect local (keep running)"
  [5]="Auto-pause, resume & lifecycle"
  [6]="Persistent vault & recovery"
  [7]="Packages, root, services & Kali"
  [8]="Replace computer + restore"
  [9]="Reconnect / repair link"
  [10]="Live diagnostics & footprint"
  [11]="OpenHands key & security"
  [12]="Exit VOIDLINK"
)

declare -A VL_CMD_SHORT=(
  [1]="Connect"
  [2]="Terminal & files"
  [3]="Remote exec"
  [4]="Disconnect local"
  [5]="Auto-pause & lifecycle"
  [6]="Vault & recovery"
  [7]="Packages / root / Kali"
  [8]="Replace & restore"
  [9]="Reconnect link"
  [10]="Diagnostics"
  [11]="API key & security"
  [12]="Exit"
)

# Narrow phones (3-column menu): labels that survive ~14 columns per cell.
declare -A VL_CMD_TINY=(
  [1]="Connect" [2]="Terminal" [3]="Exec" [4]="Disconnect" [5]="Auto-pause" [6]="Vault"
  [7]="Packages" [8]="Replace" [9]="Reconnect" [10]="Diagnose" [11]="Security" [12]="Exit"
)

declare -A VL_CMD_DESC=(
  [1]="Provision/wake sandbox + verify live"
  [2]="PTY / root / SSH / SFTP / file copy"
  [3]="Execute bash inside sandbox"
  [4]="Close local link; sandbox stays on"
  [5]="2h idle guard, pause, wake"
  [6]="Encrypted off-sandbox backup/restore"
  [7]="apt, cybersec tools, users, daemons"
  [8]="Rotate VM + restore latest snapshot"
  [9]="Re-probe tunnel, session & sshd"
  [10]="End-to-end probe & phone storage"
  [11]="Revalidate/replace key, theme, logout"
  [12]="Close controller cleanly"
)

VL_NORM_CMD=""
VL_NORM_RAW=""
VL_ERROR_SHOWN=0
VL_FORCE_GRID=0

# Normalizes raw menu input without eval or unguarded arithmetic on user strings.
# Sets VL_NORM_CMD and returns: 0=action, 2=empty (redraw), 1=invalid.
vl_normalize_command() {
  local s="${1-}"
  VL_NORM_CMD=""
  VL_NORM_RAW=""
  s="${s//$'\033[200~'/}"
  s="${s//$'\033[201~'/}"
  s="${s//$'\033[?2004h'/}"
  s="${s//$'\033[?2004l'/}"
  s="$(printf '%s' "$s" | sed -E $'s/\033(\\[[0-9;?]*[a-zA-Z]|\\][^\x07]*\x07|.)//g')"
  s="${s//$'\r'/}"
  s="${s//$'\n'/}"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  VL_NORM_RAW="${s:0:32}"

  if [[ -z "$s" ]]; then
    return 2
  fi

  if [[ "$s" =~ ^0*([0-9]+)$ ]]; then
    local n="${BASH_REMATCH[1]}"
    if (( ${#n} > 4 )); then
      return 1
    fi
    n="$(( 10#$n ))"
    if (( n == 0 )); then
      VL_NORM_CMD="12"
      return 0
    fi
    if (( n >= 1 && n <= 12 )); then
      VL_NORM_CMD="$n"
      return 0
    fi
    return 1
  fi

  case "${s,,}" in
    connect|start|resume|wake) VL_NORM_CMD="1" ;;
    terminal|term|ssh|shell|files|sftp) VL_NORM_CMD="2" ;;
    exec|run|cmd)              VL_NORM_CMD="3" ;;
    detach|idle)               VL_NORM_CMD="4" ;;
    pause|lifecycle|autopause) VL_NORM_CMD="5" ;;
    vault|backup|restore|persist) VL_NORM_CMD="6" ;;
    ops|pkg|install|kali|root) VL_NORM_CMD="7" ;;
    replace|rotate)            VL_NORM_CMD="8" ;;
    reconnect|repair)          VL_NORM_CMD="9" ;;
    diag|doctor|check)         VL_NORM_CMD="10" ;;
    auth|key|settings|security) VL_NORM_CMD="11" ;;
    wallpaper|wall|appearance|theme|w) VL_NORM_CMD="appearance" ;;
    disconnect|logout)         VL_NORM_CMD="logout" ;;
    exit|quit|q)               VL_NORM_CMD="12" ;;
    r|refresh)                 VL_NORM_CMD="refresh" ;;
    h|help|"?")                VL_NORM_CMD="help" ;;
    *)                         return 1 ;;
  esac
  return 0
}

vl_cmd_exit() {
  VL_EXIT_REQUESTED=1
  return 0
}

vl_dispatch() {
  local key="$1" rc=0 handler
  VL_ERROR_SHOWN=0
  vl_touch_ui_activity
  case "$key" in
    refresh)
      vl_dashboard_refresh_live 1
      return 0
      ;;
    help)
      vl_show_help
      return 0
      ;;
    logout)
      vl_auth_logout || true
      return 0
      ;;
    appearance)
      vl_menu_appearance
      return 0
      ;;
  esac

  # Strict numeric guard BEFORE associative array subscript lookup (prevents subscript expansion).
  if [[ ! "$key" =~ ^[0-9]{1,2}$ ]] || [[ ! -v "VL_CMD_HANDLER[$key]" ]]; then
    vl_notify ERROR "Unknown operation key '${key:0:16}'. Expected 1-12."
    return 64
  fi
  if (( 10#$key < 1 || 10#$key > 12 )); then
    vl_notify ERROR "Option $key is out of range. Choose 1-12."
    return 64
  fi

  handler="${VL_CMD_HANDLER[$key]}"
  if ! declare -F "$handler" >/dev/null 2>&1; then
    vl_notify ERROR "Internal dispatch fault: handler '$handler' is not loaded."
    vl_log ERROR "Missing handler for menu option $key: $handler"
    return 70
  fi

  vl_log INFO "Dispatch option=$key handler=$handler"
  "$handler" || rc=$?
  vl_log INFO "Completed option=$key handler=$handler rc=$rc"
  vl_touch_ui_activity
  return "$rc"
}

# ---------------------------------------------------------------------------
# Shared UI connection gate
# ---------------------------------------------------------------------------

vl_ensure_connected_ui() {
  if [[ "${VL_AGENT_READY:-0}" == "1" ]] && vl_bridge_probe >/dev/null 2>&1; then
    vl_watchdog_start >/dev/null 2>&1 || true
    return 0
  fi
  local rc=0
  vl_connect_computer 1 0 1 || rc=$?
  if (( rc == 0 )); then
    vl_watchdog_start >/dev/null 2>&1 || true
    return 0
  fi
  vl_notify ERROR "Cannot connect to OpenHands computer: ${VL_LAST_CONNECT_ERROR:-unknown error}"
  VL_ERROR_SHOWN=1
  return "$rc"
}

# Refresh Cloud status + live telemetry for dashboard cards (quiet).
vl_dashboard_refresh_live() {
  local verbose="${1:-0}"
  if [[ "$VL_AUTH_STATUS" == "none" ]]; then
    return 0
  fi
  (( verbose )) && vl_spinner_start "Refreshing OpenHands sandbox & live telemetry"
  if [[ -n "${VL_BRIDGE_BASIC:-}" && "${VL_AGENT_READY:-0}" == "1" ]]; then
    if vl_bridge_probe >/dev/null 2>&1; then
      if [[ "${VL_LINK_ESTABLISHED:-0}" == "1" && "${VL_SANDBOX_STATUS:-}" == "RUNNING" ]] \
        && [[ "$(vl_state_get connection_status IDLE)" != "CONNECTED" ]]; then
        vl_state_merge "$(jq -nc --arg tr "$(vl_current_transport_label)" \
          '{connection_status:"CONNECTED", transport:$tr, last_verified_at:(now|todate)}')" >/dev/null 2>&1 || true
      fi
    elif [[ "${VL_LINK_ESTABLISHED:-0}" == "1" && "${VL_SANDBOX_STATUS:-}" == "RUNNING" ]]; then
      vl_state_merge '{"connection_status":"RECONNECTING"}' >/dev/null 2>&1 || true
    fi
  fi
  vl_terms_refresh 0
  # Throttled self-heal after a transient Worker/bridge blip: never auto-creates or auto-resumes VMs,
  # and never runs while an interactive child, remote op, or vault job owns the terminal/link.
  if [[ "${VL_LINK_ESTABLISHED:-0}" == "1" && "${VL_SANDBOX_STATUS:-}" == "RUNNING" ]] \
    && (( ! ${VL_OP_ACTIVE:-0} && ! ${VL_CHILD_RUNNING:-0} && ! ${VL_VAULT_JOB_ACTIVE:-0} )); then
    local _now _last
    _now="$(vl_now)"
    _last="${VL_LAST_RECOVER_ATTEMPT:-0}"
    if [[ "${VL_AGENT_READY:-0}" != "1" ]] && (( _now - _last >= 15 )); then
      VL_LAST_RECOVER_ATTEMPT="$_now"
      vl_recover_link_quiet || true
    elif [[ "${VL_AGENT_READY:-0}" == "1" && "${VL_SSH_READY:-0}" == "0" ]]; then
      _last="${VL_LAST_SSH_HEAL_ATTEMPT:-0}"
      if (( _now - _last >= 30 )); then
        VL_LAST_SSH_HEAL_ATTEMPT="$_now"
        local _wr=0
        [[ "${VL_ROOT_MODE:-none}" != "none" ]] && _wr=1
        if vl_bridge_ensure_ssh "$_wr" 1 >/dev/null 2>&1 && [[ "$(vl_state_get connection_status IDLE)" == "CONNECTED" ]]; then
          vl_state_merge "$(jq -nc --arg tr "$(vl_current_transport_label)" '{transport:$tr}')" >/dev/null 2>&1 || true
        fi
      fi
    fi
  fi
  if [[ "${VL_AGENT_READY:-0}" != "1" ]] || (( verbose )); then
    if [[ "$VL_AUTH_STATUS" == "offline" ]]; then
      vl_auth_validate "${VL_OH_KEY:-}" keep >/dev/null 2>&1 && vl_auth_save "$VL_OH_KEY" >/dev/null 2>&1 || true
    fi
    if [[ "$VL_AUTH_STATUS" == "verified" ]]; then
      local rc=0
      vl_cloud_inspect >/dev/null 2>&1 || rc=$?
      (( rc == 0 || rc == 94 )) || vl_http_load_last_status
      if (( rc == 91 )); then
        vl_auth_startup_check >/dev/null 2>&1 || true
      elif (( rc != 0 && rc != 94 )); then
        VL_SANDBOX_STATUS="UNREACHABLE (${VL_LAST_HTTP_KIND})"
      fi
    fi
  fi
  (( verbose )) && vl_spinner_stop ""
  return 0
}

# ---------------------------------------------------------------------------
# Dashboard cards
# ---------------------------------------------------------------------------

vl_conn_color() {
  local conn="$1"
  case "$conn" in
    CONNECTED)                 printf '%s' "$C_OK" ;;
    PROVISIONING*|RECONNECTING*|RESUMING*) printf '%s' "$C_WARN" ;;
    PAUSED)                    printf '%s' "$C_ICE" ;;
    ERROR*|*UNREACHABLE*|*FAILED*) printf '%s' "$C_CRIMSON" ;;
    *)                         printf '%s' "$C_MUTED" ;;
  esac
}

vl_root_badge() {
  local rm="${1:-unknown}"
  case "$rm" in
    root)  printf '%b%s ROOT (uid 0)%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    sudo)  printf '%b%s SUDO (passwordless)%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    none)  printf '%b%s USER-ONLY (no root)%b' "$C_WARN" "$G_DOT_OFF" "$C_PANEL" ;;
    *)     printf '%b%s UNVERIFIED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
  esac
}

vl_telemetry_age_tag() {
  if [[ "${VL_AGENT_READY:-0}" != "1" ]]; then
    if [[ "$(jq -r '.stale // true' <<< "$VL_TELEM_META_JSON")" == "true" ]]; then
      printf 'CACHED / OFFLINE'
      return 0
    fi
  fi
  local age
  age="$(vl_telem_age)"
  if (( age > 90 )); then
    printf 'STALE %ss' "$age"
  else
    printf 'LIVE %ss AGO' "$age"
  fi
}

# Cached /pty/list rows so the dashboard never blocks on a network call per frame.
vl_terms_refresh() {
  local force="${1:-0}" now lst
  if [[ "${VL_AGENT_READY:-0}" != "1" ]]; then
    VL_TERM_SESSIONS=""; VL_TERM_CACHE_TS=0; VL_TERM_CACHE_NOTE="bridge offline"
    return 0
  fi
  now="$(vl_now)"
  if (( ! force )) && (( VL_TERM_CACHE_TS > 0 )) && (( now - VL_TERM_CACHE_TS < 10 )); then
    return 0
  fi
  lst="$(vl_bridge_req POST /pty/list '{}' 6 2>/dev/null || true)"
  VL_TERM_CACHE_TS="$now"
  if ! jq -e '.sessions | type == "array"' <<< "$lst" >/dev/null 2>&1; then
    VL_TERM_SESSIONS=""; VL_TERM_CACHE_NOTE="list unavailable"
    return 0
  fi
  VL_TERM_SESSIONS="$(jq -r '.sessions[] | [.id, (.pid|tostring), (.clients|tostring),
    ((.exit_code // "")|tostring), (.detached_s|tostring), (.actual_user // "")] | @tsv' <<< "$lst")"
  VL_TERM_CACHE_NOTE=""
}

vl_bridge_badge() {
  if [[ "${VL_AGENT_READY:-0}" == "1" ]]; then
    printf '%b%s HEALTHY%b' "$C_OK" "$G_DOT_ON" "$C_PANEL"
  elif [[ -n "${VL_WORKER_URL:-}" ]]; then
    printf '%b%s UNREACHABLE%b' "$C_CRIMSON" "$G_DOT_OFF" "$C_PANEL"
  else
    printf '%b%s NOT STARTED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL"
  fi
}

# Dedicated OpenHands connection section: endpoint, auth, sandbox, worker ingress,
# bridge health and transport in one place, with the last failure surfaced verbatim.
vl_render_connection_panel() {
  local auth_badge fp key_hint conn conn_col tr recon sbx_st ep worker_disp bridge_disp
  case "$VL_AUTH_STATUS" in
    verified) auth_badge="${C_OK}${G_DOT_ON} VERIFIED${C_PANEL}" ;;
    offline)  auth_badge="${C_WARN}${G_DOT_OFF} OFFLINE${C_PANEL}" ;;
    *)        auth_badge="${C_CRIMSON}${G_DOT_OFF} NO KEY${C_PANEL}" ;;
  esac
  fp="none"
  [[ -z "${VL_OH_KEY:-}" ]] || fp="$(vl_key_fingerprint "$VL_OH_KEY")"
  key_hint="${VL_KEY_NAME:-unlinked}"
  conn="$(vl_state_get connection_status IDLE)"
  conn_col="$(vl_conn_color "$conn")"
  tr="$(vl_state_get transport none)"
  recon="$(vl_state_get reconnect_count 0)"
  sbx_st="${VL_SANDBOX_STATUS:-NONE}"
  [[ "$conn" == "PAUSED" ]] && sbx_st="PAUSED"
  ep="${VOIDLINK_API_BASE:-unset}"
  ep="${ep#https://}"; ep="${ep#http://}"
  worker_disp="none"
  if [[ -n "${VL_WORKER_URL:-}" ]]; then
    worker_disp="${VL_WORKER_NAME:-WORKER} · ${VL_WORKER_URL#https://}${VL_WORKER_PORT:+ :$VL_WORKER_PORT}"
  fi
  bridge_disp="$(vl_bridge_badge)"
  if [[ "${VL_AGENT_READY:-0}" == "1" ]]; then
    bridge_disp+=" ${C_MUTED}${VL_BRIDGE_LATENCY_MS:-0}ms · agent $(vl_telem_get agent_version '?')${C_PANEL}"
  fi

  vl_panel_begin "OPENHANDS CONNECTION" "v${VOIDLINK_VERSION}"
  vl_kv "ENDPOINT" "${C_TEXT}$(vl_truncate "$ep" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "AUTH" "${auth_badge}  ${C_ICE}${fp}${C_PANEL}"
  vl_kv "KEY" "${C_BRIGHT}$(vl_truncate "$key_hint" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "SANDBOX" "$(vl_state_badge "$sbx_st") ${C_MUTED}$(vl_truncate "${VL_SANDBOX_ID:-$(vl_state_get sandbox_id none)}" $(( VL_W - 30 )))${C_PANEL}"
  vl_kv "WORKER" "${C_CYAN}$(vl_truncate "$worker_disp" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "BRIDGE" "$bridge_disp"
  vl_kv "LINK" "${conn_col}$(vl_truncate "$conn" 14)${C_PANEL} ${C_MUTED}${G_SEP} ${tr} ${G_SEP} reconn:${recon}${C_PANEL}"
  if [[ "${VL_AGENT_READY:-0}" != "1" && -n "${VL_LAST_HTTP_ERROR:-}" ]]; then
    vl_kv "LAST ERR" "${C_CRIMSON}$(vl_truncate "$VL_LAST_HTTP_ERROR" $(( VL_W - 18 )))${C_PANEL}"
  else
    vl_kv "LAST ERR" "${C_MUTED}none${C_PANEL}"
  fi
  vl_panel_end
}

vl_render_header_panel() { vl_render_connection_panel; }

# Terminal management: detached/attached PTYs, SSH availability and file channel.
vl_render_terminals_panel() {
  local sid spid cli ex det usr shown=0 total=0 state extra
  total="$(printf '%s\n' "${VL_TERM_SESSIONS:-}" | grep -c . || true)"
  vl_panel_begin "TERMINAL MANAGEMENT" "${total} pty"
  if [[ -n "${VL_TERM_SESSIONS:-}" ]]; then
    while IFS=$'\t' read -r sid spid cli ex det usr; do
      [[ -n "$sid" ]] || continue
      (( shown >= 3 )) && break
      (( shown++ )) || true
      if [[ -n "$ex" ]]; then
        state="${C_MUTED}exit ${ex}${C_PANEL}"
      else
        state="${C_OK}${G_DOT_ON}${C_PANEL}"
      fi
      vl_panel_line "${state} ${C_BRIGHT}$(vl_pad_text "$(vl_truncate "$sid" 12)" 12)${C_PANEL} ${C_MUTED}pid:${spid} cli:${cli} det:${det}s${C_PANEL}"
    done <<< "$VL_TERM_SESSIONS"
    if (( total > shown )); then
      extra=$(( total - shown ))
      vl_panel_line "${C_MUTED}+${extra} more — press [8] in the terminal menu${C_PANEL}"
    fi
  else
    vl_panel_line "${C_MUTED}No PTY sessions${VL_TERM_CACHE_NOTE:+ (${VL_TERM_CACHE_NOTE})} — press [2]${C_PANEL}"
  fi
  if (( VL_SSH_READY )); then
    vl_panel_line "${C_MUTED}SSH   ${C_PANEL}${C_OK}${G_DOT_ON}${C_PANEL} ${C_TEXT}port ${VL_SSH_PORT}${C_PANEL} ${C_MUTED}${VL_SSH_USER} · key-pinned${C_PANEL}"
  else
    vl_panel_line "${C_MUTED}SSH   ${C_PANEL}${C_WARN}${G_DOT_OFF} fallback: reattachable PTY${C_PANEL}"
  fi
  vl_panel_line "${C_MUTED}FILES ${C_PANEL}${C_ICE}HTTPS PUT/GET${C_PANEL} ${C_MUTED}through bridge · [2] to open${C_PANEL}"
  vl_panel_end
}

vl_render_metrics_panel() {
  local sbx_st cpus cpu load1 mem_u mem_t mem_p disk_u disk_t disk_p tag
  sbx_st="${VL_SANDBOX_STATUS:-$(vl_state_get connection_status NONE)}"
  if [[ "$(vl_state_get connection_status IDLE)" == "PAUSED" ]]; then sbx_st="PAUSED"; fi
  cpus="$(vl_telem_get cpus 0)"
  cpu="$(vl_telem_get cpu_pct -)"
  load1="$(vl_telem_get load1 -)"
  mem_u="$(vl_telem_get mem_used_mb 0)"
  mem_t="$(vl_telem_get mem_total_mb 0)"
  mem_p="$(vl_telem_get mem_pct -)"
  disk_u="$(vl_telem_get disk_used_gb 0)"
  disk_t="$(vl_telem_get disk_total_gb 0)"
  disk_p="$(vl_telem_get disk_pct -)"
  tag="$(vl_telemetry_age_tag)"

  vl_panel_begin "COMPUTER TELEMETRY" "$tag"
  vl_panel_line "${C_MUTED}SANDBOX     ${C_PANEL}$(vl_state_badge "$sbx_st")"
  if (( VL_W < 44 )); then
    vl_panel_line "${C_MUTED}CPU ${cpu}%/${cpus}c  MEM ${mem_p}%  DSK ${disk_p}%${C_PANEL}"
  else
    local bw=10
    (( VL_W >= 48 )) && bw=12
    vl_panel_line "${C_MUTED}CPU         ${C_PANEL}$(vl_meter_bar "$cpu" "$bw" "$C_CYAN") ${C_TEXT}$(vl_pad_text "${cpu}%" 6)${C_PANEL} ${C_MUTED}${cpus}vCPU ld:${load1}${C_PANEL}"
    vl_panel_line "${C_MUTED}RAM         ${C_PANEL}$(vl_meter_bar "$mem_p" "$bw" "$C_CRIMSON") ${C_TEXT}$(vl_pad_text "${mem_p}%" 6)${C_PANEL} ${C_MUTED}${mem_u}/${mem_t} MB${C_PANEL}"
    vl_panel_line "${C_MUTED}DISK        ${C_PANEL}$(vl_meter_bar "$disk_p" "$bw" "$C_EMBER") ${C_TEXT}$(vl_pad_text "${disk_p}%" 6)${C_PANEL} ${C_MUTED}${disk_u}/${disk_t} GB${C_PANEL}"
  fi
  vl_panel_end
}

vl_render_identity_panel() {
  local host os_info sid cid ws
  host="$(vl_telem_get hostname unprovisioned)"
  os_info="$(vl_telem_get os_pretty unknown) · $(vl_telem_get arch '?')"
  sid="${VL_SANDBOX_ID:-$(vl_state_get sandbox_id none)}"
  cid="${VL_CONVERSATION_ID:-$(vl_state_get conversation_id none)}"
  ws="$(vl_telem_get workspace_dir /workspace/project)"
  vl_panel_begin "COMPUTER IDENTITY" "REMOTE LINUX"
  vl_kv "HOSTNAME" "${C_EMBER}$(vl_truncate "$host" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "OS" "$(vl_truncate "$os_info" $(( VL_W - 18 )))"
  vl_kv "SANDBOX" "${C_ICE}$(vl_truncate "$sid" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "CONVO" "${C_MUTED}$(vl_truncate "$cid" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "WORKDIR" "${C_CYAN}$(vl_truncate "$ws" $(( VL_W - 18 )))${C_PANEL}"
  vl_panel_end
}

vl_render_persistence_panel() {
  local rm pid1 capa kali vault_line rec
  rm="$(vl_telem_get root_mode "${VL_ROOT_MODE:-unknown}")"
  [[ "${VL_AGENT_READY:-0}" == "1" ]] || rm="unknown"
  pid1="$(vl_telem_get pid1 '?')"
  capa="$(vl_telem_get cap_sys_admin false)"
  kali="$(vl_telem_get kali_mode unknown)"
  rec="$(vl_state_get recovery_status NONE)"
  if [[ "${VL_VAULT_MODE:-none}" == "none" ]]; then
    vault_line="${C_WARN}NOT ARMED — pause/resume disk only${C_PANEL}"
  else
    vault_line="${C_OK}${G_DOT_ON} ${VL_VAULT_MODE}${C_PANEL} ${C_MUTED}snap:${VL_VAULT_LAST_SNAPSHOT:0:10}${C_PANEL}"
  fi
  vl_panel_begin "ROOT & PERSISTENCE" "OFF-SANDBOX"
  vl_kv "ROOT" "$(vl_root_badge "$rm")"
  vl_kv "INIT/CAPS" "${pid1}  ${C_MUTED}SYS_ADMIN:${capa} · Kali:${kali}${C_PANEL}"
  vl_kv "VAULT" "$vault_line"
  local gh_line
  if vl_gh_enabled; then
    gh_line="${C_OK}${G_DOT_ON} $(vl_state_get github_repo "-")${C_PANEL} ${C_MUTED}$(vl_state_get github_last_snapshot_at "no snapshot yet" | cut -c1-16)${C_PANEL}"
  else
    gh_line="${C_MUTED}off — [6] → [8] enables auto-restore${C_PANEL}"
  fi
  vl_kv "GITHUB" "$gh_line"
  vl_kv "BACKUP" "${C_MUTED}$(vl_truncate "$(vl_state_get last_snapshot_at never)" $(( VL_W - 18 )))${C_PANEL}"
  vl_kv "RECOVERY" "${C_CYAN}$(vl_truncate "$rec" $(( VL_W - 18 )))${C_PANEL}"
  vl_panel_end
}

vl_render_lifecycle_panel() {
  local host_up link_up enabled pause_after idle_s ui_idle clients sshc busy wd_state
  host_up="$(vl_telem_get uptime_s 0)"
  local ep
  ep="$(vl_state_get link_started_epoch 0)"
  if [[ "$(vl_state_get connection_status IDLE)" == "CONNECTED" ]] && vl_is_uint "$ep" && (( ep > 0 )); then
    link_up="$(vl_fmt_duration $(( $(vl_now) - ep )))"
  else
    link_up="not linked"
  fi
  enabled="$(vl_state_get auto_pause_enabled true)"
  pause_after="$(vl_state_get idle_pause_seconds 7200)"
  idle_s="$(vl_telem_get idle_s 0)"
  ui_idle="$(vl_ui_idle_seconds)"
  clients="$(vl_telem_get active_clients 0)"
  sshc="$(vl_telem_get active_ssh 0)"
  busy="$(vl_telem_get busy false)"
  if vl_watchdog_running; then wd_state="${C_OK}active${C_PANEL}"; else wd_state="${C_MUTED}standby${C_PANEL}"; fi

  vl_panel_begin "LIFECYCLE & UPTIME" "GUARDED"
  vl_kv "HOST UP" "$(vl_fmt_duration "$host_up")"
  vl_kv "LINK UP" "${C_CYAN}${link_up}${C_PANEL}"
  if [[ "$enabled" == "true" ]]; then
    local rem=$(( pause_after - idle_s ))
    (( rem < 0 )) && rem=0
    vl_kv "AUTO-PAUSE" "${C_OK}ON${C_PANEL} · $(vl_fmt_duration "$pause_after") idle  ${C_MUTED}left:$(vl_fmt_duration "$rem")${C_PANEL}"
  else
    vl_kv "AUTO-PAUSE" "${C_WARN}OFF${C_PANEL}  ${C_MUTED}platform ~20m idle still applies${C_PANEL}"
  fi
  vl_kv "IDLE" "sbx:${idle_s}s  ui:${ui_idle}s  ${C_MUTED}watchdog:${wd_state}"
  if [[ "$busy" == "true" ]]; then
    vl_kv "GUARDS" "${C_WARN}BUSY${C_PANEL} $(vl_truncate "$(vl_telem_get busy_reasons '')" $(( VL_W - 24 )))"
  else
    vl_kv "GUARDS" "ws:${clients} ssh:${sshc} busy:${busy}"
  fi
  vl_panel_end
}

vl_render_quick_actions() {
  local qa=" ${C_CRIMSON}${C_BOLD}[1] CONNECT${C_PANEL}  ${C_CYAN}[2] TERMINAL${C_PANEL}  ${C_WARN}[5] PAUSE${C_PANEL}  ${C_OK}[6] VAULT${C_PANEL}  ${C_ICE}[10] DIAG${C_PANEL}  ${C_EMBER}[r] REFRESH${C_PANEL}"
  vl_panel_line "$qa"
}

vl_render_short_screen_hud() {
  local mode="${1:-0}" conn sbx_st rm cpu mem_p worker ptys
  conn="$(vl_state_get connection_status IDLE)"
  sbx_st="${VL_SANDBOX_STATUS:-NONE}"
  [[ "$conn" == "PAUSED" ]] && sbx_st="PAUSED"
  rm="?"
  [[ "${VL_AGENT_READY:-0}" == "1" ]] && rm="$(vl_telem_get root_mode '?')"
  cpu="$(vl_telem_get cpu_pct -)"
  mem_p="$(vl_telem_get mem_pct -)"
  worker="${VL_WORKER_NAME:-none}${VL_WORKER_PORT:+:$VL_WORKER_PORT}"
  ptys="$(printf '%s\n' "${VL_TERM_SESSIONS:-}" | grep -c . || true)"
  vl_panel_begin "VOIDLINK · OPENHANDS" "$(vl_telemetry_age_tag)"
  vl_panel_line "$(vl_conn_color "$conn")$(vl_truncate "$conn" 14)${C_PANEL} ${G_SEP} $(vl_state_badge "$sbx_st") ${G_SEP} ${C_ICE}root:${rm}${C_PANEL}"
  if (( mode >= 2 )); then
    vl_panel_line "${C_MUTED}${worker} · $(vl_bridge_badge) ${C_MUTED}pty:${ptys} · CPU ${cpu}% · MEM ${mem_p}%${C_PANEL}"
  else
    vl_panel_line "${C_MUTED}worker:${worker} · $(vl_bridge_badge) ${C_MUTED}pty:${ptys}${C_PANEL}"
    vl_panel_line "${C_MUTED}CPU ${cpu}% · MEM ${mem_p}% · IDLE $(vl_telem_get idle_s 0)s · VAULT ${VL_VAULT_MODE:-none}${C_PANEL}"
    (( mode >= 1 )) || vl_panel_line "${C_CRIMSON}[1]${C_PANEL}Connect ${C_CRIMSON}[2]${C_PANEL}Term ${C_CRIMSON}[10]${C_PANEL}Diag ${C_CRIMSON}[6]${C_PANEL}Vault ${C_CRIMSON}[?]${C_PANEL}Help"
  fi
  vl_panel_end
}

vl_render_notices() {
  local printed=0
  if [[ -n "${VL_AUTH_NOTICE:-}" ]]; then
    vl_notify WARN "$VL_AUTH_NOTICE"
    VL_AUTH_NOTICE=""
    printed=1
  fi
  if [[ -n "${VL_AUTH_WARNING:-}" ]]; then
    vl_notify WARN "$VL_AUTH_WARNING"
    VL_AUTH_WARNING=""
    printed=1
  fi
  if [[ "${VL_LEGACY_PURGED:-0}" == "1" ]]; then
    vl_notify INFO "Migrated from v2: removed all local GitHub Codespaces/PAT artifacts. Provider is now OpenHands."
    VL_LEGACY_PURGED=0
    printed=1
  fi
  return "$printed"
}

vl_render_menu_list() {
  local groups=([1]="SESSION" [5]="LIFECYCLE & PERSISTENCE" [7]="REMOTE COMPUTER" [10]="SYSTEM")
  local i desc_max
  vl_panel_begin "MAIN OPERATIONS" "1-12 / r / ?"
  for i in {1..12}; do
    if (( VL_COMPACT == 0 )) && [[ -n "${groups[$i]:-}" ]]; then
      vl_panel_line "${C_GLOW}${G_H}${G_H} ${C_BLOOD}${groups[$i]}${C_PANEL}"
    fi
    desc_max=$(( VL_W - 36 ))
    if (( VL_COMPACT == 0 && desc_max >= 20 )); then
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[$(printf '%02d' "$i")]${C_PANEL} ${C_BRIGHT}$(vl_pad_text "${VL_CMD_LABEL[$i]}" 30)${C_PANEL}${C_MUTED}${VL_CMD_DESC[$i]}${C_PANEL}"
    else
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[$(printf '%02d' "$i")]${C_PANEL} ${C_TEXT}${VL_CMD_LABEL[$i]}${C_PANEL}"
    fi
  done
  vl_panel_end
}

vl_render_menu_grid() {
  local cell_w=$(( (VL_W - 5) / 2 )) i left right
  vl_panel_begin "MAIN OPERATIONS" "1-12 ${G_SEP} r ${G_SEP} ?"
  if (( VL_LINES >= 35 && VL_COLS >= 76 )); then
    vl_render_quick_actions
    vl_panel_sep
  fi
  for i in 1 3 5 7 9 11; do
    local j=$(( i + 1 ))
    left="$(printf ' %b[%2d]%b %b%s' "$C_CRIMSON$C_BOLD" "$i" "$C_PANEL" "$C_TEXT" "${VL_CMD_SHORT[$i]}")"
    right="$(printf ' %b[%2d]%b %b%s' "$C_CRIMSON$C_BOLD" "$j" "$C_PANEL" "$C_TEXT" "${VL_CMD_SHORT[$j]}")"
    if (( cell_w >= 25 )); then
      left="$(printf ' %b[%2d]%b %b%s' "$C_CRIMSON$C_BOLD" "$i" "$C_PANEL" "$C_BRIGHT" "${VL_CMD_LABEL[$i]}")"
      right="$(printf ' %b[%2d]%b %b%s' "$C_CRIMSON$C_BOLD" "$j" "$C_PANEL" "$C_BRIGHT" "${VL_CMD_LABEL[$j]}")"
    fi
    vl_panel_line "$(vl_pad_text "$left" "$cell_w")${C_GLOW}${G_V}${C_PANEL} $(vl_pad_text "$right" "$cell_w")"
  done
  vl_panel_end
}

# Two-column compact menu for phones (<25 rows) where the tall list cannot fit.
vl_render_menu_compact() {
  local cols="${1:-2}" rows cell_w r c idx cell line
  (( cols < 2 )) && cols=2
  (( cols > 3 )) && cols=3
  rows=$(( (12 + cols - 1) / cols ))
  cell_w=$(( (VL_W - 4 - (cols - 1)) / cols ))
  vl_panel_begin "OPERATIONS" "1-12 ${G_SEP} r ${G_SEP} ?"
  for (( r = 0; r < rows; r++ )); do
    line=""
    for (( c = 0; c < cols; c++ )); do
      idx=$(( r + 1 + c * rows ))
      cell=""
      if (( idx <= 12 )); then
        local label="${VL_CMD_SHORT[$idx]}" fmt=' %b[%2d]%b %s'
        if (( cols == 3 )); then
          label="${VL_CMD_TINY[$idx]}"
          fmt=' %b[%d]%b %s'
        fi
        cell="$(printf "$fmt" "$C_CRIMSON$C_BOLD" "$idx" "$C_PANEL" "$label")"
      fi
      line+="$(vl_pad_text "$cell" "$cell_w")"
      (( c < cols - 1 )) && line+="${C_GLOW}${G_V}${C_PANEL}"
    done
    vl_panel_line "$line"
  done
  vl_panel_end
}

# Emits a pre-rendered block (with its leading blank line) only when it fits the
# remaining viewport rows, so short terminals never scroll the sigil off the top.
vl_brand_rows() {
  local w=$(( VL_W - 2 ))
  (( VL_LINES < 24 || w < 40 )) && { printf 5; return; }
  (( w < 60 )) && { printf 7; return; }
  printf 9
}

VL_COMPACT_LAYOUT=0
VL_ROWS_USED=0
vl_emit_block() {
  local block="$1" budget="$2" used="$3" n
  [[ -n "$block" ]] || { VL_ROWS_USED="$used"; return 0; }
  n="$(printf '%s\n' "$block" | wc -l)"
  if (( used + 1 + n <= budget )); then
    printf '\n%s\n' "$block"
    VL_ROWS_USED=$(( used + 1 + n ))
  else
    VL_ROWS_USED="$used"
  fi
}

# Compact dashboard for phone viewports: banner + dense HUD + key menu, sized to fit.
vl_render_compact_layout() {
  # Phone viewports: the banner is 5 rows, so pick the densest HUD/menu that still
  # leaves two rows for the prompt instead of scrolling the sigil off the top.
  local brand_rows budget
  brand_rows="$(vl_brand_rows)"
  budget=$(( VL_LINES - 4 - brand_rows - 2 ))   # prompt block + banner + menu borders
  local hud_mode=0 menu_cols=2 hud_rows=6 menu_rows=6
  (( budget < hud_rows + menu_rows )) && hud_mode=1 && hud_rows=5
  (( budget < hud_rows + menu_rows )) && hud_mode=2 && hud_rows=4
  if (( budget < hud_rows + menu_rows && VL_W >= 44 )); then
    menu_cols=3
    menu_rows=4
  fi
  VL_COMPACT_LAYOUT=1
  vl_render_short_screen_hud "$hud_mode"
  if (( VL_LINES >= 18 )) && (( hud_rows + menu_rows <= budget )); then
    vl_render_menu_compact "$menu_cols"
  fi
}

vl_render_dashboard() {
  vl_clear
  vl_boot_scan || true
  vl_render_brand

  local use_grid=0
  if (( VL_FORCE_GRID )); then
    use_grid=1
  elif (( VL_LINES < 46 && VL_W >= 44 )); then
    use_grid=1
  fi

  (( VL_LINES < 24 )) || printf '\n'
  if (( VL_LINES < 25 )); then
    # Phone viewports: the banner is 5 rows, so pick the densest HUD/menu that still
    # leaves two rows for the prompt instead of scrolling the sigil off the top.
    local brand_rows budget
    brand_rows="$(vl_brand_rows)"
    budget=$(( VL_LINES - 3 - brand_rows - 2 ))   # prompt block + banner + menu borders
    local hud_mode=0 menu_cols=2 hud_rows=6 menu_rows=6
    (( budget < hud_rows + menu_rows )) && hud_mode=1 && hud_rows=5
    (( budget < hud_rows + menu_rows )) && hud_mode=2 && hud_rows=4
    if (( budget < hud_rows + menu_rows && VL_W >= 44 )); then
      menu_cols=3
      menu_rows=4
    fi
    vl_render_short_screen_hud "$hud_mode"
    if (( VL_LINES >= 18 )) && (( hud_rows + menu_rows <= budget )); then
      vl_render_menu_compact "$menu_cols"
    fi
  elif (( VL_COLS >= 82 )); then
    local avail=$(( VL_W > 96 ? 97 : VL_COLS )) lw rw
    lw=$(( (avail - 3) / 2 ))
    rw=$(( avail - 3 - lw ))
    local budget=$(( VL_LINES - 3 )) brand_rows blk
    brand_rows="$(vl_brand_rows)"
    vl_render_side_by_side "$lw" "$rw" 1 vl_render_connection_panel vl_render_metrics_panel
    VL_ROWS_USED=$(( brand_rows + 1 + 9 ))
    if (( VL_LINES >= 34 )); then
      blk="$(vl_render_side_by_side "$lw" "$rw" 1 vl_render_terminals_panel vl_render_identity_panel)"
      vl_emit_block "$blk" "$budget" "$VL_ROWS_USED"
    fi
    if (( VL_LINES >= 44 )); then
      blk="$(vl_render_side_by_side "$lw" "$rw" 1 vl_render_persistence_panel vl_render_lifecycle_panel)"
      vl_emit_block "$blk" "$budget" "$VL_ROWS_USED"
    fi
  elif (( VL_LINES < 41 )); then
    vl_render_compact_layout
  else
    vl_render_connection_panel
    printf '\n'
    vl_render_metrics_panel
    if (( VL_LINES >= 34 )); then
      printf '\n'
      vl_render_terminals_panel
    fi
    if (( VL_LINES >= 42 )); then
      printf '\n'
      vl_render_identity_panel
    fi
    if (( VL_LINES >= 50 )); then
      printf '\n'
      vl_render_lifecycle_panel
    fi
  fi
    if (( VL_LINES >= 26 && VL_LINES < 37 )); then printf '\n'; fi

  if (( VL_LINES >= 25 )) && (( ! VL_COMPACT_LAYOUT )); then
    if (( use_grid )); then
      vl_render_menu_grid
    else
      vl_render_menu_list
    fi
  fi
  vl_render_notices || true
}

vl_show_help() {
  vl_clear
  vl_panel_begin "VOIDLINK HELP & SHORTCUTS" "v${VOIDLINK_VERSION}"
  vl_panel_line "${C_BRIGHT}1-12 / 01-012${C_PANEL}  Execute dashboard operation (whitespace & CR safe)"
  vl_panel_line "${C_BRIGHT}r / refresh   ${C_PANEL}  Re-probe OpenHands sandbox & live host telemetry"
  vl_panel_line "${C_BRIGHT}logout        ${C_PANEL}  Remove local OpenHands key (remote computer untouched)"
  vl_panel_line "${C_BRIGHT}q / 0 / 12    ${C_PANEL}  Exit controller (computer stays running / watchdog)"
  vl_panel_sep
  vl_panel_line "${C_MUTED}1 Connect${C_PANEL}      Reuses or resumes your OpenHands sandbox; burns 0 LLM tokens."
  vl_panel_line "${C_MUTED}2 Terminal${C_PANEL}     Reattachable PTY or OpenSSH over WS. Network drops preserve work."
  vl_panel_line "${C_MUTED}5 Lifecycle${C_PANEL}    Pauses ONLY after 2h true inactivity; never during active work."
  vl_panel_line "${C_MUTED}6 Vault${C_PANEL}        Arm restic or HTTPS archive BEFORE relying on deletion survival."
  vl_panel_sep
  vl_panel_line "${C_WARN}OpenHands preserves disk across PAUSE/RESUME, NOT guaranteed on deletion.${C_PANEL}"
  vl_panel_line "${C_MUTED}CLI: voidlink exec '<cmd>' | voidlink terminal [--root] | voidlink backup${C_PANEL}"
  vl_panel_line "${C_MUTED}Logs: ${LOG_FILE}${C_PANEL}"
  vl_panel_end
  vl_pause
}

# Reads dashboard input with periodic live refresh so telemetry/uptime update without a keypress.
vl_dashboard_read_input() {
  local varname="$1" _vl_in="" rc=0 waited=0 slice=2
  local prompt="  ${C_CRIMSON}${C_BOLD}VOIDLINK${C_RESET} ${C_MUTED}::${C_RESET} "
  if [[ "${VOIDLINK_AUTO_REFRESH:-1}" != "1" ]] || ! vl_has_tty; then
    vl_read_line "$prompt" _vl_in
    rc=$?
    printf -v "$varname" '%s' "$_vl_in"
    return "$rc"
  fi
  # Print prompt ONCE: re-printing inside a `read -t` loop duplicates prompts on screen.
  printf '%s' "$prompt" > /dev/tty 2>/dev/null || true
  while :; do
    _vl_in=""
    rc=0
    IFS= read -r -t "$slice" _vl_in < /dev/tty || rc=$?
    if (( rc == 0 )); then
      vl_touch_ui_activity
      printf -v "$varname" '%s' "$_vl_in"
      return 0
    fi
    if (( rc > 128 )); then
      # NEVER redraw (or return 143) while the user has partially typed input: bash discards
      # partial bytes on `read -t` timeout unless kept in $_vl_in. Wait for Enter instead.
      if [[ -n "$_vl_in" ]]; then
        # Re-inject already-read partial bytes into accumulator until newline arrives.
        local _vl_acc="$_vl_in" _vl_more=""
        while :; do
          _vl_more=""
          rc=0
          IFS= read -r -t 30 _vl_more < /dev/tty || rc=$?
          _vl_acc+="$_vl_more"
          if (( rc == 0 )); then
            vl_touch_ui_activity
            printf -v "$varname" '%s' "$_vl_acc"
            return 0
          fi
          if (( rc <= 128 )); then
            printf '\n' > /dev/tty 2>/dev/null || true
            return "$rc"
          fi
          if (( VL_REDRAW )); then
            # Terminal resized mid-typing: finish reading line first; redraw happens next loop.
            VL_REDRAW=0
          fi
        done
      fi
      if (( VL_REDRAW )); then
        return 143
      fi
      # Idle timeouts never redraw the dashboard: telemetry ages out in place and the
      # prompt stays where the user left it. Only a real SIGWINCH requests a redraw.
      waited=$(( waited + slice ))
      continue
    fi
    printf '\n' > /dev/tty 2>/dev/null || true
    return "$rc"
  done
}

vl_dashboard() {
  VL_EXIT_REQUESTED=0
  VL_INTERACTIVE_STARTED=1
  vl_dashboard_refresh_live 0
  if [[ "${VL_AUTO_CONNECT_DONE:-0}" != "1" && -n "${VL_SANDBOX_ID:-}" && "${VL_AUTH_STATUS}" == "verified" ]]; then
    VL_AUTO_CONNECT_DONE=1
    # Silent background re-link if a computer already exists (does not auto-create billable VMs unasked).
    if [[ "${VL_SANDBOX_STATUS:-}" == "RUNNING" ]]; then
      vl_connect_computer 0 0 1 >/dev/null 2>&1 && vl_watchdog_start >/dev/null 2>&1 || true
    fi
  fi

  local raw="" rc=0
  while (( ! VL_EXIT_REQUESTED )); do
    vl_dashboard_refresh_live 0
    vl_render_dashboard
    VL_REDRAW=0
    (( VL_LINES < 19 )) || printf '\n'
    rc=0
    vl_dashboard_read_input raw || rc=$?
    if (( rc == 143 )); then
      continue
    fi
    if (( rc != 0 )); then
      printf '\n'
      vl_notify INFO "Input closed (EOF) — exiting VOIDLINK cleanly."
      break
    fi

    # Optional ncurses popup launcher on 'm'/'menu' when dialog is installed.
    if [[ "${raw,,}" == "m" || "${raw,,}" == "menu" ]] && vl_dialog_available; then
      local -a ditems=()
      local k
      for k in {1..12}; do ditems+=("$k" "${VL_CMD_LABEL[$k]}"); done
      if vl_dialog_menu "VOIDLINK OPERATIONS" "Select remote computer operation:" "${ditems[@]}"; then
        raw="$VL_DIALOG_RESULT"
      else
        continue
      fi
    fi

    vl_normalize_command "$raw"
    rc=$?
    case "$rc" in
      2) continue ;;
      1)
        vl_notify ERROR "Invalid option '${VL_NORM_RAW}'. Enter 1-12, 'r' to refresh, or '?' for help."
        sleep 1
        continue
        ;;
      0)
        if [[ "$VL_NORM_CMD" == "12" ]]; then
          vl_dispatch 12 || true
          break
        fi
        vl_dispatch "$VL_NORM_CMD" || true
        ;;
    esac
  done

  vl_stop_spinner
  printf '  %bVOIDLINK session terminated. Local link closed.%b\n\n' "$C_GLOW" "$C_RESET"
  return 0
}

# ---------------------------------------------------------------------------
# Menu handlers 1..11
# ---------------------------------------------------------------------------

vl_menu_connect() {
  if vl_connect_computer 1 0 1; then
    vl_watchdog_start || true
    vl_notify OK "Connected to OpenHands computer ${VL_SANDBOX_ID:0:16} · root=${VL_ROOT_MODE} · ssh=${VL_SSH_READY}."
  else
    vl_notify ERROR "Connect failed: ${VL_LAST_CONNECT_ERROR}"
    VL_ERROR_SHOWN=1
  fi
  vl_pause
}

vl_menu_terminal() {
  local choice=""
  while true; do
    vl_clear
    vl_render_brand
    printf '\n'
    vl_panel_begin "INTERACTIVE TERMINAL & FILES" "REMOTE EXECUTION"
    vl_kv "SSH TUNNEL" "$( (( VL_SSH_READY )) && printf '%b%s READY (port %s, pinned Ed25519)%b' "$C_OK" "$G_DOT_ON" "$VL_SSH_PORT" "$C_PANEL" || printf '%b%s' "$C_WARN" "${VL_SSH_STATUS_NOTE:-not provisioned yet}" )"
    vl_kv "PTY BRIDGE" "${C_OK}Always available over WSS (reattach + 64KiB replay)${C_PANEL}"
    vl_kv "ROOT MODE" "$(vl_root_badge "${VL_ROOT_MODE:-unknown}")"
    vl_panel_end
    printf '\n'
    vl_panel_begin "SESSION TYPE" ""
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Interactive shell — OpenSSH over WSS ${C_MUTED}(~. to detach)${C_PANEL}"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Interactive shell — Reattachable PTY over WSS"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Root shell ${C_MUTED}(verified uid 0 via sudo; honest fallback)${C_PANEL}"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Kali Linux environment ${C_MUTED}(chroot or PRoot rootfs)${C_PANEL}"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} SFTP file manager (interactive, zero local cache)"
    vl_panel_line "  ${C_CRIMSON}[6]${C_PANEL} Copy file phone → sandbox (scp / streaming PUT)"
    vl_panel_line "  ${C_CRIMSON}[7]${C_PANEL} Copy file sandbox → phone (explicit user export only)"
    vl_panel_line "  ${C_CRIMSON}[8]${C_PANEL} List live / detached remote PTY sessions"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "\n  ${C_CRIMSON}${C_BOLD}TERMINAL${C_RESET} ${C_MUTED}▸${C_RESET} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    case "$choice" in
      0|"") return 0 ;;
      1|2|3)
        vl_ensure_connected_ui || { vl_pause; continue; }
        vl_clear
        printf '  %b▒▒ VOIDLINK REMOTE SESSION — all execution inside OpenHands sandbox ▒▒%b\n' "$C_CRIMSON" "$C_RESET"
        if [[ "$choice" == "1" ]]; then
          if (( VL_SSH_READY )); then
            local ssh_rc=0
            vl_ssh_interactive "${VL_SSH_USER}" || ssh_rc=$?
            # 255 = transport failure (tunnel closed / broken pipe). Never drop the user
            # back to the menu: continue in the reattachable PTY, which survives reconnects.
            if (( ssh_rc == 255 )); then
              vl_notify WARN "SSH tunnel dropped; continuing in the reattachable PTY (work preserved)."
              vl_pty_interactive auto "" main || true
            fi
          else
            vl_notify WARN "SSH unavailable (${VL_SSH_STATUS_NOTE:-unknown}); falling back to reattachable PTY."
            vl_pty_interactive auto "" main || true
          fi
        elif [[ "$choice" == "2" ]]; then
          vl_pty_interactive auto "" main || true
        else
          if (( VL_SSH_READY && VL_ROOT_SSH )); then
            local root_rc=0
            vl_ssh_interactive root || root_rc=$?
            (( root_rc == 255 )) && vl_pty_interactive root "" root || true
          else
            vl_pty_interactive root "" root || true
          fi
        fi
        vl_note_shell_closed
        vl_pause
        ;;
      4)
        vl_ensure_connected_ui || { vl_pause; continue; }
        vl_kali_enter || true
        vl_pause
        ;;
      5)
        vl_ensure_connected_ui || { vl_pause; continue; }
        if (( VL_SSH_READY )); then
          vl_clear
          vl_notify INFO "SFTP commands: ls, cd, lcd, get <remote>, put <local>, bye"
          vl_sftp_interactive "${VL_SSH_USER}" || true
        else
          vl_notify ERROR "SFTP requires in-sandbox sshd (${VL_SSH_STATUS_NOTE:-unavailable}). Use [6]/[7] streaming HTTP file copy instead."
        fi
        vl_pause
        ;;
      6|7)
        vl_ensure_connected_ui || { vl_pause; continue; }
        local lp="" rp=""
        if [[ "$choice" == "6" ]]; then
          vl_read_line "  Local phone file path: " lp || continue
          vl_read_line "  Remote sandbox destination (abs path): " rp || continue
          if [[ ! -f "$lp" ]]; then
            vl_notify ERROR "Local file not found: $lp"
          elif (( VL_SSH_READY )); then
            vl_scp_upload "$lp" "$rp" && vl_notify OK "Uploaded $lp → sandbox:$rp"
          else
            vl_bridge_upload "$lp" "$rp" 600 >/dev/null && vl_notify OK "Streamed $lp → sandbox:$rp via HTTPS PUT"
          fi
        else
          vl_read_line "  Remote sandbox file (abs path): " rp || continue
          vl_read_line "  Local phone destination file: " lp || continue
          if (( VL_SSH_READY )); then
            vl_scp_download "$rp" "$lp" && vl_notify OK "Exported sandbox:$rp → $lp"
          else
            vl_bridge_download "$rp" "$lp" && vl_notify OK "Streamed sandbox:$rp → $lp via HTTPS GET"
          fi
        fi
        vl_pause
        ;;
      8)
        vl_ensure_connected_ui || { vl_pause; continue; }
        local lst
        lst="$(vl_bridge_req POST /pty/list '{}' 10 2>/dev/null || printf '{"sessions":[]}')"
        vl_clear
        vl_panel_begin "REMOTE PTY SESSIONS" "SANDBOX"
        if [[ "$(jq -r '.sessions | length' <<< "$lst")" == "0" ]]; then
          vl_panel_line "${C_MUTED}No live or detached PTY sessions.${C_PANEL}"
        else
          while IFS=$'\t' read -r sid spid usr cli ex fg det; do
            vl_panel_line "${C_ICE}${sid}${C_PANEL} pid:${spid} user:${usr} clients:${cli} exit:${ex} fg:${fg} det:${det}s"
          done < <(jq -r '.sessions[] | [.id, .pid, .actual_user, .clients, (.exit_code|tostring), (.foreground_pgid|tostring), .detached_s] | @tsv' <<< "$lst")
        fi
        vl_panel_end
        vl_pause
        ;;
      *) vl_notify WARN "Choose 0-8."; sleep 1 ;;
    esac
  done
}

vl_menu_exec() {
  local cmd="" as_root="n"
  vl_panel_begin "REMOTE COMMAND" "SANDBOX BASH"
  vl_panel_line "${C_MUTED}Runs inside OpenHands sandbox; output streamed back; nothing saved on phone.${C_PANEL}"
  vl_panel_line "${C_MUTED}For long builds/installs prefer [2] Terminal or [7] Packages (reattachable).${C_PANEL}"
  vl_panel_end
  vl_read_line "  Remote command: " cmd || return 0
  [[ -n "$cmd" ]] || return 0
  vl_read_line "  Run with root/sudo? [y/N]: " as_root || as_root="n"
  vl_ensure_connected_ui || { vl_pause; return 1; }
  local root=0 rc=0
  [[ "${as_root,,}" == "y" || "${as_root,,}" == "yes" ]] && root=1
  printf '\n'
  vl_remote_exec "$cmd" "$root" 300 || rc=$?
  printf '\n'
  if (( rc == 0 )); then
    vl_notify OK "Remote command finished (exit=0)."
  else
    vl_notify WARN "Remote command exited with code $rc."
  fi
  vl_bridge_probe >/dev/null 2>&1 || true
  vl_pause
}

vl_menu_disconnect() {
  vl_disconnect_local
  VL_AGENT_READY=0
  vl_notify OK "Local link closed. Your OpenHands computer is STILL RUNNING (use [5] to pause)."
  vl_pause
}

vl_menu_ops() {
  vl_ensure_connected_ui || { vl_pause; return 1; }
  vl_computer_ops_menu
}

vl_menu_replace() {
  vl_ensure_connected_ui || { vl_pause; return 1; }
  if [[ "${VL_VAULT_MODE:-none}" == "none" ]]; then
    vl_notify WARN "Off-sandbox vault is NOT armed! Replacement loses installed packages & files."
    vl_confirm "Open Vault setup [6] first instead?" "yes" && { vl_vault_menu; return 0; }
    vl_confirm "Really replace computer WITHOUT an off-sandbox backup?" "yes" || return 0
  else
    vl_vault_prompt_password || return 1
    vl_confirm "Snapshot current computer, provision a fresh OpenHands sandbox, and restore?" "yes" || return 0
  fi
  if vl_rotate_computer 1; then
    vl_watchdog_start || true
    vl_notify OK "Replacement computer verified online ($(vl_state_get recovery_status NONE))."
  else
    vl_notify ERROR "Replacement failed: ${VL_LAST_CONNECT_ERROR}"
  fi
  vl_pause
}

vl_menu_reconnect() {
  vl_spinner_start "Re-probing OpenHands sandbox, session key & bridge"
  if vl_recover_link_quiet && vl_bridge_ensure_ssh 1 1 >/dev/null 2>&1; then
    vl_spinner_stop OK "Link repaired & verified (PTY + SSH/SFTP ready)."
  elif [[ "${VL_AGENT_READY:-0}" == "1" ]]; then
    vl_spinner_stop WARN "PTY bridge verified; SSH tunnel unavailable (${VL_SSH_STATUS_NOTE:-check sshd})."
  else
    vl_spinner_stop ""
    if vl_connect_computer 1 0 1; then
      vl_watchdog_start || true
      vl_notify OK "Re-established full connection."
    else
      vl_notify ERROR "Reconnect failed: ${VL_LAST_CONNECT_ERROR}"
    fi
  fi
  vl_pause
}

vl_menu_diagnostics() {
  vl_clear
  vl_render_brand
  printf '\n'
  vl_panel_begin "LIVE END-TO-END DIAGNOSTICS" "REAL PROBES"
  vl_spinner_start "Running live diagnostics"
  local key_ok="NO" cloud_ok="NO" rt_ok="NO" br_ok="NO" ssh_ok="NO" cmd_ok="NO" pty_ok="SKIP" plat_idle="?"
  if vl_auth_validate "${VL_OH_KEY:-}" keep >/dev/null 2>&1; then key_ok="PASS (${VL_KEY_SCOPE_NOTE})"; else key_ok="FAIL (${VL_LAST_HTTP_KIND})"; fi
  if [[ "$key_ok" == PASS* ]] && vl_cloud_inspect >/dev/null 2>&1; then cloud_ok="PASS (${VL_SANDBOX_STATUS})"; else cloud_ok="${VL_SANDBOX_STATUS:-NONE}"; fi
  if [[ -n "${VL_RUNTIME_URL:-}" ]] && vl_rt_alive; then
    local sinfo
    sinfo="$(vl_rt_server_info 2>/dev/null || true)"
    plat_idle="$(jq -r '(.runtime_idle_timeout_seconds // 1200) | tostring' <<< "$sinfo" 2>/dev/null || printf '?')"
    rt_ok="PASS (idle=${plat_idle}s)"
  fi
  if [[ -n "${VL_BRIDGE_BASIC:-}" ]] && vl_bridge_probe >/dev/null 2>&1; then
    br_ok="PASS (${VL_WORKER_NAME:-WORKER}:${VL_WORKER_PORT:-?}, agent $(vl_telem_get agent_version '?'), root=$(vl_telem_get root_mode '?'))"
    local out
    out="$(vl_remote_exec 'printf DIAG_OK' 0 10 2>/dev/null || true)"
    [[ "$out" == *DIAG_OK* ]] && cmd_ok="PASS (exit=0)"
    if vl_pty_selftest; then pty_ok="ok"; else pty_ok="FAIL (${VL_LAST_HTTP_ERROR:-no pty response})"; fi
    if [[ "$cmd_ok" == PASS* ]]; then cmd_ok="${cmd_ok} / pty ${pty_ok}"; else cmd_ok="FAIL (exec probe) / pty ${pty_ok}"; fi
    if (( VL_SSH_READY )); then
      out="$(vl_ssh_exec "${VL_SSH_USER}" 'printf SSH_DIAG_OK' 15 2>/dev/null || true)"
      [[ "$out" == SSH_DIAG_OK* ]] && ssh_ok="PASS (pinned ${VL_SSH_FINGERPRINT:0:19}…)" || ssh_ok="FAIL (re-run [9])"
    else
      ssh_ok="UNAVAILABLE (${VL_SSH_STATUS_NOTE:-not ensured})"
    fi
  fi
  vl_spinner_stop OK "All live probes completed."

  local cfg_bytes=0 state_bytes=0 app_bytes=0
  local app_disp="${VOIDLINK_APP_DIR:-source}" cfg_disp="$VOIDLINK_HOME"
  [[ -z "${HOME:-}" ]] || app_disp="${app_disp/#"$HOME"/\~}"
  [[ -z "${HOME:-}" ]] || cfg_disp="${cfg_disp/#"$HOME"/\~}"
  cfg_bytes="$(du -sk "$VOIDLINK_HOME" 2>/dev/null | awk '{print $1}' || printf '0')"
  state_bytes="$(du -sk "$VOIDLINK_STATE_DIR" 2>/dev/null | awk '{print $1}' || printf '0')"
  [[ -z "${VOIDLINK_APP_DIR:-}" || ! -d "${VOIDLINK_APP_DIR:-}" ]] || app_bytes="$(du -sk "$VOIDLINK_APP_DIR" 2>/dev/null | awk '{print $1}' || printf '0')"

  vl_kv "API KEY" "$key_ok"
  vl_kv "CLOUD VM" "$cloud_ok"
  vl_kv "AGENT-SRV" "$rt_ok"
  vl_kv "BRIDGE" "$(vl_truncate "$br_ok" $(( VL_W - 18 )))"
  vl_kv "EXEC PROBE" "$(vl_truncate "$cmd_ok" $(( VL_W - 18 )))"
  vl_kv "SSH PROBE" "$(vl_truncate "$ssh_ok" $(( VL_W - 18 )))"
  vl_panel_end
  printf '\n'
  vl_panel_begin "PHONE FOOTPRINT" "CONTROLLER ONLY"
  vl_kv "APP SIZE" "${app_bytes} KiB (${app_disp})"
  vl_kv "CONFIG" "${cfg_bytes} KiB (${cfg_disp})"
  vl_kv "STATE/LOGS" "${state_bytes} KiB (capped 128 KiB log rotation)"
  vl_kv "SANDBOX DATA" "${C_OK}0 bytes cached — no workspace files stored on phone${C_PANEL}"
  vl_kv "WS TRANSPORT" "$(vl_ws_transport 2>/dev/null || printf 'MISSING (pkg install websocat)')"
  vl_panel_end
  if vl_has_tty && [[ "${VOIDLINK_NO_PAUSE:-0}" != "1" ]]; then
    printf '\n'
    vl_privilege_report || true
  fi
  vl_pause
}

vl_menu_security() {
  vl_auth_settings_menu
}
