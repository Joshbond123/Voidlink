# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — persistent state & Codespaces cache with corruption recovery.
[[ -n "${_VOIDLINK_PERSIST_LOADED:-}" ]] && return 0
_VOIDLINK_PERSIST_LOADED=1

VL_STATE_JSON=""
VL_CACHE_JSON='{"codespaces":[],"total_count":0,"running":0,"stopped":0,"other":0}'
VL_CACHE_META_JSON='{"owner":"","fetched_at":"","fetched_epoch":0,"stale":true,"last_error":""}'

vl_state_default_json() {
  jq -nc --arg now "$(vl_iso8601)" '{
    schema_version: 2,
    selected_codespace: "",
    selected_display: "",
    selected_repo: "",
    selected_machine: "",
    selected_devcontainer: "",
    selected_tunnel_ready: false,
    selected_retention: "",
    selected_pending: false,
    connection_status: "IDLE",
    ssh_health: "UNTESTED",
    last_ssh_verified_at: "",
    last_ssh_error_kind: "none",
    remote_endpoint: "",
    remote_workdir: "",
    last_session_codespace: "",
    last_session_at: "",
    last_session_exit: null,
    updated_at: $now
  }'
}

vl_state_init() {
  if [[ -s "$STATE_FILE" ]] && jq -e 'type == "object"' "$STATE_FILE" >/dev/null 2>&1; then
    VL_STATE_JSON="$(cat "$STATE_FILE")"
    if [[ "$(jq -r '.schema_version // 0' <<< "$VL_STATE_JSON")" != "2" ]]; then
      vl_log INFO "Migrating state file to schema v2"
      VL_STATE_JSON="$(jq -c --arg now "$(vl_iso8601)" '. + {schema_version: 2, updated_at: $now}' <<< "$VL_STATE_JSON")"
      vl_state_flush
    fi
  else
    if [[ -e "$STATE_FILE" ]]; then
      local backup
      backup="$STATE_FILE.corrupt.$(vl_now)"
      cp "$STATE_FILE" "$backup" 2>/dev/null || true
      chmod 600 "$backup" 2>/dev/null || true
      vl_log WARN "Corrupt state file backed up to $backup; resetting defaults"
    fi
    VL_STATE_JSON="$(vl_state_default_json)"
    # Import v1 selected_codespace if present (verified against live list on refresh).
    local legacy_sel="$VOIDLINK_HOME/selected_codespace"
    if [[ "$VOIDLINK_HOME" == "$HOME/.config/voidlink" && -s "$legacy_sel" ]]; then
      local sel_name
      sel_name="$(head -n 1 "$legacy_sel" 2>/dev/null || true)"
      sel_name="${sel_name//$'\r'/}"
      sel_name="${sel_name//[$' \t']/}"
      if [[ "$sel_name" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,120}$ ]]; then
        VL_STATE_JSON="$(jq -c --arg s "$sel_name" '.selected_codespace = $s' <<< "$VL_STATE_JSON")"
        if vl_state_flush; then
          mv -f "$legacy_sel" "$legacy_sel.migrated" 2>/dev/null || true
          chmod 600 "$legacy_sel.migrated" 2>/dev/null || true
          vl_log INFO "Migrated v1 selected_codespace into state.json"
        fi
      else
        vl_log WARN "Ignored malformed v1 selected_codespace entry"
      fi
    fi
    [[ -e "$STATE_FILE" ]] || vl_state_flush
  fi
  # A freshly started process has no live SSH child: never report stale CONNECTED.
  case "$(vl_state_get connection_status "IDLE")" in
    CONNECTED|CONNECTING*|RECONNECTING*)
      vl_state_merge '{"connection_status": "IDLE (previous session closed)", "ssh_health": "UNTESTED"}' || true
      ;;
  esac
  vl_cache_load
}

vl_state_flush() {
  vl_atomic_write_str "$STATE_FILE" "$VL_STATE_JSON" || {
    vl_log ERROR "Failed to persist state to $STATE_FILE"
    return 1
  }
  return 0
}

vl_state_get() {
  local key="$1" default="${2-}"
  local val
  val="$(jq -r --arg k "$key" 'if .[$k] == null or .[$k] == "" then empty else .[$k] | tostring end' <<< "$VL_STATE_JSON" 2>/dev/null)"
  if [[ -z "$val" ]]; then printf '%s' "$default"; else printf '%s' "$val"; fi
}

# vl_state_set KEY JSON_VALUE   (JSON value, e.g. '"foo"', '0', 'null')
vl_state_set() {
  local key="$1" json_val="$2" updated
  if ! jq -e . >/dev/null 2>&1 <<< "$json_val"; then
    vl_log ERROR "Refusing invalid JSON state value for key=$key"
    return 1
  fi
  updated="$(jq -c --arg k "$key" --argjson v "$json_val" --arg now "$(vl_iso8601)" \
    '.[$k] = $v | .updated_at = $now' <<< "$VL_STATE_JSON")" || return 1
  VL_STATE_JSON="$updated"
  vl_state_flush
}

