#!/usr/bin/env bash
# VOIDLINK — uninstaller. Keeps credentials by default unless --purge is given.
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
  read -r -p "Remove VOIDLINK from $APP_DIR and $LAUNCHER? [y/N]: " ans || exit 1
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { echo "Cancelled."; exit 0; }
fi

rm -rf -- "$APP_DIR"
if [[ -f "$LAUNCHER" ]] && grep -q "VOIDLINK_APP_DIR=" "$LAUNCHER" 2>/dev/null; then
  rm -f -- "$LAUNCHER"
fi
echo "VOIDLINK application files removed."

if (( PURGE )); then
  rm -rf -- "$CONFIG_DIR" "$STATE_DIR"
  echo "Local credentials, selection state, cache, and logs purged."
else
  echo "Kept local credentials/state in $CONFIG_DIR and $STATE_DIR (use --purge to delete)."
fi
