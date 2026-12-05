# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — OpenHands Cloud sandbox lifecycle & discovery (v1 primary, v0 fallback).
# session_api_key is captured into VL_SESSION_KEY (RAM only) and NEVER written to disk.
[[ -n "${_VOIDLINK_CLOUD_LOADED:-}" ]] && return 0
_VOIDLINK_CLOUD_LOADED=1

VL_SANDBOX_SPEC=""
VL_SANDBOX_CREATED_AT=""
VL_CONVERSATION_TITLE=""
VL_CLOUD_START_PHASE=""
VL_CLOUD_LAST_DETAIL=""

readonly VL_TITLE_PREFIX="VOIDLINK Computer"
readonly VL_AGENT_PORT_DEFAULT="18773"

# Parse exposed_urls JSON array -> sets VL_RUNTIME_URL, VL_WORKER_URL, VL_WORKER_PORT.
vl_cloud_parse_urls() {
  local urls_json="${1:-[]}" preferred_port="${2:-${VOIDLINK_WORKER_PORT:-}}"
  VL_RUNTIME_URL="$(jq -r '[.[]? | select(.name == "AGENT_SERVER") | .url][0] // ""' <<< "$urls_json" | sed 's:/*$::')"
  VL_WORKER_URL=""
  VL_WORKER_PORT=""

  # OpenHands' WORKER_<n> name is a label, not a safe source of the
  # in-sandbox listen port. Always prefer the explicit exposed_urls.port.
  # Some runtimes return a generic label such as WORKER_1 while the actual
  # worker ingress maps to a high, non-privileged container port. Treating
  # that suffix as the bind port makes vl_agent try to listen on TCP/1.
  local line name url port p suffix fallback
  fallback="$preferred_port"
  if [[ ! "$fallback" =~ ^[0-9]{1,5}$ ]] || (( 10#$fallback < 1024 || 10#$fallback > 65535 )); then
    fallback="$VL_AGENT_PORT_DEFAULT"
  fi

  while IFS=

# Load v1 CloudSandboxInfo JSON object into globals.
vl_cloud_load_sandbox_json() {
  local obj="$1" urls
  VL_SANDBOX_ID="$(jq -r '.id // ""' <<< "$obj")"
  VL_SANDBOX_STATUS="$(jq -r '.status // "UNKNOWN"' <<< "$obj")"
  VL_SANDBOX_SPEC="$(jq -r '.sandbox_spec_id // ""' <<< "$obj")"
  VL_SANDBOX_CREATED_AT="$(jq -r '.created_at // ""' <<< "$obj")"
  local sk
  sk="$(jq -r '.session_api_key // ""' <<< "$obj")"
  [[ -z "$sk" || "$sk" == "null" ]] || VL_SESSION_KEY="$sk"
  urls="$(jq -c '.exposed_urls // []' <<< "$obj")"
  vl_cloud_parse_urls "$urls" "${VOIDLINK_WORKER_PORT:-$VL_AGENT_PORT_DEFAULT}"
}

# GET /api/v1/sandboxes?id=<id> -> loads sandbox on stdout as JSON.
vl_cloud_get_sandbox() {
  local sid="$1" enc body first
  [[ -n "$sid" ]] || return 94
  enc="$(vl_urlencode "$sid")"
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/sandboxes?id=${enc}" 20)" || return $?
  first="$(jq -c 'if type == "array" then (.[0] // null) elif type == "object" then (.items[0] // .) else null end' <<< "$body")"
  if [[ -z "$first" || "$first" == "null" ]]; then
    return 94
  fi
  printf '%s' "$first"
}

# GET /api/v1/app-conversations?ids=<id>
vl_cloud_get_conversation() {
  local cid="$1" enc body first
  [[ -n "$cid" ]] || return 94
  enc="$(vl_urlencode "$cid")"
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations?ids=${enc}" 20)" || return $?
  first="$(jq -c 'if type == "array" then (.[0] // null) else (.items[0] // .) end' <<< "$body")"
  if [[ -z "$first" || "$first" == "null" ]]; then
    return 94
  fi
  printf '%s' "$first"
}

# Sync known sandbox + conversation from Cloud; does NOT auto-start.
# Returns: 0 loaded, 94 no sandbox exists on Cloud, other = HTTP error.
vl_cloud_inspect() {
  local sid="${1:-${VL_SANDBOX_ID:-$(vl_state_get sandbox_id "")}}"
  local cid="${2:-${VL_CONVERSATION_ID:-$(vl_state_get conversation_id "")}}"
  local sbx="" conv="" rc=0

  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_inspect
    return $?
  fi

  if [[ -n "$sid" ]]; then
    sbx="$(vl_cloud_get_sandbox "$sid")" || rc=$?
    (( rc == 0 || rc == 94 )) || vl_http_load_last_status
    if (( rc == 0 )) && [[ -n "$sbx" ]]; then
      vl_cloud_load_sandbox_json "$sbx"
    elif (( rc == 94 )); then
      VL_SANDBOX_STATUS="MISSING"
      sbx=""
    else
      return "$rc"
    fi
  fi

  if [[ -z "$sbx" && -n "$cid" ]]; then
    rc=0
    conv="$(vl_cloud_get_conversation "$cid")" || rc=$?
    (( rc == 0 || rc == 94 )) || vl_http_load_last_status
    if (( rc == 0 )) && [[ -n "$conv" ]]; then
      local csid cstatus ckey
      csid="$(jq -r '.sandbox_id // ""' <<< "$conv")"
      cstatus="$(jq -r '.sandbox_status // ""' <<< "$conv")"
      ckey="$(jq -r '.session_api_key // ""' <<< "$conv")"
      VL_CONVERSATION_ID="$(jq -r '.id // ""' <<< "$conv")"
      VL_CONVERSATION_TITLE="$(jq -r '.title // ""' <<< "$conv")"
      [[ -z "$ckey" || "$ckey" == "null" ]] || VL_SESSION_KEY="$ckey"
      if [[ -n "$csid" && "$csid" != "$sid" ]]; then
        sid="$csid"
        sbx="$(vl_cloud_get_sandbox "$sid" 2>/dev/null || true)"
        if [[ -n "$sbx" ]]; then
          vl_cloud_load_sandbox_json "$sbx"
        else
          VL_SANDBOX_ID="$csid"
          [[ -z "$cstatus" || "$cstatus" == "null" ]] || VL_SANDBOX_STATUS="$cstatus"
        fi
      elif [[ -z "$VL_SANDBOX_ID" && -n "$cstatus" && "$cstatus" != "null" ]]; then
        VL_SANDBOX_STATUS="$cstatus"
      fi
    elif (( rc != 94 )); then
      return "$rc"
    fi
  fi

  if [[ -z "${VL_SANDBOX_ID:-}" && -z "${VL_CONVERSATION_ID:-}" ]]; then
    if vl_cloud_discover_saved_computer; then
      return 0
    fi
    VL_SANDBOX_STATUS="NONE"
    return 94
  fi

  if [[ -n "${VL_SANDBOX_ID:-}" && "$VL_SANDBOX_STATUS" == "MISSING" ]]; then
    return 94
  fi
  return 0
}

# Find an existing VOIDLINK computer conversation on this OpenHands account so
# reinstalling Termux (or clearing state) re-attaches to the same sandbox instead of leaking VMs.
vl_cloud_discover_saved_computer() {
  local page="" next="" found="" limit=0
  while (( limit < 3 )); do
    limit=$(( limit + 1 ))
    local q="limit=50&sort_order=UPDATED_AT_DESC"
    [[ -z "$next" ]] || q+="&page_id=$(vl_urlencode "$next")"
    page="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations/search?${q}" 25)" || return 1
    found="$(jq -r --arg pfx "$VL_TITLE_PREFIX" '
      [(.items // [])[]
        | select((.title // "") | startswith($pfx))
        | select((.sandbox_id // "") != "")
        | select((.sandbox_status // "") as $s | ($s != "ERROR" and $s != "MISSING" and $s != "DELETED"))
      ][0]
      | if . == null then empty else [.id, .sandbox_id, (.sandbox_status // "")] | @tsv end
    ' <<< "$page")"
    if [[ -n "$found" ]]; then
      local cid sid st
      IFS=$'\t' read -r cid sid st <<< "$found"
      VL_CONVERSATION_ID="$cid"
      VL_SANDBOX_ID="$sid"
      VL_SANDBOX_STATUS="${st:-UNKNOWN}"
      vl_state_merge "$(jq -nc --arg s "$sid" --arg c "$cid" '{sandbox_id:$s, conversation_id:$c}')" || true
      local sbx
      sbx="$(vl_cloud_get_sandbox "$sid" 2>/dev/null || true)"
      [[ -z "$sbx" ]] || vl_cloud_load_sandbox_json "$sbx"
      vl_log INFO "Re-discovered existing VOIDLINK sandbox $sid (status=${VL_SANDBOX_STATUS})"
      return 0
    fi
    next="$(jq -r '.next_page_id // ""' <<< "$page")"
    [[ -n "$next" && "$next" != "null" ]] || break
  done
  return 1
}

# Start (or attach) a headless v1 conversation bound to optional sandbox_id.
# initial_message is null: NO LLM tokens are burned by connecting from Termux.
vl_cloud_start_task() {
  local sid="${1:-}" cid="${2:-}" spec="${3:-${VOIDLINK_SANDBOX_SPEC:-}}"
  local req
  req="$(jq -nc \
    --arg title "${VL_TITLE_PREFIX} · v${VOIDLINK_VERSION}" \
    --arg sid "$sid" --arg cid "$cid" --arg spec "$spec" \
    '{
      initial_message: null,
      title: $title,
      trigger: "gui",
      agent_type: "default",
      selected_repository: null,
      selected_branch: null,
      git_provider: null
    }
    + (if $sid != "" then {sandbox_id: $sid} else {} end)
    + (if $cid != "" then {conversation_id: $cid} else {} end)
    + (if $spec != "" and $sid == "" then {sandbox_spec_id: $spec} else {} end)')"

  local task
  task="$(vl_cloud_post "$VOIDLINK_API_BASE/api/v1/app-conversations" "$req" 45 0)" || return $?
  if ! jq -e 'type == "object" and (.id != null)' <<< "$task" >/dev/null 2>&1; then
    VL_LAST_HTTP_KIND="bad_response"
    VL_LAST_HTTP_ERROR="Unexpected app-conversations start response"
    return 1
  fi
  printf '%s' "$task"
}

# Poll GET /api/v1/app-conversations/start-tasks?ids=<task_id> until READY or ERROR.
# Uses upstream cadence: 1s for first 10s, then 3s; overall timeout configurable.
vl_cloud_poll_start_task() {
  local task_json="$1" timeout="${2:-${VOIDLINK_START_TIMEOUT:-420}}"
  local tid status cid detail="" agent_url="" started now delay elapsed=0 iter=0
  tid="$(jq -r '.id // ""' <<< "$task_json")"
  status="$(jq -r '.status // ""' <<< "$task_json")"
  cid="$(jq -r '.app_conversation_id // ""' <<< "$task_json")"
  detail="$(jq -r '.detail // ""' <<< "$task_json")"
  started="$(vl_now)"

  while true; do
    VL_CLOUD_START_PHASE="$status"
    VL_CLOUD_LAST_DETAIL="$detail"
    if [[ -n "$cid" && "$cid" != "null" ]]; then
      VL_CONVERSATION_ID="$cid"
      vl_state_set_str conversation_id "$cid" || true
    fi
    case "$status" in
      READY)
        return 0
        ;;
      ERROR|FAILED|CANCELLED)
        VL_LAST_HTTP_KIND="start_failed"
        VL_LAST_HTTP_ERROR="OpenHands start task failed ($status): ${detail:-no detail}"
        vl_log ERROR "$VL_LAST_HTTP_ERROR"
        return 1
        ;;
    esac
    now="$(vl_now)"
    elapsed=$(( now - started ))
    if (( elapsed >= timeout )); then
      VL_LAST_HTTP_KIND="timeout"
      VL_LAST_HTTP_ERROR="Timed out after ${elapsed}s waiting for OpenHands start task (phase=${status:-WORKING})"
      return 98
    fi
    if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
      vl_spinner_update "Provisioning OpenHands computer (${status:-WORKING}, $(vl_fmt_duration "$elapsed"))"
    fi
    if (( elapsed < 10 )); then delay=1; else delay=3; fi
    sleep "$delay"
    iter=$(( iter + 1 ))
    local enc resp
    enc="$(vl_urlencode "$tid")"
    resp="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations/start-tasks?ids=${enc}" 20 2)" || {
      if (( elapsed + 10 >= timeout )); then return 1; fi
      continue
    }
    local row
    row="$(jq -c 'if type == "array" then (.[0] // {}) else . end' <<< "$resp")"
    status="$(jq -r '.status // ""' <<< "$row")"
    local new_cid new_detail new_sid
    new_cid="$(jq -r '.app_conversation_id // ""' <<< "$row")"
    new_detail="$(jq -r '.detail // ""' <<< "$row")"
    new_sid="$(jq -r '.request.sandbox_id // .sandbox_id // ""' <<< "$row")"
    agent_url="$(jq -r '.agent_server_url // ""' <<< "$row")"
    [[ -z "$new_cid" || "$new_cid" == "null" ]] || cid="$new_cid"
    [[ -z "$new_detail" || "$new_detail" == "null" ]] || detail="$new_detail"
    if [[ -z "${VL_SANDBOX_ID:-}" && -n "$new_sid" && "$new_sid" != "null" ]]; then
      VL_SANDBOX_ID="$new_sid"
      vl_state_set_str sandbox_id "$new_sid" || true
    fi
    [[ -z "$agent_url" || "$agent_url" == "null" ]] || VL_RUNTIME_URL="${agent_url%/}"
  done
}

# Wait until sandbox is RUNNING with exposed_urls + session_api_key populated.
vl_cloud_wait_sandbox_running() {
  local sid="$1" timeout="${2:-${VOIDLINK_START_TIMEOUT:-420}}" started now sbx st
  started="$(vl_now)"
  while true; do
    sbx="$(vl_cloud_get_sandbox "$sid")" || {
      now="$(vl_now)"
      if (( now - started >= timeout )); then return 1; fi
      sleep 3
      continue
    }
    vl_cloud_load_sandbox_json "$sbx"
    st="$VL_SANDBOX_STATUS"
    if [[ "$st" == "RUNNING" && -n "${VL_SESSION_KEY:-}" && -n "${VL_RUNTIME_URL:-}" ]]; then
      return 0
    fi
    if [[ "$st" == "ERROR" || "$st" == "MISSING" ]]; then
      VL_LAST_HTTP_KIND="sandbox_${st,,}"
      VL_LAST_HTTP_ERROR="Sandbox $sid entered status $st"
      return 1
    fi
    if [[ "$st" == "PAUSED" ]]; then
      vl_cloud_resume_raw "$sid" >/dev/null 2>&1 || true
    fi
    now="$(vl_now)"
    if (( now - started >= timeout )); then
      VL_LAST_HTTP_KIND="timeout"
      VL_LAST_HTTP_ERROR="Sandbox $sid still $st after $(( now - started ))s"
      return 98
    fi
    if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
      vl_spinner_update "Waiting for OpenHands sandbox ($st, $(vl_fmt_duration $(( now - started ))))"
    fi
    sleep 3
  done
}

vl_cloud_pause_raw() {
  local sid="$1"
  vl_cloud_post "$VOIDLINK_API_BASE/api/v1/sandboxes/$(vl_urlencode "$sid")/pause" '{}' 30 0 >/dev/null
}

vl_cloud_resume_raw() {
  local sid="$1"
  vl_cloud_post "$VOIDLINK_API_BASE/api/v1/sandboxes/$(vl_urlencode "$sid")/resume" '{}' 30 0 >/dev/null
}

# Ensure the user's OpenHands sandbox computer exists and is RUNNING.
# Sets VL_SANDBOX_ID, VL_CONVERSATION_ID, VL_RUNTIME_URL, VL_WORKER_URL, VL_SESSION_KEY (RAM).
# Does NOT touch bridge/PTY; callers must still run a real remote probe before CONNECTED.
vl_cloud_ensure_running() {
  local allow_replacement="${1:-1}" force_new="${2:-0}"
  local rc=0 rotated=0 prev_sbx=""

  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_ensure_running "$allow_replacement" "$force_new"
    return $?
  fi

  if (( force_new == 0 )); then
    rc=0
    vl_cloud_inspect || rc=$?
    case "$rc" in
      0)
        case "$VL_SANDBOX_STATUS" in
          RUNNING)
            if [[ -z "${VL_RUNTIME_URL:-}" || -z "${VL_SESSION_KEY:-}" ]]; then
              vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 60 || return $?
            fi
            ;;
          PAUSED)
            VL_SANDBOX_STATUS="STARTING"
            vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" '{recovery_status:"RESUMING", last_resume_at:$t}')" || true
            if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
              vl_spinner_update "Resuming paused OpenHands sandbox ${VL_SANDBOX_ID:0:12}"
            fi
            vl_cloud_resume_raw "$VL_SANDBOX_ID" || return $?
            vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 180 || return $?
            ;;
          STARTING)
            vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 300 || return $?
            ;;
          ERROR|MISSING)
            if (( allow_replacement )); then
              prev_sbx="$VL_SANDBOX_ID"
              rotated=1
            else
              VL_LAST_HTTP_KIND="sandbox_${VL_SANDBOX_STATUS,,}"
              VL_LAST_HTTP_ERROR="Sandbox $VL_SANDBOX_ID is ${VL_SANDBOX_STATUS}; replacement disabled"
              return 1
            fi
            ;;
          *)
            if [[ -n "${VL_SANDBOX_ID:-}" ]]; then
              if ! vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 120; then
                (( allow_replacement )) || return 1
                prev_sbx="$VL_SANDBOX_ID"
                rotated=1
              fi
            fi
            ;;
        esac
        ;;
      94)
        if (( ! allow_replacement )) && [[ -n "${VL_SANDBOX_ID:-}" ]]; then
          VL_LAST_HTTP_KIND="sandbox_missing"
          VL_LAST_HTTP_ERROR="Sandbox $VL_SANDBOX_ID no longer exists; replacement disabled"
          return 94
        fi
        rotated=1
        [[ -z "${VL_SANDBOX_ID:-}" ]] || prev_sbx="$VL_SANDBOX_ID"
        ;;
      *)
        return "$rc"
        ;;
    esac
  else
    prev_sbx="${VL_SANDBOX_ID:-}"
    rotated=1
  fi

  if (( rotated )); then
    if [[ -n "$prev_sbx" ]]; then
      vl_state_merge "$(jq -nc --arg p "$prev_sbx" --arg t "$(vl_iso8601)" \
        '{previous_sandbox_id:$p, rotated_at:$t, recovery_status:"PROVISIONING_REPLACEMENT"}')" || true
      vl_log WARN "Provisioning replacement OpenHands sandbox (previous=$prev_sbx)"
    fi
    VL_SANDBOX_ID=""
    VL_SESSION_KEY=""
    VL_RUNTIME_URL=""
    VL_WORKER_URL=""
    VL_SANDBOX_STATUS="STARTING"
  fi

  # Attach/create headless conversation so the agent-server is initialized.
  local task
  task="$(vl_cloud_start_task "$VL_SANDBOX_ID" "${VL_CONVERSATION_ID:-}")" || return $?
  local start_cid
  start_cid="$(jq -r '.app_conversation_id // ""' <<< "$task")"
  if [[ -n "$start_cid" && "$start_cid" != "null" ]]; then
    VL_CONVERSATION_ID="$start_cid"
  fi
  vl_cloud_poll_start_task "$task" || return $?

  # Resolve sandbox from conversation if not known yet.
  if [[ -z "${VL_SANDBOX_ID:-}" && -n "${VL_CONVERSATION_ID:-}" ]]; then
    local conv
    conv="$(vl_cloud_get_conversation "$VL_CONVERSATION_ID")" || return $?
    VL_SANDBOX_ID="$(jq -r '.sandbox_id // ""' <<< "$conv")"
    local ckey
    ckey="$(jq -r '.session_api_key // ""' <<< "$conv")"
    [[ -z "$ckey" || "$ckey" == "null" ]] || VL_SESSION_KEY="$ckey"
    local cst
    cst="$(jq -r '.sandbox_status // ""' <<< "$conv")"
    [[ -z "$cst" || "$cst" == "null" ]] || VL_SANDBOX_STATUS="$cst"
  fi

  if [[ -z "${VL_SANDBOX_ID:-}" ]]; then
    VL_LAST_HTTP_KIND="bad_response"
    VL_LAST_HTTP_ERROR="Start task READY but no sandbox_id returned by Cloud"
    return 1
  fi

  if [[ -z "${VL_RUNTIME_URL:-}" || -z "${VL_SESSION_KEY:-}" || "$VL_SANDBOX_STATUS" != "RUNNING" ]]; then
    vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 180 || return $?
  fi

  vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg c "${VL_CONVERSATION_ID:-}" --arg g "v1" \
    '{sandbox_id:$s, conversation_id:$c, api_gen:$g}')" || true
  VL_WAS_ROTATED="$rotated"
  return 0
}

