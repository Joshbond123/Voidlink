#!/usr/bin/env bash
# VOIDLINK — GitHub-backed sandbox persistence.
#
# The platform can replace a sandbox container while keeping the same sandbox id,
# which wipes $HOME, installed packages and anything else written to the writable
# layer. This module keeps a versioned tarball of the sandbox in a private GitHub
# repository (as release assets) so a fresh sandbox can be restored automatically.
#
# Trust model: the PAT lives ONLY on the phone (0600 in the credentials dir). The
# archive is streamed sandbox -> phone -> GitHub and back, so the token never
# enters the sandbox and never appears in argv, logs or state files.
[[ -n "${_VOIDLINK_GITHUB_LOADED:-}" ]] && return 0
_VOIDLINK_GITHUB_LOADED=1

VL_GH_PAT_FILE="${VOIDLINK_GH_PAT_FILE:-$VOIDLINK_CRED_DIR/github_pat}"
VL_GH_API="${VOIDLINK_GH_API:-https://api.github.com}"
VL_GH_UPLOAD_API="${VOIDLINK_GH_UPLOAD_API:-https://uploads.github.com}"
VL_GH_REPO_NAME="${VOIDLINK_GH_REPO_NAME:-voidlink-sandbox}"
VL_GH_KEEP="${VOIDLINK_GH_KEEP:-3}"
VL_GH_MAX_MB="${VOIDLINK_PERSIST_MAX_MB:-900}"
VL_GH_AUTOSAVE_MIN="${VOIDLINK_GH_AUTOSAVE_MIN:-15}"
VL_GH_TAG_PREFIX="vl-snapshot-"

# ---------------------------------------------------------------------------
# Credentials
# ---------------------------------------------------------------------------

vl_gh_token_valid() {
  local t="${1:-}"
  [[ "$t" =~ ^(github_pat_|ghp_|gho_|ghu_|ghs_|ghr_)[A-Za-z0-9_]{20,}$ ]]
}

vl_gh_token_load() {
  [[ -z "${VL_GH_TOKEN:-}" ]] || return 0
  [[ -f "$VL_GH_PAT_FILE" ]] || return 1
  local t
  t="$(tr -d '\r\n' < "$VL_GH_PAT_FILE" 2>/dev/null)" || return 1
  vl_gh_token_valid "$t" || return 1
  VL_GH_TOKEN="$t"
  return 0
}

vl_gh_save_token() {
  local t="${1:-}"
  vl_gh_token_valid "$t" || return 1
  printf '%s' "$t" | vl_atomic_write "$VL_GH_PAT_FILE" || return 1
  VL_GH_TOKEN="$t"
  return 0
}

vl_gh_clear() {
  rm -f -- "$VL_GH_PAT_FILE" 2>/dev/null || true
  VL_GH_TOKEN=""
  vl_state_merge '{"github_enabled":false}' >/dev/null 2>&1 || true
}

