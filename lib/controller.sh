# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — GitHub Codespaces lifecycle controller (SSH transport lives in lib/ssh.sh).
[[ -n "${_VOIDLINK_CONTROLLER_LOADED:-}" ]] && return 0
_VOIDLINK_CONTROLLER_LOADED=1

VL_TARGET=""
VL_SELECTION_NOTICE=""
VL_POLL_INTERVAL="${VOIDLINK_POLL_INTERVAL:-3}"
VL_START_TIMEOUT="${VOIDLINK_START_TIMEOUT:-240}"
VL_STOP_TIMEOUT="${VOIDLINK_STOP_TIMEOUT:-120}"
VL_CREATE_TIMEOUT="${VOIDLINK_CREATE_TIMEOUT:-300}"
VL_LIVE_CS_JSON=""
VL_POLL_STATE=""

vl_require_live_auth() {
  case "$VL_AUTH_STATUS" in
    verified) return 0 ;;
    none|invalid)
      vl_notify ERROR "GitHub authentication required. Choose [10] GitHub authentication settings first."
      return 1
      ;;
    limited)
      vl_notify ERROR "This token lacks Codespaces permission. Update it in [10] GitHub authentication settings."
      vl_log INFO "Blocked live Codespaces operation while token is limited"
      return 1
      ;;
    offline)
      vl_spinner_start "Reconnecting to GitHub API"
      vl_auth_validate "${VL_TOKEN:-}"
      local rc=$?
      vl_spinner_stop ""
      if (( rc == 0 )); then
        vl_auth_save_meta || true
        return 0
      fi
      vl_notify ERROR "GitHub is unreachable: ${VL_API_MESSAGE:-offline}"
      return 1
      ;;
  esac
  return 1
}