# Pause ONLY when explicitly requested or by the inactivity watchdog after safety checks.
vl_cloud_pause_sandbox() {
  local reason="${1:-manual}"
  [[ -n "${VL_SANDBOX_ID:-}" ]] || { VL_LAST_HTTP_ERROR="No sandbox bound"; return 94; }
  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_stop || return $?
  else
    vl_cloud_pause_raw "$VL_SANDBOX_ID" || return $?
  fi
  VL_SANDBOX_STATUS="PAUSED"
  VL_AGENT_READY=0
  VL_SSH_READY=0
  VL_LINK_ESTABLISHED=0
  vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" --arg r "$reason" \
    '{connection_status:"PAUSED", transport:"none", link_started_epoch:0, last_pause_at:$t, last_pause_reason:$r}')" || true
  vl_log INFO "Paused OpenHands sandbox $VL_SANDBOX_ID (reason=$reason)"
  return 0
}

# ---------------------------------------------------------------------------
# Legacy OpenHands v0 Cloud / self-hosted fallback
# ---------------------------------------------------------------------------
vl_v0_load_conv() {
  local c="$1" hosts first_worker="" first_agent=""
  VL_CONVERSATION_ID="$(jq -r '.conversation_id // .id // ""' <<< "$c")"
  VL_SANDBOX_ID="$(jq -r '.runtime_id // .sandbox_id // .conversation_id // ""' <<< "$c")"
  local st rst sk
  st="$(jq -r '.status // ""' <<< "$c")"
  rst="$(jq -r '.runtime_status // ""' <<< "$c")"
  sk="$(jq -r '.session_api_key // ""' <<< "$c")"
  [[ -z "$sk" || "$sk" == "null" ]] || VL_SESSION_KEY="$sk"
  case "$st" in
    RUNNING) VL_SANDBOX_STATUS="RUNNING" ;;
    STOPPED) VL_SANDBOX_STATUS="PAUSED" ;;
    STARTING) VL_SANDBOX_STATUS="STARTING" ;;
    *) VL_SANDBOX_STATUS="${st:-UNKNOWN}" ;;
  esac
  [[ "$rst" == *ERROR* ]] && VL_SANDBOX_STATUS="ERROR"
  hosts="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$VL_CONVERSATION_ID")/web-hosts" 15 1 2>/dev/null || true)"
  if jq -e '.hosts | type == "object"' <<< "$hosts" >/dev/null 2>&1; then
    while IFS=$'\t' read -r url port; do
      [[ -n "$url" ]] || continue
      if [[ -z "$first_agent" ]] && [[ "$port" == "3000" || "$port" == "8000" ]]; then
        first_agent="${url%/}"
      fi
      if [[ -z "$first_worker" && "$port" != "3000" && "$port" != "3001" && "$port" != "8000" ]]; then
        first_worker="${url%/}"
        VL_WORKER_PORT="$port"
      fi
    done < <(jq -r '.hosts | to_entries[] | [.key, (.value|tostring)] | @tsv' <<< "$hosts")
  fi
  if [[ -n "$first_agent" ]]; then VL_RUNTIME_URL="$first_agent"; fi
  if [[ -n "$first_worker" ]]; then VL_WORKER_URL="$first_worker"; fi
}

