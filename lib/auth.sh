# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — GitHub PAT authentication, permission verification & secure storage.
[[ -n "${_VOIDLINK_AUTH_LOADED:-}" ]] && return 0
_VOIDLINK_AUTH_LOADED=1

VL_AUTH_STATUS="none"       # none | verified | limited | offline | invalid
VL_USER_LOGIN=""
VL_USER_ID=""
VL_USER_NAME=""
VL_TOKEN_TYPE="none"
VL_TOKEN_EXPIRES=""
VL_TOKEN_SCOPES=""
VL_CS_ACCESS="unknown"      # yes | no | unknown
VL_VALIDATED_AT=""
VL_AUTH_NOTICE=""
VL_AUTH_WARNING=""

vl_sanitize_token() {
  local raw="${1-}"
  raw="${raw//$'\r'/}"
  raw="${raw//$'\n'/}"
  raw="${raw//[$' \t']/}"
  # Strip surrounding quotes occasionally introduced by copy/paste.
  if [[ "$raw" == \"*\" && ${#raw} -ge 2 ]]; then raw="${raw:1:-1}"; fi
  if [[ "$raw" == \'*\' && ${#raw} -ge 2 ]]; then raw="${raw:1:-1}"; fi
  if [[ ! "$raw" =~ ^[A-Za-z0-9_]{20,255}$ ]]; then
    return 1
  fi
  printf '%s' "$raw"
}

vl_auth_detect_type() {
  case "${1-}" in
    github_pat_*) printf 'fine-grained' ;;
    ghp_*)        printf 'classic' ;;
    gho_*|ghu_*)  printf 'oauth' ;;
    *)            printf 'custom' ;;
  esac
}

vl_parse_epoch() {
  local ts="${1-}" ep=""
  [[ -n "$ts" ]] || return 1
  ep="$(date -u -d "$ts" +%s 2>/dev/null)" && vl_is_uint "$ep" && { printf '%s' "$ep"; return 0; }
  ep="$(date -u -j -f '%Y-%m-%d %H:%M:%S %Z' "$ts" +%s 2>/dev/null)" && vl_is_uint "$ep" && { printf '%s' "$ep"; return 0; }
  ep="$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$ts" +%s 2>/dev/null)" && vl_is_uint "$ep" && { printf '%s' "$ep"; return 0; }
  return 1
}

vl_auth_update_expiry_warning() {
  VL_AUTH_WARNING=""
  [[ -n "$VL_TOKEN_EXPIRES" ]] || return 0
  local ep now diff hrs mins
  ep="$(vl_parse_epoch "$VL_TOKEN_EXPIRES")" || return 0
  now="$(vl_now)"
  diff=$(( ep - now ))
  if (( diff <= 0 )); then
    VL_AUTH_WARNING="Token expiration timestamp ($VL_TOKEN_EXPIRES) has passed — revalidate or replace token."
  elif (( diff < 86400 )); then
    hrs=$(( diff / 3600 ))
    mins=$(( (diff % 3600) / 60 ))
    VL_AUTH_WARNING="Token expires in ${hrs}h ${mins}m ($VL_TOKEN_EXPIRES)."
  fi
}

vl_auth_load_meta() {
  [[ -s "$AUTH_FILE" ]] || return 1
  jq -e 'type == "object"' "$AUTH_FILE" >/dev/null 2>&1 || return 1
  VL_USER_LOGIN="$(jq -r '.login // ""' "$AUTH_FILE")"
  VL_USER_ID="$(jq -r '.id // "" | tostring' "$AUTH_FILE")"
  VL_USER_NAME="$(jq -r '.name // ""' "$AUTH_FILE")"
  VL_TOKEN_TYPE="$(jq -r '.token_type // "custom"' "$AUTH_FILE")"
  VL_TOKEN_EXPIRES="$(jq -r '.expires_at // ""' "$AUTH_FILE")"
  VL_TOKEN_SCOPES="$(jq -r '.scopes // ""' "$AUTH_FILE")"
  VL_CS_ACCESS="$(jq -r '.codespace_access // "unknown"' "$AUTH_FILE")"
  VL_VALIDATED_AT="$(jq -r '.validated_at // ""' "$AUTH_FILE")"
  if [[ "$VL_AUTH_STATUS" == "none" && -n "$VL_VALIDATED_AT" ]]; then
    case "$VL_CS_ACCESS" in
      yes) VL_AUTH_STATUS="verified" ;;
      no)  VL_AUTH_STATUS="limited" ;;
    esac
  fi
  vl_auth_update_expiry_warning
  return 0
}

