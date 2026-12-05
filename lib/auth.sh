# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — OpenHands API key authentication, secure storage & account settings.
[[ -n "${_VOIDLINK_AUTH_LOADED:-}" ]] && return 0
_VOIDLINK_AUTH_LOADED=1

VL_AUTH_STATUS="none"        # none | verified | offline
VL_KEY_ID=""
VL_KEY_NAME=""
VL_KEY_USER_ID=""
VL_KEY_ORG_ID=""
VL_KEY_AUTH_TYPE=""
VL_KEY_SCOPE_NOTE=""
VL_VALIDATED_AT=""
VL_AUTH_NOTICE=""
VL_AUTH_WARNING=""

# Trim whitespace/CRLF/quotes pasted from password managers or terminals.
vl_sanitize_key() {
  local k="${1-}"
  k="${k//$'\r'/}"
  k="${k//$'\n'/}"
  k="${k#"${k%%[![:space:]]*}"}"
  k="${k%"${k##*[![:space:]]}"}"
  if [[ ${#k} -ge 2 ]]; then
    if [[ "${k:0:1}" == '"' && "${k: -1}" == '"' ]]; then k="${k:1:${#k}-2}"; fi
    if [[ "${k:0:1}" == "'" && "${k: -1}" == "'" ]]; then k="${k:1:${#k}-2}"; fi
  fi
  # Allow OpenHands sk-oh-* keys and self-hosted opaque tokens (no internal whitespace).
  if [[ -z "$k" || ${#k} -lt 12 || ${#k} -gt 512 || "$k" =~ [[:space:]] ]]; then
    return 1
  fi
  case "$k" in *[\"\'\\]*) return 1 ;; esac
  printf '%s' "$k"
}

vl_key_fingerprint() {
  local k="$1" tail
  tail="${k: -4}"
  if [[ "$k" == sk-oh-* ]]; then
    printf 'sk-oh-…%s' "$tail"
  else
    printf '%s…%s' "${k:0:3}" "$tail"
  fi
}

vl_key_hash_id() {
  if vl_have sha256sum; then
    printf '%s' "$1" | sha256sum | cut -c1-16
  else
    printf '%s' "$1" | cksum | awk '{print $1}'
  fi
}

# Validate an OpenHands key against the real Cloud API.
# Tries v1 GET /api/keys/current first; legacy unbound keys return 400 there, in which
# case we fall back to GET /api/organizations, then GET /api/user/info, then GET /api/v1/settings.
vl_auth_validate() {
  local candidate="$1" save_prev="${2:-}" body="" rc=0 code="" kind=""
  candidate="$(vl_sanitize_key "$candidate")" || {
    VL_AUTH_STATUS="none"
    VL_LAST_HTTP_KIND="bad_format"
    VL_LAST_HTTP_ERROR="Invalid OpenHands API key format (expected sk-oh-…, 12–512 chars, no spaces)."
    return 96
  }

  local old_key="${VL_OH_KEY:-}"
  VL_OH_KEY="$candidate"
  VL_ORG_ID="${VOIDLINK_ORG_ID:-}"

  # Call vl_http_request DIRECTLY (never via "$(vl_cloud_get ...)" subshell) so
  # VL_LAST_HTTP_CODE / KIND / ERROR remain visible in this shell for fallback decisions.
  rc=0
  vl_http_request cloud GET "$VOIDLINK_API_BASE/api/keys/current" "" 20 0 || rc=$?
  body="$(cat "${VL_HTTP_BODY_FILE:-/dev/null}" 2>/dev/null || true)"
  code="$VL_LAST_HTTP_CODE"
  kind="$VL_LAST_HTTP_KIND"
  if (( rc == 0 )) && jq -e 'type == "object"' <<< "$body" >/dev/null 2>&1; then
    VL_API_GEN="v1"
    VL_KEY_ID="$(jq -r '.id // .key_id // ""' <<< "$body")"
    VL_KEY_NAME="$(jq -r '.name // ""' <<< "$body")"
    VL_KEY_USER_ID="$(jq -r '.user_id // ""' <<< "$body")"
    VL_KEY_ORG_ID="$(jq -r '.org_id // ""' <<< "$body")"
    VL_KEY_AUTH_TYPE="$(jq -r '.auth_type // "api_key"' <<< "$body")"
    VL_KEY_SCOPE_NOTE="scoped"
  elif [[ "$kind" == "auth" ]]; then
    if [[ -z "$save_prev" ]]; then VL_OH_KEY="$old_key"; fi
    VL_AUTH_STATUS="none"
    return 91
  elif [[ "$code" == "400" || "$code" == "404" ]]; then
    # Legacy Cloud key without org binding, or v0 Cloud deployment.
    rc=0
    local org_body=""
    vl_http_request cloud GET "$VOIDLINK_API_BASE/api/organizations" "" 20 0 || rc=$?
    org_body="$(cat "${VL_HTTP_BODY_FILE:-/dev/null}" 2>/dev/null || true)"
    if (( rc == 0 )) && jq -e 'type == "object" or type == "array"' <<< "$org_body" >/dev/null 2>&1; then
      VL_API_GEN="v1"
      VL_KEY_SCOPE_NOTE="legacy (unscoped)"
      VL_KEY_AUTH_TYPE="legacy_api_key"
      VL_KEY_ORG_ID="$(jq -r '.current_org_id // .items[0].id // .[0].id // ""' <<< "$org_body")"
      local me="" me_rc=0
      if [[ -n "$VL_KEY_ORG_ID" && "$VL_KEY_ORG_ID" != "null" ]]; then
        vl_http_request cloud GET "$VOIDLINK_API_BASE/api/organizations/$(vl_urlencode "$VL_KEY_ORG_ID")/me" "" 20 0 || me_rc=$?
        if (( me_rc == 0 )); then
          me="$(cat "${VL_HTTP_BODY_FILE:-/dev/null}" 2>/dev/null || true)"
          VL_KEY_USER_ID="$(jq -r '.user_id // ""' <<< "$me" 2>/dev/null || true)"
        fi
      fi
      VL_KEY_ID="$(vl_key_hash_id "$candidate")"
      VL_KEY_NAME="legacy-key"
      VL_LAST_HTTP_ERROR=""
    else
      rc=0
      local u_body=""
      vl_http_request cloud GET "$VOIDLINK_API_BASE/api/user/info" "" 20 0 || rc=$?
      u_body="$(cat "${VL_HTTP_BODY_FILE:-/dev/null}" 2>/dev/null || true)"
      if (( rc == 0 )) && jq -e 'type == "object"' <<< "$u_body" >/dev/null 2>&1; then
        VL_API_GEN="v0"
        VL_KEY_SCOPE_NOTE="v0 cloud"
        VL_KEY_AUTH_TYPE="session_or_legacy"
        VL_KEY_ID="$(jq -r '.id // .user_id // ""' <<< "$u_body")"
        VL_KEY_USER_ID="$VL_KEY_ID"
        VL_KEY_NAME="$(jq -r '.login // .name // .email // "openhands-user"' <<< "$u_body")"
        [[ -n "$VL_KEY_ID" ]] || VL_KEY_ID="$(vl_key_hash_id "$candidate")"
      elif [[ "$VL_LAST_HTTP_KIND" == "auth" ]]; then
        if [[ -z "$save_prev" ]]; then VL_OH_KEY="$old_key"; fi
        VL_AUTH_STATUS="none"
        return 91
      elif [[ "$VL_LAST_HTTP_KIND" == "not_found" ]]; then
        # Self-hosted agent-server / enterprise exposing only /api/v1/settings.
        rc=0
        vl_http_request cloud GET "$VOIDLINK_API_BASE/api/v1/settings" "" 20 0 || rc=$?
        if (( rc == 0 )); then
          VL_API_GEN="v1"
          VL_KEY_SCOPE_NOTE="settings-verified"
          VL_KEY_AUTH_TYPE="bearer"
          VL_KEY_ID="$(vl_key_hash_id "$candidate")"
          VL_KEY_USER_ID=""
          VL_KEY_NAME="openhands"
        else
          if [[ -z "$save_prev" ]]; then VL_OH_KEY="$old_key"; fi
          VL_AUTH_STATUS="none"
          return "$rc"
        fi
      else
        if [[ -z "$save_prev" ]]; then VL_OH_KEY="$old_key"; fi
        VL_AUTH_STATUS="none"
        return "$rc"
      fi
    fi
  else
    if [[ -z "$save_prev" ]]; then VL_OH_KEY="$old_key"; fi
    VL_AUTH_STATUS="none"
    return "$rc"
  fi

  [[ -n "$VL_KEY_ID" && "$VL_KEY_ID" != "null" ]] || VL_KEY_ID="$(vl_key_hash_id "$candidate")"
  [[ -n "$VL_KEY_USER_ID" && "$VL_KEY_USER_ID" != "null" ]] || VL_KEY_USER_ID="$VL_KEY_ID"
  # Explicit org override wins; otherwise use the key's own org_id from Cloud so org-scoped
  # keys send X-Org-Id automatically. Personal keys have empty org_id (Cloud infers default).
  if [[ -n "${VOIDLINK_ORG_ID:-}" ]]; then
    VL_ORG_ID="$VOIDLINK_ORG_ID"
  elif [[ -n "${VL_KEY_ORG_ID:-}" && "$VL_KEY_ORG_ID" != "null" ]]; then
    VL_ORG_ID="$VL_KEY_ORG_ID"
  fi
  VL_AUTH_STATUS="verified"
  VL_ACTIVE_KEY_SOURCE="validated"
  VL_VALIDATED_AT="$(vl_iso8601)"
  VL_LAST_HTTP_ERROR=""
  return 0
}

vl_auth_save() {
  local key="$1" meta
  key="$(vl_sanitize_key "$key")" || return 96
  local tmp
  tmp="$(vl_tmpfile staged_key)" || return 1
  printf '%s' "$key" > "$tmp"
  chmod 600 "$tmp" 2>/dev/null || true
  mkdir -p "$VOIDLINK_CRED_DIR" && chmod 700 "$VOIDLINK_CRED_DIR"
  if ! mv -f "$tmp" "$KEY_FILE"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 600 "$KEY_FILE" 2>/dev/null || true
  # Verify on-disk round-trip before declaring saved.
  if [[ "$(cat "$KEY_FILE" 2>/dev/null)" != "$key" ]]; then
    vl_log ERROR "Saved OpenHands key failed read-back verification"
    return 1
  fi
  meta="$(jq -nc \
    --arg status "verified" \
    --arg key_id "$VL_KEY_ID" \
    --arg key_name "$VL_KEY_NAME" \
    --arg user_id "$VL_KEY_USER_ID" \
    --arg org_id "$VL_KEY_ORG_ID" \
    --arg auth_type "$VL_KEY_AUTH_TYPE" \
    --arg scope "$VL_KEY_SCOPE_NOTE" \
    --arg api_gen "$VL_API_GEN" \
    --arg api_base "$VOIDLINK_API_BASE" \
    --arg fp "$(vl_key_fingerprint "$key")" \
    --arg validated_at "$VL_VALIDATED_AT" \
    '{schema_version: 3, provider: "openhands", status: $status, key_id: $key_id, key_name: $key_name,
      user_id: $user_id, org_id: $org_id, auth_type: $auth_type, scope: $scope, api_gen: $api_gen,
      api_base: $api_base, fingerprint: $fp, validated_at: $validated_at}')"
  vl_atomic_write_str "$AUTH_FILE" "$meta" || return 1
  VL_OH_KEY="$key"
  VL_ACTIVE_KEY_SOURCE="file"
  return 0
}

vl_auth_load_saved() {
  # Environment override (never saved unless VOIDLINK_SAVE_ENV_KEY=1).
  local env_key="${VOIDLINK_OH_KEY:-${OPENHANDS_API_KEY:-}}"
  if [[ -n "$env_key" ]]; then
    local clean
    if clean="$(vl_sanitize_key "$env_key")"; then
      VL_OH_KEY="$clean"
      VL_ACTIVE_KEY_SOURCE="env"
      if [[ -f "$AUTH_FILE" ]] && jq -e 'type == "object"' "$AUTH_FILE" >/dev/null 2>&1; then
        VL_KEY_ID="$(jq -r '.key_id // ""' "$AUTH_FILE")"
        VL_KEY_NAME="$(jq -r '.key_name // ""' "$AUTH_FILE")"
        VL_KEY_USER_ID="$(jq -r '.user_id // ""' "$AUTH_FILE")"
        VL_KEY_ORG_ID="$(jq -r '.org_id // ""' "$AUTH_FILE")"
        VL_VALIDATED_AT="$(jq -r '.validated_at // ""' "$AUTH_FILE")"
        VL_AUTH_STATUS="$(jq -r '.status // "offline"' "$AUTH_FILE")"
      else
        VL_AUTH_STATUS="offline"
        VL_KEY_ID="$(vl_key_hash_id "$clean")"
      fi
      if [[ -n "${VOIDLINK_ORG_ID:-}" ]]; then
        VL_ORG_ID="$VOIDLINK_ORG_ID"
      elif [[ -n "${VL_KEY_ORG_ID:-}" && "$VL_KEY_ORG_ID" != "null" ]]; then
        VL_ORG_ID="$VL_KEY_ORG_ID"
      fi
      if [[ "${VOIDLINK_SAVE_ENV_KEY:-0}" == "1" ]]; then
        if vl_auth_validate "$clean" keep; then vl_auth_save "$clean" || true; fi
      fi
      return 0
    fi
  fi

  [[ -f "$KEY_FILE" ]] || { VL_AUTH_STATUS="none"; return 1; }
  local raw clean
  raw="$(cat "$KEY_FILE" 2>/dev/null || true)"
  if ! clean="$(vl_sanitize_key "$raw")"; then
    VL_AUTH_STATUS="none"
    VL_AUTH_NOTICE="Saved OpenHands key file is malformed; please re-authenticate."
    return 1
  fi
  VL_OH_KEY="$clean"
  VL_ACTIVE_KEY_SOURCE="file"
  if [[ -f "$AUTH_FILE" ]] && jq -e 'type == "object" and .provider == "openhands"' "$AUTH_FILE" >/dev/null 2>&1; then
    local saved_base
    saved_base="$(jq -r '.api_base // ""' "$AUTH_FILE")"
    if [[ -z "${VOIDLINK_API_BASE_SET:-}" && -n "$saved_base" ]]; then
      VOIDLINK_API_BASE="$saved_base"
    fi
    VL_KEY_ID="$(jq -r '.key_id // ""' "$AUTH_FILE")"
    VL_KEY_NAME="$(jq -r '.key_name // ""' "$AUTH_FILE")"
    VL_KEY_USER_ID="$(jq -r '.user_id // ""' "$AUTH_FILE")"
    VL_KEY_ORG_ID="$(jq -r '.org_id // ""' "$AUTH_FILE")"
    VL_KEY_AUTH_TYPE="$(jq -r '.auth_type // ""' "$AUTH_FILE")"
    VL_KEY_SCOPE_NOTE="$(jq -r '.scope // ""' "$AUTH_FILE")"
    VL_API_GEN="$(jq -r '.api_gen // "v1"' "$AUTH_FILE")"
    VL_VALIDATED_AT="$(jq -r '.validated_at // ""' "$AUTH_FILE")"
    VL_AUTH_STATUS="$(jq -r 'if .status == "verified" then "verified" else "offline" end' "$AUTH_FILE")"
  else
    VL_AUTH_STATUS="offline"
    VL_KEY_ID="$(vl_key_hash_id "$clean")"
  fi
  if [[ -n "${VOIDLINK_ORG_ID:-}" ]]; then
    VL_ORG_ID="$VOIDLINK_ORG_ID"
  elif [[ -n "${VL_KEY_ORG_ID:-}" && "$VL_KEY_ORG_ID" != "null" ]]; then
    VL_ORG_ID="$VL_KEY_ORG_ID"
  fi
  return 0
}

# Revalidate saved key on startup: transient outage keeps key (OFFLINE mode);
# a real HTTP 401 quarantines the rejected key so it is never silently reused.
vl_auth_startup_check() {
  [[ -n "${VL_OH_KEY:-}" ]] || return 1
  local rc=0
  vl_auth_validate "$VL_OH_KEY" keep || rc=$?
  if (( rc == 0 )); then
    vl_auth_save "$VL_OH_KEY" || true
    return 0
  fi
  if (( rc == 91 )); then
    local qfile
    qfile="$KEY_FILE.rejected.$(vl_now)"
    if [[ "$VL_ACTIVE_KEY_SOURCE" == "file" && -f "$KEY_FILE" ]]; then
      mv -f "$KEY_FILE" "$qfile" 2>/dev/null || true
      chmod 600 "$qfile" 2>/dev/null || true
    fi
    rm -f "$AUTH_FILE" 2>/dev/null || true
    VL_AUTH_STATUS="none"
    VL_OH_KEY=""
    VL_ACTIVE_KEY_SOURCE="none"
    vl_account_reset >/dev/null 2>&1 || true
    VL_AUTH_NOTICE="OpenHands rejected the saved API key (HTTP 401 — revoked or invalid). Enter a valid key."
    vl_log WARN "Saved OpenHands API key rejected with 401; quarantined"
    return 91
  fi
  if [[ -n "$VL_KEY_ID" ]]; then
    VL_AUTH_STATUS="offline"
    VL_AUTH_WARNING="OpenHands API unreachable (${VL_LAST_HTTP_KIND}); running from saved metadata. Live actions will retry."
    vl_telem_mark_stale "$VL_LAST_HTTP_ERROR" >/dev/null 2>&1 || true
    return 97
  fi
  VL_AUTH_STATUS="none"
  return "$rc"
}

# First-launch (or re-auth) hidden API key prompt. Saves ONLY after live verification.
vl_auth_prompt() {
  local reason="${1:-}" key="" rc=0 attempts=0
  vl_clear
  vl_render_wallpaper_banner
  printf '\n'
  vl_panel_begin "OPENHANDS UPLINK KEY" "FIRST LAUNCH / RE-AUTH"
  [[ -z "$reason" ]] || vl_panel_line "${C_WARN}$(vl_truncate "$reason" $(( VL_W - 6 )))${C_PANEL}"
  vl_panel_line "${C_TEXT}Enter your OpenHands API key (${C_ICE}sk-oh-…${C_TEXT}).${C_PANEL}"
  vl_panel_line "${C_MUTED}Create/manage keys at https://app.all-hands.dev/settings/api-keys${C_PANEL}"
  vl_panel_line "${C_MUTED}Verified live before saving to credentials/openhands_key (0600).${C_PANEL}"
  vl_panel_line "${C_MUTED}Nothing is executed on this phone; it only controls your sandbox.${C_PANEL}"
  vl_panel_end

  while (( attempts < 3 )); do
    attempts=$(( attempts + 1 ))
    key=""
    if vl_dialog_available && [[ "${VOIDLINK_FORCE_NATIVE_AUTH:-0}" != "1" ]]; then
      vl_dialog_passwordbox "OpenHands API Key" "Paste your OpenHands API key (sk-oh-…).\nLeave blank / Cancel to abort." key || return 1
    else
      printf '\n'
      vl_read_secret "  ${C_CRIMSON}${C_BOLD}OPENHANDS API KEY${C_RESET} ${C_MUTED}(hidden):${C_RESET} " key || return 1
    fi
    [[ -n "${key//[[:space:]]/}" ]] || { vl_notify WARN "No key entered — authentication cancelled."; return 1; }

    vl_spinner_start "Verifying OpenHands API key with ${VOIDLINK_API_BASE#https://}"
    rc=0
    vl_auth_validate "$key" keep || rc=$?
    if (( rc == 0 )); then
      if vl_auth_save "$key"; then
        vl_spinner_stop OK "Authenticated with OpenHands (${VL_KEY_SCOPE_NOTE}, key $(vl_key_fingerprint "$key"))."
        VL_AUTH_NOTICE=""
        VL_AUTH_WARNING=""
        vl_state_set_str api_gen "$VL_API_GEN" || true
        return 0
      fi
      vl_spinner_stop FAIL "Key verified but could not be written securely to $KEY_FILE."
      return 1
    fi
    vl_spinner_stop ""
    case "$rc" in
      91) vl_notify ERROR "OpenHands rejected this key (HTTP 401 Unauthorized). Nothing was saved." ;;
      92) vl_notify ERROR "OpenHands account quota/billing block (HTTP 402): ${VL_LAST_HTTP_ERROR}" ;;
      96) vl_notify ERROR "${VL_LAST_HTTP_ERROR}" ;;
      *)  vl_notify ERROR "Could not verify key (${VL_LAST_HTTP_KIND}): ${VL_LAST_HTTP_ERROR}" ;;
    esac
    if (( rc != 91 && rc != 96 )); then
      vl_notify WARN "Check internet/DNS or set VOIDLINK_API_BASE for a self-hosted OpenHands server."
    fi
  done
  return 1
}

vl_require_live_auth() {
  if [[ -z "${VL_OH_KEY:-}" ]]; then
    vl_notify ERROR "Not authenticated. Configure your OpenHands API key first ([11])."
    VL_ERROR_SHOWN=1
    return 96
  fi
  if [[ "$VL_AUTH_STATUS" == "offline" ]]; then
    local rc=0
    vl_spinner_start "Revalidating OpenHands connectivity"
    vl_auth_validate "$VL_OH_KEY" keep || rc=$?
    if (( rc == 0 )); then
      vl_auth_save "$VL_OH_KEY" || true
      vl_spinner_stop ""
      return 0
    fi
    vl_spinner_stop ""
    if (( rc == 91 )); then
      vl_auth_startup_check || true
    fi
    vl_notify ERROR "OpenHands unreachable (${VL_LAST_HTTP_KIND}): ${VL_LAST_HTTP_ERROR}"
    VL_ERROR_SHOWN=1
    return "$rc"
  fi
  return 0
}

vl_auth_settings_menu() {
  local choice="" fp="none" mode="none" kmode="none"
  [[ -z "${VL_OH_KEY:-}" ]] || fp="$(vl_key_fingerprint "$VL_OH_KEY")"
  [[ ! -f "$KEY_FILE" ]] || mode="$(vl_perms "$KEY_FILE")"
  [[ ! -f "$SSH_KEY_PATH" ]] || kmode="$(vl_perms "$SSH_KEY_PATH")"
  while true; do
    vl_clear
    vl_render_brand
    printf '\n'
    vl_panel_begin "API KEY & SECURITY" "OPENHANDS"
    vl_kv "STATUS" "$( [[ "$VL_AUTH_STATUS" == "verified" ]] && printf '%b%s VERIFIED%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" || printf '%b%s%b' "$C_WARN" "${VL_AUTH_STATUS^^}" "$C_PANEL" )"
    vl_kv "KEY" "${C_ICE}${fp}${C_PANEL}  ${C_MUTED}source:${VL_ACTIVE_KEY_SOURCE} file:${mode}${C_PANEL}"
    vl_kv "KEY ID" "${C_TEXT}$(vl_truncate "${VL_KEY_ID:-unknown}" $(( VL_W - 15 )))${C_PANEL}"
    vl_kv "NAME" "$(vl_truncate "${VL_KEY_NAME:-unknown}" $(( VL_W - 15 )))"
    vl_kv "USER" "$(vl_truncate "${VL_KEY_USER_ID:-unknown}" $(( VL_W - 15 )))"
    vl_kv "ORG" "$(vl_truncate "${VL_KEY_ORG_ID:-default/personal}" $(( VL_W - 15 )))"
    vl_kv "SCOPE" "${VL_KEY_SCOPE_NOTE:-unknown}  ${C_MUTED}api:${VL_API_GEN}${C_PANEL}"
    vl_kv "API" "${C_CYAN}$(vl_truncate "$VOIDLINK_API_BASE" $(( VL_W - 15 )))${C_PANEL}"
    vl_kv "CHECKED" "${VL_VALIDATED_AT:-never}"
    vl_kv "SSH KEY" "${kmode}  ${C_MUTED}session keys: RAM/tmpfs only${C_PANEL}"
    vl_panel_end
    printf '\n'
    vl_panel_begin "SECURITY ACTIONS" ""
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Revalidate key live with OpenHands"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Replace OpenHands API key"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Set custom API base / X-Org-Id (self-hosted / org)"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Rotate local controller SSH keypair"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Apply VOIDLINK Termux color palette (with backup)"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back to dashboard"
    vl_panel_end
    vl_read_line "\n  ${C_CRIMSON}${C_BOLD}SECURITY${C_RESET} ${C_MUTED}▸${C_RESET} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    case "$choice" in
      0|"") return 0 ;;
      1)
        vl_spinner_start "Revalidating OpenHands API key"
        if vl_auth_validate "${VL_OH_KEY:-}" keep && vl_auth_save "$VL_OH_KEY"; then
          vl_spinner_stop OK "Key verified live at $VL_VALIDATED_AT."
        else
          vl_spinner_stop FAIL "Validation failed (${VL_LAST_HTTP_KIND}): ${VL_LAST_HTTP_ERROR}"
        fi
        vl_pause
        ;;
      2)
        if vl_auth_prompt "Enter a replacement OpenHands API key."; then
          vl_account_reset >/dev/null 2>&1 || true
          return 0
        fi
        vl_pause
        ;;
      3)
        local new_base="" new_org=""
        vl_read_line "  API base [${VOIDLINK_API_BASE}]: " new_base || return 0
        if [[ -n "$new_base" ]]; then
          new_base="${new_base%/}"
          if vl_http_url_allowed "$new_base/x"; then
            VOIDLINK_API_BASE="$new_base"
          else
            vl_notify ERROR "Only https:// (or loopback http://) API bases are allowed."
          fi
        fi
        vl_read_line "  X-Org-Id (blank = personal/default): " new_org || return 0
        VOIDLINK_ORG_ID="$new_org"
        VL_ORG_ID="$new_org"
        if [[ -n "${VL_OH_KEY:-}" ]]; then
          vl_auth_validate "$VL_OH_KEY" keep && vl_auth_save "$VL_OH_KEY" && vl_notify OK "API endpoint & org saved." || vl_notify ERROR "${VL_LAST_HTTP_ERROR}"
        fi
        vl_pause
        ;;
      4)
        if vl_confirm "Generate a new controller SSH keypair? Existing sandboxes re-authorize on next connect." "yes"; then
          rm -f "$SSH_KEY_PATH" "$SSH_KEY_PATH.pub"
          if declare -F vl_ensure_controller_key >/dev/null 2>&1 && vl_ensure_controller_key force; then
            kmode="$(vl_perms "$SSH_KEY_PATH")"
            vl_notify OK "New controller Ed25519 keypair generated (0600)."
          fi
        fi
        vl_pause
        ;;
      5)
        vl_termux_apply_theme || true
        vl_pause
        ;;
      *) vl_notify WARN "Choose 0-5."; sleep 1 ;;
    esac
  done
}