vl_v0_inspect() {
  local cid="${VL_CONVERSATION_ID:-$(vl_state_get conversation_id "")}" body first
  if [[ -z "$cid" ]]; then
    body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations?limit=50" 20)" || return $?
    first="$(jq -c '[(.results // . // [])[] | select((.title // "") | startswith("VOIDLINK Computer"))][0] // null' <<< "$body")"
    [[ "$first" != "null" && -n "$first" ]] || { VL_SANDBOX_STATUS="NONE"; return 94; }
    cid="$(jq -r '.conversation_id' <<< "$first")"
  fi
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")" 20)" || return $?
  if [[ "$(jq -r '.status // ""' <<< "$body")" == "error" ]]; then return 94; fi
  vl_v0_load_conv "$body"
  return 0
}

vl_v0_ensure_running() {
  local allow_replacement="${1:-1}" force_new="${2:-0}" rc=0 resp cid
  if (( force_new == 0 )); then
    vl_v0_inspect || rc=$?
    if (( rc == 0 )) && [[ "$VL_SANDBOX_STATUS" != "ERROR" && "$VL_SANDBOX_STATUS" != "MISSING" ]]; then
      cid="$VL_CONVERSATION_ID"
      if [[ "$VL_SANDBOX_STATUS" != "RUNNING" || -z "${VL_SESSION_KEY:-}" ]]; then
        if [[ "$VL_SANDBOX_STATUS" == "PAUSED" ]]; then
          vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" '{recovery_status:"RESUMING", last_resume_at:$t}')" || true
        fi
        vl_cloud_post "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")/start" '{"providers_set":[]}' 60 0 >/dev/null || return $?
      fi
    elif (( allow_replacement == 0 )) && [[ -n "${VL_CONVERSATION_ID:-}" ]]; then
      VL_LAST_HTTP_KIND="sandbox_${VL_SANDBOX_STATUS,,}"
      VL_LAST_HTTP_ERROR="v0 conversation ${VL_CONVERSATION_ID} unavailable (${VL_SANDBOX_STATUS}); replacement disabled"
      (( rc != 0 )) && return "$rc"
      return 94
    elif (( rc != 94 && rc != 0 )); then
      return "$rc"
    else
      cid=""
    fi
  else
    cid=""
  fi

  if [[ -z "$cid" ]]; then
    VL_WAS_ROTATED=1
    resp="$(vl_cloud_post "$VOIDLINK_API_BASE/api/conversations" '{"initial_user_msg":null,"repository":null}' 120 0)" || return $?
    cid="$(jq -r '.conversation_id // .id // ""' <<< "$resp")"
  fi
  [[ -n "$cid" && "$cid" != "null" ]] || { VL_LAST_HTTP_ERROR="v0 create returned no conversation_id"; return 1; }
  VL_CONVERSATION_ID="$cid"
  local started now
  started="$(vl_now)"
  while true; do
    resp="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")" 20)" || return $?
    vl_v0_load_conv "$resp"
    if [[ "$VL_SANDBOX_STATUS" == "RUNNING" && -n "${VL_SESSION_KEY:-}" ]] && \
       jq -e '.runtime_status // "" | test("READY|RUNNING")' <<< "$resp" >/dev/null 2>&1; then
      vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg c "$cid" '{sandbox_id:$s, conversation_id:$c, api_gen:"v0"}')" || true
      return 0
    fi
    [[ "$VL_SANDBOX_STATUS" != "ERROR" ]] || { VL_LAST_HTTP_ERROR="v0 runtime entered ERROR"; return 1; }
    now="$(vl_now)"
    if (( now - started >= ${VOIDLINK_START_TIMEOUT:-420} )); then
      VL_LAST_HTTP_ERROR="v0 runtime start timed out"; return 98
    fi
    sleep 4
  done
}