vl_auth_save_meta() {
  local json
  json="$(jq -nc \
    --arg login "$VL_USER_LOGIN" \
    --arg id "$VL_USER_ID" \
    --arg name "$VL_USER_NAME" \
    --arg token_type "$VL_TOKEN_TYPE" \
    --arg expires_at "$VL_TOKEN_EXPIRES" \
    --arg scopes "$VL_TOKEN_SCOPES" \
    --arg codespace_access "$VL_CS_ACCESS" \
    --arg validated_at "$VL_VALIDATED_AT" \
    --arg api_host "$VL_API_BASE" \
    '{login: $login, id: $id, name: $name, token_type: $token_type,
      expires_at: $expires_at, scopes: $scopes, codespace_access: $codespace_access,
      validated_at: $validated_at, api_host: $api_host}')" || return 1
  vl_atomic_write_str "$AUTH_FILE" "$json"
}

# Relocates a v1 ~/.config/voidlink/github_pat into credentials/token (0600).
# Never claims authentication: the caller still validates against GitHub /user.
vl_auth_migrate_legacy_token() {
  local legacy="$VOIDLINK_HOME/github_pat"
  [[ "$VOIDLINK_HOME" == "$HOME/.config/voidlink" ]] || return 1
  [[ ! -e "$TOKEN_FILE" && -s "$legacy" ]] || return 1
  [[ "$(vl_owner_uid "$legacy")" == "$(id -u)" ]] || return 1
  chmod 600 "$legacy" 2>/dev/null || true
  local raw clean
  raw="$(cat "$legacy" 2>/dev/null || true)"
  if ! clean="$(vl_sanitize_token "$raw")"; then
    vl_log WARN "Legacy v1 github_pat failed format check; left untouched"
    return 1
  fi
  vl_atomic_write_str "$TOKEN_FILE" "$clean" || return 1
  chmod 600 "$TOKEN_FILE" 2>/dev/null || true
  # Only remove the old copy after the new 0600 credential is verified on disk.
  if [[ "$(cat "$TOKEN_FILE" 2>/dev/null)" == "$clean" && "$(vl_perms "$TOKEN_FILE")" == "600" ]]; then
    rm -f "$legacy" 2>/dev/null || true
    vl_log INFO "Migrated v1 github_pat to credentials/token (pending GitHub validation)"
    VL_TOKEN="$clean"
    VL_ACTIVE_TOKEN_SOURCE="file"
    return 0
  fi
  return 1
}

vl_auth_load_token() {
  [[ -n "${VL_TOKEN:-}" ]] && return 0
  vl_auth_migrate_legacy_token && return 0
  if [[ -s "$TOKEN_FILE" ]]; then
    local raw clean
    raw="$(cat "$TOKEN_FILE" 2>/dev/null || true)"
    if clean="$(vl_sanitize_token "$raw")"; then
      VL_TOKEN="$clean"
      VL_ACTIVE_TOKEN_SOURCE="file"
      return 0
    fi
    vl_log WARN "Stored token file failed format check"
    return 1
  fi
  if [[ -n "${VOIDLINK_PAT:-}" ]]; then
    local clean
    if clean="$(vl_sanitize_token "$VOIDLINK_PAT")"; then
      VL_TOKEN="$clean"
      VL_ACTIVE_TOKEN_SOURCE="env"
      return 0
    fi
    VL_API_MESSAGE="VOIDLINK_PAT environment variable has an invalid format."
    return 1
  fi
  return 1
}

vl_auth_persist_token() {
  local token="$1"
  vl_atomic_write_str "$TOKEN_FILE" "$token" || {
    VL_API_MESSAGE="Failed to write credential file securely at $TOKEN_FILE"
    return 1
  }
  chmod 600 "$TOKEN_FILE" 2>/dev/null || true
  VL_TOKEN="$token"
  VL_ACTIVE_TOKEN_SOURCE="file"
  vl_auth_save_meta
}