# Hydrates VL_GH_OWNER/VL_GH_REPO from state (fresh processes start with them empty).
vl_gh_repo_load() {
  if [[ -n "${VL_GH_OWNER:-}" && -n "${VL_GH_REPO:-}" ]]; then return 0; fi
  local full
  full="$(vl_state_get github_repo "")"
  [[ -n "$full" && "$full" == */* ]] || return 1
  VL_GH_OWNER="${full%%/*}"
  VL_GH_REPO="${full#*/}"
}

vl_gh_enabled() {
  local on
  on="$(vl_state_get github_enabled 0)"
  [[ "$on" == "1" || "$on" == "true" ]] || return 1
  vl_gh_token_load || return 1
  vl_gh_repo_load
}

# ---------------------------------------------------------------------------
# API
# ---------------------------------------------------------------------------

# vl_gh_api <METHOD> <path-or-url> [body] [accept]
vl_gh_api() {
  local method="$1" path="$2" body="${3:-}" accept="${4:-application/json}"
  local url="$path" rc=0
  case "$url" in http://*|https://*) ;; *) url="${VL_GH_API}${path}" ;; esac
  vl_gh_token_load || { VL_LAST_HTTP_KIND="no_auth"; VL_LAST_HTTP_ERROR="No GitHub token"; return 96; }
  local old_acc="${VOIDLINK_HTTP_ACCEPT:-}"
  VOIDLINK_HTTP_ACCEPT="$accept"
  vl_http_request github "$method" "$url" "$body" 60 1 || rc=$?
  if [[ -n "$old_acc" ]]; then VOIDLINK_HTTP_ACCEPT="$old_acc"; else unset VOIDLINK_HTTP_ACCEPT; fi
  (( rc == 0 )) || return "$rc"
  cat "$VL_HTTP_BODY_FILE"
}

vl_gh_verify() {
  local resp login
  resp="$(vl_gh_api GET /user)" || return $?
  login="$(jq -r '.login // ""' <<< "$resp" 2>/dev/null)"
  [[ -n "$login" ]] || { VL_LAST_HTTP_ERROR="GitHub /user returned no login"; return 1; }
  VL_GH_LOGIN="$login"
  return 0
}

# Ensures the private persistence repo exists; records owner/repo in state.
# shellcheck disable=SC2120  # optional owner/repo arguments, callers usually rely on defaults
vl_gh_repo_ensure() {
  local owner="${1:-}" repo="${2:-}" resp rc=0 explicit="${VOIDLINK_GH_REPO_FULL:-}"
  if [[ -n "$explicit" && -z "$owner" ]]; then
    owner="${explicit%%/*}"
    repo="${explicit#*/}"
  fi
  [[ -n "$owner" ]] || owner="${VL_GH_LOGIN:-}"
  [[ -n "$repo" ]] || repo="$VL_GH_REPO_NAME"
  [[ -n "$owner" ]] || { vl_gh_verify || return $?; owner="$VL_GH_LOGIN"; }
  rc=0
  resp="$(vl_gh_api GET "/repos/${owner}/${repo}")" || rc=$?
  if (( rc == 94 )); then
    resp="$(vl_gh_api POST /user/repos "$(jq -nc --arg n "$repo" \
      '{name:$n, private:true, description:"VOIDLINK sandbox persistence (created by voidlink)", auto_init:true, has_issues:false, has_wiki:false}')")" || return $?
    vl_log INFO "Created private persistence repo ${owner}/${repo}"
  elif (( rc != 0 )); then
    return "$rc"
  fi
  local full_name private
  full_name="$(jq -r '.full_name // ""' <<< "$resp" 2>/dev/null)"
  [[ -n "$full_name" ]] || { VL_LAST_HTTP_ERROR="GitHub repo lookup failed for ${owner}/${repo}"; return 1; }
  private="$(jq -r '.private // false' <<< "$resp" 2>/dev/null)"
  # Snapshots contain $HOME (keys, tokens, history): never publish them to a public repo.
  if [[ "$private" != "true" && "${VOIDLINK_GH_ALLOW_PUBLIC:-0}" != "1" ]]; then
    VL_LAST_HTTP_KIND="public_repo"
    VL_LAST_HTTP_ERROR="Refusing ${full_name}: snapshots may contain secrets and the repo is public (set VOIDLINK_GH_ALLOW_PUBLIC=1 to override)"
    return 1
  fi
  VL_GH_OWNER="${full_name%%/*}"
  VL_GH_REPO="${full_name#*/}"
  vl_state_merge "$(jq -nc --arg o "$VL_GH_OWNER" --arg r "$VL_GH_REPO" --arg l "${VL_GH_LOGIN:-}" \
    --arg p "$private" \
    '{github_owner:$o, github_repo:($o + "/" + $r), github_login:$l, github_repo_private:$p}')" >/dev/null 2>&1 || true
  return 0
}

# ---------------------------------------------------------------------------
# Snapshot (sandbox -> phone -> GitHub release asset)
# ---------------------------------------------------------------------------

vl_gh_persist_paths() {
  printf '%s' "${VOIDLINK_PERSIST_PATHS:-__DEFAULT__}"
}

# Absolute paths inside the sandbox that a snapshot must contain.
vl_gh_remote_paths() {
  local cfg list="" p home="${VL_REMOTE_HOME:-$HOME}"
  cfg="$(vl_gh_persist_paths)"
  if [[ "$cfg" == "__DEFAULT__" ]]; then
    list="$home /opt /usr/local /etc/apt/sources.list.d"
  else
    list="${cfg//\$HOME/$home}"
  fi
  for p in $list; do
    printf '%s\n' "$p"
  done
}

vl_gh_snapshot_tag() {
  printf '%s%s' "$VL_GH_TAG_PREFIX" "$(vl_now)"
}

# Creates the tarball inside the sandbox. Echoes the remote path on success.
vl_gh_pack_sandbox() {
  local remote_tar="/tmp/.vl-persist.$$.tar.gz" paths p rc=0
  paths="$(vl_gh_remote_paths | tr '\n' ' ')"
  [[ -n "${paths// /}" ]] || { VL_LAST_HTTP_ERROR="No persistence paths configured"; return 1; }
  # sudo so /opt and /usr/local are readable even when the sandbox user is unprivileged.
  vl_rt_exec "sudo -n true 2>/dev/null && S=sudo || S=; \
rm -f '$remote_tar'; \
\$S tar --numeric-owner -czf '$remote_tar' \
  --warning=no-file-changed --warning=no-file-removed \
  --exclude='*/cache/*' --exclude='*.cache' --exclude='*/.npm/_cacache/*' \
  --exclude='*/node_modules/*' --exclude='*/__pycache__/*' --exclude='*.tar.gz' \
  -C / $(printf '%s' "$paths" | sed 's#^/##g') 2>/dev/null; \
stat -c %s '$remote_tar' 2>/dev/null" "" 600 >/dev/null 2>&1 || rc=$?
  (( rc == 0 )) || { VL_LAST_HTTP_ERROR="Sandbox tar failed (rc=$rc)"; return 1; }
  local bytes
  bytes="$(printf '%s\n' "$VL_RT_STDOUT" | tr -dc '0-9' | tail -c 20)"
  vl_is_uint "$bytes" && (( bytes > 0 )) || { VL_LAST_HTTP_ERROR="Sandbox archive is empty"; return 1; }
  if (( bytes > VL_GH_MAX_MB * 1024 * 1024 )); then
    vl_rt_exec "rm -f '$remote_tar'" "" 10 >/dev/null 2>&1 || true
    VL_LAST_HTTP_ERROR="Sandbox archive ${bytes}B exceeds ${VL_GH_MAX_MB}MB limit (VOIDLINK_PERSIST_MAX_MB)"
    return 1
  fi
  printf '%s' "$remote_tar"
}

vl_gh_snapshot_create() {
  local note="${1:-}" tag remote_tar local_tar bytes sha asset_url rel_id
  vl_gh_enabled || { VL_LAST_HTTP_ERROR="GitHub persistence is not enabled"; return 1; }
  if [[ "$(vl_state_get github_repo_private true)" != "true" && "${VOIDLINK_GH_ALLOW_PUBLIC:-0}" != "1" ]]; then
    VL_LAST_HTTP_ERROR="Persistence repo is public; refusing to upload a sandbox snapshot"
    return 1
  fi
  [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]] || {
    VL_LAST_HTTP_ERROR="No sandbox session; cannot snapshot"; return 1; }

  remote_tar="$(vl_gh_pack_sandbox)" || return 1
  local_tar="$(vl_tmpfile gh_snapshot)" || return 1
  if ! vl_rt_download "$remote_tar" "$local_tar"; then
    vl_rt_exec "rm -f '$remote_tar'" "" 10 >/dev/null 2>&1 || true
    VL_LAST_HTTP_ERROR="Could not download sandbox archive"
    return 1
  fi
  vl_rt_exec "rm -f '$remote_tar'" "" 10 >/dev/null 2>&1 || true
  bytes="$(wc -c < "$local_tar" | tr -d ' ')"
  sha="$(vl_sha256_file "$local_tar")"
  tag="$(vl_gh_snapshot_tag)"

  local rel_json
  rel_json="$(vl_gh_api POST "/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases" \
    "$(jq -nc --arg t "$tag" --arg n "VOIDLINK snapshot ${tag#${VL_GH_TAG_PREFIX}}" \
      --arg b "${note:-Automatic sandbox snapshot}" \
      '{tag_name:$t, name:$n, body:$b, draft:false, prerelease:false}')")" || {
    VL_LAST_HTTP_ERROR="GitHub release create failed: ${VL_LAST_HTTP_ERROR}"; rm -f "$local_tar"; return 1; }
  rel_id="$(jq -r '.id // empty' <<< "$rel_json" 2>/dev/null)"
  [[ -n "$rel_id" ]] || { VL_LAST_HTTP_ERROR="GitHub release create returned no id"; rm -f "$local_tar"; return 1; }

  # Prefer the upload_url GitHub returns; fall back to the documented host.
  asset_url="$(jq -r '.upload_url // empty' <<< "$rel_json" 2>/dev/null)"
  asset_url="${asset_url%%\{*}"
  [[ -n "$asset_url" ]] || asset_url="${VL_GH_UPLOAD_API}/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases/${rel_id}/assets"
  asset_url="${asset_url}?name=snapshot.tar.gz"
  local old_ct="${VOIDLINK_HTTP_CONTENT_TYPE:-}"
  VOIDLINK_HTTP_CONTENT_TYPE="application/octet-stream"
  vl_gh_api POST "$asset_url" "@$local_tar" "application/vnd.github+json" >/dev/null || {
    rm -f "$local_tar"
    VL_LAST_HTTP_ERROR="GitHub asset upload failed: ${VL_LAST_HTTP_ERROR}"
    return 1
  }
  if [[ -n "$old_ct" ]]; then VOIDLINK_HTTP_CONTENT_TYPE="$old_ct"; else unset VOIDLINK_HTTP_CONTENT_TYPE; fi
  rm -f "$local_tar"

  vl_state_merge "$(jq -nc --arg t "$tag" --arg s "$sha" --arg at "$(vl_iso8601)" --argjson e "$(vl_now)" \
    --argjson b "${bytes:-0}" \
    '{github_last_snapshot:$t, github_last_snapshot_sha:$s, github_last_snapshot_at:$at,
      github_last_snapshot_epoch:$e, github_last_snapshot_bytes:$b, github_restore_status:"NONE"}')" >/dev/null 2>&1 || true
  vl_log INFO "GitHub snapshot ${tag} uploaded (${bytes}B, sha ${sha:0:12})"
  vl_gh_prune_releases
  printf '%s' "$tag"
}