vl_v0_stop() {
  vl_cloud_post "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$VL_CONVERSATION_ID")/stop" '{}' 45 0 >/dev/null
}
\t' read -r name url port; do
    [[ -n "$name" && -n "$url" ]] || continue

    p="$port"
    if [[ ! "$p" =~ ^[0-9]{1,5}$ ]] || (( 10#$p < 1024 || 10#$p > 65535 )); then
      suffix="${name#WORKER_}"
      if [[ "$suffix" =~ ^[0-9]{1,5}$ ]] && (( 10#$suffix >= 1024 && 10#$suffix <= 65535 )); then
        p="$suffix"
      else
        # Never bind to a privileged/invalid port just because it appears in
        # the WORKER_ label. Use the configured default as the safe fallback.
        p="$fallback"
      fi
    fi

    if [[ -z "$VL_WORKER_URL" ]] || { [[ -n "$preferred_port" ]] && [[ "$p" == "$preferred_port" ]]; }; then
      VL_WORKER_URL="${url%/}"
      VL_WORKER_PORT="$p"
      [[ -n "$preferred_port" && "$p" == "$preferred_port" ]] && break
    fi
  done < <(jq -r '.[]? | select(.name | startswith("WORKER_")) | [.name, .url, (.port // "") | tostring] | @tsv' <<< "$urls_json" 2>/dev/null)
}

# Load v1 CloudSandboxInfo JSON object into globals.
vl_cloud_load_sandbox_json() {
  local obj="$1" urls
  VL_SANDBOX_ID="$(jq -r '.id // ""' <<< "$obj")"
  VL_SANDBOX_STATUS="$(jq -r '.status // "UNKNOWN"' <<< "$obj")"
  VL_SANDBOX_SPEC="$(jq -r '.sandbox_spec_id // ""' <<< "$obj")"
  VL_SANDBOX_CREATED_AT="$(jq -r '.created_at // ""' <<< "$obj")"
  local sk
  sk="$(jq -r '.session_api_key // ""' <<< "$obj")"
  [[ -z "$sk" || "$sk" == "null" ]] || VL_SESSION_KEY="$sk"
  urls="$(jq -c '.exposed_urls // []' <<< "$obj")"
  vl_cloud_parse_urls "$urls" "${VOIDLINK_WORKER_PORT:-$VL_AGENT_PORT_DEFAULT}"
}

# GET /api/v1/sandboxes?id=<id> -> loads sandbox on stdout as JSON.
vl_cloud_get_sandbox() {
  local sid="$1" enc body first
  [[ -n "$sid" ]] || return 94
  enc="$(vl_urlencode "$sid")"
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/sandboxes?id=${enc}" 20)" || return $?
  first="$(jq -c 'if type == "array" then (.[0] // null) elif type == "object" then (.items[0] // .) else null end' <<< "$body")"
  if [[ -z "$first" || "$first" == "null" ]]; then
    return 94
  fi
  printf '%s' "$first"
}

# GET /api/v1/app-conversations?ids=<id>
vl_cloud_get_conversation() {
  local cid="$1" enc body first
  [[ -n "$cid" ]] || return 94
  enc="$(vl_urlencode "$cid")"
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations?ids=${enc}" 20)" || return $?
  first="$(jq -c 'if type == "array" then (.[0] // null) else (.items[0] // .) end' <<< "$body")"
  if [[ -z "$first" || "$first" == "null" ]]; then
    return 94
  fi
  printf '%s' "$first"
}

# Sync known sandbox + conversation from Cloud; does NOT auto-start.
# Returns: 0 loaded, 94 no sandbox exists on Cloud, other = HTTP error.
vl_cloud_inspect() {
  local sid="${1:-${VL_SANDBOX_ID:-$(vl_state_get sandbox_id "")}}"
  local cid="${2:-${VL_CONVERSATION_ID:-$(vl_state_get conversation_id "")}}"
  local sbx="" conv="" rc=0

  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_inspect
    return $?
  fi

  if [[ -n "$sid" ]]; then
    sbx="$(vl_cloud_get_sandbox "$sid")" || rc=$?
    (( rc == 0 || rc == 94 )) || vl_http_load_last_status
    if (( rc == 0 )) && [[ -n "$sbx" ]]; then
      vl_cloud_load_sandbox_json "$sbx"
    elif (( rc == 94 )); then
      VL_SANDBOX_STATUS="MISSING"
      sbx=""
    else
      return "$rc"
    fi
  fi

  if [[ -z "$sbx" && -n "$cid" ]]; then
    rc=0
    conv="$(vl_cloud_get_conversation "$cid")" || rc=$?
    (( rc == 0 || rc == 94 )) || vl_http_load_last_status
    if (( rc == 0 )) && [[ -n "$conv" ]]; then
      local csid cstatus ckey
      csid="$(jq -r '.sandbox_id // ""' <<< "$conv")"
      cstatus="$(jq -r '.sandbox_status // ""' <<< "$conv")"
      ckey="$(jq -r '.session_api_key // ""' <<< "$conv")"
      VL_CONVERSATION_ID="$(jq -r '.id // ""' <<< "$conv")"
      VL_CONVERSATION_TITLE="$(jq -r '.title // ""' <<< "$conv")"
      [[ -z "$ckey" || "$ckey" == "null" ]] || VL_SESSION_KEY="$ckey"
      if [[ -n "$csid" && "$csid" != "$sid" ]]; then
        sid="$csid"
        sbx="$(vl_cloud_get_sandbox "$sid" 2>/dev/null || true)"
        if [[ -n "$sbx" ]]; then
          vl_cloud_load_sandbox_json "$sbx"
        else
          VL_SANDBOX_ID="$csid"
          [[ -z "$cstatus" || "$cstatus" == "null" ]] || VL_SANDBOX_STATUS="$cstatus"
        fi
      elif [[ -z "$VL_SANDBOX_ID" && -n "$cstatus" && "$cstatus" != "null" ]]; then
        VL_SANDBOX_STATUS="$cstatus"
      fi
    elif (( rc != 94 )); then
      return "$rc"
    fi
  fi

  if [[ -z "${VL_SANDBOX_ID:-}" && -z "${VL_CONVERSATION_ID:-}" ]]; then
    if vl_cloud_discover_saved_computer; then
      return 0
    fi
    VL_SANDBOX_STATUS="NONE"
    return 94
  fi

  if [[ -n "${VL_SANDBOX_ID:-}" && "$VL_SANDBOX_STATUS" == "MISSING" ]]; then
    return 94
  fi
  return 0
}

# Find an existing VOIDLINK computer conversation on this OpenHands account so
# reinstalling Termux (or clearing state) re-attaches to the same sandbox instead of leaking VMs.
vl_cloud_discover_saved_computer() {
  local page="" next="" found="" limit=0
  while (( limit < 3 )); do
    limit=$(( limit + 1 ))
    local q="limit=50&sort_order=UPDATED_AT_DESC"
    [[ -z "$next" ]] || q+="&page_id=$(vl_urlencode "$next")"
    page="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations/search?${q}" 25)" || return 1
    found="$(jq -r --arg pfx "$VL_TITLE_PREFIX" '
      [(.items // [])[]
        | select((.title // "") | startswith($pfx))
        | select((.sandbox_id // "") != "")
        | select((.sandbox_status // "") as $s | ($s != "ERROR" and $s != "MISSING" and $s != "DELETED"))
      ][0]
      | if . == null then empty else [.id, .sandbox_id, (.sandbox_status // "")] | @tsv end
    ' <<< "$page")"
    if [[ -n "$found" ]]; then
      local cid sid st
      IFS=$'\t' read -r cid sid st <<< "$found"
      VL_CONVERSATION_ID="$cid"
      VL_SANDBOX_ID="$sid"
      VL_SANDBOX_STATUS="${st:-UNKNOWN}"
      vl_state_merge "$(jq -nc --arg s "$sid" --arg c "$cid" '{sandbox_id:$s, conversation_id:$c}')" || true
      local sbx
      sbx="$(vl_cloud_get_sandbox "$sid" 2>/dev/null || true)"
      [[ -z "$sbx" ]] || vl_cloud_load_sandbox_json "$sbx"
      vl_log INFO "Re-discovered existing VOIDLINK sandbox $sid (status=${VL_SANDBOX_STATUS})"
      return 0
    fi
    next="$(jq -r '.next_page_id // ""' <<< "$page")"
    [[ -n "$next" && "$next" != "null" ]] || break
  done
  return 1
}

# Start (or attach) a headless v1 conversation bound to optional sandbox_id.
# initial_message is null: NO LLM tokens are burned by connecting from Termux.
vl_cloud_start_task() {
  local sid="${1:-}" cid="${2:-}" spec="${3:-${VOIDLINK_SANDBOX_SPEC:-}}"
  local req
  req="$(jq -nc \
    --arg title "${VL_TITLE_PREFIX} · v${VOIDLINK_VERSION}" \
    --arg sid "$sid" --arg cid "$cid" --arg spec "$spec" \
    '{
      initial_message: null,
      title: $title,
      trigger: "gui",
      agent_type: "default",
      selected_repository: null,
      selected_branch: null,
      git_provider: null
    }
    + (if $sid != "" then {sandbox_id: $sid} else {} end)
    + (if $cid != "" then {conversation_id: $cid} else {} end)
    + (if $spec != "" and $sid == "" then {sandbox_spec_id: $spec} else {} end)')"

  local task
  task="$(vl_cloud_post "$VOIDLINK_API_BASE/api/v1/app-conversations" "$req" 45 0)" || return $?
  if ! jq -e 'type == "object" and (.id != null)' <<< "$task" >/dev/null 2>&1; then
    VL_LAST_HTTP_KIND="bad_response"
    VL_LAST_HTTP_ERROR="Unexpected app-conversations start response"
    return 1
  fi
  printf '%s' "$task"
}

# Poll GET /api/v1/app-conversations/start-tasks?ids=<task_id> until READY or ERROR.
# Uses upstream cadence: 1s for first 10s, then 3s; overall timeout configurable.
vl_cloud_poll_start_task() {
  local task_json="$1" timeout="${2:-${VOIDLINK_START_TIMEOUT:-420}}"
  local tid status cid detail="" agent_url="" started now delay elapsed=0 iter=0
  tid="$(jq -r '.id // ""' <<< "$task_json")"
  status="$(jq -r '.status // ""' <<< "$task_json")"
  cid="$(jq -r '.app_conversation_id // ""' <<< "$task_json")"
  detail="$(jq -r '.detail // ""' <<< "$task_json")"
  started="$(vl_now)"

  while true; do
    VL_CLOUD_START_PHASE="$status"
    VL_CLOUD_LAST_DETAIL="$detail"
    if [[ -n "$cid" && "$cid" != "null" ]]; then
      VL_CONVERSATION_ID="$cid"
      vl_state_set_str conversation_id "$cid" || true
    fi
    case "$status" in
      READY)
        return 0
        ;;
      ERROR|FAILED|CANCELLED)
        VL_LAST_HTTP_KIND="start_failed"
        VL_LAST_HTTP_ERROR="OpenHands start task failed ($status): ${detail:-no detail}"
        vl_log ERROR "$VL_LAST_HTTP_ERROR"
        return 1
        ;;
    esac
    now="$(vl_now)"
    elapsed=$(( now - started ))
    if (( elapsed >= timeout )); then
      VL_LAST_HTTP_KIND="timeout"
      VL_LAST_HTTP_ERROR="Timed out after ${elapsed}s waiting for OpenHands start task (phase=${status:-WORKING})"
      return 98
    fi
    if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
      vl_spinner_update "Provisioning OpenHands computer (${status:-WORKING}, $(vl_fmt_duration "$elapsed"))"
    fi
    if (( elapsed < 10 )); then delay=1; else delay=3; fi
    sleep "$delay"
    iter=$(( iter + 1 ))
    local enc resp
    enc="$(vl_urlencode "$tid")"
    resp="$(vl_cloud_get "$VOIDLINK_API_BASE/api/v1/app-conversations/start-tasks?ids=${enc}" 20 2)" || {
      if (( elapsed + 10 >= timeout )); then return 1; fi
      continue
    }
    local row
    row="$(jq -c 'if type == "array" then (.[0] // {}) else . end' <<< "$resp")"
    status="$(jq -r '.status // ""' <<< "$row")"
    local new_cid new_detail new_sid
    new_cid="$(jq -r '.app_conversation_id // ""' <<< "$row")"
    new_detail="$(jq -r '.detail // ""' <<< "$row")"
    new_sid="$(jq -r '.request.sandbox_id // .sandbox_id // ""' <<< "$row")"
    agent_url="$(jq -r '.agent_server_url // ""' <<< "$row")"
    [[ -z "$new_cid" || "$new_cid" == "null" ]] || cid="$new_cid"
    [[ -z "$new_detail" || "$new_detail" == "null" ]] || detail="$new_detail"
    if [[ -z "${VL_SANDBOX_ID:-}" && -n "$new_sid" && "$new_sid" != "null" ]]; then
      VL_SANDBOX_ID="$new_sid"
      vl_state_set_str sandbox_id "$new_sid" || true
    fi
    [[ -z "$agent_url" || "$agent_url" == "null" ]] || VL_RUNTIME_URL="${agent_url%/}"
  done
}

# Wait until sandbox is RUNNING with exposed_urls + session_api_key populated.
vl_cloud_wait_sandbox_running() {
  local sid="$1" timeout="${2:-${VOIDLINK_START_TIMEOUT:-420}}" started now sbx st
  started="$(vl_now)"
  while true; do
    sbx="$(vl_cloud_get_sandbox "$sid")" || {
      now="$(vl_now)"
      if (( now - started >= timeout )); then return 1; fi
      sleep 3
      continue
    }
    vl_cloud_load_sandbox_json "$sbx"
    st="$VL_SANDBOX_STATUS"
    if [[ "$st" == "RUNNING" && -n "${VL_SESSION_KEY:-}" && -n "${VL_RUNTIME_URL:-}" ]]; then
      return 0
    fi
    if [[ "$st" == "ERROR" || "$st" == "MISSING" ]]; then
      VL_LAST_HTTP_KIND="sandbox_${st,,}"
      VL_LAST_HTTP_ERROR="Sandbox $sid entered status $st"
      return 1
    fi
    if [[ "$st" == "PAUSED" ]]; then
      vl_cloud_resume_raw "$sid" >/dev/null 2>&1 || true
    fi
    now="$(vl_now)"
    if (( now - started >= timeout )); then
      VL_LAST_HTTP_KIND="timeout"
      VL_LAST_HTTP_ERROR="Sandbox $sid still $st after $(( now - started ))s"
      return 98
    fi
    if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
      vl_spinner_update "Waiting for OpenHands sandbox ($st, $(vl_fmt_duration $(( now - started ))))"
    fi
    sleep 3
  done
}

vl_cloud_pause_raw() {
  local sid="$1"
  vl_cloud_post "$VOIDLINK_API_BASE/api/v1/sandboxes/$(vl_urlencode "$sid")/pause" '{}' 30 0 >/dev/null
}

vl_cloud_resume_raw() {
  local sid="$1"
  vl_cloud_post "$VOIDLINK_API_BASE/api/v1/sandboxes/$(vl_urlencode "$sid")/resume" '{}' 30 0 >/dev/null
}

# Ensure the user's OpenHands sandbox computer exists and is RUNNING.
# Sets VL_SANDBOX_ID, VL_CONVERSATION_ID, VL_RUNTIME_URL, VL_WORKER_URL, VL_SESSION_KEY (RAM).
# Does NOT touch bridge/PTY; callers must still run a real remote probe before CONNECTED.
vl_cloud_ensure_running() {
  local allow_replacement="${1:-1}" force_new="${2:-0}"
  local rc=0 rotated=0 prev_sbx=""

  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_ensure_running "$allow_replacement" "$force_new"
    return $?
  fi

  if (( force_new == 0 )); then
    rc=0
    vl_cloud_inspect || rc=$?
    case "$rc" in
      0)
        case "$VL_SANDBOX_STATUS" in
          RUNNING)
            if [[ -z "${VL_RUNTIME_URL:-}" || -z "${VL_SESSION_KEY:-}" ]]; then
              vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 60 || return $?
            fi
            ;;
          PAUSED)
            VL_SANDBOX_STATUS="STARTING"
            vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" '{recovery_status:"RESUMING", last_resume_at:$t}')" || true
            if declare -F vl_spinner_update >/dev/null 2>&1 && [[ -n "${VL_SPINNER_PID:-}" ]]; then
              vl_spinner_update "Resuming paused OpenHands sandbox ${VL_SANDBOX_ID:0:12}"
            fi
            vl_cloud_resume_raw "$VL_SANDBOX_ID" || return $?
            vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 180 || return $?
            ;;
          STARTING)
            vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 300 || return $?
            ;;
          ERROR|MISSING)
            if (( allow_replacement )); then
              prev_sbx="$VL_SANDBOX_ID"
              rotated=1
            else
              VL_LAST_HTTP_KIND="sandbox_${VL_SANDBOX_STATUS,,}"
              VL_LAST_HTTP_ERROR="Sandbox $VL_SANDBOX_ID is ${VL_SANDBOX_STATUS}; replacement disabled"
              return 1
            fi
            ;;
          *)
            if [[ -n "${VL_SANDBOX_ID:-}" ]]; then
              if ! vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 120; then
                (( allow_replacement )) || return 1
                prev_sbx="$VL_SANDBOX_ID"
                rotated=1
              fi
            fi
            ;;
        esac
        ;;
      94)
        if (( ! allow_replacement )) && [[ -n "${VL_SANDBOX_ID:-}" ]]; then
          VL_LAST_HTTP_KIND="sandbox_missing"
          VL_LAST_HTTP_ERROR="Sandbox $VL_SANDBOX_ID no longer exists; replacement disabled"
          return 94
        fi
        rotated=1
        [[ -z "${VL_SANDBOX_ID:-}" ]] || prev_sbx="$VL_SANDBOX_ID"
        ;;
      *)
        return "$rc"
        ;;
    esac
  else
    prev_sbx="${VL_SANDBOX_ID:-}"
    rotated=1
  fi

  if (( rotated )); then
    if [[ -n "$prev_sbx" ]]; then
      vl_state_merge "$(jq -nc --arg p "$prev_sbx" --arg t "$(vl_iso8601)" \
        '{previous_sandbox_id:$p, rotated_at:$t, recovery_status:"PROVISIONING_REPLACEMENT"}')" || true
      vl_log WARN "Provisioning replacement OpenHands sandbox (previous=$prev_sbx)"
    fi
    VL_SANDBOX_ID=""
    VL_SESSION_KEY=""
    VL_RUNTIME_URL=""
    VL_WORKER_URL=""
    VL_SANDBOX_STATUS="STARTING"
  fi

  # Attach/create headless conversation so the agent-server is initialized.
  local task
  task="$(vl_cloud_start_task "$VL_SANDBOX_ID" "${VL_CONVERSATION_ID:-}")" || return $?
  local start_cid
  start_cid="$(jq -r '.app_conversation_id // ""' <<< "$task")"
  if [[ -n "$start_cid" && "$start_cid" != "null" ]]; then
    VL_CONVERSATION_ID="$start_cid"
  fi
  vl_cloud_poll_start_task "$task" || return $?

  # Resolve sandbox from conversation if not known yet.
  if [[ -z "${VL_SANDBOX_ID:-}" && -n "${VL_CONVERSATION_ID:-}" ]]; then
    local conv
    conv="$(vl_cloud_get_conversation "$VL_CONVERSATION_ID")" || return $?
    VL_SANDBOX_ID="$(jq -r '.sandbox_id // ""' <<< "$conv")"
    local ckey
    ckey="$(jq -r '.session_api_key // ""' <<< "$conv")"
    [[ -z "$ckey" || "$ckey" == "null" ]] || VL_SESSION_KEY="$ckey"
    local cst
    cst="$(jq -r '.sandbox_status // ""' <<< "$conv")"
    [[ -z "$cst" || "$cst" == "null" ]] || VL_SANDBOX_STATUS="$cst"
  fi

  if [[ -z "${VL_SANDBOX_ID:-}" ]]; then
    VL_LAST_HTTP_KIND="bad_response"
    VL_LAST_HTTP_ERROR="Start task READY but no sandbox_id returned by Cloud"
    return 1
  fi

  if [[ -z "${VL_RUNTIME_URL:-}" || -z "${VL_SESSION_KEY:-}" || "$VL_SANDBOX_STATUS" != "RUNNING" ]]; then
    vl_cloud_wait_sandbox_running "$VL_SANDBOX_ID" 180 || return $?
  fi

  vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg c "${VL_CONVERSATION_ID:-}" --arg g "v1" \
    '{sandbox_id:$s, conversation_id:$c, api_gen:$g}')" || true
  VL_WAS_ROTATED="$rotated"
  return 0
}

