# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK v3 — remote computer provisioning: privileges, packages, services, users, Kali, restore reapply.
# Everything runs INSIDE the OpenHands sandbox; Termux only sends commands and streams output.
[[ -n "${_VOIDLINK_PROVISION_LOADED:-}" ]] && return 0
_VOIDLINK_PROVISION_LOADED=1

# Require verified privilege level for root operations.
# Returns 0 if real root (uid 0) or verified passwordless sudo; 1 otherwise.
vl_require_privilege() {
  case "${VL_ROOT_MODE:-unknown}" in
    root|sudo) return 0 ;;
    *)
      vl_notify ERROR "This sandbox user has NO root privileges (uid=$(vl_telem_get uid '?'), user=$(vl_telem_get user '?')). User-space installs still work."
      return 1
      ;;
  esac
}

# Decode real capabilities & restrictions into a human-readable report (stdout).
# Args: [compact] — compact skips the raw /proc dump, tool list and platform notes so the
# report fits a phone screen (38 rows) together with the diagnostics panels above it.
# shellcheck disable=SC2120
vl_privilege_report() {
  local compact="${1:-}" rows="${VL_H:-24}"
  [[ "$rows" =~ ^[0-9]+$ ]] || rows=24
  if [[ -z "$compact" ]] && (( rows < 46 )); then compact="compact"; fi
  if [[ "${VL_AGENT_READY:-0}" != "1" ]]; then
    printf 'Not connected to a live sandbox. Run: voidlink connect\n' >&2
    return 96
  fi
  vl_bridge_probe >/dev/null 2>&1 || true
  local uid user rmode pid1 systemd capa capc userns userns_av kali os_pretty
  uid="$(vl_telem_get uid '?')"
  user="$(vl_telem_get user '?')"
  rmode="$(vl_telem_get root_mode unknown)"
  pid1="$(vl_telem_get pid1 '?')"
  systemd="$(vl_telem_get systemd false)"
  capa="$(vl_telem_get cap_sys_admin false)"
  capc="$(vl_telem_get cap_sys_chroot false)"
  userns="$(vl_telem_get userns false)"
  userns_av="$(vl_telem_get userns_available false)"
  kali="$(vl_telem_get kali_mode unknown)"
  os_pretty="$(vl_telem_get os_pretty Linux)"

  local raw_caps=""
  if [[ "$compact" != "compact" ]]; then
    raw_caps="$(vl_remote_exec 'grep -E "^(Uid|Gid|Cap(Inh|Prm|Eff|Bnd)):" /proc/self/status; echo "---"; command -v docker podman unshare systemd-run 2>/dev/null || true' 0 10 2>/dev/null || true)"
  fi

  cat <<EOF
COMPUTER IDENTITY & PRIVILEGE REPORT (live-verified)
  OS / Kernel      : ${os_pretty} · $(vl_telem_get kernel '?') ($(vl_telem_get arch '?'))
  Hostname         : $(vl_telem_get hostname '?')
  Sandbox ID       : ${VL_SANDBOX_ID:-unknown}
  Workspace        : $(vl_telem_get workspace_dir /workspace)

PRIVILEGES
  Shell UID / User : uid=${uid} (${user})
  Effective Root   : ${rmode^^}
    - root : process runs as uid 0
    - sudo : unprivileged user with verified passwordless sudo (sudo -n true == 0)
    - none : unprivileged only; user-space tools/PRoot still supported
  PID 1 / Init     : ${pid1} (systemd running: ${systemd})
  CAP_SYS_ADMIN    : ${capa}   (mount, real namespaces, dockerd)
  CAP_SYS_CHROOT   : ${capc}   (real chroot into Kali/other rootfs)
  User Namespace   : active=${userns} · available=${userns_av}
  Kali Environment : ${kali}
EOF
  if [[ "$compact" != "compact" ]]; then
    cat <<EOF

RAW /proc/self/status
${raw_caps}

PLATFORM NOTES
  - OpenHands Cloud sandboxes are container/microVM workloads. Default runtime image grants
    passwordless sudo inside the container but typically withholds CAP_SYS_ADMIN (no host mounts,
    no host kernel modules, no wireless monitor mode). Raw packet tools (nmap SYN) require CAP_NET_RAW.
  - Without systemd as PID 1, background daemons run as normal processes (e.g. nohup/setsid or
    Debian 'service' scripts); VOIDLINK's reattachable PTYs and vault hooks manage long jobs.
EOF
  else
    printf '  (compact view: run `voidlink doctor` from a taller terminal for raw caps & notes)\n'
  fi
}

