# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — lightweight local controller state & non-secret telemetry cache.
# Holds NO sandbox files and NO session_api_key / bridge_token material.
[[ -n "${_VOIDLINK_PERSIST_LOADED:-}" ]] && return 0
_VOIDLINK_PERSIST_LOADED=1

VL_STATE_JSON=""
VL_TELEM_JSON='{}'
VL_TELEM_META_JSON='{"key_id":"","sandbox_id":"","fetched_at":"","fetched_epoch":0,"stale":true,"last_error":""}'

vl_state_default_json() {
  local pause_after="${VOIDLINK_IDLE_PAUSE_SECONDS:-$VOIDLINK_IDLE_PAUSE_SECONDS_DEFAULT}"
  vl_is_uint "$pause_after" || pause_after="$VOIDLINK_IDLE_PAUSE_SECONDS_DEFAULT"
  jq -nc --arg now "$(vl_iso8601)" --argjson pause "$pause_after" '{
    schema_version: 3,
    provider: "openhands",
    sandbox_id: "",
    conversation_id: "",
    api_gen: "v1",
    connection_status: "IDLE",
    transport: "none",
    link_started_epoch: 0,
    last_verified_at: "",
    last_remote_exit: null,
    last_error_kind: "none",
    reconnect_count: 0,
    recovery_status: "NONE",
    previous_sandbox_id: "",
    rotated_at: "",
    auto_pause_enabled: true,
    idle_pause_seconds: $pause,
    last_pause_at: "",
    last_pause_reason: "",
    last_resume_at: "",
    vault_generation: 0,
    vault_updated_at: "",
    vault_chunks: 0,
    vault_bytes: 0,
    snapshot_configured: false,
    snapshot_kind: "none",
    last_snapshot_at: "",
    last_restore_at: "",
    last_restore_status: "NONE",
    last_restore_detail: "",
    updated_at: $now
  }'
}

vl_state_init() {
  if [[ -s "$STATE_FILE" ]] && jq -e 'type == "object" and (.schema_version == 3)' "$STATE_FILE" >/dev/null 2>&1; then
    VL_STATE_JSON="$(cat "$STATE_FILE")"
  else
    if [[ -e "$STATE_FILE" ]]; then
      local backup
      backup="$STATE_FILE.pre-v3.$(vl_now)"
      # Back up old/corrupt state only after stripping any legacy secret-like fields.
      if jq -e 'type == "object"' "$STATE_FILE" >/dev/null 2>&1; then
        jq -c 'del(.token, .pat, .session_api_key, .tunnelProperties, .connection)' "$STATE_FILE" > "$backup" 2>/dev/null || true
        chmod 600 "$backup" 2>/dev/null || true
      else
        rm -f -- "$STATE_FILE" 2>/dev/null || true
      fi
      vl_log INFO "Reset state to schema v3 (OpenHands provider)"
    fi
    VL_STATE_JSON="$(vl_state_default_json)"
    vl_state_flush || true
  fi
  # A newly started controller process has no live SSH/WS child: never claim stale CONNECTED.
  case "$(vl_state_get connection_status "IDLE")" in
    CONNECTED|CONNECTING*|RECONNECTING*|STREAMING*)
      vl_state_merge '{"connection_status": "IDLE (previous session closed)", "transport": "none", "link_started_epoch": 0}' || true
      ;;
  esac
  VL_SANDBOX_ID="$(vl_state_get sandbox_id "")"
  VL_CONVERSATION_ID="$(vl_state_get conversation_id "")"
  VL_API_GEN="$(vl_state_get api_gen "v1")"
  vl_telem_load
}

vl_state_flush() {
  vl_atomic_write_str "$STATE_FILE" "$VL_STATE_JSON" || {
    vl_log ERROR "Failed to persist controller state to $STATE_FILE"
    return 1
  }
  return 0
}

vl_state_get() {
  local key="$1" default="${2-}" val
  val="$(jq -r --arg k "$key" 'if .[$k] == null or .[$k] == "" then empty else .[$k] | tostring end' <<< "$VL_STATE_JSON" 2>/dev/null)"
  if [[ -z "$val" ]]; then printf '%s' "$default"; else printf '%s' "$val"; fi
}

vl_state_set() {
  local key="$1" json_val="$2" updated
  if ! jq -e . >/dev/null 2>&1 <<< "$json_val"; then
    vl_log ERROR "Refusing invalid JSON state value for key=$key"
    return 1
  fi
  updated="$(jq -c --arg k "$key" --argjson v "$json_val" --arg now "$(vl_iso8601)" \
    '.[$k] = $v | del(.session_api_key, .token, .pat, .bridge_token, .password) | .updated_at = $now' <<< "$VL_STATE_JSON")" || return 1
  VL_STATE_JSON="$updated"
  vl_state_flush
}

vl_state_set_str() {
  local key="$1" val="${2-}"
  vl_state_set "$key" "$(jq -nc --arg v "$val" '$v')"
}

vl_state_merge() {
  local obj="$1" updated
  updated="$(jq -c --argjson o "$obj" --arg now "$(vl_iso8601)" '. * $o | del(.session_api_key, .token, .pat, .bridge_token, .password) | .updated_at = $now' <<< "$VL_STATE_JSON")" || return 1
  VL_STATE_JSON="$updated"
  vl_state_flush
}