vl_gh_prune_releases() {
  local resp count=0 id
  resp="$(vl_gh_api GET "/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases?per_page=50" 2>/dev/null)" || return 0
  while read -r id; do
    [[ -n "$id" ]] || continue
    count=$(( count + 1 ))
    (( count <= VL_GH_KEEP )) && continue
    vl_gh_api DELETE "/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases/${id}" >/dev/null 2>&1 || true
  done < <(jq -r --arg p "$VL_GH_TAG_PREFIX" '.[] | select((.tag_name // "") | startswith($p)) | .id' <<< "$resp" 2>/dev/null)
  return 0
}

# Prints "<tag>\t<asset_id>" for the newest snapshot release that has an asset.
vl_gh_snapshot_latest() {
  local resp
  resp="$(vl_gh_api GET "/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases?per_page=30")" || return 1
  jq -r --arg p "$VL_GH_TAG_PREFIX" '
    [.[] | select((.tag_name // "") | startswith($p))
         | select((.assets // []) | length > 0)
         | {tag: .tag_name, asset: (.assets[0].id), created: (.created_at // "")}]
    | sort_by(.created) | reverse | .[0]
    | if . == null then empty else [.tag, (.asset|tostring)] | @tsv end
  ' <<< "$resp" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Restore (GitHub -> phone -> sandbox)
# ---------------------------------------------------------------------------

# shellcheck disable=SC2120  # optional tag argument
vl_gh_snapshot_restore() {
  local tag="${1:-}" latest asset_id local_tar remote_tar rc=0
  vl_gh_enabled || { VL_LAST_HTTP_ERROR="GitHub persistence is not enabled"; return 1; }
  [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]] || {
    VL_LAST_HTTP_ERROR="No sandbox session; cannot restore"; return 1; }

  latest="$(vl_gh_snapshot_latest)" || return 1
  if [[ -z "$latest" ]]; then
    VL_LAST_HTTP_ERROR="No GitHub snapshot found for ${VL_GH_OWNER}/${VL_GH_REPO}"
    return 2
  fi
  IFS=$'\t' read -r tag asset_id <<< "$latest"
  local_tar="$(vl_tmpfile gh_restore)" || return 1
  vl_gh_api GET "/repos/${VL_GH_OWNER}/${VL_GH_REPO}/releases/assets/${asset_id}" "" "application/octet-stream" > "$local_tar" || rc=$?
  if (( rc != 0 )); then
    rm -f "$local_tar"
    VL_LAST_HTTP_ERROR="GitHub snapshot download failed: ${VL_LAST_HTTP_ERROR}"
    return 1
  fi
  local bytes magic
  bytes="$(wc -c < "$local_tar" | tr -d ' ')"
  magic="$(head -c 2 "$local_tar" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  if [[ "$magic" != "1f8b" ]] || (( bytes < 64 )); then
    rm -f "$local_tar"
    VL_LAST_HTTP_ERROR="Downloaded snapshot is not a valid gzip archive (${bytes}B)"
    return 1
  fi

  remote_tar="/tmp/.vl-restore.$$.tar.gz"
  if ! vl_rt_upload "$local_tar" "$remote_tar"; then
    rm -f "$local_tar"
    VL_LAST_HTTP_ERROR="Could not upload snapshot into sandbox"
    return 1
  fi
  rm -f "$local_tar"
  vl_rt_exec "sudo -n true 2>/dev/null && S=sudo || S=; \$S tar --numeric-owner -xzf '$remote_tar' -C / 2>&1; rc=\$?; rm -f '$remote_tar'; exit \$rc" "" 600 >/dev/null 2>&1 || rc=$?
  if (( rc != 0 )); then
    VL_LAST_HTTP_ERROR="Snapshot extract failed inside sandbox (rc=$rc)"
    vl_state_merge "$(jq -nc --arg t "$tag" '{github_restore_status:"FAILED", github_restore_tag:$t}')" >/dev/null 2>&1 || true
    return 1
  fi
  vl_state_merge "$(jq -nc --arg t "$tag" --arg at "$(vl_iso8601)" \
    '{github_restore_status:"RESTORED", github_restore_tag:$t, github_restored_at:$at}')" >/dev/null 2>&1 || true
  vl_log INFO "Restored sandbox state from GitHub snapshot ${tag} (${bytes}B)"
  return 0
}

# Restore when the sandbox disk was reset, a new sandbox was provisioned, or nothing
# is present yet. Safe to call on every connect: it is a no-op when the disk is intact.
vl_gh_restore_if_needed() {
  vl_gh_enabled || return 0
  local fresh="${VL_DISK_FRESH:-0}" new_sbx="${VL_SANDBOX_NEW:-0}" marker_ok=0
  if (( fresh == 0 && new_sbx == 0 )); then
    vl_rt_exec 'test -f "$HOME/.local/state/voidlink/restored_from_github" && printf OK' "" 10 >/dev/null 2>&1 || true
    [[ "$(printf '%s' "$VL_RT_STDOUT" | tr -d '\r\n')" == "OK" ]] && marker_ok=1
    (( marker_ok )) || fresh=1
  fi
  (( fresh )) || return 0
  vl_log WARN "Sandbox state missing (disk reset/new sandbox): restoring from GitHub"
  local rrc=0
  vl_gh_snapshot_restore || rrc=$?
  if (( rrc == 2 )); then
    # Nothing uploaded yet: remember that so later connects do not retry on every link.
    vl_rt_exec 'umask 077; mkdir -p "$HOME/.local/state/voidlink"; date -u +%s > "$HOME/.local/state/voidlink/restored_from_github"' "" 10 >/dev/null 2>&1 || true
    vl_state_merge '{"github_restore_status":"NONE"}' >/dev/null 2>&1 || true
    vl_log INFO "No GitHub snapshot to restore yet; first snapshot will be created automatically"
    return 1
  fi
  if (( rrc == 0 )); then
    vl_rt_exec 'umask 077; mkdir -p "$HOME/.local/state/voidlink"; date -u +%s > "$HOME/.local/state/voidlink/restored_from_github"' "" 10 >/dev/null 2>&1 || true
    vl_state_merge '{"recovery_status":"GITHUB_RESTORED"}' >/dev/null 2>&1 || true
    return 0
  fi
  vl_state_merge "$(jq -nc --arg e "$VL_LAST_HTTP_ERROR" '{recovery_status:"GITHUB_RESTORE_FAILED", github_restore_error:$e}')" >/dev/null 2>&1 || true
  return 1
}

# Snapshot after meaningful work, throttled so reconnects stay fast.
vl_gh_autosave_maybe() {
  vl_gh_enabled || return 0
  [[ -n "${VL_RUNTIME_URL:-}" && -n "${VL_SESSION_KEY:-}" ]] || return 0
  local last now delta limit_s
  last="$(jq -r '.github_last_snapshot_epoch // 0' "$STATE_FILE" 2>/dev/null || printf 0)"
  vl_is_uint "$last" || last=0
  now="$(vl_now)"
  limit_s=$(( VL_GH_AUTOSAVE_MIN * 60 ))
  if (( last > 0 )); then
    delta=$(( now - last ))
    (( delta >= 0 && delta < limit_s )) && return 0
  fi
  vl_log INFO "GitHub autosave starting (interval ${VL_GH_AUTOSAVE_MIN}m)"
  vl_gh_snapshot_create "Automatic autosave" >/dev/null 2>&1 || {
    vl_log WARN "GitHub autosave failed: ${VL_LAST_HTTP_ERROR}"
    return 1
  }
  return 0
}

# ---------------------------------------------------------------------------
# Status / setup
# ---------------------------------------------------------------------------

vl_gh_status_json() {
  jq -nc \
    --argjson enabled "$(vl_gh_enabled && echo true || echo false)" \
    --argjson token "$([[ -f "$VL_GH_PAT_FILE" ]] && echo true || echo false)" \
    --arg login "$(vl_state_get github_login "")" \
    --arg repo "$(vl_state_get github_repo "")" \
    --arg last "$(vl_state_get github_last_snapshot "")" \
    --arg last_at "$(vl_state_get github_last_snapshot_at "")" \
    --arg last_bytes "$(vl_state_get github_last_snapshot_bytes 0)" \
    --arg restore "$(vl_state_get github_restore_status "NONE")" \
    --arg restored_at "$(vl_state_get github_restored_at "")" \
    --arg keep "$VL_GH_KEEP" \
    '{enabled:$enabled, token_present:$token, login:$login, repo:$repo,
      last_snapshot:$last, last_snapshot_at:$last_at,
      last_snapshot_bytes:($last_bytes|tonumber? // 0),
      restore_status:$restore, restored_at:$restored_at, keep:$keep}'
}

vl_gh_status_text() {
  local j
  j="$(vl_gh_status_json)"
  printf 'enabled=%s\n' "$(jq -r '.enabled' <<< "$j")"
  printf 'token=%s\n' "$(jq -r '.token_present' <<< "$j")"
  printf 'login=%s\n' "$(jq -r '.login // "-"' <<< "$j")"
  printf 'repo=%s\n' "$(jq -r '.repo // "-"' <<< "$j")"
  printf 'last_snapshot=%s\n' "$(jq -r '.last_snapshot // "-"' <<< "$j")"
  printf 'last_snapshot_at=%s\n' "$(jq -r '.last_snapshot_at // "-"' <<< "$j")"
  printf 'restore_status=%s\n' "$(jq -r '.restore_status' <<< "$j")"
}

# Interactive first-run setup: verify the PAT, create/reuse the private repo, enable.
vl_gh_setup_prompt() {
  local pat="" rc=0 attempts=0
  if ! vl_has_tty && [[ -n "${VOIDLINK_GH_PAT:-}" ]]; then
    vl_gh_save_token "$VOIDLINK_GH_PAT" || return 1
    vl_gh_verify && vl_gh_repo_ensure && vl_state_merge '{"github_enabled":true}' >/dev/null 2>&1 && return 0
    return 1
  fi
  if ! vl_has_tty && [[ ! -t 0 ]]; then
    vl_log WARN "GitHub setup needs a terminal; run 'voidlink github setup' interactively"
    return 1
  fi
  vl_clear 2>/dev/null || true
  vl_render_wallpaper_banner 2>/dev/null || true
  printf '\n'
  vl_panel_begin "GITHUB SANDBOX PERSISTENCE" "OPTIONAL / RECOMMENDED"
  vl_panel_line "${C_TEXT}Sandboxes can be replaced by the platform, wiping ${C_ICE}\$HOME${C_TEXT} and"
  vl_panel_line "${C_TEXT}installed packages. VOIDLINK can keep a private snapshot in GitHub"
  vl_panel_line "${C_TEXT}and restore it automatically into any new sandbox.${C_PANEL}"
  vl_panel_line "${C_MUTED}A private repo (${C_ICE}voidlink-sandbox${C_MUTED}) is created for you.${C_PANEL}"
  vl_panel_line "${C_MUTED}Token stays on this phone (0600) and is never sent to the sandbox.${C_PANEL}"
  vl_panel_line "${C_MUTED}Needs a classic PAT with ${C_ICE}repo${C_MUTED} scope: github.com/settings/tokens${C_PANEL}"
  vl_panel_line "${C_MUTED}Press Enter on an empty line to skip.${C_PANEL}"
  vl_panel_end
  while (( attempts < 3 )); do
    attempts=$(( attempts + 1 ))
    pat=""
    printf '\n'
    vl_read_secret "  ${C_CRIMSON}${C_BOLD}GITHUB PAT${C_RESET} ${C_MUTED}(hidden, blank=skip):${C_RESET} " pat || return 1
    pat="${pat//[[:space:]]/}"
    [[ -n "$pat" ]] || { vl_notify INFO "GitHub persistence skipped. Enable later: voidlink github setup"; return 0; }
    if ! vl_gh_token_valid "$pat"; then
      vl_notify WARN "That does not look like a GitHub token (expected github_pat_… or ghp_…)."
      continue
    fi
    vl_spinner_start "Verifying GitHub token"
    if ! vl_gh_save_token "$pat"; then
      vl_spinner_stop FAIL "Could not store the token securely."
      return 1
    fi
    rc=0
    vl_gh_verify || rc=$?
    if (( rc == 0 )) && vl_gh_repo_ensure; then
      vl_state_merge '{"github_enabled":true}' >/dev/null 2>&1 || true
      vl_spinner_stop OK "GitHub persistence enabled for ${VL_GH_OWNER}/${VL_GH_REPO} (as ${VL_GH_LOGIN})."
      return 0
    fi
    vl_spinner_stop ""
    case "$rc" in
      91) vl_notify ERROR "GitHub rejected the token (401). Check the PAT and its scopes." ;;
      94) vl_notify ERROR "GitHub returned 404 (missing 'repo' scope, or SSO not authorized)." ;;
      92) vl_notify ERROR "GitHub rate limit/quota: ${VL_LAST_HTTP_ERROR}" ;;
      *)  vl_notify ERROR "GitHub verification failed (${VL_LAST_HTTP_KIND}): ${VL_LAST_HTTP_ERROR}" ;;
    esac
    rm -f -- "$VL_GH_PAT_FILE" 2>/dev/null || true
    VL_GH_TOKEN=""
  done
  return 1
}

vl_menu_github() {
  local choice="" st
  while :; do
    vl_clear 2>/dev/null || true
    vl_render_brand 2>/dev/null || true
    printf '\n'
    st="$(vl_gh_status_text)"
    vl_panel_begin "GITHUB PERSISTENCE" "SANDBOX BACKUP"
    vl_panel_line "${C_MUTED}ENABLED    ${C_PANEL}$(sed -n 's/^enabled=//p' <<< "$st")"
    vl_panel_line "${C_MUTED}ACCOUNT    ${C_PANEL}$(sed -n 's/^login=//p' <<< "$st")"
    vl_panel_line "${C_MUTED}REPO       ${C_PANEL}$(sed -n 's/^repo=//p' <<< "$st")"
    vl_panel_line "${C_MUTED}LAST SNAP  ${C_PANEL}$(sed -n 's/^last_snapshot=//p' <<< "$st") $(sed -n 's/^last_snapshot_at=//p' <<< "$st")"
    vl_panel_line "${C_MUTED}RESTORE    ${C_PANEL}$(sed -n 's/^restore_status=//p' <<< "$st")"
    vl_panel_sep
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Enable / replace GitHub token"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Snapshot sandbox now"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Restore latest snapshot into sandbox"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Disable persistence (keep token)"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Forget token + disable"
    vl_panel_line "  ${C_CRIMSON}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "  GitHub > " choice || return 0
    case "${choice//[[:space:]]/}" in
      1) vl_gh_setup_prompt; vl_pause ;;
      2) vl_spinner_start "Snapshotting sandbox to GitHub"
         if vl_gh_snapshot_create "Manual snapshot" >/dev/null; then
           vl_spinner_stop OK "Snapshot uploaded to ${VL_GH_OWNER}/${VL_GH_REPO}."
         else
           vl_spinner_stop FAIL "Snapshot failed: ${VL_LAST_HTTP_ERROR}"
         fi
         vl_pause ;;
      3) vl_spinner_start "Restoring latest GitHub snapshot"
         if vl_gh_snapshot_restore; then
           vl_spinner_stop OK "Sandbox restored from GitHub."
         else
           vl_spinner_stop FAIL "Restore failed: ${VL_LAST_HTTP_ERROR}"
         fi
         vl_pause ;;
      4) vl_state_merge '{"github_enabled":false}' >/dev/null 2>&1 || true
         vl_notify OK "GitHub persistence disabled (token kept)."; vl_pause ;;
      5) vl_gh_clear; vl_notify OK "GitHub token removed and persistence disabled."; vl_pause ;;
      0|"") return 0 ;;
      *) vl_notify WARN "Choose 0-5."; sleep 1 ;;
    esac
  done
}