vl_cs_clear_missing_selection() {
  local missing="$1"
  vl_state_merge "$(jq -nc --arg m "$missing" '{
    selected_codespace: "", selected_display: "", selected_repo: "", selected_machine: "",
    selected_devcontainer: "", selected_tunnel_ready: false, selected_retention: "", selected_pending: false,
    ssh_health: (if .last_session_codespace == $m then "UNTESTED" else (.ssh_health // "UNTESTED") end)
  }')" || true
  VL_SELECTION_NOTICE="Selected Codespace '${missing}' was not found on GitHub (deleted or access revoked). Deleted Codespaces and their unbacked-up data cannot be recovered automatically."
  vl_log WARN "$VL_SELECTION_NOTICE"
}

# Refresh Codespaces inventory from GitHub (follows rel="next" up to 5 pages).
# Arg1: quiet | verbose
vl_cs_refresh() {
  local mode="${1:-quiet}"
  if [[ "$VL_AUTH_STATUS" == "none" || "$VL_AUTH_STATUS" == "invalid" || "$VL_AUTH_STATUS" == "limited" ]]; then
    return 1
  fi
  if ! vl_auth_load_token; then
    return 1
  fi

  local url="/user/codespaces?per_page=100" page=0 combined='[]' chunk
  while [[ -n "$url" ]] && (( page < 5 )); do
    if ! vl_api_request GET "$url"; then
      vl_cache_mark_stale "$VL_API_MESSAGE" || true
      if [[ "$VL_ERR_KIND" == "network" ]]; then
        VL_AUTH_STATUS="offline"
      elif [[ "$VL_ERR_KIND" == "forbidden" ]]; then
        VL_CS_ACCESS="no"
        VL_AUTH_STATUS="limited"
      fi
      [[ "$mode" == "verbose" ]] && vl_notify ERROR "Codespace discovery failed: $VL_API_MESSAGE"
      return 1
    fi
    chunk="$(jq -c '.codespaces // []' "$VL_BODY_FILE" 2>/dev/null || printf '[]')"
    combined="$(jq -nc --argjson a "$combined" --argjson b "$chunk" '$a + $b')"
    url="$VL_HDR_NEXT_URL"
    page=$(( page + 1 ))
  done

  local payload
  payload="$(jq -nc --argjson cs "$combined" '{codespaces: $cs}')"
  if ! vl_cache_save "$payload" "$VL_USER_LOGIN"; then
    [[ "$mode" == "verbose" ]] && vl_notify ERROR "Failed to parse Codespaces response from GitHub."
    return 1
  fi
  if [[ "$VL_AUTH_STATUS" == "offline" ]]; then
    VL_AUTH_STATUS="verified"
    VL_VALIDATED_AT="$(vl_iso8601)"
    vl_auth_save_meta || true
  fi

  local selected exists
  selected="$(vl_state_get selected_codespace "")"
  if [[ -n "$selected" ]]; then
    exists="$(jq -r --arg n "$selected" '[.codespaces[] | select(.name == $n)] | length' <<< "$VL_CACHE_JSON")"
    if [[ "$exists" == "0" ]]; then
      vl_cs_clear_missing_selection "$selected"
    else
      local entry
      entry="$(jq -c --arg n "$selected" '.codespaces[] | select(.name == $n)' <<< "$VL_CACHE_JSON")"
      vl_state_merge "$(jq -nc --argjson e "$entry" '{
        selected_codespace: $e.name,
        selected_display: $e.display_name,
        selected_repo: $e.repo,
        selected_machine: $e.machine_display,
        selected_devcontainer: ($e.devcontainer_path // ""),
        selected_tunnel_ready: ($e.tunnel_ready // false),
        selected_retention: ($e.retention_expires_at // ""),
        selected_pending: ($e.pending_operation // false),
        ssh_health: (if ($e.state // "") != "Available" and .connection_status == "IDLE"
                     then "UNTESTED" else (.ssh_health // "UNTESTED") end)
      }')" || true
    fi
  fi
  return 0
}

# Reads a single fresh Codespace record into VL_LIVE_CS_JSON.
vl_cs_get_live() {
  local name="$1" enc
  enc="$(vl_urlencode "$name")"
  if ! vl_api_request GET "/user/codespaces/$enc"; then
    if [[ "$VL_ERR_KIND" == "not_found" ]]; then
      vl_cs_clear_missing_selection "$name"
      vl_notify ERROR "Codespace '$name' was not found (HTTP 404). Deleted Codespaces and their data cannot be recovered automatically."
      vl_cs_refresh quiet || true
    else
      vl_notify ERROR "Could not read Codespace '$name': $VL_API_MESSAGE"
    fi
    return 1
  fi
  VL_LIVE_CS_JSON="$(cat "$VL_BODY_FILE")"
  return 0
}

# Poll actual GitHub state until desired state, terminal failure, or timeout.
# Returns: 0 reached | 1 API/terminal failure | 2 repeated network loss | 3 timeout
vl_cs_poll_until() {
  local name="$1" desired="$2" timeout="$3" enc
  enc="$(vl_urlencode "$name")"
  local start now elapsed state="Checking" net_fails=0
  start="$(vl_now)"
  VL_POLL_STATE=""

  while true; do
    now="$(vl_now)"
    elapsed=$(( now - start ))
    if (( elapsed >= timeout )); then
      vl_spinner_stop WARN "Timed out after ${timeout}s waiting for $desired on '$name' (last confirmed state: ${state})."
      vl_cs_refresh quiet || true
      return 3
    fi

    vl_spinner_start "[$name] ${state} -> ${desired} (timeout ${timeout}s)"
    if vl_api_request GET "/user/codespaces/$enc"; then
      net_fails=0
      state="$(jq -r '.state // "Unknown"' "$VL_BODY_FILE")"
      VL_POLL_STATE="$state"
      if [[ "$state" == "$desired" ]]; then
        elapsed=$(( $(vl_now) - start ))
        vl_spinner_stop OK "GitHub confirmed '$name' is ${state} (${elapsed}s)."
        vl_cs_refresh quiet || true
        return 0
      fi
      if [[ "$desired" == "Available" && "$state" == "Failed" ]]; then
        vl_spinner_stop FAIL "GitHub reported state=Failed while starting '$name'. Open [7] Machine info for details."
        vl_cs_refresh quiet || true
        return 1
      fi
    else
      local kind="$VL_ERR_KIND"
      if [[ "$kind" == "not_found" ]]; then
        vl_spinner_stop FAIL "Codespace '$name' disappeared (HTTP 404). Deleted Codespaces and data cannot be recovered automatically."
        vl_cs_clear_missing_selection "$name"
        return 1
      elif [[ "$kind" == "network" || "$kind" == "server" ]]; then
        net_fails=$(( net_fails + 1 ))
        if (( net_fails >= 4 )); then
          vl_spinner_stop FAIL "Network lost while polling '$name' (last state: ${state}). Reconnect and check [7] Machine info."
          VL_AUTH_STATUS="offline"
          return 2
        fi
        vl_log WARN "Transient poll failure ($net_fails/4) for $name: $VL_API_MESSAGE"
      else
        vl_spinner_stop FAIL "State poll failed (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
        return 1
      fi
    fi
    vl_spinner_stop ""
    sleep "$VL_POLL_INTERVAL" 2>/dev/null || return 130
  done
}

# Interactive picker over a JSON array.
# Sets global VL_PICK_INDEX (1-based) and returns 0 on selection, 1 on cancel.
# UI is drawn on fd 2 / tty — NEVER captured via command substitution.
VL_PICK_INDEX=""
vl_pick_from_json() {
  local arr_json="$1" desc_expr="$2" title="$3" page_size="${4:-0}"
  VL_PICK_INDEX=""
  local count
  count="$(jq 'length' <<< "$arr_json")"
  (( count > 0 )) || return 1

  if (( page_size <= 0 )); then
    page_size=$(( VL_LINES - 12 ))
    (( page_size < 4 )) && page_size=4
    (( page_size > 14 )) && page_size=14
  fi

  if vl_dialog_available; then
    local args=() i desc
    for (( i = 0; i < count; i++ )); do
      desc="$(jq -r ".[$i] | $desc_expr" <<< "$arr_json")"
      desc="${desc//$'\t'/ }"
      desc="${desc//$'\n'/ }"
      args+=("$(( i + 1 ))" "$(vl_truncate "$desc" $(( VL_COLS - 14 )))")
    done
    if vl_dialog_menu "$title" "Choose an entry (1-$count):" "${args[@]}"; then
      local c="$VL_DIALOG_RESULT"
      if [[ "$c" =~ ^[0-9]+$ ]]; then
        VL_PICK_INDEX="$(( 10#$c ))"
        return 0
      fi
    fi
    return 1
  fi

  local page=0 pages=$(( (count + page_size - 1) / page_size )) start end choice i desc
  while true; do
    start=$(( page * page_size ))
    end=$(( start + page_size ))
    (( end > count )) && end=$count
    {
      vl_panel_begin "$title" "PAGE $(( page + 1 ))/$pages"
      for (( i = start; i < end; i++ )); do
        desc="$(jq -r ".[$i] | $desc_expr" <<< "$arr_json")"
        vl_panel_line "$(printf '%b[%2d]%b %s' "$C_CRIMSON$C_BOLD" "$(( i + 1 ))" "$C_PANEL" "$desc")"
      done
      vl_panel_end
    } >&2
    local nav_hint="Enter 1-$count"
    (( pages > 1 )) && nav_hint="${nav_hint}, n=next, p=prev"
    vl_read_line "  ${C_CRIMSON}SELECT${C_RESET} (${nav_hint}, 0=cancel) ${G_PTR} " choice || return 1
    choice="${choice//[$' \t\r\n']/}"
    case "${choice,,}" in
      0|q) return 1 ;;
      n) (( pages > 1 )) && page=$(( (page + 1) % pages )); continue ;;
      p) (( pages > 1 )) && page=$(( (page + pages - 1) % pages )); continue ;;
    esac
    if [[ "$choice" =~ ^[0-9]+$ ]]; then
      local idx=$(( 10#$choice ))
      if (( idx >= 1 && idx <= count )); then
        VL_PICK_INDEX="$idx"
        return 0
      fi
      vl_notify WARN "Out of range '${choice:0:12}': choose a number between 1 and $count." >&2
      continue
    fi
    vl_notify WARN "Invalid selection '${choice:0:16}'. Enter a number 1-$count." >&2
  done
}

# Menu [2] — Select Codespace.
vl_cs_select() {
  vl_require_live_auth || { vl_pause; return 1; }
  vl_spinner_start "Discovering Codespaces for @${VL_USER_LOGIN}"
  local refresh_rc=0
  vl_cs_refresh quiet || refresh_rc=$?
  vl_spinner_stop ""

  local count
  count="$(jq -r '.total_count // 0' <<< "$VL_CACHE_JSON")"
  if (( refresh_rc != 0 )) && [[ "$(vl_cache_meta_stale)" == "true" ]] && (( count == 0 )); then
    vl_notify ERROR "Unable to discover Codespaces: ${VL_API_MESSAGE:-offline}"
    vl_pause
    return 1
  fi

  if (( count == 0 )); then
    vl_clear
    vl_panel_begin "NO CODESPACES FOUND" "@${VL_USER_LOGIN}"
    vl_panel_line "${C_MUTED}This GitHub account has no existing Codespaces.${C_PANEL}"
    vl_panel_line "${C_MUTED}Provision a new machine with [5] Create Codespace, or refresh.${C_PANEL}"
    vl_panel_end
    printf '\n  [1] Create Codespace   [2] Refresh   [0] Back\n'
    local c=""
    vl_read_line "  ${C_CRIMSON}CHOICE${C_RESET} ${G_PTR} " c || return 1
    case "${c//[$' \t\r']/}" in
      1) vl_cs_create; return $? ;;
      2) vl_cs_select; return $? ;;
      *) return 1 ;;
    esac
  fi

  vl_clear
  vl_render_brand
  printf '\n'
  local arr idx entry name state repo
  arr="$(jq -c '.codespaces' <<< "$VL_CACHE_JSON")"
  if ! vl_pick_from_json "$arr" \
    '(.state | ascii_upcase) + "  " + .name + "  [" + .repo + "]  " + (.machine_display // "")' \
    "SELECT TARGET CODESPACE"; then
    vl_notify INFO "Target selection cancelled (current: $(vl_state_get selected_codespace "none"))."
    return 1
  fi
  idx="$VL_PICK_INDEX"
  entry="$(jq -c ".[$(( idx - 1 ))]" <<< "$arr")"
  name="$(jq -r '.name' <<< "$entry")"
  state="$(jq -r '.state' <<< "$entry")"
  repo="$(jq -r '.repo' <<< "$entry")"
  vl_state_merge "$(jq -nc --argjson e "$entry" '{
    selected_codespace: $e.name,
    selected_display: $e.display_name,
    selected_repo: $e.repo,
    selected_machine: $e.machine_display,
    selected_devcontainer: ($e.devcontainer_path // ""),
    selected_tunnel_ready: ($e.tunnel_ready // false),
    selected_retention: ($e.retention_expires_at // ""),
    selected_pending: ($e.pending_operation // false),
    ssh_health: (if ($e.state // "") != "Available" and .connection_status == "IDLE"
                 then "UNTESTED" else (.ssh_health // "UNTESTED") end)
  }')" || return 1
  VL_TARGET="$name"
  vl_notify OK "Target locked: ${name} [${state}] (${repo})"
  return 0
}

vl_cache_meta_stale() {
  # Note: jq's `//` treats `false` as empty, so `.stale // true` would be wrong.
  jq -r 'if .stale == false then "false" else "true" end' <<< "$VL_CACHE_META_JSON"
}

# Ensures VL_TARGET holds a valid selected Codespace name.
vl_cs_ensure_selected() {
  if ! vl_require_live_auth; then
    vl_pause
    return 1
  fi
  VL_TARGET="$(vl_state_get selected_codespace "")"
  if [[ -n "$VL_TARGET" ]]; then
    return 0
  fi
  vl_notify INFO "No Codespace is currently selected."
  if vl_confirm "Select a Codespace now?" "yes"; then
    vl_cs_select || return 1
    VL_TARGET="$(vl_state_get selected_codespace "")"
    [[ -n "$VL_TARGET" ]]
    return $?
  fi
  return 1
}

# Menu [3] — Start Codespace (idempotent).
# Usage: vl_cs_start [with-tunnel] [EXPLICIT_NAME]
# When EXPLICIT_NAME is passed (reconnect / retry), never overwrite it from selected_codespace.
vl_cs_start() {
  local mode="" explicit_name="" arg
  for arg in "$@"; do
    case "$arg" in
      with-tunnel) mode="with-tunnel" ;;
      plain) ;;
      *) explicit_name="$arg" ;;
    esac
  done
  if [[ -n "$explicit_name" ]]; then
    vl_require_live_auth || { vl_pause; return 1; }
    VL_TARGET="$explicit_name"
  else
    vl_cs_ensure_selected || return 1
  fi
  local name="$VL_TARGET"
  vl_spinner_start "Reading current state of '$name'"
  if ! vl_cs_get_live "$name"; then
    vl_spinner_stop ""
    vl_pause
    return 1
  fi
  vl_spinner_stop ""
  local state enc
  state="$(jq -r '.state // "Unknown"' <<< "$VL_LIVE_CS_JSON")"
  enc="$(vl_urlencode "$name")"

  if [[ "$state" == "Available" ]]; then
    if [[ "$mode" == "with-tunnel" ]]; then
      vl_cs_wait_tunnel_ready "$name"
      return $?
    fi
    vl_notify OK "'$name' is already running (Available)."
    vl_cs_refresh quiet || true
    return 0
  fi

  case "$state" in
    ShuttingDown|Stopping)
      vl_notify INFO "'$name' is still shutting down (${state}) — waiting for Shutdown before starting."
      vl_cs_poll_until "$name" "Shutdown" "$VL_STOP_TIMEOUT" || return $?
      vl_notify INFO "Requesting start for '$name' now that Shutdown completed..."
      if ! vl_api_request POST "/user/codespaces/$enc/start"; then
        vl_notify ERROR "Start after shutdown failed (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
        return 1
      fi
      ;;
    Starting|Provisioning|Queued|Created|Awaiting|Rebuilding)
      vl_notify INFO "'$name' is already transitioning (${state}) — waiting for Available."
      ;;
    *)
      vl_notify INFO "Requesting start for '$name' (current state: ${state})..."
      if ! vl_api_request POST "/user/codespaces/$enc/start"; then
        if [[ "$VL_ERR_KIND" == "network" || "$VL_ERR_KIND" == "conflict" ]]; then
          # Ambiguous network drop or transition conflict: check real state before failing.
          if vl_api_request GET "/user/codespaces/$enc"; then
            local after
            after="$(jq -r '.state // "Unknown"' "$VL_BODY_FILE")"
            if [[ "$after" == "Available" || "$after" == "Starting" || "$after" == "Provisioning" || "$after" == "Queued" ]]; then
              vl_notify WARN "Start response interrupted; GitHub reports state=${after}. Continuing to poll."
              vl_cs_poll_until "$name" "Available" "$VL_START_TIMEOUT"
              return $?
            fi
          fi
        fi
        vl_notify ERROR "Start failed (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
        return 1
      fi
      ;;
  esac

  if ! vl_cs_poll_until "$name" "Available" "$VL_START_TIMEOUT"; then
    return $?
  fi
  if [[ "$mode" == "with-tunnel" ]]; then
    vl_cs_wait_tunnel_ready "$name"
    return $?
  fi
  return 0
}

# Menu [4] — Stop Codespace (with explicit confirmation & actual result).
vl_cs_stop() {
  vl_cs_ensure_selected || return 1
  local name="$VL_TARGET"
  vl_spinner_start "Checking state & uncommitted work on '$name'"
  if ! vl_cs_get_live "$name"; then
    vl_spinner_stop ""
    vl_pause
    return 1
  fi
  vl_spinner_stop ""

  local state repo branch uncommitted unpushed enc
  state="$(jq -r '.state // "Unknown"' <<< "$VL_LIVE_CS_JSON")"
  if [[ "$state" == "Shutdown" ]]; then
    vl_notify OK "'$name' is already stopped (Shutdown)."
    vl_cs_refresh quiet || true
    return 0
  fi

  repo="$(jq -r '.repository.full_name // "unknown"' <<< "$VL_LIVE_CS_JSON")"
  branch="$(jq -r '.git_status.ref // "unknown"' <<< "$VL_LIVE_CS_JSON")"
  uncommitted="$(jq -r '.git_status.has_uncommitted_changes // false' <<< "$VL_LIVE_CS_JSON")"
  unpushed="$(jq -r '.git_status.has_unpushed_changes // false' <<< "$VL_LIVE_CS_JSON")"
  enc="$(vl_urlencode "$name")"

  vl_panel_begin "CONFIRM SHUTDOWN" "$state"
  vl_kv "TARGET" "$name"
  vl_kv "REPO" "$repo"
  vl_kv "BRANCH" "$branch"
  if [[ "$uncommitted" == "true" || "$unpushed" == "true" ]]; then
    vl_kv "GIT" "${C_WARN}uncommitted=${uncommitted} unpushed=${unpushed}${C_PANEL}"
  else
    vl_kv "GIT" "working tree clean (per GitHub metadata)"
  fi
  vl_panel_line "${C_MUTED}Stopping shuts down the VM but preserves its disk.${C_PANEL}"
  vl_panel_line "${C_MUTED}Deleting a Codespace destroys data; commit & push important work.${C_PANEL}"
  vl_panel_end

  if ! vl_confirm "Stop Codespace '$name'?" "yes"; then
    vl_notify INFO "Stop cancelled — '$name' remains ${state}."
    return 0
  fi

  if ! vl_api_request POST "/user/codespaces/$enc/stop"; then
    if [[ "$VL_ERR_KIND" == "network" || "$VL_ERR_KIND" == "conflict" ]]; then
      if vl_api_request GET "/user/codespaces/$enc"; then
        local after
        after="$(jq -r '.state // "Unknown"' "$VL_BODY_FILE")"
        if [[ "$after" == "Shutdown" ]]; then
          vl_notify OK "GitHub confirmed '$name' is Shutdown."
          vl_cs_refresh quiet || true
          return 0
        fi
      fi
    fi
    vl_notify ERROR "Stop failed (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
    return 1
  fi

  if vl_cs_poll_until "$name" "Shutdown" "$VL_STOP_TIMEOUT"; then
    if [[ "$(vl_state_get last_session_codespace "")" == "$name" ]]; then
      vl_state_merge '{"connection_status": "IDLE", "ssh_health": "STOPPED", "selected_tunnel_ready": false}' || true
    fi
    return 0
  fi
  return 1
}

# Menu [6] — List all Codespaces.
vl_cs_list_all() {
  vl_clear
  vl_render_brand
  printf '\n'
  local refreshed=0
  if [[ "$VL_AUTH_STATUS" != "none" && "$VL_AUTH_STATUS" != "invalid" && "$VL_AUTH_STATUS" != "limited" ]]; then
    vl_spinner_start "Fetching Codespaces inventory"
    vl_cs_refresh quiet && refreshed=1
    vl_spinner_stop ""
  fi

  local stale fetched count selected
  stale="$(vl_cache_meta_stale)"
  fetched="$(jq -r '.fetched_at // "never"' <<< "$VL_CACHE_META_JSON")"
  count="$(jq -r '.total_count // 0' <<< "$VL_CACHE_JSON")"
  selected="$(vl_state_get selected_codespace "")"

  local badge="LIVE ${fetched}"
  if [[ "$stale" == "true" || "$refreshed" == "0" ]]; then
    badge="STALE/CACHED ${fetched}"
  fi
  vl_panel_begin "DISCOVERED CODESPACES (${count})" "$(vl_truncate "$badge" 34)"
  if (( count == 0 )); then
    if [[ "$refreshed" == "0" && "$stale" == "true" ]]; then
      vl_panel_line "${C_CRIMSON}No live data: ${VL_API_MESSAGE:-not authenticated}${C_PANEL}"
    else
      vl_panel_line "${C_MUTED}No Codespaces exist on @${VL_USER_LOGIN:-this account}.${C_PANEL}"
      vl_panel_line "${C_MUTED}Use [5] Create Codespace to provision one.${C_PANEL}"
    fi
  else
    local i row marker line state_disp
    for (( i = 0; i < count; i++ )); do
      row="$(jq -c ".codespaces[$i]" <<< "$VL_CACHE_JSON")"
      local n st rp mach idle
      n="$(jq -r '.name' <<< "$row")"
      st="$(jq -r '.state' <<< "$row")"
      rp="$(jq -r '.repo' <<< "$row")"
      mach="$(jq -r '.machine_display // .machine // "default"' <<< "$row")"
      idle="$(jq -r 'if .idle_timeout_minutes then "\(.idle_timeout_minutes)m" else "-" end' <<< "$row")"
      marker="  "
      [[ "$n" == "$selected" ]] && marker="${C_CRIMSON}${G_PTR} ${C_PANEL}"
      printf -v state_disp '%b' "$(vl_state_badge "$st")"
      if (( VL_W >= 80 )); then
        line="${marker}${C_CRIMSON}[$(printf '%02d' "$(( i + 1 ))")]${C_PANEL} $(vl_pad_text "$n" 24) $(vl_pad_text "$state_disp" 16) $(vl_pad_text "$rp" 20) $(vl_pad_text "$mach" 14) ${idle}"
        vl_panel_line "$line"
      else
        vl_panel_line "${marker}${C_CRIMSON}[$(( i + 1 ))]${C_PANEL} ${C_BRIGHT}${n}${C_PANEL}"
        vl_panel_line "    ${state_disp} ${C_MUTED}${G_SEP}${C_PANEL} $(vl_truncate "$rp" $(( VL_W - 22 ))) ${C_MUTED}idle:${idle}${C_PANEL}"
      fi
    done
  fi
  vl_panel_end
  if [[ "$stale" == "true" && -n "$(jq -r '.last_error // ""' <<< "$VL_CACHE_META_JSON")" ]]; then
    printf '\n  %bOffline/cache note:%b %s\n' "$C_WARN" "$C_RESET" "$(jq -r '.last_error' <<< "$VL_CACHE_META_JSON")"
  fi
  vl_pause
}

# Menu [7] — View machine information.
vl_cs_info() {
  vl_cs_ensure_selected || return 1
  local name="$VL_TARGET"
  vl_spinner_start "Fetching live telemetry for '$name'"
  if ! vl_cs_get_live "$name"; then
    vl_spinner_stop ""
    vl_pause
    return 1
  fi
  vl_spinner_stop ""

  local j="$VL_LIVE_CS_JSON" st
  st="$(jq -r '.state // "Unknown"' <<< "$j")"
  vl_clear
  vl_render_brand
  printf '\n'
  vl_panel_begin "MACHINE TELEMETRY" "$(vl_truncate "$name" 36)"
  vl_kv "NAME" "$name"
  vl_kv "DISPLAY" "$(jq -r '.display_name // "-"' <<< "$j")"
  vl_kv "STATE" "$(vl_state_badge "$st")"
  vl_kv "OWNER" "$(jq -r '.owner.login // "-"' <<< "$j")"
  vl_kv "BILLABLE" "$(jq -r '.billable_owner.login // "-"' <<< "$j")"
  vl_kv "REPO" "$(jq -r '.repository.full_name // "-"' <<< "$j")"
  vl_kv "BRANCH" "$(jq -r '.git_status.ref // "-"' <<< "$j")"
  vl_kv "GIT SYNC" "ahead=$(jq -r '.git_status.ahead // 0' <<< "$j") behind=$(jq -r '.git_status.behind // 0' <<< "$j") dirty=$(jq -r '.git_status.has_uncommitted_changes // false' <<< "$j") unpushed=$(jq -r '.git_status.has_unpushed_changes // false' <<< "$j")"
  vl_panel_sep
  vl_kv "MACHINE" "$(jq -r '.machine.display_name // "-"' <<< "$j")"
  vl_kv "SKU" "$(jq -r '.machine.name // "-"' <<< "$j")"
  vl_kv "CPU / RAM" "$(jq -r '"\(.machine.cpus // 0) vCPU / \((((.machine.memory_in_bytes // 0) / 1073741824) | floor)) GiB"' <<< "$j")"
  vl_kv "STORAGE" "$(jq -r '"\((((.machine.storage_in_bytes // 0) / 1073741824) | floor)) GiB"' <<< "$j")"
  vl_kv "PREBUILD" "$(jq -r '.prebuild // "none"' <<< "$j")"
  vl_kv "LOCATION" "$(jq -r '.location // "-"' <<< "$j")"
  vl_panel_sep
  vl_kv "IDLE" "$(jq -r 'if .idle_timeout_minutes then "\(.idle_timeout_minutes) minutes" else "plan default" end' <<< "$j")"
  vl_kv "RETENTION" "$(jq -r 'if .retention_period_minutes then "\(.retention_period_minutes) min after shutdown" else "plan default" end' <<< "$j")"
  vl_kv "CREATED" "$(jq -r '.created_at // "-"' <<< "$j")"
  vl_kv "LAST USED" "$(jq -r '.last_used_at // "-"' <<< "$j")"
  vl_kv "DEVCONT" "$(jq -r '.devcontainer_path // "default"' <<< "$j")"
  vl_kv "PENDING" "$(jq -r '.pending_operation // false' <<< "$j")"
  if vl_tunnel_ready_from_json "$j"; then
    vl_kv "TUNNEL" "${C_OK}ready (credentials issued)${C_PANEL}"
  else
    vl_kv "TUNNEL" "${C_WARN}not issued via this endpoint${C_PANEL}"
  fi
  vl_kv "SSH PROBE" "$(vl_state_get ssh_health "UNTESTED") @ $(vl_state_get last_ssh_verified_at "never")"
  if jq -e '.last_known_stop_notice != null and .last_known_stop_notice != ""' <<< "$j" >/dev/null 2>&1; then
    vl_kv "NOTICE" "$(jq -r '.last_known_stop_notice' <<< "$j")"
  fi
  vl_panel_sep
  vl_kv "WEB URL" "$(jq -r '.web_url // "-"' <<< "$j")"
  vl_panel_line "${C_MUTED}Note: stopping preserves disk. Deleted Codespaces and unbacked-up${C_PANEL}"
  vl_panel_line "${C_MUTED}data cannot be recovered automatically by VOIDLINK.${C_PANEL}"
  vl_panel_end
  vl_pause
}

# Menu [5] — Create Codespace.
vl_cs_create() {
  vl_require_live_auth || { vl_pause; return 1; }
  vl_clear
  vl_render_brand
  printf '\n'
  vl_panel_begin "PROVISION NEW CODESPACE" "STEP 1: REPOSITORY"
  vl_panel_line "${C_MUTED}Select a repository accessible to your GitHub token.${C_PANEL}"
  vl_panel_line "${C_WARN}Codespaces consume plan quota and may incur charges on GitHub.${C_PANEL}"
  vl_panel_end
  printf '\n  [1] Choose from my recent repositories\n  [2] Enter owner/repo manually\n  [0] Cancel\n'
  local src="" repo="" repo_id="" default_branch=""
  vl_read_line "  ${C_CRIMSON}REPO SOURCE${C_RESET} ${G_PTR} " src || return 1
  case "${src//[$' \t\r']/}" in
    1)
      vl_spinner_start "Loading repositories accessible to this token"
      if ! vl_api_request GET "/user/repos?per_page=30&sort=pushed&affiliation=owner,collaborator,organization_member"; then
        vl_spinner_stop ERROR "Could not list repositories: $VL_API_MESSAGE"
        vl_pause
        return 1
      fi
      vl_spinner_stop ""
      local repos_json rcount
      repos_json="$(jq -c '[.[] | {full_name, private, language: (.language // "plain"), pushed_at}]' "$VL_BODY_FILE")"
      rcount="$(jq 'length' <<< "$repos_json")"
      if (( rcount == 0 )); then
        vl_notify WARN "No repositories returned (fine-grained PATs only list explicitly granted repos)."
        vl_read_line "  Enter owner/repo manually (blank cancels): " repo || return 1
      else
        vl_render_brand
        local ridx
        if ! vl_pick_from_json "$repos_json" \
          '.full_name + (if .private then " [private]" else " [public]" end) + "  (" + .language + ")"' \
          "SELECT REPOSITORY"; then
          vl_notify INFO "Creation cancelled."
          return 1
        fi
        ridx="$VL_PICK_INDEX"
        repo="$(jq -r ".[$(( ridx - 1 ))].full_name" <<< "$repos_json")"
      fi
      ;;
    2)
      vl_read_line "  Repository (owner/repo): " repo || return 1
      ;;
    *)
      vl_notify INFO "Creation cancelled."
      return 1
      ;;
  esac

  repo="${repo#"${repo%%[![:space:]]*}"}"
  repo="${repo%"${repo##*[![:space:]]}"}"
  repo="${repo%.git}"
  repo="${repo#https://github.com/}"
  local repo_re='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
  if [[ ! "$repo" =~ $repo_re ]]; then
    vl_notify ERROR "Invalid repository '${repo:0:40}'. Expected format: owner/repo"
    vl_pause
    return 1
  fi

  vl_spinner_start "Reading repository metadata for $repo"
  if ! vl_api_request GET "/repos/$repo"; then
    vl_spinner_stop ERROR "Cannot access '$repo': $VL_API_MESSAGE"
    vl_pause
    return 1
  fi
  vl_spinner_stop ""
  repo_id="$(jq -r '.id' "$VL_BODY_FILE")"
  default_branch="$(jq -r '.default_branch // "main"' "$VL_BODY_FILE")"
  vl_is_uint "$repo_id" || { vl_notify ERROR "GitHub did not return a numeric repository ID."; return 1; }

  # Duplicate prevention: discover existing Codespaces for this repository first so
  # users reconnect to an existing VM instead of silently provisioning duplicates.
  if vl_cs_refresh quiet; then
    local dup_count dup_action=""
    dup_count="$(jq --arg r "$repo" '[.codespaces[] | select(.repo == $r)] | length' <<< "$VL_CACHE_JSON")"
    if (( dup_count > 0 )); then
      vl_panel_begin "EXISTING CODESPACES" "$dup_count FOUND"
      vl_panel_line "${C_MUTED}REPO${C_PANEL} ${C_BRIGHT}$(vl_truncate "$repo" $(( VL_W - 10 )))${C_PANEL}"
      local drow dn dst dbr
      while IFS= read -r drow; do
        dn="$(jq -r '.name' <<< "$drow")"
        dst="$(jq -r '.state' <<< "$drow")"
        dbr="$(jq -r '.branch // "-"' <<< "$drow")"
        vl_panel_line "  ${C_CRIMSON}${G_PTR}${C_PANEL} ${dn}  $(vl_state_badge "$dst")  ${C_MUTED}[${dbr}]${C_PANEL}"
      done < <(jq -c --arg r "$repo" '.codespaces[] | select(.repo == $r)' <<< "$VL_CACHE_JSON")
      vl_panel_line "${C_WARN}Reusing an existing Codespace preserves its disk & avoids extra quota.${C_PANEL}"
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Select & reuse an existing Codespace (recommended)"
      vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Continue provisioning a separate Codespace"
      vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Cancel"
      vl_panel_end
      vl_read_line "  ${C_CRIMSON}DUPLICATE CHECK${C_RESET} ${G_PTR} " dup_action "1" || return 1
      case "${dup_action//[$' \t\r']/}" in
        1) vl_cs_select; return $? ;;
        2) ;;
        *) vl_notify INFO "Creation cancelled — existing Codespaces left untouched."; return 0 ;;
      esac
    fi
  fi

  # Step 2: Machine catalog (optional when API denies or repo has none).
  local machines_json="[]" machine="" mcount=0
  vl_spinner_start "Querying available machine SKUs for $repo"
  if vl_api_request GET "/repos/$repo/codespaces/machines"; then
    machines_json="$(jq -c '[.machines // [] | .[] | {name, display_name, cpus, mem_gb: ((.memory_in_bytes // 0)/1073741824|floor), storage_gb: ((.storage_in_bytes // 0)/1073741824|floor)}] | sort_by(.cpus, .mem_gb)' "$VL_BODY_FILE")"
    mcount="$(jq 'length' <<< "$machines_json")"
  fi
  vl_spinner_stop ""

  if (( mcount > 0 )); then
    printf '\n'
    local arr_with_default midx
    arr_with_default="$(jq -c '[{name:"", display_name:"GitHub default machine", cpus:0, mem_gb:0, storage_gb:0}] + .' <<< "$machines_json")"
    if vl_pick_from_json "$arr_with_default" \
      'if .name == "" then .display_name else .name + " — " + (.cpus|tostring) + " vCPU / " + (.mem_gb|tostring) + " GiB RAM / " + (.storage_gb|tostring) + " GiB disk" end' \
      "STEP 2: MACHINE SKU"; then
      midx="$VL_PICK_INDEX"
      if (( midx > 1 )); then
        machine="$(jq -r ".[$(( midx - 1 ))].name" <<< "$arr_with_default")"
      else
        # Default to smallest available SKU (predictable 2-core billing) if present.
        machine="$(jq -r '.[0].name // ""' <<< "$machines_json")"
      fi
    else
      vl_notify INFO "Creation cancelled."
      return 1
    fi
  else
    vl_notify INFO "Machine catalog unavailable for this repo/plan; GitHub will assign the default machine."
  fi

  # Step 3: Branch, idle timeout, optional devcontainer & location.
  local ref="" idle="" devcont="" location=""
  vl_read_line "  Branch / ref: " ref "$default_branch" || return 1
  local ref_re='^[A-Za-z0-9._/-]+$'
  if [[ ! "$ref" =~ $ref_re ]]; then
    vl_notify ERROR "Invalid branch/ref '${ref:0:32}'."
    vl_pause
    return 1
  fi

  vl_read_line "  Idle timeout in minutes (5-240): " idle "${VOIDLINK_DEFAULT_IDLE_MINUTES:-15}" || return 1
  if ! vl_is_uint "$idle"; then
    vl_notify ERROR "Idle timeout must be an integer number of minutes."
    vl_pause
    return 1
  fi
  idle="$(( 10#$idle ))"
  if (( idle < 5 || idle > 240 )); then
    vl_notify ERROR "Idle timeout '$idle' is outside GitHub's supported 5-240 minute range."
    vl_pause
    return 1
  fi

  vl_read_line "  Devcontainer path (blank = default): " devcont "" || return 1
  if [[ -n "$devcont" && ! "$devcont" =~ $ref_re ]]; then
    vl_notify ERROR "Invalid devcontainer path."
    vl_pause
    return 1
  fi
  vl_read_line "  Location e.g. WestUs2/EuropeWest/SoutheastAsia (blank = auto): " location "" || return 1
  if [[ -n "$location" && ! "$location" =~ ^[A-Za-z0-9]+$ ]]; then
    vl_notify ERROR "Invalid location code."
    vl_pause
    return 1
  fi

  # Pre-flight devcontainer check: warn if custom image/Dockerfile lacks sshd so
  # `gh codespace ssh` does not fail immediately after creation.
  if [[ -z "$devcont" ]]; then
    local dc_probe="" dc_candidate dc_enc dc_status="default (universal image includes sshd)"
    for dc_candidate in .devcontainer/devcontainer.json .devcontainer.json devcontainer.json; do
      dc_enc="$(vl_urlencode "$dc_candidate")"
      if vl_api_request GET "/repos/$repo/contents/$dc_enc?ref=$(vl_urlencode "$ref")" >/dev/null 2>&1; then
        if [[ "$(jq -r '.encoding // ""' "$VL_BODY_FILE")" == "base64" ]]; then
          dc_probe="$(jq -r '.content // ""' "$VL_BODY_FILE" | tr -d '\n' | base64 -d 2>/dev/null || true)"
          devcont="$dc_candidate"
          break
        fi
      fi
    done
    if [[ -n "$dc_probe" ]] && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$dc_probe"; then
      if jq -e '(.features // {}) | to_entries | any(.key | test("devcontainers/features/sshd"))' >/dev/null 2>&1 <<< "$dc_probe"; then
        dc_status="sshd feature present"
      elif jq -e '(.image // "" | test("mcr\.microsoft\.com/(devcontainers|vscode-devcontainers)/"))' >/dev/null 2>&1 <<< "$dc_probe"; then
        dc_status="official devcontainers image (includes sshd)"
      else
        dc_status="CUSTOM image/Dockerfile WITHOUT sshd feature"
        vl_panel_begin "SSH SERVER WARNING" "$devcont"
        vl_panel_line "${C_WARN}This devcontainer does not declare ghcr.io/devcontainers/features/sshd:1.${C_PANEL}"
        vl_panel_line "${C_MUTED}Custom minimal images often fail: 'failed to start SSH server'.${C_PANEL}"
        vl_panel_end
        if vl_confirm "Commit the devcontainer sshd:1 + ensure-sshd.sh fix to $repo before creating?" "yes"; then
          vl_ssh_commit_devcontainer_fix "$repo" "$devcont" || true
          vl_pause
        fi
      fi
    fi
    vl_notify INFO "Devcontainer SSH pre-check: $dc_status"
  fi

  vl_panel_begin "CONFIRM PROVISIONING" "BILLING / QUOTA NOTICE"
  vl_kv "REPO" "$repo (id $repo_id)"
  vl_kv "REF" "$ref"
  vl_kv "MACHINE" "${machine:-GitHub default}"
  vl_kv "IDLE" "${idle} minutes"
  vl_kv "DEVCONT" "${devcont:-default}"
  vl_kv "LOCATION" "${location:-automatic}"
  vl_panel_line "${C_WARN}Provisioning may consume paid quota once free allowance is exhausted.${C_PANEL}"
  vl_panel_end

  # Double gate: typed CREATE is always required unless explicitly allowed for CI.
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" && "${VOIDLINK_ALLOW_PAID_CREATE:-0}" != "1" ]]; then
    vl_notify ERROR "Refusing unattended Codespace creation without VOIDLINK_ALLOW_PAID_CREATE=1."
    return 1
  fi
  if ! vl_confirm "Create this Codespace on GitHub?" "CREATE"; then
    vl_notify INFO "Creation cancelled — nothing was provisioned."
    return 0
  fi

  local payload
  payload="$(jq -nc \
    --argjson repo_id "$repo_id" \
    --arg ref "$ref" \
    --arg machine "$machine" \
    --argjson idle "$idle" \
    --arg devcont "$devcont" \
    --arg location "$location" \
    '{repository_id: $repo_id, ref: $ref, idle_timeout_minutes: $idle}
     + (if $machine != "" then {machine: $machine} else {} end)
     + (if $devcont != "" then {devcontainer_path: $devcont} else {} end)
     + (if $location != "" then {location: $location} else {} end)')"

  vl_spinner_start "Submitting provisioning request to GitHub"
  if ! vl_api_request POST "/user/codespaces" "$payload"; then
    vl_spinner_stop ERROR "Provisioning failed (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
    vl_pause
    return 1
  fi
  vl_spinner_stop ""

  local new_name new_state
  new_name="$(jq -r '.name // ""' "$VL_BODY_FILE")"
  new_state="$(jq -r '.state // "Created"' "$VL_BODY_FILE")"
  if [[ -z "$new_name" ]]; then
    vl_notify ERROR "GitHub accepted the request but returned no Codespace name. Run [6] List all Codespaces."
    vl_pause
    return 1
  fi

  vl_state_set_str selected_codespace "$new_name" || true
  vl_state_set_str selected_repo "$repo" || true
  VL_TARGET="$new_name"
  vl_notify OK "GitHub accepted creation: $new_name (initial state: $new_state). Auto-selected as target."
  vl_cs_refresh quiet || true

  if [[ "$new_state" != "Available" ]]; then
    if ! vl_cs_poll_until "$new_name" "Available" "$VL_CREATE_TIMEOUT"; then
      vl_notify WARN "'$new_name' is created and selected, but not yet Available. Check [7] Machine info shortly."
      vl_pause
      return 1
    fi
  fi
  if vl_cs_wait_tunnel_ready "$new_name"; then
    vl_notify OK "'$new_name' is Available, tunnel-ready, and selected. Container postStart (sshd) may still be finishing."
  else
    vl_notify WARN "'$new_name' is Available and selected, but tunnel credentials are still provisioning. Use [1] Connect shortly."
  fi
  return 0
}

# ---- Connect / Terminal / Reconnect orchestration (transport in lib/ssh.sh) ----

# Ensures target is running AND tunnel endpoint is ready (never creates duplicates).
vl_cs_ensure_ready_for_ssh() {
  local name="$1"
  vl_spinner_start "Checking live state of '$name'"
  local rc=0
  vl_cs_get_live "$name" || rc=$?
  vl_spinner_stop ""
  if (( rc != 0 )); then
    return 1
  fi
  local st
  st="$(jq -r '.state // "Unknown"' <<< "$VL_LIVE_CS_JSON")"
  if [[ "$st" != "Available" ]]; then
    vl_notify INFO "Target '$name' is ${st}. Starting existing Codespace (no duplicate will be created)..."
    vl_cs_start plain "$name" || return 1
  fi
  # Tunnel credential gating + live sshd probe are performed once by vl_ssh_preflight.
  return 0
}

# Menu [1] — Connect to Codespace (start if stopped -> tunnel gate -> verified SSH probe -> full TTY).
vl_cs_connect() {
  vl_cs_ensure_selected || return 1
  local name="$VL_TARGET" rc=0
  if ! vl_cs_ensure_ready_for_ssh "$name"; then
    vl_notify ERROR "Cannot connect: '$name' is not ready for SSH."
    vl_pause
    return 1
  fi
  vl_ssh_with_retry "$name" interactive "${VOIDLINK_SSH_RETRIES:-3}" || rc=$?
  vl_pause
  return "$rc"
}

# Menu [8] — Remote terminal & operations hub.
# [1]/[2] keep their original positions for muscle memory & automation compatibility.
vl_cs_terminal() {
  vl_cs_ensure_selected || return 1
  local name="$VL_TARGET"
  while true; do
    vl_panel_begin "REMOTE TERMINAL & OPS" "$(vl_truncate "$name" 38)"
    vl_kv "LINK" "$(vl_state_get connection_status "IDLE")"
    vl_kv "SSH" "$(vl_state_get ssh_health "UNTESTED")"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Interactive remote shell (verified preflight, full -tt TTY)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Run a single remote command"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[3]${C_PANEL} Remote identity check (whoami / hostname / pwd / uname / ls)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[4]${C_PANEL} Persistence & Git sync (status / commit+push / ff-pull)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[5]${C_PANEL} File transfer (upload / download via gh codespace cp)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[6]${C_PANEL} SSH diagnostics & container sshd repair"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[7]${C_PANEL} Clear local link state (does NOT stop remote VM)"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back to dashboard"
    vl_panel_end
    local choice="" cmd="" rc=0 rc_color=""
    vl_read_line "  ${C_CRIMSON}TERMINAL${C_RESET} ${G_PTR} " choice || return 0
    case "${choice//[$' \t\r']/}" in
      1)
        if vl_cs_ensure_ready_for_ssh "$name"; then
          vl_ssh_with_retry "$name" interactive "${VOIDLINK_SSH_RETRIES:-2}" || true
        fi
        vl_pause
        return 0
        ;;
      2)
        vl_read_line "  ${C_EMBER}REMOTE CMD${C_RESET} ${G_PTR} " cmd || return 0
        if [[ -z "${cmd//[$' \t']/}" ]]; then
          vl_notify WARN "Empty command — nothing executed."
          continue
        fi
        if (( ${#cmd} > 4096 )); then
          vl_notify ERROR "Command too long (${#cmd} > 4096 chars)."
          continue
        fi
        if vl_cs_ensure_ready_for_ssh "$name" && vl_ssh_preflight "$name"; then
          rc=0
          vl_ssh_exec_raw "$name" command "$cmd" || rc=$?
          rc_color="$C_OK"
          (( rc != 0 )) && rc_color="$C_CRIMSON"
          printf '  %bRemote command exit code:%b %b%d%b\n' "$C_MUTED" "$C_RESET" "$rc_color" "$rc" "$C_RESET"
        else
          rc=1
        fi
        vl_pause
        return "$rc"
        ;;
      3)
        if vl_cs_ensure_ready_for_ssh "$name"; then
          vl_remote_identity_check "$name" || true
        fi
        vl_pause
        return 0
        ;;
      4)
        if vl_cs_ensure_ready_for_ssh "$name"; then
          vl_remote_git_sync "$name" || true
        fi
        return 0
        ;;
      5)
        if vl_cs_ensure_ready_for_ssh "$name"; then
          vl_remote_file_transfer "$name" || true
        fi
        return 0
        ;;
      6)
        vl_ssh_diagnostics_menu "$name"
        return 0
        ;;
      7)
        vl_ssh_disconnect_local
        vl_pause
        return 0
        ;;
      0|"") return 0 ;;
      *)
        vl_notify WARN "Invalid terminal option '${choice:0:16}'. Choose 0-7."
        sleep 1
        ;;
    esac
  done
}