# Validates candidate against GitHub /user and /user/codespaces.
# Returns: 0 full access | 1 bad credentials (401) | 2 missing Codespaces permission
#          3 network unreachable | 4 other HTTP error | 5 malformed token
vl_auth_validate() {
  local candidate="$1" clean prev_token
  if ! clean="$(vl_sanitize_token "$candidate")"; then
    VL_ERR_KIND="validation"
    VL_API_MESSAGE="Empty or malformed token. Paste a valid GitHub Personal Access Token (no spaces or line breaks)."
    return 5
  fi

  prev_token="${VL_TOKEN:-}"
  VL_TOKEN="$clean"
  VL_AUTH_WARNING=""

  if ! vl_api_request GET "/user"; then
    local kind="$VL_ERR_KIND"
    if [[ "$kind" == "auth" ]]; then
      VL_AUTH_STATUS="invalid"
      VL_API_MESSAGE="${VL_API_MESSAGE:-Bad credentials} (HTTP 401 — token is invalid, expired, or revoked)."
      [[ -z "$prev_token" ]] && VL_TOKEN=""
      return 1
    elif [[ "$kind" == "network" ]]; then
      VL_TOKEN="$prev_token"
      return 3
    else
      VL_TOKEN="$prev_token"
      return 4
    fi
  fi

  VL_USER_LOGIN="$(jq -r '.login // ""' "$VL_BODY_FILE")"
  VL_USER_ID="$(jq -r '.id // "" | tostring' "$VL_BODY_FILE")"
  VL_USER_NAME="$(jq -r '.name // ""' "$VL_BODY_FILE")"
  VL_TOKEN_TYPE="$(vl_auth_detect_type "$clean")"
  VL_TOKEN_EXPIRES="$VL_HDR_EXPIRES"
  VL_TOKEN_SCOPES="$VL_HDR_SCOPES"
  VL_VALIDATED_AT="$(vl_iso8601)"
  vl_auth_update_expiry_warning

  if [[ -z "$VL_USER_LOGIN" ]]; then
    VL_TOKEN="$prev_token"
    VL_ERR_KIND="unknown"
    VL_API_MESSAGE="GitHub /user response did not include an account login."
    return 4
  fi

  # Probe Codespaces permission using the official Codespaces list endpoint.
  if vl_api_request GET "/user/codespaces?per_page=1"; then
    VL_CS_ACCESS="yes"
    VL_AUTH_STATUS="verified"
    VL_TOKEN="$clean"
    vl_log INFO "Authenticated @$VL_USER_LOGIN ($VL_TOKEN_TYPE token); Codespaces permission verified"
    return 0
  fi

  local kind="$VL_ERR_KIND"
  if [[ "$kind" == "forbidden" || "$kind" == "not_found" ]]; then
    VL_CS_ACCESS="no"
    VL_AUTH_STATUS="limited"
    local remedy
    if [[ "$VL_TOKEN_TYPE" == "classic" ]]; then
      remedy="Classic PAT requires the 'codespace' scope (and SSO authorization if enforced by an organization)."
    elif [[ "$VL_TOKEN_TYPE" == "fine-grained" ]]; then
      remedy="Fine-grained PAT requires Account permissions -> Codespaces: Read and write, plus access to target repositories (Contents: Read)."
    else
      remedy="Token identity is valid, but GitHub denied /user/codespaces. Grant Codespaces read/write permission."
    fi
    VL_API_MESSAGE="${VL_API_MESSAGE} ${remedy}"
    VL_TOKEN="$clean"
    vl_log WARN "Identity @$VL_USER_LOGIN verified but Codespaces permission missing"
    return 2
  elif [[ "$kind" == "network" ]]; then
    VL_CS_ACCESS="unknown"
    VL_TOKEN="$prev_token"
    return 3
  fi

  VL_CS_ACCESS="unknown"
  VL_TOKEN="$clean"
  return 4
}

vl_auth_permission_help_text() {
  cat <<'EOF'
Fine-grained PAT : Settings -> Developer settings -> Personal access tokens ->
                   Fine-grained tokens -> Account permissions -> Codespaces = Read and write
                   + Repository access to the repos you will open (Contents: Read).
Classic PAT      : Enable the 'codespace' scope (and 'repo' to create Codespaces
                   on private repositories). Authorize SSO if your org requires it.
EOF
}