# Install packages remotely inside the sandbox. Uses interactive PTY when attached to a TTY so
# long apt operations stream live and are protected from pause; falls back to /exec for scripts.
vl_pkg_install() {
  local pkgs="$*"
  [[ -n "$pkgs" ]] || { vl_notify WARN "Specify one or more package names."; return 2; }
  vl_require_privilege || {
    vl_notify INFO "Tip: without sudo, use pip install --user, npm install, cargo install, or ~/.local binaries."
    return 1
  }
  local cmd="export DEBIAN_FRONTEND=noninteractive; "
  if vl_has_tty && [[ "${VL_INTERACTIVE_STARTED:-0}" != "1" ]]; then
    # Run in a dedicated reattachable PTY so Ctrl+C/network drop never leaves dpkg half-configured.
    vl_pty_run_command "sudo -n apt-get update && sudo -n apt-get install -y ${pkgs}"
  else
    vl_remote_exec "export DEBIAN_FRONTEND=noninteractive; sudo -n apt-get update -qq && sudo -n apt-get install -y ${pkgs}" 1 1800
  fi
}

vl_pkg_update() {
  vl_require_privilege || return 1
  if vl_has_tty && [[ "${VL_INTERACTIVE_STARTED:-0}" != "1" ]]; then
    vl_pty_run_command "export DEBIAN_FRONTEND=noninteractive; sudo -n apt-get update && sudo -n apt-get full-upgrade -y"
  else
    vl_remote_exec "export DEBIAN_FRONTEND=noninteractive; sudo -n apt-get update -qq && sudo -n apt-get full-upgrade -y" 1 3600
  fi
}

# Run a one-off command inside a reattachable PTY (streams output in real time, survives drops).
vl_pty_run_command() {
  local cmd="$1" pty_id=""
  pty_id="op-$(vl_now)"
  vl_pty_interactive auto "" "$pty_id" "${cmd}; rc=\$?; echo; printf '\r\n[VOIDLINK] exited with code %s — press Enter to return\r\n' \"\$rc\"; read -r _; exit \"\$rc\""
}

# Service management aware of container PID 1.
vl_service_action() {
  local action="$1" svc="$2"
  [[ -n "$action" && -n "$svc" ]] || return 2
  vl_require_privilege || return 1
  if [[ "$(vl_telem_get systemd false)" == "true" ]]; then
    vl_remote_exec "systemctl $(printf '%q' "$action") $(printf '%q' "$svc")" 1 120
  else
    vl_notify INFO "systemd is not PID 1 in this sandbox — using SysV 'service' / daemon script."
    vl_remote_exec "if command -v service >/dev/null 2>&1; then service $(printf '%q' "$svc") $(printf '%q' "$action"); elif [ -x /etc/init.d/$(printf '%q' "$svc") ]; then /etc/init.d/$(printf '%q' "$svc") $(printf '%q' "$action"); else echo 'No service manager for $svc; start daemon directly (e.g. setsid nohup ...)'; exit 1; fi" 1 120
  fi
}

