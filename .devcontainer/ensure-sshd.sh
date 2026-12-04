#!/usr/bin/env bash
# VOIDLINK — idempotent container SSH server bootstrap for GitHub Codespaces.
#
# Why this exists:
# `gh codespace ssh` connects to the VM host agent over a Live Share tunnel and
# calls StartRemoteServerAsync(UserPublicKey). The host agent then starts sshd
# INSIDE this dev container. If openssh-server, host keys, or the privilege-
# separation directory are missing, that RPC fails with:
#   "error getting ssh server details: failed to start SSH server:
#    Please check if an SSH server is installed in the container."
#
# Safe to run on every container start/resume (postStartCommand).
set -uo pipefail

log() { printf '[voidlink-sshd] %s\n' "$*" >&2; }

sudo_if() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo -n "$@"
  else
    return 1
  fi
}

find_sshd() {
  if [[ -x /usr/sbin/sshd ]]; then printf '/usr/sbin/sshd'; return 0; fi
  command -v sshd 2>/dev/null && return 0
  return 1
}

SSHD_BIN="$(find_sshd || true)"

if [[ -z "$SSHD_BIN" ]]; then
  if [[ "${VOIDLINK_SSHD_AUTO_INSTALL:-1}" == "1" ]]; then
    export DEBIAN_FRONTEND=noninteractive
    if command -v apt-get >/dev/null 2>&1; then
      log "openssh-server missing; installing via apt-get..."
      sudo_if apt-get update -y && sudo_if apt-get install -y --no-install-recommends openssh-server openssh-client lsof
    elif command -v apk >/dev/null 2>&1; then
      log "openssh-server missing; installing via apk..."
      sudo_if apk add --no-cache openssh-server openssh-client
    elif command -v dnf >/dev/null 2>&1; then
      log "openssh-server missing; installing via dnf..."
      sudo_if dnf install -y openssh-server openssh-clients
    fi
    SSHD_BIN="$(find_sshd || true)"
  fi
fi

if [[ -z "$SSHD_BIN" ]]; then
  log 'ERROR: sshd is not installed in this container. Add "ghcr.io/devcontainers/features/sshd:1" to devcontainer.json and rebuild.'
  exit 1
fi

# Host keys, privilege separation dir, and PAM loginuid quirk inside containers.
sudo_if mkdir -p /run/sshd /var/run/sshd || { log "ERROR: cannot create /run/sshd (root or passwordless sudo required)"; exit 1; }
sudo_if chmod 0755 /run/sshd /var/run/sshd
if ! ls /etc/ssh/ssh_host_*_key >/dev/null 2>&1; then
  log "Generating missing SSH host keys..."
  sudo_if ssh-keygen -A
fi
if [[ -f /etc/pam.d/sshd ]]; then
  sudo_if sed -i 's/session\s*required\s*pam_loginuid\.so/session optional pam_loginuid.so/g' /etc/pam.d/sshd || true
fi

# Official devcontainers sshd feature init script, if present, is preferred.
if [[ -x /usr/local/share/ssh-init.sh ]]; then
  /usr/local/share/ssh-init.sh true || true
fi

# Validate config before starting/reloading; never leave a broken daemon.
if ! sudo_if "$SSHD_BIN" -t 2>/tmp/voidlink-sshd-test.log; then
  log "ERROR: sshd config validation failed: $(cat /tmp/voidlink-sshd-test.log 2>/dev/null)"
  exit 1
fi

if ! pgrep -x sshd >/dev/null 2>&1; then
  if sudo_if /etc/init.d/ssh start >/dev/null 2>&1; then
    :
  elif sudo_if service ssh start >/dev/null 2>&1; then
    :
  else
    sudo_if "$SSHD_BIN"
  fi
fi

if pgrep -x sshd >/dev/null 2>&1; then
  log "sshd is running (pid $(pgrep -x sshd | head -n 1))."
  exit 0
fi
log "ERROR: sshd did not stay running. Inspect /var/log/auth.log or run: sudo $SSHD_BIN -ddd"
exit 1