# Telemetry cache holds ONLY non-secret host metrics (never session keys or files).
vl_telem_sanitize() {
  jq -c '{
    uid: (.uid // null),
    user: (.user // ""),
    root_mode: (.root_mode // "unknown"),
    hostname: (.hostname // ""),
    os_pretty: (.os_pretty // ""),
    kernel: (.kernel // ""),
    arch: (.arch // ""),
    cpus: (.cpus // 0),
    cpu_pct: (.cpu_pct // null),
    load1: (.load1 // null),
    mem_total_mb: (.mem_total_mb // 0),
    mem_used_mb: (.mem_used_mb // 0),
    mem_pct: (.mem_pct // null),
    disk_total_gb: (.disk_total_gb // 0),
    disk_used_gb: (.disk_used_gb // 0),
    disk_pct: (.disk_pct // null),
    boot_time: (.boot_time // 0),
    uptime_s: (.uptime_s // 0),
    server_uptime_s: (.server_uptime_s // 0),
    platform_idle_timeout_s: (.platform_idle_timeout_s // null),
    idle_s: (.idle_s // 0),
    active_clients: (.active_clients // 0),
    active_ssh: (.active_ssh // 0),
    busy: (.busy // false),
    busy_reasons: (.busy_reasons // []),
    pid1: (.pid1 // ""),
    systemd: (.systemd // false),
    cap_sys_admin: (.cap_sys_admin // false),
    userns: (.userns // false),
    chroot_ok: (.chroot_ok // false),
    kali_mode: (.kali_mode // "unknown"),
    workspace_dir: (.workspace_dir // "/workspace"),
    home: (.home // ""),
    agent_version: (.agent_version // ""),
    ssh_enabled: (.ssh_enabled // false),
    ssh_port: (.ssh_port // null),
    self_pause: (.self_pause // false)
  } | del(.session_api_key, .token, .bridge_token)' 2>/dev/null
}

vl_telem_load() {
  local tf="$CACHE_DIR/telemetry.json" mf="$CACHE_DIR/telemetry_meta.json"
  if [[ -s "$tf" ]] && jq -e 'type == "object"' "$tf" >/dev/null 2>&1; then
    VL_TELEM_JSON="$(vl_telem_sanitize < "$tf")"
  fi
  if [[ -s "$mf" ]] && jq -e 'type == "object"' "$mf" >/dev/null 2>&1; then
    VL_TELEM_META_JSON="$(cat "$mf")"
  fi
}

vl_telem_save() {
  local raw="$1" key_id="${2:-}" sbx="${3:-${VL_SANDBOX_ID:-}}" clean meta
  clean="$(vl_telem_sanitize <<< "$raw")" || return 1
  [[ -n "$clean" && "$clean" != "null" ]] || return 1
  meta="$(jq -nc --arg kid "$key_id" --arg sbx "$sbx" --arg now "$(vl_iso8601)" --argjson ep "$(vl_now)" \
    '{key_id: $kid, sandbox_id: $sbx, fetched_at: $now, fetched_epoch: $ep, stale: false, last_error: ""}')"
  VL_TELEM_JSON="$clean"
  VL_TELEM_META_JSON="$meta"
  vl_atomic_write_str "$CACHE_DIR/telemetry.json" "$VL_TELEM_JSON" || return 1
  vl_atomic_write_str "$CACHE_DIR/telemetry_meta.json" "$VL_TELEM_META_JSON" || return 1
  return 0
}

vl_telem_mark_stale() {
  local err="${1:-offline}"
  VL_TELEM_META_JSON="$(jq -c --arg e "$(vl_redact "$err")" '.stale = true | .last_error = $e' <<< "$VL_TELEM_META_JSON")"
  vl_atomic_write_str "$CACHE_DIR/telemetry_meta.json" "$VL_TELEM_META_JSON"
}

vl_telem_get() {
  local key="$1" default="${2-}" v
  v="$(jq -r --arg k "$key" 'if .[$k] == null or .[$k] == "" then empty else .[$k] | tostring end' <<< "$VL_TELEM_JSON" 2>/dev/null)"
  if [[ -z "$v" ]]; then printf '%s' "$default"; else printf '%s' "$v"; fi
}

vl_telem_age() {
  local ep
  ep="$(jq -r '.fetched_epoch // 0' <<< "$VL_TELEM_META_JSON")"
  vl_is_uint "$ep" || { printf '999999'; return 0; }
  local age=$(( $(vl_now) - ep ))
  (( age < 0 )) && age=0
  printf '%s' "$age"
}

vl_account_reset() {
  VL_REMOTE_HOME=""
  rm -f "$CACHE_DIR/telemetry.json" "$CACHE_DIR/telemetry_meta.json" 2>/dev/null || true
  VL_TELEM_JSON='{}'
  VL_TELEM_META_JSON='{"key_id":"","sandbox_id":"","fetched_at":"","fetched_epoch":0,"stale":true,"last_error":""}'
  VL_STATE_JSON="$(vl_state_default_json)"
  VL_SANDBOX_ID=""
  VL_CONVERSATION_ID=""
  VL_SESSION_KEY=""
  VL_BRIDGE_TOKEN=""
  VL_BRIDGE_BASIC=""
  VL_BRIDGE_AUTH_PLAIN=""
  VL_AGENT_READY=0
  VL_SSH_READY=0
  VL_LINK_ESTABLISHED=0
  vl_state_flush
}
