# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — Codespaces SSH transport, key management, verified handshake, and sshd repair.
#
# Grounded in github.com/cli/cli (pkg/cmd/codespace/ssh.go, internal/codespaces/rpc/invoker.go):
#   1. GET /user/codespaces/{name} -> state == Available AND connection.tunnelProperties complete.
#   2. gh opens Live Share tunnel to VM host agent -> RPC StartRemoteServerAsync(UserPublicKey).
#   3. Host agent starts sshd INSIDE the dev container (fails if openssh-server/keys/run-dir missing).
#   4. gh forwards 127.0.0.1:<port> -> container sshd and execs local `ssh` with the selected key.
[[ -n "${_VOIDLINK_SSH_LOADED:-}" ]] && return 0
_VOIDLINK_SSH_LOADED=1
VL_SSH_LIB_DIR="${VOIDLINK_LIB_DIR:-$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)}"

VL_SSH_KEY=""
VL_SSH_OPTS=()
VL_SSH_LAST_KIND="none"
VL_SSH_LAST_DETAIL=""
VL_SSH_VERIFIED=0
VL_SSH_REMOTE_USER=""
VL_SSH_REMOTE_HOST=""
VL_SSH_REMOTE_PWD=""
VL_SSH_REMOTE_WORK=""
VL_SSH_REMOTE_SSHD=""

# Probe & connection failure return codes (distinct from remote command exit codes).
readonly VL_RC_SSHD_MISSING=90
readonly VL_RC_SSH_TUNNEL=91
readonly VL_RC_SSH_AUTH=92
readonly VL_RC_SSH_KEYS=93
readonly VL_RC_SSH_TIMEOUT=94

vl_gh_exec() {
  # GH_TOKEN takes precedence over GITHUB_TOKEN in gh, but unset ambient tokens
  # explicitly so a stale GITHUB_TOKEN on the device can never hijack the session.
  env -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN \
    GH_NO_UPDATE_NOTIFIER=1 GH_TOKEN="$VL_TOKEN" gh "$@"
}

vl_ssh_kind_to_rc() {
  case "${1:-unknown}" in
    sshd_missing) return "$VL_RC_SSHD_MISSING" ;;
    tunnel)       return "$VL_RC_SSH_TUNNEL" ;;
    auth)         return "$VL_RC_SSH_AUTH" ;;
    keys)         return "$VL_RC_SSH_KEYS" ;;
    timeout)      return "$VL_RC_SSH_TIMEOUT" ;;
    gh_missing)   return 127 ;;
    *)            return 1 ;;
  esac
}

# Validates or creates the dedicated ~/.ssh/codespaces.auto Ed25519 keypair that
# `gh codespace ssh` uses. Fixes half-generated pairs and stale .pub mismatches so
# `gh` never falls back to an unrelated ~/.ssh/id_* key from `ssh -G localhost`.
vl_ssh_ensure_keypair() {
  if ! vl_have ssh-keygen; then
    VL_SSH_LAST_KIND="keys"
    VL_SSH_LAST_DETAIL="ssh-keygen not found. Run: pkg install openssh"
    return "$VL_RC_SSH_KEYS"
  fi
  local ssh_dir="$HOME/.ssh" key="${VOIDLINK_SSH_KEY:-$HOME/.ssh/codespaces.auto}"
  if ! mkdir -p "$ssh_dir" 2>/dev/null; then
    VL_SSH_LAST_KIND="keys"
    VL_SSH_LAST_DETAIL="Cannot create $ssh_dir"
    return "$VL_RC_SSH_KEYS"
  fi
  chmod 700 "$ssh_dir" 2>/dev/null || true

  local pub="${key}.pub" derived="" stored="" valid_priv=0
  if [[ -f "$key" ]]; then
    chmod 600 "$key" 2>/dev/null || true
    if derived="$(ssh-keygen -y -f "$key" 2>/dev/null)" && [[ -n "$derived" ]]; then
      valid_priv=1
    else
      local bad_bak=""
      bad_bak="$key.corrupt.$(vl_now)"
      mv -f "$key" "$bad_bak" 2>/dev/null || rm -f "$key"
      chmod 600 "$bad_bak" 2>/dev/null || true
      vl_log WARN "Quarantined unreadable SSH private key to $bad_bak"
    fi
  fi

  if (( valid_priv == 0 )); then
    rm -f "$pub" 2>/dev/null || true
    if ! ssh-keygen -q -t ed25519 -N '' -C 'voidlink-termux-codespaces' -f "$key" >/dev/null 2>&1; then
      VL_SSH_LAST_KIND="keys"
      VL_SSH_LAST_DETAIL="Failed to generate Ed25519 keypair at $key"
      return "$VL_RC_SSH_KEYS"
    fi
    derived="$(ssh-keygen -y -f "$key" 2>/dev/null || true)"
  fi

  chmod 600 "$key" 2>/dev/null || true
  [[ ! -f "$pub" ]] || stored="$(awk '{print $1" "$2}' "$pub" 2>/dev/null || true)"
  if [[ "$stored" != "$(awk '{print $1" "$2}' <<< "$derived")" ]]; then
    printf '%s %s\n' "$derived" 'voidlink-termux-codespaces' > "$pub"
    vl_log INFO "Refreshed SSH public key file $pub from private key"
  fi
  chmod 644 "$pub" 2>/dev/null || true
  VL_SSH_KEY="$key"
  return 0
}

# Forces regeneration of the Codespaces client keypair (used after publickey rejection).
vl_ssh_repair_keypair() {
  local key="${VOIDLINK_SSH_KEY:-$HOME/.ssh/codespaces.auto}" stamp
  stamp="$(vl_now)"
  [[ ! -f "$key" ]] || { mv -f "$key" "$key.rejected.$stamp" 2>/dev/null && chmod 600 "$key.rejected.$stamp" 2>/dev/null; } || true
  rm -f "${key}.pub" 2>/dev/null || true
  vl_log WARN "Rotated rejected local Codespaces SSH keypair"
  vl_ssh_ensure_keypair
}