# Post-restore: re-apply dpkg selections / apt manual inventory + user restore hook.
vl_provision_after_restore() {
  local quiet="${1:-0}" warnings=0
  vl_bridge_probe >/dev/null 2>&1 || true
  if [[ "${VL_ROOT_MODE:-none}" == "root" || "${VL_ROOT_MODE:-none}" == "sudo" ]]; then
    # Restored manifest lives inside the archive at the agent state path, or user kept one in /etc/voidlink.
    local missing_count=0
    missing_count="$(vl_remote_exec '
      mf=$(ls -1 /dev/shm/voidlink-agent-*/manifest_files/apt-manual.txt /tmp/voidlink-agent-*/manifest_files/apt-manual.txt /etc/voidlink/apt-manual.txt 2>/dev/null | head -n1)
      if [ -n "$mf" ] && [ -s "$mf" ] && command -v dpkg-query >/dev/null 2>&1; then
        c=0
        while IFS= read -r p; do
          [ -n "$p" ] || continue
          dpkg-query -W -f=\${Status} "$p" 2>/dev/null | grep -q "install ok installed" || c=$((c+1))
        done < "$mf"
        echo "$c"
      else
        echo 0
      fi' 0 30 2>/dev/null | tail -n1)"
    if vl_is_uint "$missing_count" && (( missing_count > 0 )); then
      (( quiet )) || vl_notify INFO "Re-applying $missing_count missing apt packages from restored inventory..."
      if ! vl_remote_exec '
        set -e
        mf=$(ls -1 /dev/shm/voidlink-agent-*/manifest_files/apt-manual.txt /tmp/voidlink-agent-*/manifest_files/apt-manual.txt /etc/voidlink/apt-manual.txt 2>/dev/null | head -n1)
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        xargs -r -a "$mf" apt-get install -y -qq --no-install-recommends || true
      ' 1 1200 >/dev/null 2>&1; then
        warnings=$(( warnings + 1 ))
      fi
    fi
  fi

  # User/system post-restore hook (e.g. restart dev servers, restore crontab, start daemons).
  local hook_rc=0
  vl_remote_exec '
    for h in /etc/voidlink/on-restore.sh "$HOME/.voidlink/on-restore.sh" "$HOME/.config/voidlink/on-restore.sh"; do
      if [ -f "$h" ]; then
        echo "[voidlink] running restore hook: $h"
        bash "$h" || exit $?
      fi
    done
    # Restore user crontab if captured in manifest.
    cf=$(ls -1 /dev/shm/voidlink-agent-*/manifest_files/crontab.txt /tmp/voidlink-agent-*/manifest_files/crontab.txt 2>/dev/null | head -n1)
    if [ -n "$cf" ] && [ -s "$cf" ] && command -v crontab >/dev/null 2>&1; then crontab "$cf" || true; fi
  ' 0 300 >/dev/null 2>&1 || hook_rc=$?
  (( hook_rc == 0 )) || warnings=$(( warnings + 1 ))
  (( warnings == 0 ))
}

# ---------------------------------------------------------------------------
# Kali Linux & cyber-security environment (remote sandbox only)
# ---------------------------------------------------------------------------

vl_kali_status() {
  vl_remote_exec '
    for r in /opt/voidlink/kali/rootfs "$HOME/.voidlink/kali/rootfs" "$HOME/kali-rootfs"; do
      if [ -f "$r/etc/os-release" ] || [ -f "$r/etc/debian_version" ]; then
        echo "ROOTFS=$r"
        grep PRETTY_NAME "$r/etc/os-release" 2>/dev/null || true
        [ -x "${r%/rootfs}/enter.sh" ] && echo "LAUNCHER=${r%/rootfs}/enter.sh"
        exit 0
      fi
    done
    if grep -qi kali /etc/os-release 2>/dev/null; then echo "NATIVE=1"; exit 0; fi
    echo "NONE=1"
  ' 0 15 2>/dev/null
}