# Renders the native (non-dialog) authentication screen.
vl_render_auth_screen() {
  local err="${1-}"
  vl_clear
  vl_render_brand
  printf '\n'
  vl_panel_begin "SECURE AUTHENTICATION" "FIRST-LINK UPLINK"
  vl_panel_line "${C_BRIGHT}GitHub Personal Access Token required${C_PANEL}"
  vl_panel_line "${C_MUTED}Your token is validated directly against api.github.com.${C_PANEL}"
  vl_panel_line "${C_MUTED}Typing is hidden. Stored locally with mode 600 in Termux private home.${C_PANEL}"
  vl_panel_sep
  vl_panel_line "${C_EMBER}Fine-grained:${C_PANEL} Account perms ${G_PTR} Codespaces: Read and write"
  vl_panel_line "${C_EMBER}Classic PAT :${C_PANEL} Enable the 'codespace' scope (+ repo for private repos)"
  if [[ -n "$err" ]]; then
    vl_panel_sep
    vl_panel_line "${C_CRIMSON}${C_BOLD}[REJECTED / ERROR]${C_PANEL}"
    local wrapped="$err"
    while (( $(vl_visible_len "$wrapped") > VL_W - 6 )); do
      vl_panel_line "${C_EMBER}${wrapped:0:$((VL_W - 6))}${C_PANEL}"
      wrapped="${wrapped:$((VL_W - 6))}"
    done
    vl_panel_line "${C_EMBER}${wrapped}${C_PANEL}"
  fi
  vl_panel_end
  printf '\n'
}

# Popup loop. Returns 0 when authenticated (full or user-accepted limited), 1 on cancel.
vl_auth_popup() {
  local err_detail="${1-}" attempts=0 token="" rc=0 choice=""
  while true; do
    token=""
    if vl_dialog_available; then
      local msg="Paste your GitHub Personal Access Token.\nTyping is hidden. Never share your token."
      if [[ -n "$err_detail" ]]; then
        msg="${err_detail}\n\n${msg}"
      fi
      local h_lines=$(( VL_LINES ))
      if [[ -n "$err_detail" && "$h_lines" -ge 18 ]]; then
        vl_dialog_init_rc
        local w=$(( VL_COLS - 4 ))
        (( w > 68 )) && w=68
        vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" \
          --title " GITHUB AUTHENTICATION " --insecure \
          --passwordbox "$msg" 15 "$w"
        rc=$?
      else
        vl_dialog_password " GITHUB AUTHENTICATION " "$msg"
        rc=$?
      fi
      if (( rc == 125 )); then
        vl_render_auth_screen "$err_detail"
        vl_read_secret "  ${C_CRIMSON}GITHUB PAT${C_RESET} ${C_MUTED}(hidden, blank cancels)${C_RESET}: " token || return 1
      elif (( rc == 0 )); then
        token="$VL_DIALOG_RESULT"
      else
        vl_clear
        vl_log INFO "Authentication popup cancelled (dialog rc=$rc)"
        return 1
      fi
    else
      vl_render_auth_screen "$err_detail"
      vl_read_secret "  ${C_CRIMSON}GITHUB PAT${C_RESET} ${C_MUTED}(hidden, blank cancels)${C_RESET}: " token || return 1
    fi

    if [[ -z "${token//[$' \t\r\n']/}" ]]; then
      vl_clear
      return 1
    fi

    vl_clear
    vl_render_brand
    printf '\n'
    vl_spinner_start "Validating token with GitHub API (/user + /user/codespaces)"
    vl_auth_validate "$token"
    rc=$?
    vl_spinner_stop ""
    err_detail="$VL_API_MESSAGE"

    case "$rc" in
      0)
        if ! vl_auth_persist_token "$token"; then
          err_detail="$VL_API_MESSAGE"
          (( attempts++ ))
          continue
        fi
        # Clear other account's cached targets if the GitHub identity changed.
        vl_cache_belongs_to_user "$VL_USER_LOGIN" || vl_account_reset
        vl_notify OK "GitHub confirmed identity: @${VL_USER_LOGIN} — Codespaces access verified."
        if [[ -n "$VL_AUTH_WARNING" ]]; then
          vl_notify WARN "$VL_AUTH_WARNING"
        fi
        vl_pause
        return 0
        ;;
      2)
        vl_clear
        vl_render_brand
        printf '\n'
        vl_panel_begin "PERMISSION WARNING" "IDENTITY OK / CODESPACES DENIED"
        vl_panel_line "${C_OK}GitHub identity confirmed:${C_PANEL} @${VL_USER_LOGIN}"
        vl_panel_line "${C_WARN}Codespaces API access is NOT granted to this token.${C_PANEL}"
        vl_panel_sep
        while IFS= read -r line; do
          vl_panel_line "${C_MUTED}${line}${C_PANEL}"
        done < <(vl_auth_permission_help_text)
        vl_panel_end
        printf '\n  [1] Re-enter a token with Codespaces permission\n'
        printf '  [2] Save token and continue in LIMITED mode (discovery/start/stop disabled)\n'
        printf '  [0] Cancel\n'
        vl_read_line "  ${C_CRIMSON}CHOICE${C_RESET} ${G_PTR} " choice || return 1
        case "${choice//[$' \t\r']/}" in
          1) continue ;;
          2)
            vl_cache_belongs_to_user "$VL_USER_LOGIN" || vl_account_reset
            vl_auth_persist_token "$token" || return 1
            vl_notify WARN "Saved @${VL_USER_LOGIN} in LIMITED mode. Codespaces operations require permission."
            vl_pause
            return 0
            ;;
          *) return 1 ;;
        esac
        ;;
      3)
        vl_clear
        vl_notify ERROR "Network unreachable: $err_detail"
        printf '\n  %bVOIDLINK never claims authentication succeeded without GitHub confirmation.%b\n' "$C_MUTED" "$C_RESET"
        printf '  [1] Retry connection   [2] Re-enter token   [0] Cancel\n'
        vl_read_line "  ${C_CRIMSON}CHOICE${C_RESET} ${G_PTR} " choice || return 1
        case "${choice//[$' \t\r']/}" in
          1|2) continue ;;
          *) return 1 ;;
        esac
        ;;
      *)
        (( attempts++ ))
        vl_notify ERROR "${err_detail:-Token validation failed.}"
        if (( attempts >= 5 )); then
          vl_read_line "  ${C_WARN}5 failed attempts.${C_RESET} Press Enter to retry, or type q to cancel: " choice || return 1
          [[ "${choice,,}" == "q" ]] && return 1
          attempts=0
        else
          sleep 1
        fi
        ;;
    esac
  done
}

