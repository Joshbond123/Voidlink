#!/usr/bin/env bash
# VOIDLINK v3 — Android Termux installer (OpenHands remote computer controller).
# Safe to run from Android shared storage (noexec) via:  bash install.sh
# CRLF self-heal: trailing `#` absorbs any CR on this line so Windows/Android
# editors cannot break `bash install.sh` before normalization runs.
[ -z "${__VL_LF_BOOT:-}" ] && grep -q $'\r' "${BASH_SOURCE[0]}" 2>/dev/null && { __VL_LF_BOOT=1; export __VL_LF_BOOT; __VL_SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; export __VL_SOURCE_DIR; _vlt="$(mktemp "${TMPDIR:-/tmp}/voidlink-inst.XXXXXXXX")"; sed 's/\r$//' "${BASH_SOURCE[0]}" > "$_vlt"; bash "$_vlt" "$@"; _vlr=$?; rm -f "$_vlt"; exit $_vlr; } #
set -Eeuo pipefail

NO_LAUNCH=0
ALLOW_NON_TERMUX="${VOIDLINK_ALLOW_NON_TERMUX:-0}"
for arg in "$@"; do
  case "$arg" in
    --no-launch) NO_LAUNCH=1 ;;
    --allow-non-termux) ALLOW_NON_TERMUX=1 ;;
    -h|--help)
      printf 'Usage: bash install.sh [--no-launch] [--allow-non-termux]\n'
      exit 0
      ;;
    *)
      printf 'install.sh: unknown option: %s\n' "$arg" >&2
      exit 64
      ;;
  esac
done

on_err() {
  local rc=$?
  printf '\n  [VOIDLINK INSTALLER] ERROR (exit %d) at line %s: %s\n' "$rc" "${BASH_LINENO[0]:-?}" "${BASH_COMMAND:-?}" >&2
  printf '  Check your network connection and Termux package mirrors (pkg update), then retry.\n' >&2
  exit "$rc"
}
trap on_err ERR

SOURCE_DIR="${__VL_SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

if [[ -z "${PREFIX:-}" && -d /data/data/com.termux/files/usr ]]; then
  PREFIX="/data/data/com.termux/files/usr"
fi
PREFIX="${PREFIX:-/usr}"