# Provision Kali Linux rootfs remotely inside the sandbox.
# Uses real chroot if CAP_SYS_CHROOT/euid 0 permits; otherwise unprivileged PRoot (-0 fake root id).
# Never claims kernel-level Kali capabilities that the container lacks.
vl_kali_install() {
  local rhome base use_chroot=0
  rhome="$(vl_remote_home 2>/dev/null || printf '/home/%s' "$(vl_telem_get user openhands)")"
  base="${rhome%/}/.voidlink/kali"
  if [[ "${VL_ROOT_MODE:-none}" != "none" && "$(vl_telem_get cap_sys_chroot false)" == "true" ]]; then
    base="/opt/voidlink/kali"
  fi
  vl_notify INFO "Downloading official Kali Linux rootfs INSIDE the sandbox (phone storage untouched)..."
  local rc=0
  vl_remote_exec "
    set -u
    base=$(printf '%q' "$base")
    arch=\$(uname -m)
    case \"\$arch\" in
      x86_64|amd64) karch=amd64 ;;
      aarch64|arm64) karch=arm64 ;;
      *) echo \"Unsupported arch for Kali rootfs: \$arch\"; exit 1 ;;
    esac
    if [ \"\$(id -u)\" != 0 ] && sudo -n true 2>/dev/null; then
      export DEBIAN_FRONTEND=noninteractive
      sudo -n apt-get update -qq >/dev/null 2>&1 || true
      sudo -n apt-get install -y -qq proot tar xz-utils curl ca-certificates >/dev/null 2>&1 || true
    fi
    mkdir -p \"\$base/rootfs\"
    url=\"https://kali.download/nethunter-images/current/rootfs/kalifs-\${karch}-minimal.tar.xz\"
    echo \"Fetching \$url\"
    curl -fSL --retry 3 --connect-timeout 20 \"\$url\" -o \"\$base/kalifs.tar.xz\" || exit 1
    if [ -w /opt ] 2>/dev/null && [[ \"\$base\" = /opt/* ]]; then SUDO='sudo -n'; else SUDO=''; fi
    \$SUDO tar -xJpf \"\$base/kalifs.tar.xz\" -C \"\$base/rootfs\" || proot -0 tar -xJf \"\$base/kalifs.tar.xz\" -C \"\$base/rootfs\" || exit 1
    rm -f \"\$base/kalifs.tar.xz\"
    cap_chroot=\$(grep CapEff /proc/self/status | awk '{print \$2}')
    use_chroot=0
    if [ \"$(vl_telem_get cap_sys_chroot false)\" = true ] && { [ \"\$(id -u)\" = 0 ] || sudo -n true 2>/dev/null; }; then use_chroot=1; fi
    cat > \"\$base/enter.sh\" <<EOS
#!/usr/bin/env bash
set -u
R=\"\$base/rootfs\"
if [ \"$use_chroot\" = 1 ]; then
  S=''; [ \"\$(id -u)\" = 0 ] || S='sudo -n'
  \$S mkdir -p \"\$R/dev\" \"\$R/proc\" \"\$R/sys\"
  exec \$S chroot \"\$R\" /usr/bin/env -i HOME=/root TERM=\"\${TERM:-xterm-256color}\" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/bash --login
else
  if ! command -v proot >/dev/null 2>&1; then echo 'proot missing in sandbox'; exit 1; fi
  echo '[VOIDLINK] Entering Kali via PRoot user-space (-0 emulated uid 0; kernel restrictions still apply)'
  exec proot -0 -r \"\$R\" -b /dev -b /proc -b /sys -w /root \\
    /usr/bin/env -i HOME=/root TERM=\"\${TERM:-xterm-256color}\" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/bash --login
fi
EOS
    chmod 755 \"\$base/enter.sh\"
    \"\$base/enter.sh\" -c 'echo KALI_READY; cat /etc/os-release | head -n 2' 2>/dev/null || {
      printf 'echo KALI_VERIFY_OK; grep PRETTY_NAME /etc/os-release; exit\\n' | \"\$base/enter.sh\"
    }
  " 0 1800 || rc=$?
  if (( rc == 0 )); then
    vl_bridge_probe >/dev/null 2>&1 || true
    vl_notify OK "Kali Linux rootfs ready at $base (launcher: $base/enter.sh)."
  else
    vl_notify ERROR "Kali rootfs setup failed (exit=$rc). Check sandbox network/storage."
  fi
  return "$rc"
}

vl_kali_enter() {
  local st launcher=""
  st="$(vl_kali_status)"
  launcher="$(sed -n 's/^LAUNCHER=//p' <<< "$st")"
  if [[ -z "$launcher" ]]; then
    if grep -q '^NATIVE=1' <<< "$st"; then
      vl_pty_interactive auto "" kali
      return $?
    fi
    if vl_confirm "Kali rootfs is not installed yet. Download & install Kali inside the sandbox now?" "yes"; then
      vl_kali_install || return 1
      st="$(vl_kali_status)"
      launcher="$(sed -n 's/^LAUNCHER=//p' <<< "$st")"
    else
      return 1
    fi
  fi
  vl_pty_run_command "$(printf '%q' "$launcher")"
}

# Interactive computer operations hub (packages / services / users / privileges / Kali).
vl_computer_ops_menu() {
  local choice=""
  while true; do
    vl_clear
    vl_render_brand
    printf '\n'
    vl_panel_begin "COMPUTER OPERATIONS" "REMOTE SANDBOX"
    vl_kv "COMPUTER" "${VL_SANDBOX_ID:-not connected}"
    vl_kv "OS" "$(vl_truncate "$(vl_telem_get os_pretty unknown)" $(( VL_W - 15 )))"
    vl_kv "ROOT" "$(vl_telem_get root_mode unknown)  ${C_MUTED}uid=$(vl_telem_get uid '?') user=$(vl_telem_get user '?')${C_PANEL}"
    vl_kv "INIT" "$(vl_telem_get pid1 '?')  ${C_MUTED}CAP_SYS_ADMIN=$(vl_telem_get cap_sys_admin false) CHROOT=$(vl_telem_get cap_sys_chroot false)${C_PANEL}"
    vl_kv "KALI" "$(vl_telem_get kali_mode unknown)"
    vl_panel_end
    printf '\n'
    vl_panel_begin "OPERATIONS" ""
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Full live privilege & restriction report"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Install apt packages (remote, streamed, pause-protected)"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Update & full-upgrade remote OS packages"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Install cyber-security toolkit (nmap, nikto, sqlmap, hydra, gobuster…)"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Kali Linux environment (install / enter rootfs)"
    vl_panel_line "  ${C_CRIMSON}[6]${C_PANEL} Service control (start / stop / restart / status)"
    vl_panel_line "  ${C_CRIMSON}[7]${C_PANEL} User & permission management (add user / sudo / password)"
    vl_panel_line "  ${C_CRIMSON}[8]${C_PANEL} Configure on-restore hook (~/.voidlink/on-restore.sh)"
    vl_panel_line "  ${C_MUTED}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "\n  ${C_CRIMSON}${C_BOLD}OPS${C_RESET} ${C_MUTED}▸${C_RESET} " choice || return 0
    choice="${choice//[$' \t\r']/}"
    case "$choice" in
      0|"") return 0 ;;
      1)
        vl_clear
        vl_privilege_report
        vl_pause
        ;;
      2)
        local pkgs=""
        vl_read_line "  Packages to install remotely (space separated): " pkgs || return 0
        [[ -z "$pkgs" ]] || vl_pkg_install $pkgs
        vl_pause
        ;;
      3)
        if vl_confirm "Run apt-get update && full-upgrade inside the sandbox?" "yes"; then
          vl_pkg_update
        fi
        vl_pause
        ;;
      4)
        local toolkit="nmap netcat-openbsd socat dnsutils whois curl wget git python3-pip nikto hydra gobuster sqlmap john hashcat tcpdump"
        vl_panel_begin "CYBERSEC TOOLKIT" "REMOTE APT"
        vl_panel_line "${C_TEXT}${toolkit}${C_PANEL}"
        vl_panel_line "${C_MUTED}Installs inside the sandbox via sudo apt-get (persists on disk + vault).${C_PANEL}"
        vl_panel_end
        if vl_confirm "Install cyber-security toolkit inside the sandbox?" "yes"; then
          # shellcheck disable=SC2086
          vl_pkg_install $toolkit
        fi
        vl_pause
        ;;
      5)
        vl_kali_enter
        vl_pause
        ;;
      6)
        local act="" svc=""
        vl_read_line "  Action (start|stop|restart|status|enable): " act || return 0
        vl_read_line "  Service name (e.g. cron, nginx, ssh, postgresql): " svc || return 0
        [[ -z "$act" || -z "$svc" ]] || vl_service_action "$act" "$svc"
        vl_pause
        ;;
      7)
        local uname="" uact=""
        vl_read_line "  Username: " uname || return 0
        [[ -n "$uname" ]] || continue
        vl_read_line "  Action (add|sudo|lock|del|password): " uact || return 0
        if vl_require_privilege; then
          case "$uact" in
            add) vl_remote_exec "useradd -m -s /bin/bash $(printf '%q' "$uname") || adduser --disabled-password --gecos '' $(printf '%q' "$uname")" 1 60 ;;
            sudo) vl_remote_exec "usermod -aG sudo $(printf '%q' "$uname")" 1 60 ;;
            lock) vl_remote_exec "usermod -L $(printf '%q' "$uname")" 1 60 ;;
            del) vl_confirm "Delete user $uname (keep home)?" "yes" && vl_remote_exec "userdel $(printf '%q' "$uname")" 1 60 ;;
            password)
              local npw=""
              vl_read_secret "  New password for $uname: " npw || true
              [[ -z "$npw" ]] || vl_remote_exec "chpasswd" 1 30 <<< "$(printf '%s:%s' "$uname" "$npw")" || \
                vl_remote_exec "printf '%s:%s\\n' $(printf '%q' "$uname") $(printf '%q' "$npw") | chpasswd" 1 30
              ;;
            *) vl_notify WARN "Unknown user action" ;;
          esac
        fi
        vl_pause
        ;;
      8)
        vl_notify INFO "Opening ~/.voidlink/on-restore.sh in remote editor (runs automatically after vault restore)."
        vl_pty_run_command 'mkdir -p "$HOME/.voidlink"; [ -f "$HOME/.voidlink/on-restore.sh" ] || printf "#!/usr/bin/env bash\n# Runs inside the sandbox after VOIDLINK restores your vault.\n# Example: setsid nohup python3 /workspace/project/server.py >/tmp/server.log 2>&1 &\n" > "$HOME/.voidlink/on-restore.sh"; chmod 700 "$HOME/.voidlink/on-restore.sh"; ${EDITOR:-nano} "$HOME/.voidlink/on-restore.sh" || vi "$HOME/.voidlink/on-restore.sh"'
        vl_pause
        ;;
      *) vl_notify WARN "Choose 0-8."; sleep 1 ;;
    esac
  done
}
