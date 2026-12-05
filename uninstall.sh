#!/usr/bin/env bash
# VOIDLINK v3 — uninstaller (OpenHands edition).
# Keeps local credentials/vault config by default unless --purge is given.
# NEVER pauses or deletes your remote OpenHands sandboxes or off-sandbox backups.
[ -z "${__VL_LF_BOOT:-}" ] && grep -q $'\r' "${BASH_SOURCE[0]}" 2>/dev/null && { __VL_LF_BOOT=1; export __VL_LF_BOOT; _vlt="$(mktemp "${TMPDIR:-/tmp}/voidlink-uninst.XXXXXXXX")"; sed 's/\r$//' "${BASH_SOURCE[0]}" > "$_vlt"; bash "$_vlt" "$@"; _vlr=$?; rm -f "$_vlt"; exit $_vlr; } #
set -Eeuo pipefail

PURGE=0
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --purge) PURGE=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) printf 'Usage: bash uninstall.sh [--purge] [--yes]\n'; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$arg" >&2; exit 64 ;;
  esac
done

VL_INSTALLED_APP_DIR=""
VL_INSTALLED_PREFIX=""
APP_DIR="${VOIDLINK_APP_DIR:-${VL_INSTALLED_APP_DIR:-$HOME/.local/share/voidlink}}"
PREFIX="${PREFIX:-${VL_INSTALLED_PREFIX:-/data/data/com.termux/files/usr}}"
LAUNCHER="$PREFIX/bin/voidlink"
CONFIG_DIR="${VOIDLINK_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/voidlink}"
STATE_DIR="${VOIDLINK_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/voidlink}"

if (( ! ASSUME_YES )); then
  read -r -p "Remove VOIDLINK from $APP_DIR and $LAUNCHER? (Remote OpenHands computer is untouched) [y/N]: " ans || exit 1
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { echo "Cancelled."; exit 0; }
fi

# Only delete APP_DIR if it looks like a VOIDLINK install (safety guard).
if [[ -f "$APP_DIR/bin/voidlink" && -d "$APP_DIR/lib" && -f "$APP_DIR/lib/core.sh" ]]; then
  rm -rf -- "$APP_DIR"
else
  echo "Skipped $APP_DIR (not a recognized VOIDLINK install directory)."
fi
if [[ -f "$LAUNCHER" ]] && grep -q "VOIDLINK_APP_DIR=" "$LAUNCHER" 2>/dev/null; then
  rm -f -- "$LAUNCHER"
fi
# Remove the installed wallpaper copy + Termux:Boot hook (Android wallpaper itself stays).
WALLPAPER_FILE="${VOIDLINK_DATA_DIR:-$HOME/.local/share/voidlink}/wallpaper.png"
WALLPAPER_BOOT="$HOME/.termux/boot/00-voidlink-wallpaper"
rm -f -- "$WALLPAPER_FILE" "$WALLPAPER_BOOT" 2>/dev/null || true
echo "VOIDLINK application files removed. Remote OpenHands computer was NOT modified."

if (( PURGE )); then
  rm -rf -- "$CONFIG_DIR" "$STATE_DIR"
  echo "Local OpenHands key, vault config, controller SSH keypair, state, cache, and logs purged."
else
  echo "Kept local credentials/state in $CONFIG_DIR and $STATE_DIR (use --purge to delete)."
fi