# Startup flow: preserve valid credentials offline; only quarantine on confirmed 401.
vl_auth_bootstrap() {
  VL_AUTH_NOTICE=""
  vl_auth_load_meta || true

  if ! vl_auth_load_token; then
    VL_AUTH_STATUS="none"
    if ! vl_auth_popup "${VL_API_MESSAGE:-}"; then
      vl_notify INFO "Authentication cancelled. Run 'voidlink' whenever you are ready to link GitHub."
      return 1
    fi
    return 0
  fi

  local cached_login="$VL_USER_LOGIN"
  vl_spinner_start "Verifying saved GitHub session"
  vl_auth_validate "$VL_TOKEN"
  local rc=$?
  vl_spinner_stop ""

  case "$rc" in
    0)
      vl_cache_belongs_to_user "$VL_USER_LOGIN" || vl_account_reset
      vl_auth_save_meta || true
      if [[ "$VL_ACTIVE_TOKEN_SOURCE" == "env" && "${VOIDLINK_SAVE_ENV_PAT:-0}" == "1" ]]; then
        vl_auth_persist_token "$VL_TOKEN" || true
      fi
      return 0
      ;;
    2)
      vl_cache_belongs_to_user "$VL_USER_LOGIN" || vl_account_reset
      vl_auth_save_meta || true
      VL_AUTH_NOTICE="Token is valid for @$VL_USER_LOGIN but lacks Codespaces permission. Use [10] Auth settings to replace it."
      return 0
      ;;
    3|4)
      # Network failure, rate limit, or 5xx: NEVER delete saved credentials.
      if [[ -n "$cached_login" ]]; then
        VL_AUTH_STATUS="offline"
        VL_USER_LOGIN="$cached_login"
        VL_AUTH_NOTICE="GitHub unreachable (${VL_ERR_KIND}): $VL_API_MESSAGE Saved credentials kept; cached data shown until reconnected."
        vl_cache_mark_stale "$VL_API_MESSAGE" || true
        return 0
      fi
      vl_notify WARN "$VL_API_MESSAGE"
      vl_auth_popup "Could not reach GitHub to verify saved token: $VL_API_MESSAGE"
      return $?
      ;;
    1)
      if [[ "$VL_ACTIVE_TOKEN_SOURCE" == "file" && -f "$TOKEN_FILE" ]]; then
        local rejected
        rejected="$TOKEN_FILE.rejected.$(vl_now)"
        mv -f "$TOKEN_FILE" "$rejected" 2>/dev/null || rm -f "$TOKEN_FILE"
        chmod 600 "$rejected" 2>/dev/null || true
        vl_log WARN "Quarantined 401-rejected token file at $rejected"
      fi
      VL_TOKEN=""
      VL_AUTH_STATUS="none"
      vl_clear
      vl_notify WARN "GitHub rejected the saved token (401 Bad credentials — expired or revoked). Please authenticate again."
      vl_auth_popup "Saved token was rejected by GitHub (401)."
      return $?
      ;;
  esac
  return 1
}

