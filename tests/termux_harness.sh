#!/usr/bin/env bash
# VOIDLINK v3 — isolated Termux-layout test harness builder.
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
for tool in python3 node jq curl ssh ssh-keygen scp sftp tar sed base64 stty tput openssl; do
  rp="$(command -v "$tool" 2>/dev/null || true)"
  [[ -z "$rp" ]] || ln -sf "$rp" "$WORK/usr/bin/$tool"
done
if [[ -n "$DIALOG_BIN" && -x "$DIALOG_BIN" ]]; then
  ln -sf "$DIALOG_BIN" "$WORK/usr/bin/dialog"
fi

# Test `pkg` shim: records package operations without touching the host system.
# If asked to install `websocat` or `dialog`, materializes a test double so the
# installer's post-install verification can proceed deterministically offline.
cat > "$WORK/usr/bin/pkg" <<'PKGSHIM'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "${VL_HARNESS_WORK:?}/pkg_calls.log"
if [[ "${1:-}" == "install" ]]; then
  shift
  [[ "${1:-}" == "-y" ]] && shift
  for p in "$@"; do
    case "$p" in
      websocat)
        if [[ "${VL_HARNESS_PROVIDE_WEBSOCAT:-1}" == "1" && ! -e "$VL_HARNESS_WORK/usr/bin/websocat" ]]; then
          cat > "$VL_HARNESS_WORK/usr/bin/websocat" <<'WS'
#!/usr/bin/env bash
# Harness websocat shim. Mirrors websocat 1.13 semantics that matter for auth:
#   * --basic-auth takes PLAIN `user:password` and websocat base64-encodes it itself
#   * there is no WEBSOCAT_BASIC_AUTH env hook: without --basic-auth the handshake is 401
#   * -b/-E/-q/--ping-* are accepted; anything else is a hard argument error
printf '%s\n' "$*" >> "${VL_HARNESS_WORK}/websocat_calls.log"
basic=""; url=""
if [[ "${1:-}" == "--help" ]]; then
  printf 'websocat 1.13.0\n  --basic-auth <USER:PASSWORD>\n  --ping-interval <SECONDS>\n  --ping-timeout <SECONDS>\n  --autoreconnect-delay-millis <MILLIS>\n'
  exit 0
fi
while (( $# )); do
  case "$1" in
    --basic-auth) basic="${2:-}"; shift 2 ;;
    -b|-E|-q|--ping-interval=*|--ping-timeout=*|--autoreconnect-delay-millis=*) shift ;;
    --ping-interval|--ping-timeout) shift 2 ;;
    -*) printf 'websocat: error: unexpected argument %s\n' "$1" >&2; exit 2 ;;
    *) url="$1"; shift ;;
  esac
done
if [[ -z "$basic" || -z "$url" ]]; then
  printf 'websocat: WebSocketError: Received unexpected status code (401 Unauthorized)\n' >&2
  printf 'websocat: error running\n' >&2
  exit 1
fi
VL_WS_BASIC="$(printf '%s' "$basic" | base64 | tr -d '\r\n')"
export VL_WS_BASIC
exec node "${VL_HARNESS_WS_CLIENT:?}" "$url"
WS
          chmod 755 "$VL_HARNESS_WORK/usr/bin/websocat"
        fi
        ;;
      dialog)
        : # Built-in TUI fallback is valid when dialog binary is absent in CI.
        ;;
    esac
  done
fi
exit 0
PKGSHIM
chmod 755 "$WORK/usr/bin/pkg"

# Copy source into simulated Android shared storage with Windows/Drive CRLF endings
# and non-executable file modes (./install.sh must fail; bash install.sh must work).
mkdir -p "$WORK/shared/VOIDLINK"
cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$WORK/shared/VOIDLINK/"
[[ ! -f "$REPO_ROOT/README.md" ]] || cp "$REPO_ROOT/README.md" "$WORK/shared/VOIDLINK/"
[[ ! -f "$REPO_ROOT/TEST_REPORT.md" ]] || cp "$REPO_ROOT/TEST_REPORT.md" "$WORK/shared/VOIDLINK/"
cp -r "$REPO_ROOT/bin" "$REPO_ROOT/lib" "$REPO_ROOT/sandbox" "$WORK/shared/VOIDLINK/"
[[ ! -d "$REPO_ROOT/assets" ]] || cp -r "$REPO_ROOT/assets" "$WORK/shared/VOIDLINK/"
find "$WORK/shared/VOIDLINK" -type f \( -name '*.sh' -o -name 'voidlink' -o -name 'vl_agent' -o -name 'ws_client.js' \) \
  -exec sed -i 's/\r*$/\r/' {} +
find "$WORK/shared/VOIDLINK" -type f -exec chmod 644 {} +

cat > "$WORK/harness.env" <<EOF
export VL_HARNESS_WORK="$WORK"
export VL_HARNESS_WS_CLIENT="$WORK/home/.local/share/voidlink/lib/ws_client.js"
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

echo "Harness ready at $WORK (noexec_mount=$NOEXEC_MOUNT, dialog=${DIALOG_BIN:-none})"