IS_TERMUX=0
if [[ -n "${TERMUX_VERSION:-}" || "$PREFIX" == */com.termux/* || -f "$PREFIX/etc/termux/termux.properties" ]]; then
  IS_TERMUX=1
fi

C_RED=$'\033[38;5;196m'; C_DIM=$'\033[38;5;245m'; C_BOLD=$'\033[1m'; C_RST=$'\033[0m'
if [[ -n "${NO_COLOR:-}" || ! -t 1 ]]; then
  C_RED="" C_DIM="" C_BOLD="" C_RST=""
fi

printf '\n  %b%s▒▒ VOIDLINK v3 // TERMUX INSTALLER ▒▒%b\n' "$C_RED" "$C_BOLD" "$C_RST"
printf '  %bOpenHands Sandbox Computer — Remote Cybersecurity Operations Controller%b\n\n' "$C_DIM" "$C_RST"

# 1. Verify Termux environment.
if (( ! IS_TERMUX && ! ALLOW_NON_TERMUX )); then
  printf '  [FAIL] This installer is designed for Android Termux.\n' >&2
  printf '  Detected PREFIX=%s (TERMUX_VERSION=%s).\n' "$PREFIX" "${TERMUX_VERSION:-unset}" >&2
  printf '  Run inside Termux on Android, or pass --allow-non-termux for a Linux test install.\n' >&2
  exit 1
fi
if (( IS_TERMUX )); then
  printf '  [1/6] Termux environment detected (PREFIX=%s)\n' "$PREFIX"
else
  printf '  [1/6] Non-Termux compatibility mode explicitly enabled (PREFIX=%s)\n' "$PREFIX"
fi

case "$SOURCE_DIR" in
  /sdcard/*|/storage/emulated/*|/storage/[0-9A-F][0-9A-F][0-9A-F][0-9A-F]-*)
    printf '        Shared storage detected: Android mounts it noexec.\n'
    printf '        Running via "bash install.sh" is supported; files will be copied to private home.\n'
    ;;
esac

[[ -f "$SOURCE_DIR/bin/voidlink" && -d "$SOURCE_DIR/lib" && -f "$SOURCE_DIR/sandbox/vl_agent" ]] || {
  printf '  [FAIL] Incomplete package: bin/voidlink, lib/, or sandbox/vl_agent missing (%s)\n' "$SOURCE_DIR" >&2
  exit 66
}

# 2. Install missing dependencies. NO GitHub CLI (`gh`) is required or installed.
declare -A CMD_PKG=(
  [curl]="curl"
  [jq]="jq"
  [ssh]="openssh"
  [ssh-keygen]="openssh"
  [sftp]="openssh"
  [scp]="openssh"
  [stty]="coreutils"
  [base64]="coreutils"
  [tar]="tar"
  [sed]="sed"
  [tput]="ncurses-utils"
)
missing_pkgs=()
for cmd in curl jq ssh ssh-keygen sftp scp stty base64 tar sed tput; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    missing_pkgs+=("${CMD_PKG[$cmd]}")
  fi
done

# WebSocket transport: node >=22 (no secrets on argv) -> websocat -> python3 (stdlib client).
# Only ask pkg for websocat when none of the three is usable.
have_ws=0
if command -v node >/dev/null 2>&1; then
  nmaj="$(node -p 'parseInt(process.versions.node.split(".")[0],10)' 2>/dev/null || printf '0')"
  [[ "$nmaj" =~ ^[0-9]+$ ]] && (( nmaj >= 22 )) && have_ws=1
fi
if (( ! have_ws )) && command -v websocat >/dev/null 2>&1; then
  have_ws=1
fi
if (( ! have_ws )) && command -v python3 >/dev/null 2>&1; then
  have_ws=1
fi
if (( ! have_ws )); then
  missing_pkgs+=("websocat")
fi

# Deduplicate package list.
if (( ${#missing_pkgs[@]} > 0 )); then
  mapfile -t missing_pkgs < <(printf '%s\n' "${missing_pkgs[@]}" | sort -u)
  printf '  [2/6] Installing required Termux packages: %s\n' "${missing_pkgs[*]}"
  if command -v pkg >/dev/null 2>&1; then
    pkg update -y || printf '  [WARN] pkg update failed; attempting install from cached package lists...\n'
    pkg install -y "${missing_pkgs[@]}"
  else
    printf '  [FAIL] Missing tools (%s) and Termux pkg manager is unavailable.\n' "${missing_pkgs[*]}" >&2
    exit 1
  fi
else
  printf '  [2/6] All required dependencies already present (no gh CLI needed)\n'
fi

# dialog is optional: cyberpunk popups use it when available, native TUI otherwise.
if ! command -v dialog >/dev/null 2>&1 && command -v pkg >/dev/null 2>&1; then
  if [[ "${VOIDLINK_SKIP_OPTIONAL_DEPS:-0}" != "1" ]]; then
    printf '        Installing optional popup renderer: dialog\n'
    if ! pkg install -y dialog; then
      printf '  [WARN] Optional package dialog could not be installed; using built-in cyberpunk TUI.\n'
    fi
  fi
fi

for cmd in curl jq ssh ssh-keygen; do
  command -v "$cmd" >/dev/null 2>&1 || {
    printf '  [FAIL] Required dependency still missing after install: %s\n' "$cmd" >&2
    exit 1
  }
done

# 3. Copy application files into Termux private home (atomic staging).
APP_DIR="${VOIDLINK_INSTALL_DIR:-$HOME/.local/share/voidlink}"
BIN_DIR="$PREFIX/bin"
STAGE_DIR="${APP_DIR}.staging.$$"
BACKUP_DIR="${APP_DIR}.old.$$"

printf '  [3/6] Staging application into %s\n' "$APP_DIR"
rm -rf -- "$STAGE_DIR"
( umask 077; mkdir -p "$STAGE_DIR/bin" "$STAGE_DIR/lib" "$STAGE_DIR/sandbox" "$STAGE_DIR/assets" "$BIN_DIR" )
cp "$SOURCE_DIR/bin/voidlink" "$STAGE_DIR/bin/voidlink"
cp "$SOURCE_DIR"/lib/*.sh "$STAGE_DIR/lib/"
cp "$SOURCE_DIR/lib/ws_client.js" "$STAGE_DIR/lib/ws_client.js"
cp "$SOURCE_DIR/lib/ws_client.py" "$STAGE_DIR/lib/ws_client.py"
cp "$SOURCE_DIR/sandbox/vl_agent" "$STAGE_DIR/sandbox/vl_agent"
if [[ -f "$SOURCE_DIR/assets/voidlink-wallpaper.png" ]]; then
  cp "$SOURCE_DIR/assets/voidlink-wallpaper.png" "$STAGE_DIR/assets/voidlink-wallpaper.png"
else
  printf '  [WARN] assets/voidlink-wallpaper.png missing; wallpaper install will be unavailable.\n'
fi
for extra in uninstall.sh README.md TEST_REPORT.md VERSION; do
  [[ ! -f "$SOURCE_DIR/$extra" ]] || cp "$SOURCE_DIR/$extra" "$STAGE_DIR/$extra"
done

# Normalize Windows/Android-editor CRLF endings so case patterns & shebangs never break.
# Rewrite bash shebangs to $PREFIX/bin/bash because Android lacks /usr/bin/env.
# sandbox/vl_agent runs INSIDE the Linux sandbox, so it keeps #!/usr/bin/env python3.
normalize_script() {
  local file="$1" tmp="$1.norm.$$"
  sed -e 's/\r$//' -e "1s|^#!.*bash.*|#!${PREFIX}/bin/bash|" "$file" > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}
for f in "$STAGE_DIR/bin/voidlink" "$STAGE_DIR"/lib/*.sh; do
  normalize_script "$f"
done
sed -i 's/\r$//' "$STAGE_DIR/lib/ws_client.js" "$STAGE_DIR/lib/ws_client.py" "$STAGE_DIR/sandbox/vl_agent"
if [[ -f "$STAGE_DIR/uninstall.sh" ]]; then
  normalize_script "$STAGE_DIR/uninstall.sh"
  sed -i \
    -e "s|^VL_INSTALLED_APP_DIR=.*|VL_INSTALLED_APP_DIR=\"${APP_DIR}\"|" \
    -e "s|^VL_INSTALLED_PREFIX=.*|VL_INSTALLED_PREFIX=\"${PREFIX}\"|" \
    "$STAGE_DIR/uninstall.sh"
fi

# 4. Configure strict private permissions before swapping into place.
printf '  [4/6] Applying private permissions (700 dirs / 600 data / 700 executables)\n'
chmod 700 "$STAGE_DIR" "$STAGE_DIR/bin" "$STAGE_DIR/lib" "$STAGE_DIR/sandbox"
find "$STAGE_DIR" -type f -exec chmod 600 {} +
chmod 700 "$STAGE_DIR/bin/voidlink" "$STAGE_DIR/sandbox/vl_agent"
[[ ! -f "$STAGE_DIR/uninstall.sh" ]] || chmod 700 "$STAGE_DIR/uninstall.sh"
# The wallpaper must stay world-readable for the Termux:API helper process.
[[ ! -f "$STAGE_DIR/assets/voidlink-wallpaper.png" ]] || chmod 644 "$STAGE_DIR/assets/voidlink-wallpaper.png"

rm -rf -- "$BACKUP_DIR"
if [[ -e "$APP_DIR" ]]; then
  mv -- "$APP_DIR" "$BACKUP_DIR"
fi
if mv -- "$STAGE_DIR" "$APP_DIR"; then
  rm -rf -- "$BACKUP_DIR"
else
  [[ ! -e "$BACKUP_DIR" ]] || mv -- "$BACKUP_DIR" "$APP_DIR"
  exit 1
fi

# 5. Create global `voidlink` launcher.
printf '  [5/6] Creating global launcher: %s/voidlink\n' "$BIN_DIR"
LAUNCHER_TMP="$BIN_DIR/.voidlink.launcher.$$"
( umask 077; cat > "$LAUNCHER_TMP" <<EOF
#!${PREFIX}/bin/bash
# Generated by VOIDLINK v3 installer — OpenHands remote computer controller.
VOIDLINK_APP_DIR="${APP_DIR}"
export VOIDLINK_APP_DIR
if [ ! -x "\$VOIDLINK_APP_DIR/bin/voidlink" ]; then
  printf 'VOIDLINK is not installed at %s. Re-run: bash install.sh\n' "\$VOIDLINK_APP_DIR" >&2
  exit 78
fi
exec "\$VOIDLINK_APP_DIR/bin/voidlink" "\$@"
EOF
)
chmod 700 "$LAUNCHER_TMP"
mv -f -- "$LAUNCHER_TMP" "$BIN_DIR/voidlink"

# Purge any legacy v1/v2 GitHub Codespaces PAT/selection files on upgrade.
for legacy in \
  "${VOIDLINK_HOME:-$HOME/.config/voidlink}/github_pat" \
  "${VOIDLINK_HOME:-$HOME/.config/voidlink}/selected_codespace" \
  "${VOIDLINK_HOME:-$HOME/.config/voidlink}/credentials/token" \
  "${VOIDLINK_STATE_DIR:-$HOME/.local/state/voidlink}/cache/codespaces.json"; do
  [[ ! -f "$legacy" ]] || rm -f -- "$legacy"
done

# Install the wallpaper when the Termux:API bridge is present. Never fail the whole
# install over it, but always report the real reason instead of silently skipping.
if (( IS_TERMUX )); then
  if command -v termux-wallpaper >/dev/null 2>&1; then
    if VOIDLINK_APP_DIR="$APP_DIR" "$BIN_DIR/voidlink" wallpaper >/dev/null 2>&1; then
      printf '  Wallpaper         : applied (Termux:API) + Termux:Boot hook\n'
    else
      printf '  [WARN] Wallpaper could not be applied. Run: voidlink wallpaper\n'
    fi
  else
    printf '  Wallpaper         : skipped — install Termux:API (pkg install termux-api + Termux:API app),\n'
    printf '                      then run: voidlink wallpaper\n'
  fi
fi

# Verify installation before declaring success.
VOIDLINK_ALLOW_NON_TERMUX=1 "$BIN_DIR/voidlink" --self-check >/dev/null
printf '  [6/6] Installation verified successfully\n'
printf '\n  %b%sINSTALLATION COMPLETE%b\n' "$C_RED" "$C_BOLD" "$C_RST"
printf '  Launch anytime with: %bvoidlink%b\n' "$C_BOLD" "$C_RST"
printf '  OpenHands key      : %s (0600)\n' "${VOIDLINK_HOME:-$HOME/.config/voidlink}/credentials/openhands_key"
printf '  Get an API key     : https://app.all-hands.dev/settings/api-keys\n'
printf '  Uninstall          : bash %s/uninstall.sh\n\n' "$APP_DIR"

# 6. Start VOIDLINK automatically.
if (( ! NO_LAUNCH )); then
  printf '  Starting VOIDLINK...\n'
  exec "$BIN_DIR/voidlink"
fi