vl_ssh_build_opts() {
  local key="${VL_SSH_KEY:-${VOIDLINK_SSH_KEY:-$HOME/.ssh/codespaces.auto}}"
  VL_SSH_OPTS=(
    -i "$key"
    -o IdentitiesOnly=yes
    -o BatchMode=yes
    -o PasswordAuthentication=no
    -o NoHostAuthenticationForLocalhost=yes
    -o "ConnectTimeout=${VOIDLINK_SSH_CONNECT_TIMEOUT:-15}"
    -o "ServerAliveInterval=${VOIDLINK_SSH_KEEPALIVE:-15}"
    -o "ServerAliveCountMax=${VOIDLINK_SSH_KEEPALIVE_MAX:-4}"
    -o TCPKeepAlive=yes
  )
}

# Matches cli/cli connectionReady(): Available + complete tunnelProperties.
# Accepts both REST camelCase (tunnelProperties/tunnelId) and snake_case variants.
vl_tunnel_ready_from_json() {
  jq -e '
    .state == "Available"
    and (.pending_operation == null or .pending_operation == false)
    and ((.connection.tunnelProperties // .connection.tunnel_properties // {}) |
      ((.connectAccessToken // .connect_access_token // "") | length > 0)
      and ((.managePortsAccessToken // .manage_ports_access_token // "") | length > 0)
      and ((.serviceUri // .service_uri // "") | length > 0)
      and ((.tunnelId // .tunnel_id // "") | length > 0)
      and ((.clusterId // .cluster_id // "") | length > 0)
      and ((.domain // "") | length > 0))
  ' >/dev/null 2>&1 <<< "${1-}"
}

# Waits after VM reaches Available until GitHub has issued tunnel credentials and
# no pending operation is in progress. Never prints or caches tunnel tokens.
vl_cs_wait_tunnel_ready() {
  local name="$1" timeout="${2:-${VOIDLINK_TUNNEL_WAIT:-45}}" enc
  enc="$(vl_urlencode "$name")"
  local start now state="Checking" pending="false" has_conn="0"
  start="$(vl_now)"
  vl_spinner_start "[$name] Waiting for tunnel endpoint & host agent"
  while true; do
    now="$(vl_now)"
    if (( now - start >= timeout )); then
      vl_spinner_stop WARN "VM is ${state}, but tunnel credentials were not ready after ${timeout}s (pending_operation=${pending})."
      return 3
    fi
    # cli/cli requests ?internal=true&refresh=true so GitHub populates connection.tunnelProperties.
    if vl_api_request GET "/user/codespaces/$enc?internal=true&refresh=true"; then
      local json
      json="$(cat "$VL_BODY_FILE")"
      state="$(jq -r '.state // "Unknown"' <<< "$json")"
      pending="$(jq -r 'if .pending_operation == null or .pending_operation == false then "false" else "true" end' <<< "$json")"
      has_conn="$(jq -r 'if (.connection | type) == "object" then "1" else "0" end' <<< "$json")"
      if vl_tunnel_ready_from_json "$json"; then
        VL_LIVE_CS_JSON="$json"
        vl_spinner_stop OK "Tunnel endpoint ready for '$name' (host agent online)."
        return 0
      fi
      if [[ "$state" == "Available" && "$pending" == "false" && "$has_conn" == "0" ]]; then
        # Endpoint omits connection metadata (public REST surface): allow a brief
        # post-start settle, then let the real SSH probe be the authority.
        local settle="${VOIDLINK_TUNNEL_SETTLE:-2}"
        if (( now - start >= settle )); then
          VL_LIVE_CS_JSON="$json"
          vl_spinner_stop OK "VM Available; connection metadata hidden by API — verifying via live SSH probe."
          return 0
        fi
      fi
      if [[ "$state" == "Failed" ]]; then
        vl_spinner_stop FAIL "Codespace '$name' entered Failed state while preparing tunnel."
        return 1
      fi
    else
      if [[ "$VL_ERR_KIND" == "not_found" ]]; then
        vl_spinner_stop FAIL "Codespace '$name' disappeared (HTTP 404). Deleted Codespaces cannot be recovered automatically."
        vl_cs_clear_missing_selection "$name"
        return 1
      fi
    fi
    sleep "$VL_POLL_INTERVAL" 2>/dev/null || { vl_spinner_stop ""; return 130; }
  done
}

# Classifies `gh codespace ssh` / OpenSSH stderr into actionable failure kinds.
vl_ssh_classify_stderr() {
  local err="${1-}" rc="${2:-1}" mode="${3:-interactive}"
  local low="${err,,}"
  VL_SSH_LAST_DETAIL=""
  if [[ "$low" == *"failed to start ssh server"* || "$low" == *"ssh server is installed in the container"* || "$low" == *"error getting ssh server details"* ]]; then
    VL_SSH_LAST_KIND="sshd_missing"
    VL_SSH_LAST_DETAIL="VM host agent could not start sshd inside the dev container (missing openssh-server, host keys, /run/sshd, or container still initializing)."
  elif [[ "$low" == *"selecting ssh keys"* || "$low" == *"generating automatic keypair"* || "$low" == *"could not load ssh configuration"* || "$low" == *"unprotected private key"* || "$low" == *"bad permissions"* || "$low" == *"load key "* ]]; then
    VL_SSH_LAST_KIND="keys"
    VL_SSH_LAST_DETAIL="Local SSH client key or ~/.ssh configuration error."
  elif [[ "$low" == *"permission denied (publickey"* || "$low" == *"too many authentication failures"* || "$low" == *"no supported authentication methods"* ]]; then
    VL_SSH_LAST_KIND="auth"
    VL_SSH_LAST_DETAIL="Container sshd rejected the client public key."
  elif [[ "$low" == *"error connecting to codespace"* || "$low" == *"port forwarder"* || "$low" == *"forwarded port"* || "$low" == *"tunnel closed"* || "$low" == *"rel.tunnels"* || "$low" == *"websocket"* || "$low" == *"no route to host"* || "$low" == *"network is unreachable"* || "$low" == *"connection refused"* || "$low" == *"timed out while waiting"* ]]; then
    VL_SSH_LAST_KIND="tunnel"
    VL_SSH_LAST_DETAIL="Could not reach the Codespaces tunnel relay (network drop, blocked relay, or host agent still waking)."
  elif [[ "$low" == *"i/o timeout"* || "$low" == *"connection timed out"* || "$rc" == "124" ]]; then
    VL_SSH_LAST_KIND="timeout"
    VL_SSH_LAST_DETAIL="SSH handshake timed out before remote shell responded."
  elif [[ "$rc" == "255" ]]; then
    VL_SSH_LAST_KIND="drop"
    VL_SSH_LAST_DETAIL="SSH transport dropped mid-session (exit 255 — network change or Codespace suspended)."
  elif [[ "$mode" == "command" || "$mode" == "probe" ]] && [[ "$low" == *"shell closed:"* ]]; then
    # `gh` wraps non-zero remote command exits as `shell closed: exit status N`.
    VL_SSH_LAST_KIND="remote_exit"
    VL_SSH_LAST_DETAIL="Remote command exited non-zero on the Codespace."
  elif [[ "$mode" == "command" ]] && (( rc > 0 && rc < 90 )); then
    VL_SSH_LAST_KIND="remote_exit"
    VL_SSH_LAST_DETAIL="Remote command exited with status $rc."
  else
    VL_SSH_LAST_KIND="unknown"
    VL_SSH_LAST_DETAIL="SSH exited with code $rc."
  fi
  return 0
}

# Read-only remote probe script executed through REAL `gh codespace ssh` + sshd.
vl_ssh_probe_script() {
  cat <<'PROBE'
u="$(id -un 2>/dev/null || whoami)"
h="$(hostname 2>/dev/null || uname -n)"
p="$(pwd)"
s=""
for c in /usr/sbin/sshd /usr/local/sbin/sshd /sbin/sshd; do
  [ -x "$c" ] && { s="$c"; break; }
done
[ -n "$s" ] || s="$(command -v sshd 2>/dev/null || printf 'missing')"
w="${GITHUB_WORKSPACE:-}"
if [ -z "$w" ] && [ -d /workspaces ]; then
  for d in /workspaces/*; do
    [ -d "$d" ] && { w="$d"; break; }
  done
fi
[ -n "$w" ] || w="$HOME"
k="$(uname -sr 2>/dev/null || printf 'Linux')"
printf 'VL_PROBE_OK\t%s\t%s\t%s\t%s\t%s\t%s\n' "$u" "$h" "$p" "$s" "$w" "$k"
PROBE
}

# Executes a real end-to-end SSH probe (tunnel -> host agent -> container sshd -> remote bash).
# Returns 0 ONLY when the remote machine actually answered VL_PROBE_OK.
vl_ssh_probe() {
  local name="$1" budget="${2:-${VOIDLINK_SSH_PROBE_TIMEOUT:-45}}" rc=0
  VL_SSH_VERIFIED=0
  if ! vl_have gh; then
    VL_SSH_LAST_KIND="gh_missing"
    VL_SSH_LAST_DETAIL="GitHub CLI ('gh') missing. Run: pkg install gh"
    return 127
  fi
  vl_ssh_ensure_keypair || return $?
  vl_ssh_build_opts

  local out_f="$VL_RUNTIME_DIR/ssh_probe.out" err_f="$VL_RUNTIME_DIR/ssh_probe.err" script_f="$VL_RUNTIME_DIR/ssh_probe.sh"
  : > "$out_f"; : > "$err_f"
  vl_ssh_probe_script > "$script_f"
  chmod 600 "$script_f"

  if vl_have timeout; then
    timeout --foreground "$budget" env -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN \
      GH_NO_UPDATE_NOTIFIER=1 GH_TOKEN="$VL_TOKEN" gh codespace ssh -c "$name" \
      -- "${VL_SSH_OPTS[@]}" -T bash -s < "$script_f" > "$out_f" 2> "$err_f" || rc=$?
  else
    vl_gh_exec codespace ssh -c "$name" -- "${VL_SSH_OPTS[@]}" -T bash -s \
      < "$script_f" > "$out_f" 2> "$err_f" || rc=$?
  fi

  local marker="" r_user="" r_host="" r_pwd="" r_sshd="" r_work="" r_os="" line=""
  line="$(grep -a '^VL_PROBE_OK' "$out_f" 2>/dev/null | head -n 1 || true)"
  if (( rc == 0 )) && [[ -n "$line" ]]; then
    IFS=$'\t' read -r marker r_user r_host r_pwd r_sshd r_work r_os <<< "$line"
    marker="${marker%$'\r'}"
    r_os="${r_os%$'\r'}"
    if [[ "$marker" == "VL_PROBE_OK" && -n "$r_user" && -n "$r_host" ]]; then
      VL_SSH_VERIFIED=1
      VL_SSH_LAST_KIND="none"
      VL_SSH_LAST_DETAIL=""
      VL_SSH_REMOTE_USER="$r_user"
      VL_SSH_REMOTE_HOST="$r_host"
      VL_SSH_REMOTE_PWD="$r_pwd"
      VL_SSH_REMOTE_WORK="$r_work"
      VL_SSH_REMOTE_SSHD="$r_sshd"
      vl_state_merge "$(jq -nc --arg n "$name" --arg now "$(vl_iso8601)" \
        --arg rh "$r_user@$r_host" --arg rw "$r_work" \
        '{ssh_health: "HEALTHY", last_ssh_verified_at: $now, last_ssh_error_kind: "none",
          remote_endpoint: $rh, remote_workdir: $rw, last_session_codespace: $n}')" || true
      vl_log INFO "SSH probe verified target=$name remote=$r_user@$r_host sshd=$r_sshd work=$r_work"
      return 0
    fi
  fi

  local err_txt
  err_txt="$(cat "$err_f" 2>/dev/null || true)"
  vl_ssh_classify_stderr "$err_txt" "$rc" "probe"
  vl_state_merge "$(jq -nc --arg k "$VL_SSH_LAST_KIND" \
    '{ssh_health: "FAILED", last_ssh_error_kind: $k}')" || true
  vl_log WARN "SSH probe failed target=$name kind=$VL_SSH_LAST_KIND rc=$rc detail=$VL_SSH_LAST_DETAIL"
  local out_rc=1
  vl_ssh_kind_to_rc "$VL_SSH_LAST_KIND" || out_rc=$?
  return "$out_rc"
}

# Full preflight: wait for tunnel credentials -> ensure keypair -> probe with bounded
# retries (handles postCreate/postStart races, stale pubkey, and transient tunnel drops).
# Only returns 0 after a real remote shell answered the probe.
vl_ssh_preflight() {
  local name="$1" quiet="${2:-0}"
  vl_cs_wait_tunnel_ready "$name" || return $?

  local max_attempts="${VOIDLINK_SSHD_RETRIES:-4}" attempt=1 rc=0 delay rotated=0
  vl_is_uint "$max_attempts" || max_attempts=4
  (( max_attempts >= 1 )) || max_attempts=1

  while (( attempt <= max_attempts )); do
    if (( quiet == 0 )); then
      vl_spinner_start "[$name] Verifying container sshd & remote shell (attempt $attempt/$max_attempts)"
    fi
    rc=0
    vl_ssh_probe "$name" || rc=$?
    if (( quiet == 0 )); then
      vl_spinner_stop ""
    fi
    if (( rc == 0 )); then
      return 0
    fi

    if [[ "$VL_SSH_LAST_KIND" == "auth" || "$VL_SSH_LAST_KIND" == "keys" ]] && (( rotated == 0 )); then
      rotated=1
      vl_notify WARN "SSH key rejected or invalid — rotating ~/.ssh/codespaces.auto and re-registering via host agent."
      vl_ssh_repair_keypair || return "$VL_RC_SSH_KEYS"
      continue
    fi

    if (( attempt < max_attempts )); then
      case "$VL_SSH_LAST_KIND" in
        sshd_missing|tunnel|timeout) ;;
        *) break ;;
      esac
      delay=$(( attempt * 2 ))
      if (( quiet == 0 )); then
        vl_notify INFO "Remote SSH not ready yet (${VL_SSH_LAST_KIND}). Retrying in ${delay}s (container postStart may still be running)..."
      fi
      sleep "$delay" 2>/dev/null || return 130
      # Re-read live state; if VM dropped out of Available, start it again.
      if vl_cs_get_live "$name" >/dev/null 2>&1; then
        local st
        st="$(jq -r '.state // "Unknown"' <<< "$VL_LIVE_CS_JSON")"
        if [[ "$st" != "Available" ]]; then
          vl_cs_start plain "$name" || return 1
          vl_cs_wait_tunnel_ready "$name" || return $?
        fi
      fi
    fi
    attempt=$(( attempt + 1 ))
  done

  if [[ "$VL_SSH_LAST_KIND" == "sshd_missing" ]]; then
    vl_ssh_remediate_sshd "$name"
    return $?
  fi

  vl_ssh_print_failure "$name" "$VL_SSH_LAST_KIND"
  vl_ssh_kind_to_rc "$VL_SSH_LAST_KIND" || return $?
}

vl_ssh_print_failure() {
  local name="$1" kind="$2"
  vl_notify ERROR "SSH connection to '$name' was NOT established (${kind})."
  printf '  %bReason:%b %s\n' "$C_WARN" "$C_RESET" "${VL_SSH_LAST_DETAIL:-unknown error}"
  case "$kind" in
    tunnel|timeout)
      printf '  %bAction:%b Check internet connectivity and that *.rel.tunnels.api.visualstudio.com (TCP 443) is reachable, then use [9] Reconnect.\n' "$C_MUTED" "$C_RESET"
      ;;
    auth|keys)
      printf '  %bAction:%b Run [8] Remote terminal -> [6] SSH diagnostics to reset the client keypair.\n' "$C_MUTED" "$C_RESET"
      ;;
    gh_missing)
      printf '  %bAction:%b pkg install gh openssh\n' "$C_MUTED" "$C_RESET"
      ;;
  esac
}

# Remediation workflow when VM host agent reports:
# "failed to start SSH server: Please check if an SSH server is installed in the container."
vl_ssh_remediate_sshd() {
  local name="$1"
  vl_notify ERROR "Container SSH server failed to start on '$name' (host agent StartRemoteServerAsync rejected)."
  printf '  %bThe VM is running, but sshd inside the dev container is missing or failed to start.%b\n' "$C_WARN" "$C_RESET"

  if [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] || ! vl_has_tty; then
    printf '  %bFix:%b Add "ghcr.io/devcontainers/features/sshd:1" to .devcontainer/devcontainer.json + postStartCommand ensure-sshd.sh, then rebuild.\n' "$C_MUTED" "$C_RESET"
    return "$VL_RC_SSHD_MISSING"
  fi

  local repo="" dcpath="" choice=""
  if vl_cs_get_live "$name" >/dev/null 2>&1; then
    repo="$(jq -r '.repository.full_name // ""' <<< "$VL_LIVE_CS_JSON")"
    dcpath="$(jq -r '.devcontainer_path // ""' <<< "$VL_LIVE_CS_JSON")"
  fi

  while true; do
    vl_panel_begin "CONTAINER SSH REPAIR" "$name"
    vl_kv "REPO" "${repo:-unknown}"
    vl_kv "DEVCONT" "${dcpath:-default universal image / none}"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Re-probe SSH now (after fixing in web terminal)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Export devcontainer sshd:1 fix locally"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[3]${C_PANEL} Commit devcontainer fix to repository (opt-in)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[4]${C_PANEL} Rebuild container via gh codespace rebuild"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Return without connecting"
    vl_panel_end
    printf '\n'
    vl_read_line "  ${C_CRIMSON}SSH FIX${C_RESET} ${G_PTR} " choice || return "$VL_RC_SSHD_MISSING"
    case "${choice//[$' \t\r']/}" in
      1)
        vl_ssh_probe "$name" && { vl_notify OK "Container sshd is now responding — remote endpoint verified."; return 0; }
        ;;
      2)
        local out_dir=""
        if vl_ssh_export_devcontainer_fix "$repo" "$dcpath" out_dir; then
          vl_notify OK "Wrote devcontainer SSH fix to $out_dir"
          printf '  Commit .devcontainer/devcontainer.json and .devcontainer/ensure-sshd.sh to %s, then choose [4] Rebuild.\n' "${repo:-your repo}"
        fi
        vl_pause
        ;;
      3)
        vl_ssh_commit_devcontainer_fix "$repo" "$dcpath" || true
        vl_pause
        ;;
      4)
        vl_ssh_rebuild_container "$name" && return 0
        ;;
      0|"") return "$VL_RC_SSHD_MISSING" ;;
      *)
        vl_notify WARN "Invalid repair option '${choice:0:12}'. Choose 0-4."
        sleep 1
        ;;
    esac
  done
}

# Builds merged devcontainer JSON content into $3 (variable name) — merges existing repo config if accessible.
vl_ssh_build_devcontainer_fix() {
  local repo="$1" dcpath="${2:-.devcontainer/devcontainer.json}" out_var="$3"
  [[ -n "$dcpath" && "$dcpath" != "null" ]] || dcpath=".devcontainer/devcontainer.json"
  local existing="" enc_path
  enc_path="$(vl_urlencode "$dcpath")"
  if [[ -n "$repo" && "$repo" != "unknown" ]] && vl_api_request GET "/repos/$repo/contents/$enc_path" >/dev/null 2>&1; then
    if [[ "$(jq -r '.encoding // ""' "$VL_BODY_FILE")" == "base64" ]]; then
      existing="$(jq -r '.content // ""' "$VL_BODY_FILE" | tr -d '\n' | base64 -d 2>/dev/null || true)"
    fi
  fi
  local merged
  if [[ -n "$existing" ]] && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$existing"; then
    merged="$(jq -c '
      .features = ((.features // {}) + {"ghcr.io/devcontainers/features/sshd:1": {}})
      | .postStartCommand = (
          if ((.postStartCommand // "") | type) == "string" then
            (if (.postStartCommand // "") == "" then "bash .devcontainer/ensure-sshd.sh"
             elif (.postStartCommand | contains("ensure-sshd.sh")) then .postStartCommand
             else .postStartCommand + " && bash .devcontainer/ensure-sshd.sh" end)
          else .postStartCommand
          end)
    ' <<< "$existing")" || merged=""
  fi
  if [[ -z "${merged:-}" ]]; then
    merged='{
  "name": "Codespace (SSH enabled)",
  "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
  "features": {
    "ghcr.io/devcontainers/features/sshd:1": {}
  },
  "postStartCommand": "bash .devcontainer/ensure-sshd.sh"
}'
  fi
  printf -v "$out_var" '%s\n' "$merged"
}

vl_ssh_export_devcontainer_fix() {
  local repo="$1" dcpath="$2" out_var="$3"
  local safe="${repo//\//_}"
  local out_dir="$HOME/voidlink-ssh-fix/${safe:-codespace}/.devcontainer"
  local json=""
  vl_ssh_build_devcontainer_fix "$repo" "$dcpath" json
  mkdir -p "$out_dir" 2>/dev/null || return 1
  chmod 700 "$HOME/voidlink-ssh-fix" "$HOME/voidlink-ssh-fix/${safe:-codespace}" 2>/dev/null || true
  printf '%s' "$json" > "$out_dir/devcontainer.json"
  cp "$VL_SSH_LIB_DIR/remote_sshd_ensure.sh" "$out_dir/ensure-sshd.sh"
  chmod 644 "$out_dir/devcontainer.json"
  chmod 755 "$out_dir/ensure-sshd.sh"
  printf -v "$out_var" '%s' "$out_dir"
  return 0
}

# Optional, explicitly confirmed GitHub Contents API commit of the devcontainer SSH fix.
vl_ssh_commit_devcontainer_fix() {
  local repo="$1" dcpath="${2:-.devcontainer/devcontainer.json}"
  if [[ -z "$repo" || "$repo" == "unknown" || ! "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    vl_notify ERROR "Cannot determine target repository for this Codespace."
    return 1
  fi
  local confirm=""
  vl_read_line "  Type COMMIT FIX to push .devcontainer SSH config to $repo: " confirm || return 1
  if [[ "$confirm" != "COMMIT FIX" ]]; then
    vl_notify INFO "Repository commit cancelled."
    return 1
  fi

  local json="" branch="" dc_file=".devcontainer/devcontainer.json" es_file=".devcontainer/ensure-sshd.sh"
  vl_ssh_build_devcontainer_fix "$repo" "$dcpath" json
  if ! vl_api_request GET "/repos/$repo"; then
    vl_notify ERROR "Cannot access repository $repo (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
    return 1
  fi
  branch="$(jq -r '.default_branch // "main"' "$VL_BODY_FILE")"
  if ! vl_api_request GET "/repos/$repo/branches/$(vl_urlencode "$branch")" >/dev/null 2>&1; then
    branch="main"
  fi
  # Prefer live Codespace branch if set.
  local cs_ref
  cs_ref="$(jq -r '.git_status.ref // ""' <<< "${VL_LIVE_CS_JSON:-{}}")"
  [[ -z "$cs_ref" || "$cs_ref" == "null" ]] || branch="$cs_ref"

  local file content b64 sha enc_file payload msg
  msg="chore(devcontainer): enable sshd feature for Termux gh codespace ssh"
  for file in "$dc_file" "$es_file"; do
    if [[ "$file" == "$dc_file" ]]; then content="$json"; else content="$(cat "$VL_SSH_LIB_DIR/remote_sshd_ensure.sh")"$'\n'; fi
    b64="$(printf '%s' "$content" | base64 | tr -d '\n')"
    enc_file="$(vl_urlencode "$file")"
    sha=""
    if vl_api_request GET "/repos/$repo/contents/$enc_file?ref=$(vl_urlencode "$branch")" >/dev/null 2>&1; then
      sha="$(jq -r '.sha // ""' "$VL_BODY_FILE")"
    fi
    payload="$(jq -nc --arg m "$msg" --arg c "$b64" --arg b "$branch" --arg s "$sha" \
      'if $s == "" then {message:$m, content:$c, branch:$b} else {message:$m, content:$c, branch:$b, sha:$s} end')"
    if ! vl_api_request PUT "/repos/$repo/contents/$enc_file" "$payload"; then
      vl_notify ERROR "Failed to commit $file to $repo@$branch (HTTP $VL_HTTP_CODE): $VL_API_MESSAGE"
      printf '  %bFine-grained PAT needs Repository permissions -> Contents: Read and write on %s.%b\n' "$C_WARN" "$repo" "$C_RESET"
      return 1
    fi
    vl_notify OK "Committed $file to $repo@$branch."
  done
  printf '  %bNext: choose [4] Rebuild container so the new devcontainer feature is installed.%b\n' "$C_EMBER" "$C_RESET"
  return 0
}

vl_ssh_rebuild_container() {
  local name="$1" confirm=""
  vl_panel_begin "CONFIRM CONTAINER REBUILD" "$name"
  vl_panel_line "${C_WARN}Rebuild restarts the dev container using the repo's devcontainer config.${C_PANEL}"
  vl_panel_line "${C_MUTED}- /workspaces volume (your repo files, incl. uncommitted edits) is preserved.${C_PANEL}"
  vl_panel_line "${C_MUTED}- Container rootfs changes OUTSIDE /workspaces (apt installs in /usr, /etc) reset.${C_PANEL}"
  vl_panel_line "${C_MUTED}- Repo devcontainer must include sshd (or default image) for SSH to start.${C_PANEL}"
  vl_panel_end
  vl_read_line "  Type REBUILD to rebuild '$name' now: " confirm || return 1
  if [[ "$confirm" != "REBUILD" ]]; then
    vl_notify INFO "Rebuild cancelled."
    return 1
  fi
  local rc=0
  vl_gh_exec codespace rebuild -c "$name" || rc=$?
  if (( rc != 0 )); then
    vl_notify ERROR "gh codespace rebuild failed (exit $rc). Commit the devcontainer fix first ([3])."
    return 1
  fi
  vl_cs_wait_tunnel_ready "$name" "${VOIDLINK_REBUILD_TIMEOUT:-300}" || return 1
  vl_ssh_probe "$name"
}

# Runs `gh codespace ssh` attached to the controlling terminal.
# MODE: interactive | command (command string in $3).
# For interactive mode, callers MUST have passed vl_ssh_preflight first; this function
# never claims "attached" before invoking gh and verifies remote completion afterward.
vl_ssh_exec_raw() {
  local name="$1" mode="${2:-interactive}" cmd="${3-}" rc=0
  if ! vl_have gh; then
    VL_SSH_LAST_KIND="gh_missing"
    VL_SSH_LAST_DETAIL="GitHub CLI ('gh') missing. Run: pkg install gh"
    vl_notify ERROR "$VL_SSH_LAST_DETAIL"
    return 127
  fi
  vl_ssh_ensure_keypair || { vl_notify ERROR "$VL_SSH_LAST_DETAIL"; return $?; }
  vl_ssh_build_opts

  local err_file="$VL_RUNTIME_DIR/ssh_session.err"
  : > "$err_file"
  vl_stop_spinner

  VL_CHILD_RUNNING=1
  trap ':' INT QUIT

  if [[ "$mode" == "command" ]]; then
    local script_file="$VL_RUNTIME_DIR/remote_cmd.sh"
    if ! vl_atomic_write_str "$script_file" "$cmd"$'\n'; then
      VL_CHILD_RUNNING=0
      vl_install_traps
      vl_notify ERROR "Could not stage remote command script."
      return 1
    fi
    # -T: no remote PTY for one-shot commands -> exact stdout bytes & exit status.
    vl_gh_exec codespace ssh -c "$name" -- "${VL_SSH_OPTS[@]}" -T bash -s \
      < "$script_file" 2> >(tee "$err_file" >&2) || rc=$?
    wait 2>/dev/null || true
    rm -f "$script_file"
  else
    printf '\n'
    vl_panel_begin "SECURE SHELL UPLINK" "VERIFIED ENDPOINT"
    vl_kv "LOCAL" "Termux (Android) — dashboard suspended"
    vl_kv "REMOTE" "${VL_SSH_REMOTE_USER:-codespace}@${VL_SSH_REMOTE_HOST:-$name}"
    vl_kv "WORKDIR" "${VL_SSH_REMOTE_WORK:-${VL_SSH_REMOTE_PWD:-~}}"
    vl_panel_line "${C_OK}sshd verified.${C_PANEL} Full TTY (-tt) opening."
    vl_panel_line "${C_MUTED}Resize, Ctrl+C/D & long jobs supported.${C_PANEL}"
    vl_panel_line "${C_MUTED}Type 'exit' or Ctrl+D to return.${C_PANEL}"
    vl_panel_end
    printf '\n'

    # -tt forces remote PTY allocation; OpenSSH forwards SIGWINCH automatically on resize.
    if vl_has_tty; then
      vl_gh_exec codespace ssh -c "$name" -- -tt "${VL_SSH_OPTS[@]}" \
        < /dev/tty > /dev/tty 2> >(tee "$err_file" > /dev/tty) || rc=$?
    else
      vl_gh_exec codespace ssh -c "$name" -- -tt "${VL_SSH_OPTS[@]}" \
        2> >(tee "$err_file" >&2) || rc=$?
    fi
    wait 2>/dev/null || true
  fi

  VL_CHILD_RUNNING=0
  vl_install_traps
  stty sane < /dev/tty >/dev/null 2>&1 || true

  local err_txt status now
  err_txt="$(cat "$err_file" 2>/dev/null || true)"
  now="$(vl_iso8601)"

  printf '\n'
  if (( rc == 0 )); then
    status="IDLE"
    VL_SSH_LAST_KIND="none"
    vl_state_merge "$(jq -nc --arg st "$status" --argjson rc 0 --arg now "$now" \
      '{connection_status: $st, last_session_exit: $rc, last_session_at: $now,
        ssh_health: "HEALTHY", last_ssh_error_kind: "none"}')" || true
    if [[ "$mode" == "interactive" ]]; then
      vl_notify OK "Remote session on '$name' completed (exit 0). Returning to dashboard."
    fi
  else
    vl_ssh_classify_stderr "$err_txt" "$rc" "$mode"
    case "$VL_SSH_LAST_KIND" in
      remote_exit)
        status="IDLE"
        vl_state_merge "$(jq -nc --arg st "$status" --argjson rc "$rc" --arg now "$now" \
          '{connection_status: $st, last_session_exit: $rc, last_session_at: $now}')" || true
        ;;
      drop)
        status="DROPPED (exit 255)"
        vl_state_merge "$(jq -nc --arg st "$status" --argjson rc "$rc" --arg now "$now" --arg k "$VL_SSH_LAST_KIND" \
          '{connection_status: $st, last_session_exit: $rc, last_session_at: $now,
            ssh_health: "DROPPED", last_ssh_error_kind: $k}')" || true
        vl_notify WARN "Remote session on '$name' dropped (exit 255) — network change or Codespace suspended."
        ;;
      *)
        status="SSH ERROR ($VL_SSH_LAST_KIND)"
        vl_state_merge "$(jq -nc --arg st "$status" --argjson rc "$rc" --arg now "$now" --arg k "$VL_SSH_LAST_KIND" \
          '{connection_status: $st, last_session_exit: $rc, last_session_at: $now,
            ssh_health: "FAILED", last_ssh_error_kind: $k}')" || true
        vl_ssh_print_failure "$name" "$VL_SSH_LAST_KIND"
        ;;
    esac
  fi
  vl_log INFO "SSH session target=$name mode=$mode exit=$rc kind=$VL_SSH_LAST_KIND"
  return "$rc"
}

# Retry wrapper for interactive sessions.
# vl_ssh_with_retry NAME MODE MAX_ATTEMPTS [COMMAND]
vl_ssh_with_retry() {
  local name="$1" mode="$2" max_attempts="$3" cmd="${4-}"
  VL_TARGET="$name"

  if [[ "$mode" == "command" ]]; then
    vl_ssh_exec_raw "$name" command "$cmd"
    return $?
  fi

  # Verify a real remote shell BEFORE ever printing an "attached" banner.
  vl_ssh_preflight "$name" || return $?

  local attempt=1 rc=0 delay
  while (( attempt <= max_attempts )); do
    if (( attempt > 1 )); then
      vl_state_set_str connection_status "RECONNECTING ($attempt/$max_attempts)" || true
      vl_notify INFO "Reconnect attempt $attempt/$max_attempts to '$name'..."
      if ! vl_ssh_preflight "$name"; then
        if ! vl_confirm "Remote endpoint still unreachable. Keep retrying?" "yes"; then
          return 1
        fi
        continue
      fi
    else
      vl_state_merge "$(jq -nc --arg n "$name" \
        '{connection_status: "CONNECTED", last_session_codespace: $n}')" || true
    fi

    rc=0
    vl_ssh_exec_raw "$name" interactive || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    # Only transport drops (255) / tunnel resets are retried here. Remote command
    # exit codes and explicit user cancellation are returned as-is.
    if [[ "$VL_SSH_LAST_KIND" != "drop" && "$VL_SSH_LAST_KIND" != "tunnel" ]]; then
      return "$rc"
    fi
    if (( attempt < max_attempts )); then
      delay=$(( 2 ** attempt ))
      if ! vl_confirm "SSH transport dropped. Reconnect in ${delay}s?" "yes"; then
        vl_state_set_str connection_status "DISCONNECTED (user)" || true
        return "$rc"
      fi
      sleep "$delay" 2>/dev/null || return 130
      if vl_cs_get_live "$name" >/dev/null 2>&1; then
        local st
        st="$(jq -r '.state // "Unknown"' <<< "$VL_LIVE_CS_JSON")"
        if [[ "$st" != "Available" ]]; then
          vl_cs_start plain "$name" || return 1
        fi
      fi
    fi
    attempt=$(( attempt + 1 ))
  done
  vl_notify ERROR "Could not maintain SSH to '$name' after $max_attempts attempts (last exit $rc)."
  return "$rc"
}

# Disconnects local session state without touching GitHub or stopping the VM.
vl_ssh_disconnect_local() {
  vl_state_merge '{"connection_status": "DISCONNECTED (local)"}' || true
  VL_SSH_VERIFIED=0
  vl_notify OK "Local SSH link state cleared. Remote Codespace was NOT stopped or modified."
}

# One-shot remote execution helper that stages a script safely via bash -s.
vl_ssh_run_script() {
  local name="$1" script="$2" rc=0
  if (( VL_SSH_VERIFIED == 0 )); then
    vl_ssh_preflight "$name" || return $?
  fi
  vl_ssh_exec_raw "$name" command "$script" || rc=$?
  return "$rc"
}

# Menu 8 -> [3]: proves output originates on the remote Codespace, not Android/Termux.
vl_remote_identity_check() {
  local name="$1"
  printf '\n  %bExecuting on REMOTE Codespace '%s' (never on local Termux)...%b\n' "$C_EMBER" "$name" "$C_RESET"
  local script
  script="$(cat <<'REMOTE'
printf '=== REMOTE CODESPACE IDENTITY ===\n'
printf 'CODESPACES        : %s\n' "${CODESPACES:-unset}"
printf 'CODESPACE_NAME    : %s\n' "${CODESPACE_NAME:-unset}"
printf 'whoami            : '; whoami
printf 'hostname          : '; hostname
printf 'pwd               : '; pwd
printf 'uname -a          : '; uname -a
printf -- '--- ls -la ---\n'
ls -la
REMOTE
)"
  local rc=0
  vl_ssh_run_script "$name" "$script" || rc=$?
  printf '\n  %bRemote command exit code:%b %b%d%b\n' "$C_MUTED" "$C_RESET" \
    "$([[ $rc -eq 0 ]] && printf '%s' "$C_OK" || printf '%s' "$C_CRIMSON")" "$rc" "$C_RESET"
  return "$rc"
}

# Menu 8 -> [4]: remote Git status, safe commit+push, and fast-forward pull.
vl_remote_git_sync() {
  local name="$1" work="${VL_SSH_REMOTE_WORK:-/workspaces}"
  vl_ssh_preflight "$name" || return $?
  work="$VL_SSH_REMOTE_WORK"
  local choice="" msg="" qwork qmsg script rc

  while true; do
    qwork="$(printf '%q' "$work")"
    script="cd $qwork 2>/dev/null || { echo 'No git workspace found at $work'; exit 2; }
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo 'Workspace is not a git repository.'; exit 3
fi
printf '=== REMOTE GIT SYNC: %s ===\\n' \"\$(git rev-parse --show-toplevel)\"
printf 'BRANCH : %s\\n' \"\$(git branch --show-current)\"
git status -sb
printf 'DIRTY_FILES=%s\\n' \"\$(git status --porcelain | wc -l | tr -d ' ')\"
UP=\"\$(git rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null || true)\"
if [ -n \"\$UP\" ]; then
  COUNTS=\"\$(git rev-list --left-right --count HEAD...@\{u\})\"
  printf 'AHEAD_BEHIND=%s\\n' \"\$COUNTS\"
else
  printf 'AHEAD_BEHIND=no-upstream\\n'
fi"
    rc=0
    vl_ssh_run_script "$name" "$script" || rc=$?
    if (( rc != 0 )); then
      vl_pause
      return "$rc"
    fi

    vl_panel_begin "PERSISTENCE & GIT SYNC" "$name"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Commit all changes & git push (no force)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Pull latest (git pull --ff-only)"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[3]${C_PANEL} Refresh status"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "  ${C_CRIMSON}GIT SYNC${C_RESET} ${G_PTR} " choice || return 0
    case "${choice//[$' \t\r']/}" in
      1)
        vl_read_line "  Commit message: " msg "chore: sync workspace changes from VOIDLINK Termux" || return 0
        [[ -n "${msg//[$' \t']/}" ]] || msg="chore: sync workspace changes from VOIDLINK Termux"
        (( ${#msg} <= 200 )) || { vl_notify ERROR "Commit message too long (>200 chars)."; continue; }
        qmsg="$(printf '%q' "$msg")"
        script="cd $qwork && git add -A && if git diff --cached --quiet; then echo 'Nothing to commit — working tree clean.'; else git -c user.name=\"\${GIT_AUTHOR_NAME:-\$(git config user.name || echo voidlink-user)}\" -c user.email=\"\${GIT_AUTHOR_EMAIL:-\$(git config user.email || echo codespace@users.noreply.github.com)}\" commit -m $qmsg && git push; fi"
        if ! vl_confirm "Commit & push all workspace changes on '$name'?" "yes"; then continue; fi
        rc=0
        vl_ssh_run_script "$name" "$script" || rc=$?
        if (( rc == 0 )); then
          vl_notify OK "Remote workspace committed & pushed (or already clean)."
          vl_cs_refresh quiet || true
        else
          vl_notify ERROR "Remote commit/push failed (exit $rc). Resolve auth/conflicts in remote terminal."
        fi
        vl_pause
        ;;
      2)
        if vl_confirm "Run 'git pull --ff-only' in remote workspace?" "yes"; then
          rc=0
          vl_ssh_run_script "$name" "cd $qwork && git pull --ff-only" || rc=$?
          (( rc == 0 )) && vl_cs_refresh quiet || true
          vl_pause
        fi
        ;;
      3) continue ;;
      0|"") return 0 ;;
      *) vl_notify WARN "Invalid sync option. Choose 0-3."; sleep 1 ;;
    esac
  done
}

# Menu 8 -> [5]: upload/download files using official `gh codespace cp`.
vl_remote_file_transfer() {
  local name="$1" dir="" src="" dst="" rec_flag="" rc=0
  vl_ssh_preflight "$name" || return $?
  vl_panel_begin "FILE TRANSFER (gh codespace cp)" "$name"
  vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Upload: Termux -> Codespace"
  vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Download: Codespace -> Termux"
  vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
  vl_panel_end
  vl_read_line "  ${C_CRIMSON}TRANSFER${C_RESET} ${G_PTR} " dir || return 0
  case "${dir//[$' \t\r']/}" in
    1)
      vl_read_line "  Local Termux path: " src || return 0
      vl_read_line "  Remote destination (e.g. /workspaces/repo/): " dst "${VL_SSH_REMOTE_WORK:-/workspaces}/" || return 0
      [[ -e "$src" ]] || { vl_notify ERROR "Local path does not exist: $src"; vl_pause; return 1; }
      [[ ! -d "$src" ]] || rec_flag="-r"
      [[ "$dst" == remote:* ]] || dst="remote:$dst"
      ;;
    2)
      vl_read_line "  Remote path on Codespace: " src || return 0
      vl_read_line "  Local Termux destination: " dst "$HOME/Download/" || return 0
      [[ "$src" == remote:* ]] || src="remote:$src"
      vl_read_line "  Recursive (-r) for directories? [y/N]: " rec_flag "n" || return 0
      [[ "${rec_flag,,}" == "y" || "${rec_flag,,}" == "yes" ]] && rec_flag="-r" || rec_flag=""
      ;;
    0|"") return 0 ;;
    *) vl_notify WARN "Invalid transfer option."; vl_pause; return 1 ;;
  esac
  if (( ${#src} > 512 || ${#dst} > 512 )); then
    vl_notify ERROR "Path too long."
    vl_pause
    return 1
  fi
  vl_notify INFO "Transferring via gh codespace cp..."
  local args=(codespace cp -c "$name")
  [[ -z "$rec_flag" ]] || args+=("$rec_flag")
  args+=("--" "$src" "$dst")
  vl_gh_exec "${args[@]}" || rc=$?
  if (( rc == 0 )); then
    vl_notify OK "File transfer completed: $src -> $dst"
  else
    vl_notify ERROR "File transfer failed (exit $rc). Check paths, permissions, and -r for directories."
  fi
  vl_pause
  return "$rc"
}

# Menu 8 -> [6]: SSH diagnostics & repair console.
vl_ssh_diagnostics_menu() {
  local name="$1" choice="" gh_ver=""
  gh_ver="$(gh --version 2>/dev/null | head -n 1 || printf 'gh unavailable')"
  while true; do
    vl_panel_begin "SSH DIAGNOSTICS & REPAIR" "$name"
    vl_kv "GH CLI" "$gh_ver"
    vl_kv "KEY" "${VOIDLINK_SSH_KEY:-$HOME/.ssh/codespaces.auto}"
    vl_kv "HEALTH" "$(vl_state_get ssh_health "UNTESTED")"
    vl_kv "LAST ERR" "$(vl_state_get last_ssh_error_kind "none")"
    vl_kv "ENDPOINT" "$(vl_state_get remote_endpoint "not verified yet")"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[1]${C_PANEL} Run verified end-to-end SSH probe now"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[2]${C_PANEL} Rotate local Codespaces SSH keypair & re-probe"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[3]${C_PANEL} Container sshd repair / devcontainer sshd:1 tools"
    vl_panel_line "  ${C_CRIMSON}${C_BOLD}[4]${C_PANEL} Apply VOIDLINK dark/crimson theme to Termux colors"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "  ${C_CRIMSON}SSH DIAG${C_RESET} ${G_PTR} " choice || return 0
    case "${choice//[$' \t\r']/}" in
      1)
        if vl_ssh_preflight "$name"; then
          vl_notify OK "Verified remote shell: ${VL_SSH_REMOTE_USER}@${VL_SSH_REMOTE_HOST} (sshd: ${VL_SSH_REMOTE_SSHD})"
        fi
        vl_pause
        ;;
      2)
        if vl_confirm "Rotate ~/.ssh/codespaces.auto keypair?" "yes"; then
          vl_ssh_repair_keypair && vl_ssh_preflight "$name" || true
          vl_pause
        fi
        ;;
      3)
        vl_ssh_remediate_sshd "$name" || true
        ;;
      4)
        vl_termux_apply_theme || true
        vl_pause
        ;;
      0|"") return 0 ;;
      *) vl_notify WARN "Invalid diagnostics option. Choose 0-4."; sleep 1 ;;
    esac
  done
}
