# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — GitHub REST client.
# Security: token is piped to `curl -K -` over stdin, never placed on argv.
[[ -n "${_VOIDLINK_API_LOADED:-}" ]] && return 0
_VOIDLINK_API_LOADED=1

VL_API_BASE="${VOIDLINK_API_BASE:-https://api.github.com}"
VL_API_BASE="${VL_API_BASE%/}"
VL_MAX_RETRIES="${VOIDLINK_API_RETRIES:-3}"

VL_HTTP_CODE="000"
VL_CURL_RC=0
VL_ERR_KIND="none"
VL_API_MESSAGE=""
VL_BODY_FILE=""
VL_HDR_EXPIRES=""
VL_HDR_SCOPES=""
VL_HDR_ACCEPTED_SCOPES=""
VL_HDR_REMAINING=""
VL_HDR_RESET=""
VL_HDR_NEXT_URL=""

vl_api_is_github_host() {
  [[ "$VL_API_BASE" == "https://api.github.com" || "$VL_API_BASE" == https://*.github.com ]]
}

vl_api_parse_headers() {
  local hdr_file="$1"
  VL_HDR_EXPIRES="" VL_HDR_SCOPES="" VL_HDR_ACCEPTED_SCOPES=""
  VL_HDR_REMAINING="" VL_HDR_RESET="" VL_HDR_NEXT_URL=""
  [[ -f "$hdr_file" ]] || return 0
  local line key val
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      [Hh][Tt][Tt][Pp]/*)
        # Reset on each response header block (e.g. interim 1xx).
        VL_HDR_EXPIRES="" VL_HDR_SCOPES="" VL_HDR_ACCEPTED_SCOPES=""
        VL_HDR_REMAINING="" VL_HDR_RESET="" VL_HDR_NEXT_URL=""
        continue
        ;;
    esac
    [[ "$line" == *:* ]] || continue
    key="${line%%:*}"
    val="${line#*:}"
    # Trim leading/trailing whitespace.
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    case "${key,,}" in
      github-authentication-token-expiration) VL_HDR_EXPIRES="$val" ;;
      x-oauth-scopes)                         VL_HDR_SCOPES="$val" ;;
      x-accepted-oauth-scopes)                VL_HDR_ACCEPTED_SCOPES="$val" ;;
      x-ratelimit-remaining)                  VL_HDR_REMAINING="$val" ;;
      x-ratelimit-reset)                      VL_HDR_RESET="$val" ;;
      link)
        local link_re='<([^>]+)>;[[:space:]]*rel="next"'
        if [[ "$line" =~ $link_re ]]; then
          VL_HDR_NEXT_URL="${BASH_REMATCH[1]}"
        fi
        ;;
    esac
  done < "$hdr_file"
}

vl_api_classify() {
  local code="$1" curl_rc="$2"
  if (( curl_rc != 0 )) || [[ "$code" == "000" || -z "$code" ]]; then
    VL_ERR_KIND="network"
    case "$curl_rc" in
      6)  VL_API_MESSAGE="DNS lookup failed — check your internet connection." ;;
      7)  VL_API_MESSAGE="Could not connect to GitHub API (connection refused/unreachable)." ;;
      28) VL_API_MESSAGE="GitHub API request timed out — network may be slow or interrupted." ;;
      35) VL_API_MESSAGE="TLS handshake with GitHub failed." ;;
      60) VL_API_MESSAGE="TLS certificate verification failed — check device date/time and CA certs." ;;
      *)  VL_API_MESSAGE="Network error while contacting GitHub (curl exit $curl_rc)." ;;
    esac
    return 1
  fi
  if [[ "$code" =~ ^2[0-9][0-9]$ ]]; then
    VL_ERR_KIND="none"
    VL_API_MESSAGE=""
    return 0
  fi

  local detail=""
  if [[ -s "$VL_BODY_FILE" ]] && jq -e . "$VL_BODY_FILE" >/dev/null 2>&1; then
    detail="$(jq -r '
      (.message // "Unknown GitHub API error") +
      (if (.errors | type) == "array" and (.errors | length) > 0 then
        " — " + ([.errors[] | (.message // .code // (.field + ": " + (.value|tostring)) // tostring)] | join("; "))
       else "" end)
    ' "$VL_BODY_FILE" 2>/dev/null || true)"
  fi

  case "$code" in
    400) VL_ERR_KIND="validation" ;;
    401) VL_ERR_KIND="auth"
         : "${detail:=Bad credentials — token is invalid, expired, or revoked.}" ;;
    402) VL_ERR_KIND="quota"
         : "${detail:=Payment required — Codespaces spending limit or quota exhausted.}" ;;
    403)
         if [[ "${VL_HDR_REMAINING:-1}" == "0" ]]; then
           VL_ERR_KIND="rate_limit"
           local reset_human="soon"
           if vl_is_uint "${VL_HDR_RESET:-}"; then
             reset_human="$(date -u -d "@$VL_HDR_RESET" +%H:%M:%S\ UTC 2>/dev/null || printf '%s' "$VL_HDR_RESET")"
           fi
           detail="${detail:-GitHub API rate limit exceeded} (resets ${reset_human})."
         else
           VL_ERR_KIND="forbidden"
           : "${detail:=Forbidden — token lacks permission or organization policy/SSO blocks access.}"
         fi
         ;;
    404) VL_ERR_KIND="not_found"
         : "${detail:=Resource not found or not accessible to this token.}" ;;
    409) VL_ERR_KIND="conflict"
         : "${detail:=Conflict — Codespace is busy transitioning state.}" ;;
    422) VL_ERR_KIND="validation"
         : "${detail:=Validation failed — check repository, branch, machine, or permissions.}" ;;
    429) VL_ERR_KIND="rate_limit"
         : "${detail:=Secondary rate limit triggered — slow down and retry shortly.}" ;;
    5??) VL_ERR_KIND="server"
         : "${detail:=GitHub server error (HTTP $code).}" ;;
    *)   VL_ERR_KIND="unknown"
         : "${detail:=Unexpected HTTP status $code from GitHub.}" ;;
  esac
  VL_API_MESSAGE="$detail"
  return 1
}

# vl_api_request METHOD PATH_OR_URL [JSON_BODY]
# Returns 0 on 2xx; sets VL_HTTP_CODE, VL_BODY_FILE, VL_ERR_KIND, VL_API_MESSAGE.
vl_api_request() {
  local method="${1^^}" endpoint="$2" body="${3-}"
  local token="${VL_TOKEN:-}"
  local url="$endpoint"

  if [[ "$endpoint" =~ ^https?:// ]]; then
    if [[ "$endpoint" != "$VL_API_BASE/"* ]]; then
      VL_ERR_KIND="security"
      VL_API_MESSAGE="Blocked request to non-API host to protect credentials."
      vl_log ERROR "Blocked cross-host API request: ${endpoint%%/*}//${endpoint#*//}"
      return 1
    fi
    url="$endpoint"
  else
    [[ "$endpoint" == /* ]] || endpoint="/$endpoint"
    url="${VL_API_BASE}${endpoint}"
  fi

  # Prevent curl config-file injection via URL or token characters.
  local url_re='^https?://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$'
  if [[ ! "$url" =~ $url_re ]]; then
    VL_ERR_KIND="validation"
    VL_API_MESSAGE="Invalid API URL characters."
    return 1
  fi
  if [[ -n "$token" && ! "$token" =~ ^[A-Za-z0-9_]+$ ]]; then
    VL_ERR_KIND="validation"
    VL_API_MESSAGE="Invalid token characters."
    return 1
  fi

  VL_BODY_FILE="$VL_RUNTIME_DIR/api_body.json"
  local hdr_file="$VL_RUNTIME_DIR/api_headers.txt"
  local err_file="$VL_RUNTIME_DIR/curl_stderr.txt"
  local req_file="$VL_RUNTIME_DIR/api_request.json"
  local max_attempts=1
  if [[ "$method" == "GET" || "$method" == "HEAD" ]]; then
    max_attempts="$VL_MAX_RETRIES"
  fi
  vl_is_uint "$max_attempts" || max_attempts=1
  (( max_attempts >= 1 )) || max_attempts=1

  local attempt=1 backoff rc
  while (( attempt <= max_attempts )); do
    : > "$VL_BODY_FILE"
    : > "$hdr_file"
    : > "$err_file"
    if [[ -n "$body" ]]; then
      vl_atomic_write_str "$req_file" "$body" || return 1
    fi

    VL_HTTP_CODE="$(
      {
        printf 'silent\nshow-error\n'
        printf 'connect-timeout = %s\n' "${VOIDLINK_CONNECT_TIMEOUT:-10}"
        printf 'max-time = %s\n' "${VOIDLINK_MAX_TIME:-30}"
        printf 'request = "%s"\n' "$method"
        printf 'url = "%s"\n' "$url"
        printf 'header = "Accept: application/vnd.github+json"\n'
        printf 'header = "X-GitHub-Api-Version: %s"\n' "$VOIDLINK_API_VERSION"
        printf 'header = "User-Agent: VOIDLINK/%s (Termux)"\n' "$VOIDLINK_VERSION"
        printf 'header = "Expect:"\n'
        if [[ -n "$token" ]]; then
          printf 'header = "Authorization: Bearer %s"\n' "$token"
        fi
        if [[ -n "$body" ]]; then
          printf 'header = "Content-Type: application/json"\n'
          printf 'data-binary = "@%s"\n' "$req_file"
        fi
        printf 'output = "%s"\n' "$VL_BODY_FILE"
        printf 'dump-header = "%s"\n' "$hdr_file"
        printf 'write-out = "%%{http_code}"\n'
      } | curl -q -K - 2>"$err_file"
    )"
    rc=$?
    VL_CURL_RC=$rc
    vl_api_parse_headers "$hdr_file"
    if vl_api_classify "$VL_HTTP_CODE" "$rc"; then
      vl_log DEBUG "API $method $endpoint -> HTTP $VL_HTTP_CODE"
      return 0
    fi

    vl_log WARN "API $method $endpoint -> HTTP $VL_HTTP_CODE kind=$VL_ERR_KIND msg=$VL_API_MESSAGE"

    if (( attempt < max_attempts )) && \
       [[ "$VL_ERR_KIND" == "network" || "$VL_ERR_KIND" == "server" || "$VL_ERR_KIND" == "rate_limit" ]]; then
      if [[ "$VL_ERR_KIND" == "rate_limit" && "${VL_HDR_REMAINING:-1}" == "0" ]]; then
        # Primary rate limit will not recover in seconds; do not spin.
        return 1
      fi
      backoff=$(( attempt * ${VOIDLINK_API_BACKOFF:-2} ))
      (( backoff > 6 )) && backoff=6
      vl_log INFO "Retrying $method $endpoint in ${backoff}s (attempt $((attempt + 1))/$max_attempts)"
      sleep "$backoff" 2>/dev/null || true
    else
      return 1
    fi
    attempt=$(( attempt + 1 ))
  done
  return 1
}
