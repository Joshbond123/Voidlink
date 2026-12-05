#!/usr/bin/env bash
# VOIDLINK wallpaper — installs the brand PNG for Android/Termux and keeps it
# across Termux restarts. Termux cannot set a wallpaper itself: it shells out to
# the Termux:API app (`termux-wallpaper`). When that bridge is missing we say so
# explicitly instead of pretending the wallpaper was applied.
[[ -n "${_VOIDLINK_WALLPAPER_LOADED:-}" ]] && return 0
_VOIDLINK_WALLPAPER_LOADED=1

VL_WALLPAPER_ASSET="assets/voidlink-wallpaper.png"
VL_WALLPAPER_BOOT_NAME="00-voidlink-wallpaper"

_vl_wp_say() {
  local level="$1"; shift
  if declare -F vl_notify >/dev/null 2>&1; then
    vl_notify "$level" "$*"
  else
    printf '[%s] %s\n' "$level" "$*" >&2
  fi
}

vl_wallpaper_source() {
  local base="${VOIDLINK_APP_DIR:-}" here
  if [[ -n "$base" && -f "$base/$VL_WALLPAPER_ASSET" ]]; then
    printf '%s' "$base/$VL_WALLPAPER_ASSET"
    return 0
  fi
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || return 1
  [[ -f "$here/$VL_WALLPAPER_ASSET" ]] && printf '%s' "$here/$VL_WALLPAPER_ASSET"
}

# Stable copy outside the app dir so reinstall/upgrade never breaks a boot hook.
vl_wallpaper_path() {
  local data="${VOIDLINK_DATA_DIR:-${HOME:-/tmp}/.local/share/voidlink}"
  printf '%s/wallpaper.png' "$data"
}

vl_wallpaper_boot_script() {
  printf '%s/.termux/boot/%s' "${HOME:-/tmp}" "$VL_WALLPAPER_BOOT_NAME"
}

vl_wallpaper_api_available() {
  command -v termux-wallpaper >/dev/null 2>&1
}

vl_wallpaper_verify_png() {
  local f="${1:-}" size magic
  [[ -f "$f" ]] || return 1
  size="$(wc -c < "$f" 2>/dev/null | tr -d ' ')"
  [[ "$size" =~ ^[0-9]+$ ]] && (( size > 1024 )) || return 1
  magic="$(head -c 8 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  [[ "$magic" == "89504e470d0a1a0a" ]]
}

# Copy the asset to its stable path with safe permissions. Returns the path on stdout.
vl_wallpaper_stage() {
  local src dest dir
  src="$(vl_wallpaper_source)" || {
    _vl_wp_say ERROR "Wallpaper asset missing ($VL_WALLPAPER_ASSET). Reinstall VOIDLINK."
    return 1
  }
  if ! vl_wallpaper_verify_png "$src"; then
    _vl_wp_say ERROR "Wallpaper asset is not a valid PNG: $src"
    return 1
  fi
  dest="$(vl_wallpaper_path)"
  dir="${dest%/*}"
  ( umask 077; mkdir -p "$dir" ) || {
    _vl_wp_say ERROR "Cannot create $dir"
    return 1
  }
  chmod 700 "$dir" 2>/dev/null || true
  cp -f "$src" "$dest" || {
    _vl_wp_say ERROR "Cannot copy wallpaper to $dest"
    return 1
  }
  # 644: the Termux:API helper process must be able to read the file.
  chmod 644 "$dest" 2>/dev/null || {
    _vl_wp_say ERROR "Cannot set permissions on $dest"
    return 1
  }
  printf '%s' "$dest"
}

# Termux:Boot hook re-applies the wallpaper after a reboot (survives Termux restarts).
vl_wallpaper_persist() {
  local dest="${1:-$(vl_wallpaper_path)}" bootdir script sh_bin
  bootdir="${HOME:-/tmp}/.termux/boot"
  script="$bootdir/$VL_WALLPAPER_BOOT_NAME"
  sh_bin="${PREFIX:-}/bin/sh"
  [[ -x "$sh_bin" ]] || sh_bin="/bin/sh"
  ( umask 077; mkdir -p "$bootdir" ) || {
    _vl_wp_say ERROR "Cannot create $bootdir (is HOME writable?)"
    return 1
  }
  chmod 700 "$bootdir" 2>/dev/null || true
  cat > "$script" <<EOF
#!${sh_bin}
# VOIDLINK WALLPAPER — re-applied by Termux:Boot (install the Termux:Boot app).
[ -f "$dest" ] || exit 0
command -v termux-wallpaper >/dev/null 2>&1 || exit 0
termux-wallpaper -f "$dest" >/dev/null 2>&1
EOF
  chmod 700 "$script" || return 1
  _vl_wp_say OK "Persistence hook installed: $script (requires the Termux:Boot app)"
}

