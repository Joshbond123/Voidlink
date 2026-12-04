#!/usr/bin/env bash
# VOIDLINK — isolated Termux-layout test harness builder.
# Not an Android emulator: reproduces Termux's HOME/PREFIX layout, dynamic
# $PREFIX/bin/bash shebangs, pkg entry point, and shared-storage CRLF/noexec input.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${1:?usage: termux_harness.sh WORK_DIR [DIALOG_BIN]}"
DIALOG_BIN="${2:-}"
if [[ -z "$DIALOG_BIN" ]] && command -v dialog >/dev/null 2>&1; then
  DIALOG_BIN="$(command -v dialog)"
fi

rm -rf -- "$WORK"
mkdir -p "$WORK/home" "$WORK/usr/bin" "$WORK/usr/tmp" "$WORK/usr/etc/termux" "$WORK/shared"
chmod 700 "$WORK/home" "$WORK/usr/tmp"
: > "$WORK/usr/etc/termux/termux.properties"

# Attempt a genuine noexec mount first (before copying shared-storage files).
NOEXEC_MOUNT=0
if [[ "${VL_HARNESS_TRY_MOUNT:-1}" == "1" ]] && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
  if sudo -n mount -t tmpfs -o noexec,nosuid,nodev tmpfs "$WORK/shared" 2>/dev/null; then
    NOEXEC_MOUNT=1
  fi
fi

REAL_BASH="$(command -v bash)"
ln -sf "$REAL_BASH" "$WORK/usr/bin/bash"
if [[ -n "$DIALOG_BIN" && -x "$DIALOG_BIN" ]]; then
  ln -sf "$DIALOG_BIN" "$WORK/usr/bin/dialog"
fi

# Test `pkg` shim: records package operations without touching the host system.
cat > "$WORK/usr/bin/pkg" <<'PKGSHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${VL_HARNESS_WORK:?}/pkg_calls.log"
exit 0
PKGSHIM
chmod 755 "$WORK/usr/bin/pkg"

# Copy source into simulated Android shared storage with Windows/Drive CRLF endings
# and non-executable file modes (./install.sh must fail; bash install.sh must work).
mkdir -p "$WORK/shared/VOIDLINK"
cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$WORK/shared/VOIDLINK/"
[[ ! -f "$REPO_ROOT/README.md" ]] || cp "$REPO_ROOT/README.md" "$WORK/shared/VOIDLINK/"
cp -r "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$WORK/shared/VOIDLINK/"
[[ ! -d "$REPO_ROOT/.devcontainer" ]] || cp -r "$REPO_ROOT/.devcontainer" "$WORK/shared/VOIDLINK/"
find "$WORK/shared/VOIDLINK" -type f \( -name '*.sh' -o -name 'voidlink' \) -exec sed -i 's/\r*$/\r/' {} +
find "$WORK/shared/VOIDLINK" -type f -exec chmod 644 {} +

cat > "$WORK/harness.env" <<EOF
export VL_HARNESS_WORK="$WORK"
export HOME="$WORK/home"
export PREFIX="$WORK/usr"
export TMPDIR="$WORK/usr/tmp"
export TERMUX_VERSION="0.118.1"
export ANDROID_ROOT="/system"
export ANDROID_DATA="/data"
export PATH="$WORK/usr/bin:/usr/local/bin:/usr/bin:/bin"
export VOIDLINK_HOME="$WORK/home/.config/voidlink"
export VOIDLINK_STATE_DIR="$WORK/home/.local/state/voidlink"
export VL_HARNESS_NOEXEC_MOUNT="$NOEXEC_MOUNT"
export TERM="xterm-256color"
export LANG="C.UTF-8"
EOF

# Optional `gh` transport bridge to a REAL local OpenSSH sshd for PTY tests.
if [[ -n "${VL_TEST_SSH_PORT:-}" && -n "${VL_TEST_SSH_KEY:-}" ]]; then
  REAL_GH="$(command -v gh)"
  SSH_USER="${VL_TEST_SSH_USER:-$(id -un)}"
  cat > "$WORK/usr/bin/gh" <<'GHBRIDGE'
#!/usr/bin/env bash
# Test bridge: emulates `gh codespace ssh|cp|rebuild` against a REAL local OpenSSH sshd.
set -u
if [[ "${1:-}" == "codespace" && "${2:-}" == "cp" ]]; then
  shift 2
  [[ -n "${GH_TOKEN:-}" ]] || { echo "bridge: GH_TOKEN missing" >&2; exit 90; }
  target="" rec=0
  while (( $# > 0 )); do
    case "$1" in
      -c|--codespace) target="$2"; shift 2 ;;
      -r|--recursive) rec=1; shift ;;
      -e) shift 2 ;;
      --) shift; break ;;
      *) shift ;;
    esac
  done
  src="${1:-}"; dst="${2:-}"
  printf 'op=cp target=%s rec=%s src=%s dst=%s\n' "$target" "$rec" "$src" "$dst" >> "@WORK@/gh_cp_calls.log"
  scp_args=(-i "@KEY@" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile="@KNOWN_HOSTS@" -o LogLevel=ERROR -P "@PORT@")
  (( rec == 1 )) && scp_args+=(-r)
  [[ "$src" == remote:* ]] && src="@USER@@127.0.0.1:${src#remote:}"
  [[ "$dst" == remote:* ]] && dst="@USER@@127.0.0.1:${dst#remote:}"
  exec /usr/bin/scp "${scp_args[@]}" -- "$src" "$dst"
