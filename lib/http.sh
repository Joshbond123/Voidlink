# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — secret-safe HTTP transport.
# - Headers/credentials are fed to `curl -q -K -` over stdin (never argv, never disk config).
# - JSON bodies are staged as 0600 files inside VL_RUNTIME_DIR and passed as @file so
#   secret payloads (credentials, commands) never appear in /proc/<curl>/cmdline.
[[ -n "${_VOIDLINK_HTTP_LOADED:-}" ]] && return 0
_VOIDLINK_HTTP_LOADED=1

VL_HTTP_BODY_FILE=""
VL_HTTP_HEADERS_FILE=""

# Validate that we never send credentials over cleartext HTTP to a remote host.
vl_http_url_allowed() {
  local url="$1"
  case "$url" in
    https://*|wss://*) return 0 ;;
    http://127.0.0.1:*|http://127.0.0.1/*|http://localhost:*|http://localhost/*|http://\[::1\]:*|ws://127.0.0.1:*|ws://localhost:*)
      return 0 ;;
    http://*|ws://*)
      [[ "${VOIDLINK_ALLOW_HTTP:-0}" == "1" ]] && return 0
      return 1 ;;
    *) return 1 ;;
  esac
}

# Extract a concise error message from an HTTP response body (redacted).
vl_http_extract_error() {
  local file="${1:-}" raw=""
  if [[ -n "$file" && -s "$file" ]]; then
    raw="$(jq -r 'if type == "object" then
      (.detail // .message // .error // .msg // "")
      | if type == "array" then (map(if type == "object" then (.msg // tostring) else tostring end) | join("; "))
        elif type == "object" then tostring else . end
      elif type == "string" then . else "" end' "$file" 2>/dev/null || true)"
    if [[ -z "$raw" ]]; then
      raw="$(head -c 300 "$file" 2>/dev/null | tr '\r\n' '  ' || true)"
    fi
  fi
  raw="${raw:0:240}"
  vl_redact "$raw"
}

vl_http_classify() {
  local code="$1" curl_rc="$2"
  if (( curl_rc == 28 )); then
    printf 'timeout'
    return 0
  fi
  if (( curl_rc != 0 )) || [[ "$code" == "000" || -z "$code" ]]; then
    printf 'network'
    return 0
  fi
  case "$code" in
    2*) printf 'ok' ;;
    400) printf 'bad_request' ;;
    401) printf 'auth' ;;
    402) printf 'quota' ;;
    403) printf 'forbidden' ;;
    404) printf 'not_found' ;;
    409) printf 'conflict' ;;
    422) printf 'unprocessable' ;;
    429) printf 'rate_limit' ;;
    5*) printf 'server' ;;
    *) printf 'http_error' ;;
  esac
}

# Persist last HTTP outcome in tmpfs (0600, secret-free diagnostic fields only) so callers that
# invoked vl_cloud_get/vl_bridge_req inside "$(...)" can recover accurate error kind/message
# via vl_http_load_last_status instead of reading stale parent-shell globals.
vl_http_save_last_status() {
  [[ -n "${VL_RUNTIME_DIR:-}" && -d "$VL_RUNTIME_DIR" ]] || return 0
  local f="$VL_RUNTIME_DIR/http_last" err="${VL_LAST_HTTP_ERROR:-}"
  err="${err//$'\t'/ }"; err="${err//$'\r'/ }"; err="${err//$'\n'/ }"
  ( umask 077; printf '%s\t%s\t%s\n' "${VL_LAST_HTTP_CODE:-000}" "${VL_LAST_HTTP_KIND:-none}" "${err:0:240}" > "$f.tmp" && mv -f "$f.tmp" "$f" ) 2>/dev/null || true
}