vl_wallpaper_apply() {
  local dest="${1:-$(vl_wallpaper_path)}" err=""
  if ! vl_wallpaper_api_available; then
    _vl_wp_say WARN "Termux:API bridge not found. Install it with: pkg install termux-api (and the Termux:API app), then run: voidlink wallpaper"
    return 1
  fi
  if ! err="$(termux-wallpaper -f "$dest" 2>&1)"; then
    _vl_wp_say ERROR "termux-wallpaper failed: ${err:-unknown error}. Is the Termux:API app installed and allowed?"
    return 1
  fi
  return 0
}

vl_wallpaper_install() {
  local dest
  dest="$(vl_wallpaper_stage)" || return 1
  vl_wallpaper_apply "$dest" || return 1
  vl_wallpaper_persist "$dest" || true
  _vl_wp_say OK "Wallpaper applied from $dest"
  return 0
}

vl_wallpaper_uninstall() {
  local dest script
  dest="$(vl_wallpaper_path)"
  script="$(vl_wallpaper_boot_script)"
  rm -f -- "$dest" "$script" 2>/dev/null || true
  _vl_wp_say OK "Removed installed wallpaper copy and boot hook (Android wallpaper left as-is)."
}

vl_wallpaper_status() {
  local src dest script api="missing" png="no"
  src="$(vl_wallpaper_source 2>/dev/null || true)"
  dest="$(vl_wallpaper_path)"
  script="$(vl_wallpaper_boot_script)"
  vl_wallpaper_api_available && api="present"
  [[ -f "$dest" ]] && vl_wallpaper_verify_png "$dest" && png="valid"
  printf 'asset=%s\n' "${src:-missing}"
  printf 'installed=%s\n' "$dest"
  printf 'installed_png=%s\n' "$png"
  printf 'termux_api=%s\n' "$api"
  printf 'boot_hook=%s\n' "$([[ -x "$script" ]] && printf 'present' || printf 'missing')"
}

vl_menu_appearance() {
  local choice="" st
  while :; do
    vl_clear 2>/dev/null || true
    vl_render_brand 2>/dev/null || true
    printf '\n'
    st="$(vl_wallpaper_status)"
    vl_panel_begin "APPEARANCE & WALLPAPER" "TERMUX"
    vl_panel_line "${C_MUTED}ASSET      ${C_PANEL}$(vl_truncate "$(printf '%s\n' "$st" | sed -n 's/^asset=//p')" $(( VL_W - 18 )))"
    vl_panel_line "${C_MUTED}INSTALLED  ${C_PANEL}$(vl_truncate "$(printf '%s\n' "$st" | sed -n 's/^installed=//p')" $(( VL_W - 18 )))"
    vl_panel_line "${C_MUTED}PNG        ${C_PANEL}$(printf '%s\n' "$st" | sed -n 's/^installed_png=//p')"
    vl_panel_line "${C_MUTED}TERMUX:API ${C_PANEL}$(printf '%s\n' "$st" | sed -n 's/^termux_api=//p')"
    vl_panel_line "${C_MUTED}BOOT HOOK  ${C_PANEL}$(printf '%s\n' "$st" | sed -n 's/^boot_hook=//p')"
    vl_panel_sep
    vl_panel_line "  ${C_CRIMSON}[1]${C_PANEL} Install & apply wallpaper"
    vl_panel_line "  ${C_CRIMSON}[2]${C_PANEL} Re-apply installed wallpaper"
    vl_panel_line "  ${C_CRIMSON}[3]${C_PANEL} Install Termux:Boot persistence hook"
    vl_panel_line "  ${C_CRIMSON}[4]${C_PANEL} Apply VOIDLINK obsidian terminal palette"
    vl_panel_line "  ${C_CRIMSON}[5]${C_PANEL} Remove installed wallpaper copy + hook"
    vl_panel_line "  ${C_CRIMSON}[0]${C_PANEL} Back"
    vl_panel_end
    vl_read_line "  Appearance > " choice || return 0
    case "${choice//[[:space:]]/}" in
      1) vl_wallpaper_install; vl_pause ;;
      2) vl_wallpaper_apply "$(vl_wallpaper_path)" && vl_notify OK "Wallpaper re-applied."; vl_pause ;;
      3) vl_wallpaper_persist "$(vl_wallpaper_path)"; vl_pause ;;
      4) vl_termux_apply_theme; vl_pause ;;
      5) vl_wallpaper_uninstall; vl_pause ;;
      0|"") return 0 ;;
      *) vl_notify WARN "Choose 0-5."; sleep 1 ;;
    esac
  done
}