# Pause ONLY when explicitly requested or by the inactivity watchdog after safety checks.
vl_cloud_pause_sandbox() {
  local reason="${1:-manual}"
  [[ -n "${VL_SANDBOX_ID:-}" ]] || { VL_LAST_HTTP_ERROR="No sandbox bound"; return 94; }
  if [[ "$VL_API_GEN" == "v0" ]]; then
    vl_v0_stop || return $?
  else
    vl_cloud_pause_raw "$VL_SANDBOX_ID" || return $?
  fi
  VL_SANDBOX_STATUS="PAUSED"
  VL_AGENT_READY=0
  VL_SSH_READY=0
  VL_LINK_ESTABLISHED=0
  vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" --arg r "$reason" \
    '{connection_status:"PAUSED", transport:"none", link_started_epoch:0, last_pause_at:$t, last_pause_reason:$r}')" || true
  vl_log INFO "Paused OpenHands sandbox $VL_SANDBOX_ID (reason=$reason)"
  return 0
}

# ---------------------------------------------------------------------------
# Legacy OpenHands v0 Cloud / self-hosted fallback
# ---------------------------------------------------------------------------
vl_v0_load_conv() {
  local c="$1" hosts first_worker="" first_agent=""
  VL_CONVERSATION_ID="$(jq -r '.conversation_id // .id // ""' <<< "$c")"
  VL_SANDBOX_ID="$(jq -r '.runtime_id // .sandbox_id // .conversation_id // ""' <<< "$c")"
  local st rst sk
  st="$(jq -r '.status // ""' <<< "$c")"
  rst="$(jq -r '.runtime_status // ""' <<< "$c")"
  sk="$(jq -r '.session_api_key // ""' <<< "$c")"
  [[ -z "$sk" || "$sk" == "null" ]] || VL_SESSION_KEY="$sk"
  case "$st" in
    RUNNING) VL_SANDBOX_STATUS="RUNNING" ;;
    STOPPED) VL_SANDBOX_STATUS="PAUSED" ;;
    STARTING) VL_SANDBOX_STATUS="STARTING" ;;
    *) VL_SANDBOX_STATUS="${st:-UNKNOWN}" ;;
  esac
  [[ "$rst" == *ERROR* ]] && VL_SANDBOX_STATUS="ERROR"
  hosts="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$VL_CONVERSATION_ID")/web-hosts" 15 1 2>/dev/null || true)"
  if jq -e '.hosts | type == "object"' <<< "$hosts" >/dev/null 2>&1; then
    while IFS=$'\t' read -r url port; do
      [[ -n "$url" ]] || continue
      if [[ -z "$first_agent" ]] && [[ "$port" == "3000" || "$port" == "8000" ]]; then
        first_agent="${url%/}"
      fi
      if [[ -z "$first_worker" && "$port" != "3000" && "$port" != "3001" && "$port" != "8000" ]]; then
        first_worker="${url%/}"
        VL_WORKER_PORT="$port"
      fi
    done < <(jq -r '.hosts | to_entries[] | [.key, (.value|tostring)] | @tsv' <<< "$hosts")
  fi
  if [[ -n "$first_agent" ]]; then VL_RUNTIME_URL="$first_agent"; fi
  if [[ -n "$first_worker" ]]; then VL_WORKER_URL="$first_worker"; fi
}