vl_auth_revalidate_interactive() {
  if ! vl_auth_load_token; then
    vl_auth_popup ""
    return $?
  fi
  vl_spinner_start "Revalidating GitHub identity & Codespaces permission"
  vl_auth_validate "$VL_TOKEN"
  local rc=$?
  vl_spinner_stop ""
  case "$rc" in
    0)
      vl_auth_save_meta || true
      vl_notify OK "Verified @${VL_USER_LOGIN} — Codespaces Read/Write available."
      ;;
    2)
      vl_auth_save_meta || true
      vl_notify WARN "Identity @${VL_USER_LOGIN} valid, but Codespaces access denied: $VL_API_MESSAGE"
      ;;
    3)
      VL_AUTH_STATUS="offline"
      vl_notify ERROR "Offline: $VL_API_MESSAGE"
      ;;
    1)
      VL_AUTH_STATUS="invalid"
      vl_notify ERROR "$VL_API_MESSAGE Use 'Replace token' below or [11] Disconnect."
      ;;
    *)
      vl_notify ERROR "$VL_API_MESSAGE"
      ;;
  esac
  return "$rc"
}

# Menu [10] — GitHub authentication settings.
vl_auth_settings() {
  while true; do
    vl_clear
    vl_render_brand
    printf '\n'
    local tok_len=0 src_desc=""
    if [[ -n "${VL_TOKEN:-}" ]]; then tok_len=${#VL_TOKEN}; fi
    case "$VL_ACTIVE_TOKEN_SOURCE" in
      file) src_desc="$TOKEN_FILE (mode $(vl_perms "$TOKEN_FILE"))" ;;
      env)  src_desc="Environment variable VOIDLINK_PAT (not written to disk)" ;;
      *)    src_desc="No credential loaded" ;;
    esac
    local exp_display="${VL_TOKEN_EXPIRES:-Not reported by GitHub}"
    [[ -n "$VL_AUTH_WARNING" ]] && exp_display="${exp_display} [WARNING: expiring soon]"

    local status_color="$C_OK"
    [[ "$VL_AUTH_STATUS" == "limited" ]] && status_color="$C_WARN"
    [[ "$VL_AUTH_STATUS" == "offline" || "$VL_AUTH_STATUS" == "none" || "$VL_AUTH_STATUS" == "invalid" ]] && status_color="$C_CRIMSON"

    vl_panel_begin "GITHUB AUTHENTICATION SETTINGS" "IDENTITY & CREDENTIALS"
    vl_kv "STATUS" "${status_color}${VL_AUTH_STATUS^^}${C_PANEL}"
    vl_kv "USER" "@${VL_USER_LOGIN:-none} ${C_MUTED}${VL_USER_NAME:+(}${VL_USER_NAME}${VL_USER_NAME:+)}${C_PANEL}"
    vl_kv "TOKEN" "${VL_TOKEN_TYPE} PAT (${tok_len} chars — value never displayed)"
    vl_kv "STORAGE" "$(vl_truncate "$src_desc" $(( VL_W - 14 )))"
    vl_kv "DIR MODE" "$(vl_perms "$VOIDLINK_CRED_DIR") ($VOIDLINK_CRED_DIR)"
    vl_kv "EXPIRES" "$exp_display"
    if [[ "$VL_TOKEN_TYPE" == "classic" ]]; then
      vl_kv "SCOPES" "${VL_TOKEN_SCOPES:-none reported}"
    else
      vl_kv "SCOPES" "Fine-grained permissions (checked live via /user/codespaces)"
    fi
    vl_kv "CS ACCESS" "${VL_CS_ACCESS^^}"
    vl_kv "CHECKED" "${VL_VALIDATED_AT:-never}"
    vl_panel_end
    printf '\n'
    printf '  %b[1]%b Revalidate token with GitHub now\n' "$C_CRIMSON$C_BOLD" "$C_RESET"
    printf '  %b[2]%b Replace Personal Access Token\n' "$C_CRIMSON$C_BOLD" "$C_RESET"
    printf '  %b[3]%b Permission setup & revocation instructions\n' "$C_CRIMSON$C_BOLD" "$C_RESET"
    printf '  %b[0]%b Back to dashboard\n' "$C_MUTED" "$C_RESET"
    local choice=""
    printf '\n'
    vl_read_line "  ${C_CRIMSON}AUTH${C_RESET} ${G_PTR} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    choice="${choice#0}"
    : "${choice:=0}"
    case "$choice" in
      1) vl_auth_revalidate_interactive || true; vl_pause ;;
      2)
        if vl_auth_popup ""; then
          vl_cs_refresh quiet >/dev/null 2>&1 || true
        fi
        ;;
      3)
        printf '\n'
        vl_auth_permission_help_text
        printf '\n  Revoke or rotate tokens at: https://github.com/settings/tokens\n'
        printf '  (Fine-grained: https://github.com/settings/personal-access-tokens)\n'
        vl_pause
        ;;
      0|"") return 0 ;;
      *)
        vl_notify WARN "Invalid auth-settings choice '${choice:0:16}'. Choose 0–3."
        sleep 1
        ;;
    esac
  done
}