fi
if [[ "${1:-}" == "codespace" && "${2:-}" == "rebuild" ]]; then
  printf 'op=rebuild args=%s\n' "${*:3}" >> "@WORK@/gh_rebuild_calls.log"
  if [[ -n "${VL_TEST_SSH_SSHD_FAIL_FILE:-}" && -f "$VL_TEST_SSH_SSHD_FAIL_FILE" ]]; then
    if [[ "$(cat "$VL_TEST_SSH_SSHD_FAIL_FILE" 2>/dev/null)" != "pinned" ]]; then
      rm -f "$VL_TEST_SSH_SSHD_FAIL_FILE"
    fi
  fi
  echo "Rebuilding container... done (test bridge)"
  exit 0
fi
if [[ "${1:-}" == "codespace" && "${2:-}" == "ssh" && "${3:-}" != "--help" && "${3:-}" != "-h" ]]; then
  shift 2
  [[ -n "${GH_TOKEN:-}" ]] || { echo "bridge: GH_TOKEN missing" >&2; exit 90; }
  target=""
  while (( $# > 0 )); do
    case "$1" in
      -c|--codespace) target="$2"; shift 2 ;;
      --) shift; break ;;
      *) shift ;;
    esac
  done
  # Correctly separate value-taking OpenSSH options from boolean flags (-tt, -T, -C...).
  # In `gh codespace ssh -- [opts] [command]`, gh supplies user@localhost itself, so the
  # first non-option token begins the remote command.
  ssh_flags=()
  while (( $# > 0 )) && [[ "$1" == -* ]]; do
    case "$1" in
      -i|-o|-p|-l|-F|-J|-b|-c|-D|-E|-e|-I|-L|-m|-O|-Q|-R|-S|-W|-w)
        if (( $# < 2 )); then
          echo "bridge: SSH option $1 requires a value" >&2
          exit 64
        fi
        ssh_flags+=("$1" "$2")
        shift 2
        ;;
      --) shift; break ;;
      -*) ssh_flags+=("$1"); shift ;;
    esac
  done
  is_tty=0; [[ -t 0 && -t 1 ]] && is_tty=1
  printf 'target=%s tty=%s flags=%s cmd=%s\n' "$target" "$is_tty" "${ssh_flags[*]:-}" "${*:-<interactive>}" >> "@WORK@/gh_ssh_calls.log"

  # Simulated host-agent StartRemoteServerAsync failure (exact cli/cli error string).
  if [[ -n "${VL_TEST_SSH_SSHD_FAIL_FILE:-}" && -f "$VL_TEST_SSH_SSHD_FAIL_FILE" ]]; then
    remaining="$(cat "$VL_TEST_SSH_SSHD_FAIL_FILE" 2>/dev/null || printf 'always')"
    echo "error getting ssh server details: failed to start SSH server: Please check if an SSH server is installed in the container." >&2
    if [[ "$remaining" =~ ^[0-9]+$ ]] && (( remaining > 1 )); then
      printf '%s\n' "$(( remaining - 1 ))" > "$VL_TEST_SSH_SSHD_FAIL_FILE"
    elif [[ "$remaining" == "1" ]]; then
      rm -f "$VL_TEST_SSH_SSHD_FAIL_FILE"
    fi
    exit 1
  fi

  drop_mode="${VL_TEST_SSH_DROP_MODE:-all}"
  is_probe_or_cmd=0
  [[ "${1:-}" == "bash" && "${2:-}" == "-s" ]] && is_probe_or_cmd=1
  if [[ -n "${VL_TEST_SSH_DROP_FILE:-}" && -f "$VL_TEST_SSH_DROP_FILE" ]]; then
    if [[ "$drop_mode" == "all" ]] || { [[ "$drop_mode" == "interactive" ]] && (( is_probe_or_cmd == 0 )); }; then
      rm -f "$VL_TEST_SSH_DROP_FILE"
      echo "ssh: Connection to codespace tunnel reset by peer (simulated single transport drop)" >&2
      exit 255
    fi
  fi

  # Strip client key options already injected by the bridge so the harness key authenticates.
  filtered=()
  i=0
  while (( i < ${#ssh_flags[@]} )); do
    f="${ssh_flags[$i]}"
    if [[ "$f" == "-i" ]]; then
      i=$(( i + 2 ))
      continue
    fi
    filtered+=("$f")
    i=$(( i + 1 ))
  done
  exec /usr/bin/ssh \
    -i "@KEY@" -o IdentitiesOnly=yes \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile="@KNOWN_HOSTS@" \
    -o LogLevel=ERROR -p "@PORT@" \
    ${filtered[@]+"${filtered[@]}"} "@USER@@127.0.0.1" ${1+"$@"}
fi
exec "@REAL_GH@" "$@"
GHBRIDGE
  python3 - "$WORK/usr/bin/gh" "$WORK" "$VL_TEST_SSH_KEY" "${VL_TEST_SSH_KNOWN_HOSTS:-/dev/null}" "$VL_TEST_SSH_PORT" "$SSH_USER" "$REAL_GH" <<'PY'
import sys
from pathlib import Path
path, work, key, kh, port, user, real_gh = sys.argv[1:]
p = Path(path)
s = p.read_text()
for token, val in {
    "@WORK@": work, "@KEY@": key, "@KNOWN_HOSTS@": kh,
    "@PORT@": port, "@USER@": user, "@REAL_GH@": real_gh,
}.items():
    s = s.replace(token, val)
p.write_text(s)
PY
  chmod 755 "$WORK/usr/bin/gh"
fi

echo "Harness ready at $WORK (noexec_mount=$NOEXEC_MOUNT, dialog=${DIALOG_BIN:-none})"
