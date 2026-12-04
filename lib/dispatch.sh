# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — dashboard renderer & strict, injection-safe command dispatch.
[[ -n "${_VOIDLINK_DISPATCH_LOADED:-}" ]] && return 0
_VOIDLINK_DISPATCH_LOADED=1

declare -A VL_CMD_HANDLER=(
  [1]="vl_cs_connect"
  [2]="vl_cs_select"
  [3]="vl_cs_start"
  [4]="vl_cs_stop"
  [5]="vl_cs_create"
  [6]="vl_cs_list_all"
  [7]="vl_cs_info"
  [8]="vl_cs_terminal"
  [9]="vl_cs_reconnect"
  [10]="vl_auth_settings"
  [11]="vl_auth_disconnect"
  [12]="vl_cmd_exit"
)

declare -A VL_CMD_LABEL=(
  [1]="Connect to Codespace"
  [2]="Select Codespace"
  [3]="Start Codespace"
  [4]="Stop Codespace"
  [5]="Create Codespace"
  [6]="List all Codespaces"
  [7]="View machine information"
  [8]="Open remote terminal"
  [9]="Reconnect to existing Codespace"
  [10]="GitHub authentication settings"
  [11]="Disconnect GitHub account"
  [12]="Exit application"
)

declare -A VL_CMD_SHORT=(
  [1]="Connect"
  [2]="Select target"
  [3]="Start machine"
  [4]="Stop machine"
  [5]="Create new"
  [6]="List all"
  [7]="Machine info"
  [8]="Remote terminal"
  [9]="Reconnect"
  [10]="Auth settings"
  [11]="Disconnect"
  [12]="Exit"
)

declare -A VL_CMD_DESC=(
  [1]="Auto-start target & open interactive SSH"
  [2]="Choose active remote computer"
  [3]="Power on stopped target & poll state"
  [4]="Shut down target (confirmed)"
  [5]="Provision repo/machine/idle timeout"
  [6]="Inventory table of all Codespaces"
  [7]="Live VM, Git & billing telemetry"
  [8]="Interactive shell or remote command"
  [9]="Resume last session with retry"
  [10]="Verify, inspect or replace PAT"
  [11]="Remove local GitHub credential"
  [12]="Close VOIDLINK cleanly"
)

VL_NORM_CMD=""
VL_NORM_RAW=""
VL_ERROR_SHOWN=0
VL_FORCE_GRID=0

# Normalizes raw menu input.
# Sets VL_NORM_CMD and returns: 0=action, 2=empty (redraw), 1=invalid.
vl_normalize_command() {
  local s="${1-}"
  VL_NORM_CMD=""
  VL_NORM_RAW=""
  # Strip bracketed paste wrappers and all ANSI escape sequences.
  s="${s//$'\033[200~'/}"
  s="${s//$'\033[201~'/}"
  s="${s//$'\033[?2004h'/}"
  s="${s//$'\033[?2004l'/}"
  s="$(printf '%s' "$s" | sed -E $'s/\033(\\[[0-9;?]*[a-zA-Z]|\\][^\x07]*\x07|.)//g')"
  # Remove CR/LF/NUL and trim leading/trailing whitespace.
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
    # Guard against absurdly long numbers overflowing arithmetic.
    if (( ${#n} > 4 )); then
      return 1
    fi
    n="$(( 10#$n ))"
    if (( n == 0 )); then
      VL_NORM_CMD="12"   # 0 / 00 = Exit alias (matches legacy habit)
      return 0
    fi
    if (( n >= 1 && n <= 12 )); then
      VL_NORM_CMD="$n"
      return 0
    fi
    return 1
  fi

  case "${s,,}" in
    connect)                 VL_NORM_CMD="1" ;;
    select|target)           VL_NORM_CMD="2" ;;
    start)                   VL_NORM_CMD="3" ;;
    stop)                    VL_NORM_CMD="4" ;;
    create|provision)        VL_NORM_CMD="5" ;;
    list|ls|discover)        VL_NORM_CMD="6" ;;
    info|status|machine)     VL_NORM_CMD="7" ;;
    terminal|term|ssh)       VL_NORM_CMD="8" ;;
    reconnect|resume)        VL_NORM_CMD="9" ;;
    auth|settings)           VL_NORM_CMD="10" ;;
    disconnect|logout)       VL_NORM_CMD="11" ;;
    exit|quit|q)             VL_NORM_CMD="12" ;;
    r|refresh)               VL_NORM_CMD="refresh" ;;
    h|help|"?")              VL_NORM_CMD="help" ;;
    *)                       return 1 ;;
  esac
  return 0
}