# Menu [9] — Reconnect to existing Codespace (last session preferred; never provisions a duplicate).
vl_cs_reconnect() {
  vl_require_live_auth || { vl_pause; return 1; }
  local last name
  last="$(vl_state_get last_session_codespace "")"
  name="${last:-$(vl_state_get selected_codespace "")}"
  if [[ -z "$name" ]]; then
    vl_notify INFO "No previous session or selected target — choose an existing Codespace first."
    vl_cs_select || return 1
    name="$(vl_state_get selected_codespace "")"
  fi
  [[ -n "$name" ]] || return 1
  VL_TARGET="$name"

  local last_exit last_at
  last_exit="$(vl_state_get last_session_exit "none")"
  last_at="$(vl_state_get last_session_at "never")"
  vl_state_set_str connection_status "RECONNECTING" || true
  vl_notify INFO "Reconnecting to existing '$name' (last session: ${last_at}, exit: ${last_exit})."

  if ! vl_cs_ensure_ready_for_ssh "$name"; then
    vl_notify ERROR "Reconnect aborted: '$name' could not reach tunnel-ready state."
    vl_pause
    return 1
  fi
  local rc=0
  vl_ssh_with_retry "$name" interactive "${VOIDLINK_SSH_RETRIES:-3}" || rc=$?
  vl_pause
  return "$rc"
}