# Menu [11] — Disconnect GitHub account.
vl_auth_disconnect() {
  if [[ "$VL_AUTH_STATUS" == "none" && ! -f "$TOKEN_FILE" && -z "${VL_TOKEN:-}" ]]; then
    vl_notify INFO "No GitHub account is currently connected."
    if vl_confirm "Authenticate with a GitHub PAT now?"; then
      vl_auth_popup "" || true
    fi
    return 0
  fi

  vl_clear
  vl_panel_begin "DISCONNECT GITHUB ACCOUNT" "LOCAL CREDENTIAL REMOVAL"
  vl_panel_line "${C_BRIGHT}Account:${C_PANEL} @${VL_USER_LOGIN:-unknown}"
  vl_panel_line "${C_MUTED}This removes the local token, cached identity, and selected target.${C_PANEL}"
  vl_panel_line "${C_MUTED}Your Codespaces on GitHub are NOT stopped or deleted.${C_PANEL}"
  vl_panel_line "${C_WARN}To invalidate the PAT itself, revoke it at github.com/settings/tokens.${C_PANEL}"
  vl_panel_end
  printf '\n'
  if ! vl_confirm "Disconnect @${VL_USER_LOGIN:-this account} from this device?"; then
    vl_notify INFO "Disconnect cancelled."
    return 0
  fi

  rm -f "$TOKEN_FILE" "$AUTH_FILE" 2>/dev/null || true
  VL_TOKEN=""
  VL_ACTIVE_TOKEN_SOURCE="none"
  VL_AUTH_STATUS="none"
  VL_USER_LOGIN="" VL_USER_ID="" VL_USER_NAME=""
  VL_TOKEN_TYPE="none" VL_TOKEN_EXPIRES="" VL_TOKEN_SCOPES=""
  VL_CS_ACCESS="unknown" VL_VALIDATED_AT="" VL_AUTH_WARNING=""
  vl_account_reset
  vl_log INFO "Disconnected GitHub account and removed local credentials"
  vl_notify OK "Local GitHub credential removed. Codespaces on GitHub were left untouched."
  printf '\n  [1] Link a GitHub token now   [2] Locked dashboard   [0] Exit\n'
  local choice=""
  vl_read_line "  ${C_CRIMSON}CHOICE${C_RESET} ${G_PTR} " choice || return 0
  case "${choice//[$' \t\r']/}" in
    1) vl_auth_popup "" || true ;;
    2) return 0 ;;
    *) exit 0 ;;
  esac
}