vl_cmd_exit() {
  VL_EXIT_REQUESTED=1
  return 0
}

# Executes a canonical command key (1..12, refresh, help) without eval.
vl_dispatch() {
  local key="$1" rc=0 handler
  VL_ERROR_SHOWN=0
  case "$key" in
    refresh)
      vl_spinner_start "Refreshing GitHub session & Codespace inventory"
      if [[ "$VL_AUTH_STATUS" != "none" ]]; then
        vl_auth_validate "${VL_TOKEN:-}" >/dev/null 2>&1 || true
      fi
      vl_cs_refresh quiet || true
      vl_spinner_stop ""
      return 0
      ;;
    help)
      vl_show_help
      return 0
      ;;
  esac

  # Strict numeric guard BEFORE associative array subscript lookup: prevents
  # subscript expansion attacks on older Bash versions and garbage keys.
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

  if (( rc != 0 && VL_ERROR_SHOWN == 0 )); then
    # Handlers may return 1 on user cancel (e.g. no target selected).
    if [[ "$rc" != "130" ]]; then
      vl_log DEBUG "Option $key returned non-zero rc=$rc"
    fi
  fi
  return "$rc"
}

vl_render_header_panel() {
  local auth_badge user target conn target_state
  case "$VL_AUTH_STATUS" in
    verified) auth_badge="${C_OK}${G_DOT_ON} VERIFIED${C_PANEL}" ;;
    limited)  auth_badge="${C_WARN}${G_DOT_ON} LIMITED${C_PANEL}" ;;
    offline)  auth_badge="${C_WARN}${G_DOT_OFF} OFFLINE${C_PANEL}" ;;
    *)        auth_badge="${C_CRIMSON}${G_DOT_OFF} DISCONNECTED${C_PANEL}" ;;
  esac
  user="@${VL_USER_LOGIN:-unlinked}"
  target="$(vl_state_get selected_codespace "none selected")"
  conn="$(vl_state_get connection_status "IDLE")"
  local conn_color="$C_MUTED"
  [[ "$conn" == CONNECTING* || "$conn" == RECONNECTING* ]] && conn_color="$C_WARN"
  [[ "$conn" == DEGRADED* ]] && conn_color="$C_CRIMSON"

  vl_panel_begin "UPLINK STATUS" "GITHUB CODESPACES"
  if (( VL_W < 56 )); then
    vl_panel_line "${C_MUTED}AUTH${C_PANEL}  ${auth_badge} ${C_BRIGHT}$(vl_truncate "$user" 18)${C_PANEL}"
    vl_panel_line "${C_MUTED}LINK${C_PANEL}  ${conn_color}$(vl_truncate "$conn" $(( VL_W - 10 )))${C_PANEL}"
    vl_panel_line "${C_MUTED}TRGT${C_PANEL}  ${C_EMBER}$(vl_truncate "$target" $(( VL_W - 10 )))${C_PANEL}"
  else
    vl_panel_line "${C_MUTED}AUTH  ${C_PANEL}${auth_badge}   ${C_MUTED}USER${C_PANEL}  ${C_BRIGHT}${user}${C_PANEL}"
    vl_panel_line "${C_MUTED}LINK  ${C_PANEL}${conn_color}$(vl_truncate "$conn" 30)${C_PANEL}"
    vl_panel_line "${C_MUTED}TRGT  ${C_PANEL}${C_EMBER}$(vl_truncate "$target" $(( VL_W - 10 )))${C_PANEL}"
  fi
  vl_panel_end
}