vl_auth_logout() {
  vl_clear
  vl_panel_begin "CLEAR LOCAL CREDENTIALS" "OPENHANDS"
  vl_panel_line "${C_TEXT}Deletes the saved OpenHands API key, controller SSH keypair,${C_PANEL}"
  vl_panel_line "${C_TEXT}local state, and ephemeral files on this phone.${C_PANEL}"
  vl_panel_line "${C_WARN}Your remote OpenHands sandboxes and off-sandbox vault snapshots are NOT deleted.${C_PANEL}"
  vl_panel_end
  printf '\n'
  vl_confirm "Clear saved OpenHands key and local controller state?" "yes" || {
    vl_notify INFO "Cancelled — credentials unchanged."
    vl_pause
    return 1
  }
  vl_auth_purge_local
  vl_notify OK "Local OpenHands key and controller state cleared. Remote computer untouched."
  vl_pause
  return 0
}

vl_auth_purge_local() {
  vl_stop_watchdog
  rm -f "$KEY_FILE" "$AUTH_FILE" "$SSH_KEY_PATH" "$SSH_KEY_PATH.pub" 2>/dev/null || true
  local f
  for f in "$VOIDLINK_CRED_DIR/openhands_key.rejected."*; do
    [[ ! -f "$f" ]] || rm -f -- "$f" 2>/dev/null || true
  done
  VL_OH_KEY=""
  VL_ACTIVE_KEY_SOURCE="none"
  VL_AUTH_STATUS="none"
  VL_KEY_ID="" VL_KEY_NAME="" VL_KEY_USER_ID="" VL_KEY_ORG_ID=""
  VL_VALIDATED_AT=""
  vl_account_reset
}