vl_http_load_last_status() {
  local f="${VL_RUNTIME_DIR:-}/http_last" c k e
  [[ -n "${VL_RUNTIME_DIR:-}" && -f "$f" ]] || return 0
  IFS=$'\t' read -r c k e < "$f" || return 0
  VL_LAST_HTTP_CODE="${c:-000}"
  VL_LAST_HTTP_KIND="${k:-none}"
  VL_LAST_HTTP_ERROR="${e:-}"
  return 0
}

# vl_http_request AUTH_MODE METHOD URL [BODY] [TIMEOUT_SEC] [RETRIES]
#   AUTH_MODE: cloud | runtime | bridge | none | basic:<base64>
#   BODY:      "" (none) | "-" (read stdin) | "@/path" (0600 file) | inline JSON text
# Returns 0 on HTTP 2xx (and curl_rc==0); non-zero otherwise.
# Sets: VL_HTTP_BODY_FILE, VL_HTTP_HEADERS_FILE, VL_LAST_HTTP_CODE, VL_LAST_HTTP_KIND, VL_LAST_HTTP_ERROR.
vl_http_request() {
  local rc=0
  _vl_http_request_impl "$@" || rc=$?
  vl_http_save_last_status
  return "$rc"
}

_vl_http_request_impl() {
  local auth_mode="$1" method="$2" url="$3" body="${4:-}" timeout="${5:-30}" retries="${6:-}"
  local connect_timeout="${VOIDLINK_HTTP_CONNECT_TIMEOUT:-10}"
  local curl_rc=0 code="000" attempt=0 max_attempts=1
  local cfg body_file="" hdr_file out_file extra_ct=1 mp_file="${VOIDLINK_HTTP_MULTIPART_FILE:-}"

  if ! vl_http_url_allowed "$url"; then
    VL_LAST_HTTP_CODE="000"
    VL_LAST_HTTP_KIND="insecure_url"
    VL_LAST_HTTP_ERROR="Refusing non-HTTPS remote URL: ${url%%/*}"
    vl_log ERROR "Blocked insecure or malformed URL (scheme/host rejected)"
    return 95
  fi

  if [[ -z "$retries" ]]; then
    case "${method^^}" in
      GET|HEAD) retries="${VOIDLINK_HTTP_GET_RETRIES:-2}" ;;
      *) retries=0 ;;
    esac
  fi
  vl_is_uint "$retries" || retries=0
  max_attempts=$(( retries + 1 ))

  if [[ -n "$body" ]]; then
    if [[ "$body" == "-" ]]; then
      body_file="$(vl_tmpfile req_body)" || return 70
      cat > "$body_file"
    elif [[ "$body" == @* ]]; then
      body_file="${body#@}"
    else
      body_file="$(vl_tmpfile req_body)" || return 70
      printf '%s' "$body" > "$body_file"
      chmod 600 "$body_file" 2>/dev/null || true
    fi
  fi

  hdr_file="$(vl_tmpfile resp_hdr)" || return 70
  out_file="$(vl_tmpfile resp_body)" || return 70
  VL_HTTP_BODY_FILE="$out_file"
  VL_HTTP_HEADERS_FILE="$hdr_file"

  # Build curl -K config in memory; single-quoted values cannot break out because
  # keys/tokens are validated to contain no quotes/CR/LF/backslashes.
  local auth_header="" org_header="" gh_header=""
  case "$auth_mode" in
    cloud)
      [[ -n "${VL_OH_KEY:-}" ]] || { VL_LAST_HTTP_KIND="no_auth"; VL_LAST_HTTP_ERROR="No OpenHands API key loaded"; return 96; }
      case "$VL_OH_KEY" in *[\"\'\\]*|*$'\r'*|*$'\n'*)
        VL_LAST_HTTP_KIND="bad_credential"; VL_LAST_HTTP_ERROR="Credential contains illegal characters"; return 96
        ;;
      esac
      auth_header="header = \"Authorization: Bearer ${VL_OH_KEY}\""
      case "${VL_ORG_ID:-}" in
        "") ;;
        *[\"\'\\]*|*$'\r'*|*$'\n'*) ;;
        *) org_header="header = \"X-Org-Id: ${VL_ORG_ID}\"" ;;
      esac
      ;;
    runtime)
      [[ -n "${VL_SESSION_KEY:-}" ]] || { VL_LAST_HTTP_KIND="no_session"; VL_LAST_HTTP_ERROR="No sandbox session key loaded"; return 96; }
      case "$VL_SESSION_KEY" in
        *[\"\'\\]*|*$'\r'*|*$'\n'*)
          VL_LAST_HTTP_KIND="bad_credential"; VL_LAST_HTTP_ERROR="Session key contains illegal characters"; return 96
          ;;
      esac
      auth_header="header = \"X-Session-API-Key: ${VL_SESSION_KEY}\""
      ;;
    github)
      [[ -n "${VL_GH_TOKEN:-}" ]] || { VL_LAST_HTTP_KIND="no_auth"; VL_LAST_HTTP_ERROR="No GitHub token loaded"; return 96; }
      case "$VL_GH_TOKEN" in *[\"\'\\]*|*$'\r'*|*$'\n'*)
        VL_LAST_HTTP_KIND="bad_credential"; VL_LAST_HTTP_ERROR="GitHub token contains illegal characters"; return 96
        ;;
      esac
      auth_header="header = \"Authorization: Bearer ${VL_GH_TOKEN}\""
      gh_header="header = \"X-GitHub-Api-Version: 2022-11-28\""
      ;;
    bridge)
      [[ -n "${VL_BRIDGE_BASIC:-}" ]] || { VL_LAST_HTTP_KIND="no_bridge"; VL_LAST_HTTP_ERROR="No sandbox bridge token loaded"; return 96; }
      auth_header="header = \"Authorization: Basic ${VL_BRIDGE_BASIC}\""
      ;;
    basic:*)
      auth_header="header = \"Authorization: Basic ${auth_mode#basic:}\""
      ;;
    none) ;;
    *)
      VL_LAST_HTTP_KIND="bad_auth_mode"; VL_LAST_HTTP_ERROR="Unknown auth mode"; return 70 ;;
  esac

  # Multipart uploads set their own Content-Type boundary via -F.
  [[ "$method" == "MULTIPART" ]] && { method="POST"; extra_ct=0; }

  cfg="silent