vl_render_overview_panel() {
  local total running stopped other sel target_state machine_disp cache_tag
  total="$(jq -r '.total_count // 0' <<< "$VL_CACHE_JSON")"
  running="$(jq -r '.running // 0' <<< "$VL_CACHE_JSON")"
  stopped="$(jq -r '.stopped // 0' <<< "$VL_CACHE_JSON")"
  other="$(jq -r '.other // 0' <<< "$VL_CACHE_JSON")"
  sel="$(vl_state_get selected_codespace "")"

  if [[ "$(vl_cache_meta_stale)" == "true" ]]; then
    cache_tag="CACHED/OFFLINE"
  else
    local epoch age
    epoch="$(jq -r '.fetched_epoch // 0' <<< "$VL_CACHE_META_JSON")"
    age=$(( $(vl_now) - epoch ))
    (( age < 0 )) && age=0
    cache_tag="SYNC ${age}s AGO"
  fi

  target_state="NONE"
  machine_disp=""
  if [[ -n "$sel" ]]; then
    local row
    row="$(jq -c --arg n "$sel" '[.codespaces[] | select(.name == $n)][0] // empty' <<< "$VL_CACHE_JSON")"
    if [[ -n "$row" ]]; then
      target_state="$(jq -r '.state' <<< "$row")"
      machine_disp="$(jq -r 'if .cpus > 0 then "\(.machine_display) (\(.cpus)vCPU/\(.mem_gb)G)" else .machine_display end' <<< "$row")"
    else
      target_state="UNVERIFIED"
    fi
  fi

  vl_panel_begin "SYSTEM OVERVIEW" "$cache_tag"
  local c1="${C_BRIGHT}TOTAL ${total}${C_PANEL}"
  local c2="${C_OK}RUN ${running}${C_PANEL}"
  local c3="${C_MUTED}STOP ${stopped}${C_PANEL}"
  local c4="${C_WARN}OTHER ${other}${C_PANEL}"
  vl_panel_line "  ${c1}   ${c2}   ${c3}   ${c4}"
  vl_panel_line "${C_MUTED}TARGET${C_PANEL} $(vl_state_badge "$target_state") ${C_MUTED}$(vl_truncate "${machine_disp:-no machine selected}" $(( VL_W - 26 )))${C_PANEL}"
  vl_panel_end
}

vl_render_notices() {
  local printed=0
  if [[ -n "$VL_SELECTION_NOTICE" ]]; then
    vl_notify WARN "$VL_SELECTION_NOTICE"
    VL_SELECTION_NOTICE=""
    printed=1
  fi
  if [[ -n "$VL_AUTH_NOTICE" ]]; then
    vl_notify WARN "$VL_AUTH_NOTICE"
    VL_AUTH_NOTICE=""
    printed=1
  fi
  if [[ -n "$VL_AUTH_WARNING" ]]; then
    vl_notify WARN "$VL_AUTH_WARNING"
    printed=1
  fi
  return "$printed"
}

vl_render_menu_list() {
  local groups=([1]="SESSION" [3]="MACHINE CONTROL" [6]="INVENTORY & TELEMETRY" [10]="IDENTITY" [12]="SYSTEM")
  local i desc_max
  vl_panel_begin "MAIN OPERATIONS" "1-12 / r / ?"
  for i in {1..12}; do
    if (( VL_COMPACT == 0 )) && [[ -n "${groups[$i]:-}" ]]; then
      vl_panel_line "${C_GLOW}${G_H}${G_H} ${C_BLOOD}${groups[$i]}${C_PANEL}"
    fi
    desc_max=$(( VL_W - 36 ))
    if (( VL_COMPACT == 0 && desc_max >= 20 )); then
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[$(printf '%02d' "$i")]${C_PANEL} ${C_BRIGHT}$(vl_pad_text "${VL_CMD_LABEL[$i]}" 33)${C_PANEL}${C_MUTED}${VL_CMD_DESC[$i]}${C_PANEL}"
    else
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[$(printf '%02d' "$i")]${C_PANEL} ${C_TEXT}${VL_CMD_LABEL[$i]}${C_PANEL}"
    fi
  done
  vl_panel_end
}

vl_render_menu_grid() {
  local cell_w=$(( (VL_W - 5) / 2 )) i left right
  vl_panel_begin "MAIN OPERATIONS" "1-12 ${G_SEP} r ${G_SEP} ?"
  for i in 1 3 5 7 9 11; do
    local j=$(( i + 1 ))
    left="$(printf ' %b[%2d]%b %s' "$C_CRIMSON$C_BOLD" "$i" "$C_PANEL" "${VL_CMD_SHORT[$i]}")"
    right="$(printf ' %b[%2d]%b %s' "$C_CRIMSON$C_BOLD" "$j" "$C_PANEL" "${VL_CMD_SHORT[$j]}")"
    if (( cell_w >= 24 )); then
      left="$(printf ' %b[%2d]%b %s' "$C_CRIMSON$C_BOLD" "$i" "$C_PANEL" "${VL_CMD_LABEL[$i]}")"
      right="$(printf ' %b[%2d]%b %s' "$C_CRIMSON$C_BOLD" "$j" "$C_PANEL" "${VL_CMD_LABEL[$j]}")"
    fi
    vl_panel_line "$(vl_pad_text "$left" "$cell_w")${C_GLOW}${G_V}${C_PANEL} $(vl_pad_text "$right" "$cell_w")"
  done
  vl_panel_end
}