vl_v0_inspect() {
  local cid="${VL_CONVERSATION_ID:-$(vl_state_get conversation_id "")}" body first
  if [[ -z "$cid" ]]; then
    body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations?limit=50" 20)" || return $?
    first="$(jq -c '[(.results // . // [])[] | select((.title // "") | startswith("VOIDLINK Computer"))][0] // null' <<< "$body")"
    [[ "$first" != "null" && -n "$first" ]] || { VL_SANDBOX_STATUS="NONE"; return 94; }
    cid="$(jq -r '.conversation_id' <<< "$first")"
  fi
  body="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")" 20)" || return $?
  if [[ "$(jq -r '.status // ""' <<< "$body")" == "error" ]]; then return 94; fi
  vl_v0_load_conv "$body"
  return 0
}

vl_v0_ensure_running() {
  local allow_replacement="${1:-1}" force_new="${2:-0}" rc=0 resp cid
  if (( force_new == 0 )); then
    vl_v0_inspect || rc=$?
    if (( rc == 0 )) && [[ "$VL_SANDBOX_STATUS" != "ERROR" && "$VL_SANDBOX_STATUS" != "MISSING" ]]; then
      cid="$VL_CONVERSATION_ID"
      if [[ "$VL_SANDBOX_STATUS" != "RUNNING" || -z "${VL_SESSION_KEY:-}" ]]; then
        if [[ "$VL_SANDBOX_STATUS" == "PAUSED" ]]; then
          vl_state_merge "$(jq -nc --arg t "$(vl_iso8601)" '{recovery_status:"RESUMING", last_resume_at:$t}')" || true
        fi
        vl_cloud_post "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")/start" '{"providers_set":[]}' 60 0 >/dev/null || return $?
      fi
    elif (( allow_replacement == 0 )) && [[ -n "${VL_CONVERSATION_ID:-}" ]]; then
      VL_LAST_HTTP_KIND="sandbox_${VL_SANDBOX_STATUS,,}"
      VL_LAST_HTTP_ERROR="v0 conversation ${VL_CONVERSATION_ID} unavailable (${VL_SANDBOX_STATUS}); replacement disabled"
      (( rc != 0 )) && return "$rc"
      return 94
    elif (( rc != 94 && rc != 0 )); then
      return "$rc"
    else
      cid=""
    fi
  else
    cid=""
  fi

  if [[ -z "$cid" ]]; then
    VL_WAS_ROTATED=1
    resp="$(vl_cloud_post "$VOIDLINK_API_BASE/api/conversations" '{"initial_user_msg":null,"repository":null}' 120 0)" || return $?
    cid="$(jq -r '.conversation_id // .id // ""' <<< "$resp")"
  fi
  [[ -n "$cid" && "$cid" != "null" ]] || { VL_LAST_HTTP_ERROR="v0 create returned no conversation_id"; return 1; }
  VL_CONVERSATION_ID="$cid"
  local started now
  started="$(vl_now)"
  while true; do
    resp="$(vl_cloud_get "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$cid")" 20)" || return $?
    vl_v0_load_conv "$resp"
    if [[ "$VL_SANDBOX_STATUS" == "RUNNING" && -n "${VL_SESSION_KEY:-}" ]] && \
       jq -e '.runtime_status // "" | test("READY|RUNNING")' <<< "$resp" >/dev/null 2>&1; then
      vl_state_merge "$(jq -nc --arg s "$VL_SANDBOX_ID" --arg c "$cid" '{sandbox_id:$s, conversation_id:$c, api_gen:"v0"}')" || true
      return 0
    fi
    [[ "$VL_SANDBOX_STATUS" != "ERROR" ]] || { VL_LAST_HTTP_ERROR="v0 runtime entered ERROR"; return 1; }
    now="$(vl_now)"
    if (( now - started >= ${VOIDLINK_START_TIMEOUT:-420} )); then
      VL_LAST_HTTP_ERROR="v0 runtime start timed out"; return 98
    fi
    sleep 4
  done
}

vl_v0_stop() {
  vl_cloud_post "$VOIDLINK_API_BASE/api/conversations/$(vl_urlencode "$VL_CONVERSATION_ID")/stop" '{}' 45 0 >/dev/null
}