show-error
connect-timeout ${connect_timeout}
max-time ${timeout}
write-out \"%{http_code}\"
dump-header \"${hdr_file}\"
output \"${out_file}\"
request \"${method}\"
url = \"${url}\"
header = \"Accept: ${VOIDLINK_HTTP_ACCEPT:-application/json}\"
header = \"User-Agent: VOIDLINK-Termux/${VOIDLINK_VERSION}\""

  [[ -n "$auth_header" ]] && cfg+=$'\n'"$auth_header"
  [[ -n "$org_header" ]] && cfg+=$'\n'"$org_header"
  [[ -n "$gh_header" ]] && cfg+=$'\n'"$gh_header"
  if [[ -n "$body_file" ]] && (( extra_ct )); then
    cfg+=$'\n''header = "Content-Type: '"${VOIDLINK_HTTP_CONTENT_TYPE:-application/json}"'"'
  fi

  while (( attempt < max_attempts )); do
    attempt=$(( attempt + 1 ))
    : > "$hdr_file"
    : > "$out_file"
    curl_rc=0
    if [[ -n "$body_file" ]]; then
      code="$(printf '%s\n' "$cfg" | curl -q -K - --data-binary "@${body_file}" 2>"$VL_RUNTIME_DIR/curl_err")" || curl_rc=$?
    elif [[ -n "$mp_file" ]]; then
      code="$(printf '%s\n' "$cfg" | curl -q -K - -F "file=@${mp_file}" 2>"$VL_RUNTIME_DIR/curl_err")" || curl_rc=$?
    else
      code="$(printf '%s\n' "$cfg" | curl -q -K - 2>"$VL_RUNTIME_DIR/curl_err")" || curl_rc=$?
    fi
    [[ "$code" =~ ^[0-9]{3}$ ]] || code="000"
    VL_LAST_HTTP_CODE="$code"
    VL_LAST_HTTP_KIND="$(vl_http_classify "$code" "$curl_rc")"

    if [[ "$VL_LAST_HTTP_KIND" == "ok" ]]; then
      VL_LAST_HTTP_ERROR=""
      rm -f "$VL_RUNTIME_DIR/curl_err" 2>/dev/null || true
      return 0
    fi

    VL_LAST_HTTP_ERROR="$(vl_http_extract_error "$out_file")"
    if [[ -z "$VL_LAST_HTTP_ERROR" && $curl_rc -ne 0 && -s "$VL_RUNTIME_DIR/curl_err" ]]; then
      VL_LAST_HTTP_ERROR="$(tr '\r\n' '  ' < "$VL_RUNTIME_DIR/curl_err" | cut -c1-200)"
      VL_LAST_HTTP_ERROR="$(vl_redact "$VL_LAST_HTTP_ERROR")"
    fi
    [[ -n "$VL_LAST_HTTP_ERROR" ]] || VL_LAST_HTTP_ERROR="HTTP ${code} (${VL_LAST_HTTP_KIND})"

    case "$VL_LAST_HTTP_KIND" in
      network|timeout|server|rate_limit)
        if (( attempt < max_attempts )); then
          local backoff=$(( attempt * 2 ))
          if [[ "$VL_LAST_HTTP_KIND" == "rate_limit" ]]; then
            local ra
            ra="$(awk 'BEGIN{IGNORECASE=1} /^Retry-After:/ {gsub(/\r/,"",$2); print $2}' "$hdr_file" 2>/dev/null | tail -n1)"
            if vl_is_uint "${ra:-}" && (( ra > 0 && ra <= 10 )); then backoff="$ra"; fi
          fi
          vl_log WARN "HTTP $method ${url%%\?*} -> ${VL_LAST_HTTP_KIND}; retry $attempt/$retries in ${backoff}s"
          sleep "$backoff" 2>/dev/null || true
          continue
        fi
        ;;
    esac
    break
  done

  vl_log WARN "HTTP $method ${url%%\?*} -> ${VL_LAST_HTTP_CODE} (${VL_LAST_HTTP_KIND}): ${VL_LAST_HTTP_ERROR}"
  case "$VL_LAST_HTTP_KIND" in
    auth) return 91 ;;
    quota) return 92 ;;
    not_found) return 94 ;;
    timeout) return 98 ;;
    network) return 97 ;;
    *) return 1 ;;
  esac
}

# Convenience helpers — print response body on stdout on success.
vl_cloud_get()  { vl_http_request cloud GET  "$1" "" "${2:-30}" "${3:-}" && cat "$VL_HTTP_BODY_FILE"; }
vl_cloud_post() { vl_http_request cloud POST "$1" "$2" "${3:-30}" "${4:-0}" && cat "$VL_HTTP_BODY_FILE"; }
vl_cloud_put()  { vl_http_request cloud PUT  "$1" "$2" "${3:-30}" 0 && cat "$VL_HTTP_BODY_FILE"; }
vl_cloud_del()  { vl_http_request cloud DELETE "$1" "${2:-}" "${3:-30}" 0 && cat "$VL_HTTP_BODY_FILE"; }
vl_cloud_patch() { vl_http_request cloud PATCH "$1" "$2" "${3:-30}" 0 && cat "$VL_HTTP_BODY_FILE"; }

vl_rt_get()     { vl_http_request runtime GET "$1" "" "${2:-30}" "${3:-}" && cat "$VL_HTTP_BODY_FILE"; }
vl_rt_post()    { vl_http_request runtime POST "$1" "$2" "${3:-60}" "${4:-0}" && cat "$VL_HTTP_BODY_FILE"; }