vl_state_set_str() {
  local key="$1" val="${2-}"
  vl_state_set "$key" "$(jq -nc --arg v "$val" '$v')"
}

# Merge an object of fields into state in a single atomic write.
vl_state_merge() {
  local obj="$1" updated
  updated="$(jq -c --argjson o "$obj" --arg now "$(vl_iso8601)" '. * $o | .updated_at = $now' <<< "$VL_STATE_JSON")" || return 1
  VL_STATE_JSON="$updated"
  vl_state_flush
}

vl_cache_load() {
  local cf="$CACHE_DIR/codespaces.json" mf="$CACHE_DIR/meta.json"
  if [[ -s "$cf" ]] && jq -e '.codespaces | type == "array"' "$cf" >/dev/null 2>&1; then
    VL_CACHE_JSON="$(cat "$cf")"
  fi
  if [[ -s "$mf" ]] && jq -e 'type == "object"' "$mf" >/dev/null 2>&1; then
    VL_CACHE_META_JSON="$(cat "$mf")"
  fi
}

vl_cache_save() {
  local raw_codespaces="$1" owner="$2" normalized meta now epoch
  now="$(vl_iso8601)"
  epoch="$(vl_now)"
  normalized="$(jq -c '
    {
      codespaces: [(.codespaces // [])[] | {
        name: (.name // ""),
        display_name: (.display_name // .name // ""),
        state: (.state // "Unknown"),
        repo: (.repository.full_name // "unknown"),
        repository_id: (.repository.id // null),
        branch: (.git_status.ref // ""),
        uncommitted: (.git_status.has_uncommitted_changes // false),
        unpushed: (.git_status.has_unpushed_changes // false),
        machine: (.machine.name // ""),
        machine_display: (.machine.display_name // ""),
        cpus: (.machine.cpus // 0),
        mem_gb: (((.machine.memory_in_bytes // 0) / 1073741824) | floor),
        storage_gb: (((.machine.storage_in_bytes // 0) / 1073741824) | floor),
        idle_timeout_minutes: (.idle_timeout_minutes // null),
        created_at: (.created_at // ""),
        last_used_at: (.last_used_at // ""),
        location: (.location // ""),
        web_url: (.web_url // ""),
        retention_period_minutes: (.retention_period_minutes // null),
        retention_expires_at: (.retention_expires_at // ""),
        devcontainer_path: (.devcontainer_path // ""),
        pending_operation: (if .pending_operation == null or .pending_operation == false then false else true end),
        tunnel_ready: (
          .state == "Available"
          and (.pending_operation == null or .pending_operation == false)
          and (((.connection.tunnelProperties // {}) |
            ((.connectAccessToken // "") | length > 0)
            and ((.managePortsAccessToken // "") | length > 0)
            and ((.serviceUri // "") | length > 0)
            and ((.tunnelId // "") | length > 0)
            and ((.clusterId // "") | length > 0)
            and ((.domain // "") | length > 0)))
        ),
        prebuild: (.prebuild // null)
      }]
    } |
    .total_count = (.codespaces | length) |
    .running = ([.codespaces[] | select(.state == "Available")] | length) |
    .stopped = ([.codespaces[] | select(.state == "Shutdown")] | length) |
    .other = (.total_count - .running - .stopped)
  ' <<< "$raw_codespaces")" || return 1

  meta="$(jq -nc --arg owner "$owner" --arg now "$now" --argjson epoch "$epoch" \
    '{owner: $owner, fetched_at: $now, fetched_epoch: $epoch, stale: false, last_error: ""}')"

  VL_CACHE_JSON="$normalized"
  VL_CACHE_META_JSON="$meta"
  vl_atomic_write_str "$CACHE_DIR/codespaces.json" "$VL_CACHE_JSON" || return 1
  vl_atomic_write_str "$CACHE_DIR/meta.json" "$VL_CACHE_META_JSON" || return 1
  return 0
}

vl_cache_mark_stale() {
  local err="${1:-offline}" updated
  updated="$(jq -c --arg e "$err" '.stale = true | .last_error = $e' <<< "$VL_CACHE_META_JSON")" || return 1
  VL_CACHE_META_JSON="$updated"
  vl_atomic_write_str "$CACHE_DIR/meta.json" "$VL_CACHE_META_JSON"
}

vl_cache_belongs_to_user() {
  local user="$1" owner
  owner="$(jq -r '.owner // ""' <<< "$VL_CACHE_META_JSON")"
  [[ -n "$user" && "$owner" == "$user" ]]
}

# Called on disconnect or account switch so one account never sees another's targets.
vl_account_reset() {
  local cf="$CACHE_DIR/codespaces.json" mf="$CACHE_DIR/meta.json"
  rm -f "$cf" "$mf" 2>/dev/null || true
  VL_CACHE_JSON='{"codespaces":[],"total_count":0,"running":0,"stopped":0,"other":0}'
  VL_CACHE_META_JSON='{"owner":"","fetched_at":"","fetched_epoch":0,"stale":true,"last_error":""}'
  VL_STATE_JSON="$(vl_state_default_json)"
  vl_state_flush
}