vl_render_dashboard() {
  vl_clear
  vl_render_brand
  printf '\n'

  # Choose layout that fits without scrolling on Android portrait keyboards.
  local use_grid=0
  if (( VL_FORCE_GRID )); then
    use_grid=1
  elif (( VL_LINES < 38 && VL_W >= 44 )); then
    use_grid=1
  fi

  if (( VL_LINES < 25 )); then
    # Very short screen (phone with tall soft keyboard): merge header + overview.
    vl_render_header_panel
    local total running stopped sel st
    total="$(jq -r '.total_count // 0' <<< "$VL_CACHE_JSON")"
    running="$(jq -r '.running // 0' <<< "$VL_CACHE_JSON")"
    stopped="$(jq -r '.stopped // 0' <<< "$VL_CACHE_JSON")"
    sel="$(vl_state_get selected_codespace "")"
    st="NONE"
    if [[ -n "$sel" ]]; then
      st="$(jq -r --arg n "$sel" '([.codespaces[] | select(.name == $n)][0].state // "UNVERIFIED")' <<< "$VL_CACHE_JSON")"
    fi
    local ov_tag="SYNC"
    [[ "$(vl_cache_meta_stale)" == "true" ]] && ov_tag="CACHED"
    vl_panel_begin "OVERVIEW" "$ov_tag"
    vl_panel_line "${C_BRIGHT}TOTAL ${total}${C_PANEL} ${C_OK}RUN ${running}${C_PANEL} ${C_MUTED}STOP ${stopped}${C_PANEL} ${G_SEP} $(vl_state_badge "$st")"
    vl_panel_end
  else
    vl_render_header_panel
    printf '\n'
    vl_render_overview_panel
  fi
  printf '\n'

  if (( use_grid )); then
    vl_render_menu_grid
  else
    vl_render_menu_list
  fi
  vl_render_notices || true
}

vl_show_help() {
  vl_clear
  vl_panel_begin "VOIDLINK HELP & SHORTCUTS" "v${VOIDLINK_VERSION}"
  vl_panel_line "${C_BRIGHT}1-12 / 01-012${C_PANEL}  Execute dashboard operation (whitespace & CR safe)"
  vl_panel_line "${C_BRIGHT}r / refresh   ${C_PANEL}  Revalidate token & refresh Codespace states"
  vl_panel_line "${C_BRIGHT}? / h / help  ${C_PANEL}  Show this help screen"
  vl_panel_line "${C_BRIGHT}q / 0 / 12    ${C_PANEL}  Exit application cleanly"
  vl_panel_sep
  vl_panel_line "${C_MUTED}1 Connect${C_PANEL}      Auto-starts target if stopped, then opens SSH."
  vl_panel_line "${C_MUTED}8 Terminal${C_PANEL}     Interactive shell OR one-shot remote command."
  vl_panel_line "${C_MUTED}9 Reconnect${C_PANEL}    Resumes last SSH target with transport retries."
  vl_panel_line "${C_MUTED}5 Create${C_PANEL}       Requires typed CREATE before any billable API call."
  vl_panel_sep
  vl_panel_line "${C_MUTED}Remote shell: type 'exit' or Ctrl+D to return to this dashboard.${C_PANEL}"
  vl_panel_line "${C_MUTED}Logs: ${LOG_FILE}${C_PANEL}"
  vl_panel_line "${C_MUTED}Deleted Codespaces & unbacked-up data cannot be recovered.${C_PANEL}"
  vl_panel_end
  vl_pause
}

vl_dashboard() {
  VL_EXIT_REQUESTED=0
  VL_INTERACTIVE_STARTED=1
  if [[ "$VL_AUTH_STATUS" != "none" && "$VL_AUTH_STATUS" != "limited" ]]; then
    vl_cs_refresh quiet || true
  fi

  local raw="" rc=0
  while (( ! VL_EXIT_REQUESTED )); do
    vl_render_dashboard
    VL_REDRAW=0
    printf '\n'
    rc=0
    vl_read_line "  ${C_CRIMSON}${C_BOLD}VOIDLINK${C_RESET} ${C_MUTED}::${C_RESET} " raw || rc=$?
    if (( rc != 0 )); then
      if (( rc > 128 )) && (( VL_REDRAW )); then
        continue
      fi
      printf '\n'
      vl_notify INFO "Input closed (EOF) — exiting VOIDLINK cleanly."
      break
    fi

    vl_normalize_command "$raw"
    rc=$?
    case "$rc" in
      2)
        # Blank Enter / stray newline from installer or dialog: just redraw.
        continue
        ;;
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
  printf '  %b%sVOIDLINK session terminated. Link closed.%b\n\n' "$C_GLOW" "" "$C_RESET"
  return 0
}
