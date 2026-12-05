# shellcheck shell=bash
# Sourced library module: cross-module globals are consumed by bin/voidlink and sibling libs.
# shellcheck disable=SC2034
# VOIDLINK — cyberpunk terminal UI: responsive charcoal/crimson panels, spinners,
# safe TTY input, and optional ncurses `dialog` popups sized for Android screens.
[[ -n "${_VOIDLINK_UI_LOADED:-}" ]] && return 0
_VOIDLINK_UI_LOADED=1

VL_COLS=80
VL_LINES=24
VL_W=78
VL_COMPACT=0
VL_UTF8=1
VL_COLOR=1
VL_REDRAW=1

vl_ui_init() {
  local term="${TERM:-dumb}"
  VL_COLOR=1
  if [[ -n "${NO_COLOR:-}" || "${VOIDLINK_NO_COLOR:-0}" == "1" || "$term" == "dumb" ]]; then
    VL_COLOR=0
  elif [[ ! -t 1 && "${VOIDLINK_FORCE_COLOR:-0}" != "1" ]]; then
    VL_COLOR=0
  fi

  local colors=0
  if vl_have tput && [[ "$term" != "dumb" ]]; then
    colors="$(tput colors 2>/dev/null || printf '0')"
  fi

  if (( VL_COLOR )); then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_BG=$'\033[48;5;16m'
    C_PANEL=$'\033[22;38;5;252;48;5;233m'
    C_PANEL_HI=$'\033[22;38;5;255;48;5;234m'
    if [[ "${colors:-0}" =~ ^[0-9]+$ ]] && (( colors >= 256 || VOIDLINK_FORCE_COLOR == 1 )); then
      C_CRIMSON=$'\033[38;5;196m'
      C_BLOOD=$'\033[38;5;160m'
      C_EMBER=$'\033[38;5;203m'
      C_BORDER=$'\033[38;5;124m'
      C_GLOW=$'\033[38;5;88m'
      C_TEXT=$'\033[38;5;252m'
      C_BRIGHT=$'\033[38;5;255m'
      C_MUTED=$'\033[38;5;242m'
      C_OK=$'\033[38;5;84m'
      C_WARN=$'\033[38;5;214m'
      C_CYAN=$'\033[38;5;45m'
      C_ICE=$'\033[38;5;117m'
      C_WALL==$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
\033[38;5;238m'
      C_ERR_BG=$'\033[48;5;52m'
    else
      C_CRIMSON=$'\033[91m'
      C_BLOOD=$'\033[31m'
      C_EMBER=$'\033[91m'
      C_BORDER=$'\033[31m'
      C_GLOW=$'\033[2;31m'
      C_TEXT=$'\033[37m'
      C_BRIGHT=$'\033[97m'
      C_MUTED=$'\033[90m'
      C_OK=$'\033[92m'
      C_WARN=$'\033[93m'
      C_CYAN=$'\033[96m'
      C_ICE=$'\033[36m'
      C_WALL=$'\033[90m'
      C_ERR_BG=$'\033[41m'
      C_BG=$'\033[40m'
      C_PANEL=$'\033[22;37;40m'
      C_PANEL_HI=$'\033[22;97;40m'
    fi
  else
    C_RESET="" C_BOLD="" C_DIM="" C_BG="" C_PANEL="" C_PANEL_HI=""
    C_CRIMSON="" C_BLOOD="" C_EMBER="" C_BORDER="" C_GLOW=""
    C_TEXT="" C_BRIGHT="" C_MUTED="" C_OK="" C_WARN="" C_CYAN="" C_ICE="" C_WALL="" C_ERR_BG=""
  fi

  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ "${VOIDLINK_ASCII:-0}" == "1" ]]; then
    VL_UTF8=0
  elif [[ "$loc" =~ ([Uu][Tt][Ff]-?8) ]]; then
    VL_UTF8=1
  else
    # Termux default locales are UTF-8 even when LANG is unset on some devices.
    if [[ "${VOIDLINK_FORCE_UTF8:-1}" == "1" ]]; then VL_UTF8=1; else VL_UTF8=0; fi
  fi

  if (( VL_UTF8 )); then
    G_H="─"; G_V="│"; G_TL="┌"; G_TR="┐"; G_BL="└"; G_BR="┘"
    G_LT="├"; G_RT="┤"; G_DH="═"; G_DTL="╔"; G_DTR="╗"; G_DBL="╚"; G_DBR="╝"; G_DV="║"
    G_DOT_ON="●"; G_DOT_OFF="○"; G_PTR="▸"; G_SEP="·"; G_ELL="…"; G_SCAN="▒"
  else
    G_H="-"; G_V="|"; G_TL="+"; G_TR="+"; G_BL="+"; G_BR="+"
    G_LT="+"; G_RT="+"; G_DH="="; G_DTL="+"; G_DTR="+"; G_DBL="+"; G_DBR="+"; G_DV="|"
    G_DOT_ON="*"; G_DOT_OFF="o"; G_PTR=">"; G_SEP="|"; G_ELL="~"; G_SCAN="#"
  fi
  vl_ui_measure
}

vl_ui_measure() {
  local rows="" cols=""
  if vl_has_tty; then
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null || true)
  fi
  if ! vl_is_uint "${rows:-}" || ! vl_is_uint "${cols:-}" || (( ${rows:-0} == 0 )); then
    if vl_is_uint "${VOIDLINK_COLS:-}" && vl_is_uint "${VOIDLINK_LINES:-}"; then
      cols="$VOIDLINK_COLS"
      rows="$VOIDLINK_LINES"
    elif vl_is_uint "${COLUMNS:-}" && vl_is_uint "${LINES:-}"; then
      cols="$COLUMNS"
      rows="$LINES"
    elif vl_have tput && [[ "${TERM:-dumb}" != "dumb" ]]; then
      cols="$(tput cols 2>/dev/null || true)"
      rows="$(tput lines 2>/dev/null || true)"
    fi
  fi
  vl_is_uint "${cols:-}" || cols=80
  vl_is_uint "${rows:-}" || rows=24
  (( cols > 0 )) || cols=80
  (( rows > 0 )) || rows=24
  VL_COLS=$cols
  VL_LINES=$rows
  VL_W=$(( cols - 2 ))
  (( VL_W > 96 )) && VL_W=96
  (( VL_W < 30 )) && VL_W=$cols
  if (( rows < 34 || cols < 64 )); then VL_COMPACT=1; else VL_COMPACT=0; fi
}

vl_strip_ansi() {
  printf '%s' "${1-}" | sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

vl_visible_len() {
  local s
  s="$(vl_strip_ansi "${1-}")"
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ -z "$loc" || "$loc" == "C" || "$loc" == "POSIX" ]]; then
    if (( VL_UTF8 )); then
      local g
      # Literal replacements (not a bracket byte-class) work in C and UTF-8 locales.
      for g in '─' '│' '┌' '┐' '└' '┘' '├' '┤' '┬' '┴' '┼' '═' '║' '╔' '╗' '╚' '╝' '▒' '░' '▓' '▸' '▹' '●' '○' '◉' '◆' '·' '…'; do
        s="${s//"$g"/x}"
      done
    fi
    LC_ALL=C printf '%s' "${#s}"
  else
    printf '%s' "${#s}"
  fi
}

vl_truncate() {
  local raw="${1-}" max="${2:-20}"
  local plain
  plain="$(vl_strip_ansi "$raw")"
  (( max <= 1 )) && { printf '%s' "$plain"; return 0; }
  local len
  len="$(vl_visible_len "$plain")"
  if (( len <= max )); then
    printf '%s' "$raw"
    return 0
  fi
  local keep=$(( max - 1 )) out
  out="${plain:0:keep}"
  if (( VL_UTF8 )); then
    printf '%s%s' "$out" "$G_ELL"
  else
    printf '%s~' "$out"
  fi
}

# Truncate and right-pad ANSI-colored text to an exact visible column width.
vl_pad_text() {
  local text="${1-}" width="${2:-10}" out vis pad
  out="$(vl_truncate "$text" "$width")"
  vis="$(vl_visible_len "$out")"
  pad=$(( width - vis ))
  (( pad < 0 )) && pad=0
  printf '%s%*s' "$out" "$pad" ""
}

vl_repeat() {
  local ch="$1" count="${2:-0}" out=""
  (( count <= 0 )) && { printf ''; return 0; }
  printf -v out '%*s' "$count" ''
  printf '%s' "${out// /$ch}"
}

vl_clear() {
  vl_ui_measure
  if [[ -t 1 || "${VOIDLINK_FORCE_COLOR:-0}" == "1" ]]; then
    printf '%s\033[2J\033[H' "${C_BG:-}"
  else
    printf '\033[2J\033[H'
  fi
}

# Renders a panel row padded to exact width: 1 leading space + border + inner + border.
# Total visible width is always VL_W + 1 for begin/sep/line/end.
vl_panel_begin() {
  local title="${1-}" right="${2-}" inner=$(( VL_W - 2 ))
  local left_cap="" right_cap="" fill
  if [[ -n "$title" ]]; then
    left_cap=" ${title} "
  fi
  if [[ -n "$right" ]]; then
    right_cap=" ${right} "
  fi
  local llen rlen
  llen="$(vl_visible_len "$left_cap")"
  rlen="$(vl_visible_len "$right_cap")"
  if (( llen + rlen > inner - 1 )); then
    right_cap=""
    rlen=0
  fi
  if (( llen > inner - 1 )); then
    left_cap="$(vl_truncate "$left_cap" $(( inner - 1 )))"
    llen="$(vl_visible_len "$left_cap")"
  fi
  fill=$(( inner - llen - rlen ))
  (( fill < 0 )) && fill=0
  printf ' %b%s%b%s%b%s%b%s%b%s%b\n' \
    "$C_GLOW" "$G_TL" \
    "$C_BLOOD$C_BOLD" "$left_cap" \
    "$C_BORDER" "$(vl_repeat "$G_H" "$fill")" \
    "$C_MUTED" "$right_cap" \
    "$C_GLOW" "$G_TR" "$C_RESET"
}

vl_panel_sep() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%b%s%b%s\n' "$C_GLOW" "$G_LT" "$C_BORDER" "$(vl_repeat "$G_H" "$inner")" "$C_GLOW" "$G_RT$C_RESET"
}

vl_panel_end() {
  local inner=$(( VL_W - 2 ))
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_BL" "$(vl_repeat "$G_H" "$inner")" "$G_BR" "$C_RESET"
}

vl_panel_line() {
  local content="${1-}" text_w=$(( VL_W - 4 ))
  local vis pad
  (( text_w < 1 )) && text_w=1
  vis="$(vl_visible_len "$content")"
  if (( vis > text_w )); then
    content="$(vl_truncate "$content" "$text_w")"
    vis="$(vl_visible_len "$content")"
  fi
  pad=$(( text_w - vis ))
  printf ' %b%s%b %s%*s %b%s%b\n' \
    "$C_BORDER" "$G_V" "$C_PANEL" "$content" "$pad" "" "$C_BG$C_BORDER" "$G_V" "$C_RESET"
}

# Key/value row aligned to a fixed label column.
vl_kv() {
  local key="$1" val="$2" kcolor="${3:-$C_MUTED}" vcolor="${4:-$C_TEXT}"
  local plain_key="$key" pad
  pad=$(( 12 - ${#plain_key} ))
  (( pad < 1 )) && pad=1
  vl_panel_line "${kcolor}${key}${C_PANEL}$(vl_repeat ' ' "$pad")${vcolor}${val}${C_PANEL}"
}

vl_section_label() {
  local text="$1"
  printf '  %b%s%b\n' "$C_BLOOD$C_BOLD" "$text" "$C_RESET"
}

# Deterministic ambient circuit-grid wallpaper row (pure bash, no external deps).
# Renders a subtle obsidian grid with crimson traces and ice-cyan node pulses.
vl_wallpaper_line() {
  local width="$1" row="$2"
  local w_eff="$width"
  (( w_eff > 94 )) && w_eff=94
  local dot="$G_SEP" trace="$G_H" node="+" light="$G_SCAN"
  if (( VL_UTF8 )); then node="┼"; fi
  local out="" i ch="" col="$C_WALL"
  for (( i = 0; i < w_eff; i++ )); do
    local h=$(( (i * 37 + row * 53 + i * row * 7) % 97 ))
    col="$C_WALL"
    if (( row % 2 == 1 && (h % 5 == 0 || (i > 8 && i < w_eff - 8 && i % 11 == row)) )); then
      ch="$trace"
      (( h % 13 == 0 )) && col="$C_GLOW"
    elif (( h == 3 || h == 19 || h == 71 )); then
      ch="$node"
      if (( h == 19 )); then col="$C_GLOW"; else col="$C_WALL"; fi
    elif (( h == 42 || h == 84 )); then
      ch="$light"
      col="$C_GLOW"
    else
      ch="$dot"
    fi
    out+="${col}${ch}"
  done
  printf '%s%b' "$out" "$C_RESET"
}

vl_render_wallpaper_banner() {
  local w=$(( VL_W - 2 ))
  (( w > 94 )) && w=94
  local r=0
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DTL" "$(vl_repeat "$G_DH" "$w")" "$G_DTR" "$C_RESET"
  for r in 0 1 2; do
    local bg_line=""
    bg_line="$(vl_wallpaper_line "$w" "$r")"
    if (( r == 1 )); then
      # Center the brand lockup inside the wallpaper band.
      local lockup="  VOIDLINK  "
      local tag="OPENHANDS SANDBOX UPLINK"
      (( VL_COLS < 68 )) && tag="SECURE UPLINK"
      local right_tag="v${VOIDLINK_VERSION} "
      local lp="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN}${C_RESET}${C_BRIGHT}${C_BOLD} VOIDLINK ${C_RESET}${C_BORDER}${G_DV}${C_RESET} ${C_ICE}${tag}${C_RESET}"
      local lvis rvis pad
      lvis="$(vl_visible_len "$lp")"
      rvis="$(vl_visible_len "$right_tag")"
      pad=$(( w - lvis - rvis ))
      (( pad < 1 )) && { lp="$(vl_truncate "$lp" $(( w - rvis - 1 )))"; lvis="$(vl_visible_len "$lp")"; pad=$(( w - lvis - rvis )); }
      printf ' %b%s%b%b%*s%b%s%b%s%b\n' \
        "$C_GLOW" "$G_DV" "$C_PANEL" "$lp" "$pad" "" "$C_MUTED" "$right_tag" "$C_GLOW" "$G_DV" "$C_RESET"
    else
      printf ' %b%s%b%s%b%s%b\n' "$C_GLOW" "$G_DV" "$C_PANEL" "$bg_line" "$C_GLOW" "$G_DV" "$C_RESET"
    fi
  done
  printf ' %b%s%s%s%b\n' "$C_GLOW" "$G_DBL" "$(vl_repeat "$G_DH" "$w")" "$G_DBR" "$C_RESET"
}

# Subtle one-shot boot scanline (<0.35s), TTY-only and disabled with VOIDLINK_ANIM=0.
vl_boot_scan() {
  [[ "${VOIDLINK_ANIM:-1}" == "1" ]] || return 0
  [[ "${VOIDLINK_BOOT_SCAN_DONE:-0}" == "1" ]] && return 0
  vl_has_tty || return 0
  VOIDLINK_BOOT_SCAN_DONE=1
  local w=$(( VL_W > 64 ? 64 : VL_W )) i
  printf '\033[?25l' > /dev/tty 2>/dev/null || true
  for i in 0 1 2 3 4; do
    printf '\r  %bINIT UPLINK %b%s%b%s %d%%%b' \
      "$C_CRIMSON" "$C_BLOOD" "$(vl_repeat "$G_DH" $(( i * w / 5 )))" \
      "$C_GLOW" "$(vl_repeat "$G_H" $(( w - i * w / 5 )))" "$(( i * 25 ))" "$C_RESET" > /dev/tty 2>/dev/null || break
    sleep 0.05 2>/dev/null || break
  done
  printf '\r\033[K\033[?25h' > /dev/tty 2>/dev/null || true
}

# Captures a panel rendered at a specific width into a newline-delimited string.
vl_capture_at_width() {
  local saved_w="$VL_W" width="$1" out
  shift
  VL_W="$width"
  out="$("$@")"
  VL_W="$saved_w"
  printf '%s' "$out"
}

# Renders two panels side-by-side at exact column widths.
# Total visible width: (left_w + 1) + gap + (right_w + 1).
vl_render_side_by_side() {
  local left_w="$1" right_w="$2" gap="${3:-1}" left_fn="$4" right_fn="$5"
  local left_out right_out target_total=$(( left_w + 1 )) i=0 max_lines=0
  left_out="$(vl_capture_at_width "$left_w" "$left_fn")"
  right_out="$(vl_capture_at_width "$right_w" "$right_fn")"
  local -a L_LINES=() R_LINES=()
  mapfile -t L_LINES <<< "$left_out"
  mapfile -t R_LINES <<< "$right_out"
  max_lines="${#L_LINES[@]}"
  (( ${#R_LINES[@]} > max_lines )) && max_lines="${#R_LINES[@]}"
  for (( i = 0; i < max_lines; i++ )); do
    local lline="${L_LINES[$i]:-}" rline="${R_LINES[$i]:-}" vis pad
    vis="$(vl_visible_len "$lline")"
    pad=$(( target_total - vis + gap ))
    (( pad < gap )) && pad=$gap
    printf '%s%*s%s\n' "$lline" "$pad" "" "$rline"
  done
}

# Opt-in Termux:Style color palette matching VOIDLINK's obsidian/crimson/ice theme.
# Never overwrites an existing colors.properties without a timestamped backup.
vl_termux_apply_theme() {
  local tdir="${HOME}/.termux" tfile="${HOME}/.termux/colors.properties"
  if [[ -f "$tfile" ]]; then
    if grep -q '^# VOIDLINK OBSIDIAN THEME' "$tfile" 2>/dev/null; then
      vl_notify OK "Termux already uses the VOIDLINK obsidian theme ($tfile)."
      return 0
    fi
    if ! vl_confirm "Back up and replace $tfile with VOIDLINK's obsidian/crimson palette?" "yes"; then
      vl_notify INFO "Termux theme unchanged."
      return 1
    fi
    local bak=""
    bak="$tfile.bak.$(date +%Y%m%d%H%M%S 2>/dev/null || vl_now)"
    cp -p "$tfile" "$bak" 2>/dev/null && vl_notify INFO "Existing Termux colors backed up to $bak"
  fi
  mkdir -p "$tdir" 2>/dev/null || { vl_notify ERROR "Cannot create $tdir"; return 1; }
  cat > "$tfile" <<'THEME'
# VOIDLINK OBSIDIAN THEME — dark cybersecurity palette
background=#07080a
foreground=#e8eaed
cursor=#ff1744
color0=#0b0d10
color1=#ff1744
color2=#00e676
color3=#ffb300
color4=#2979ff
color5=#d500f9
color6=#00e5ff
color7=#cfd8dc
color8=#546e7a
color9=#ff5252
color10=#69f0ae
color11=#ffd740
color12=#40c4ff
color13=#e040fb
color14=#84ffff
color15=#ffffff
THEME
  chmod 600 "$tfile" 2>/dev/null || true
  vl_notify OK "Applied VOIDLINK obsidian palette to $tfile. Run 'termux-reload-settings' or restart Termux."
  return 0
}

vl_render_brand() {
  # Keep the circuit wallpaper visible on desktop and mobile. The previous
  # wide-screen ASCII-logo branch bypassed the wallpaper entirely.
  if (( VL_LINES < 19 )); then
    local left="  ${C_CRIMSON}${C_BOLD}${G_SCAN}${G_SCAN} VOIDLINK ${C_MUTED}v${VOIDLINK_VERSION} ${C_BORDER}${G_V} ${C_ICE}SECURE UPLINK${C_RESET}"
    printf '%s\n' "$(vl_truncate "$left" "$VL_COLS")"
  else
    vl_render_wallpaper_banner
  fi
}

vl_state_badge() {
  local state="${1:-Unknown}"
  case "${state^^}" in
    RUNNING|CONNECTED) printf '%b%s RUNNING%b' "$C_OK" "$G_DOT_ON" "$C_PANEL" ;;
    PAUSED|STOPPED)    printf '%b%s PAUSED%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    STARTING|PROVISIONING*|RESUMING|WORKING|WAITING_FOR_SANDBOX|RESTORING)
      printf '%b%s %s%b' "$C_WARN" "$G_DOT_ON" "${state^^}" "$C_PANEL" ;;
    ERROR|MISSING|FAILED|*UNREACHABLE*|PROBE_FAILED)
      printf '%b%s %s%b' "$C_CRIMSON" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
    NONE|"")           printf '%b%s NO COMPUTER%b' "$C_MUTED" "$G_DOT_OFF" "$C_PANEL" ;;
    *)                 printf '%b%s %s%b' "$C_ICE" "$G_DOT_OFF" "${state^^}" "$C_PANEL" ;;
  esac
}

vl_meter_bar() {
  local pct="${1:-0}" width="${2:-14}" color="${3:-$C_CRIMSON}" filled empty i out=""
  if [[ ! "$pct" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%b%s%b' "$C_MUTED" "$(vl_repeat '─' "$width")" "$C_PANEL"
    return 0
  fi
  local ipct="${pct%%.*}"
  (( ipct > 100 )) && ipct=100
  filled=$(( ipct * width / 100 ))
  empty=$(( width - filled ))
  local fch="█" ech="░"
  (( VL_UTF8 )) || { fch="#"; ech="-"; }
  (( ipct >= 85 )) && color="$C_CRIMSON"
  printf '%b%s%b%s%b' "$color" "$(vl_repeat "$fch" "$filled")" "$C_GLOW" "$(vl_repeat "$ech" "$empty")" "$C_PANEL"
}

vl_notify() {
  local level="${1:-INFO}"
  shift || true
  local msg="$*"
  local tag="INFO" color="$C_EMBER"
  case "$level" in
    OK)    tag=" OK "; color="$C_OK" ;;
    WARN)  tag="WARN"; color="$C_WARN" ;;
    ERROR) tag="FAIL"; color="$C_CRIMSON" ;;
    *)     tag="INFO"; color="$C_EMBER" ;;
  esac
  if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET" >&2
  else
    printf '\n  %b[%s]%b %b%s%b\n' "$color$C_BOLD" "$tag" "$C_RESET" "$C_TEXT" "$msg" "$C_RESET"
  fi
  vl_log "$level" "$msg"
}

vl_spinner_start() {
  local label="${1:-Working}"
  vl_spinner_stop "" >/dev/null 2>&1 || true
  if [[ "${VOIDLINK_ANIM:-1}" == "0" ]] || ! vl_has_tty; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label" >&2
    else
      printf '  %b%s%b %s...\n' "$C_MUTED" "$G_PTR" "$C_RESET" "$label"
    fi
    return 0
  fi
  local label_file="$VL_RUNTIME_DIR/spinner_label"
  if [[ -n "$VL_RUNTIME_DIR" ]]; then
    printf '%s' "$label" > "$label_file" 2>/dev/null || true
  fi
  (
    local frames
    if (( VL_UTF8 )); then
      frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    else
      frames=('|' '/' '-' "\\")
    fi
    local start i=0 el
    start="$(vl_now)"
    trap 'exit 0' TERM INT
    while true; do
      el=$(( $(vl_now) - start ))
      local cur_label="$label"
      if [[ -n "$label_file" && -f "$label_file" ]]; then
        cur_label="$(cat "$label_file" 2>/dev/null || printf '%s' "$label")"
      fi
      printf '\r\033[K  %b%s%b %b%s%b %b[%02ds]%b' \
        "$C_CRIMSON" "${frames[$(( i % ${#frames[@]} ))]}" "$C_RESET" \
        "$C_TEXT" "$cur_label" "$C_RESET" "$C_MUTED" "$el" "$C_RESET" > /dev/tty 2>/dev/null || exit 0
      i=$(( i + 1 ))
      sleep 0.12 2>/dev/null || sleep 1
    done
  ) &
  VL_SPINNER_PID=$!
}

# vl_spinner_stop OK|FAIL|WARN|"" [message]
vl_spinner_stop() {
  local status="${1-}" msg="${2-}"
  if [[ -n "${VL_SPINNER_PID:-}" ]]; then
    kill "$VL_SPINNER_PID" 2>/dev/null || true
    wait "$VL_SPINNER_PID" 2>/dev/null || true
    VL_SPINNER_PID=""
    if vl_has_tty; then
      printf '\r\033[K' > /dev/tty 2>/dev/null || true
    fi
  fi
  [[ -z "${VL_RUNTIME_DIR:-}" ]] || rm -f "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  if [[ -n "$status" && -n "$msg" ]]; then
    vl_notify "$status" "$msg"
  elif [[ -n "$msg" ]]; then
    if [[ "${VOIDLINK_JSON_STDOUT:-0}" == "1" ]]; then
      printf '\r\033[K  %s\n' "$msg" >&2
    else
      printf '\r\033[K  %s\n' "$msg"
    fi
  fi
}

vl_spinner_update() {
  local label="${1-}"
  if [[ -n "${VL_RUNTIME_DIR:-}" && -f "$VL_RUNTIME_DIR/spinner_label" ]]; then
    printf '%s' "$label" > "$VL_RUNTIME_DIR/spinner_label.tmp" 2>/dev/null &&       mv -f "$VL_RUNTIME_DIR/spinner_label.tmp" "$VL_RUNTIME_DIR/spinner_label" 2>/dev/null || true
  fi
  return 0
}

# Reads one line from /dev/tty (or stdin if no tty).
# Return codes: 0 = line read, 1 = EOF, 130 = interrupted.
vl_read_line() {
  local prompt="$1" varname="$2" default="${3-}" val=""
  # Bash `read -p` does not interpret backslash escapes; normalize \n / \t passed by menus.
  prompt="${prompt//\\n/$'\n'}"
  prompt="${prompt//\\t/$'\t'}"
  local full_prompt="$prompt"
  if [[ -n "$default" ]]; then
    full_prompt="${prompt}${C_MUTED} [${default}]${C_RESET}"
  fi
  local rc=0
  if vl_has_tty; then
    IFS= read -r -p "$full_prompt" val < /dev/tty || rc=$?
    if (( rc != 0 )); then
      printf '\n' > /dev/tty 2>/dev/null || true
      return "$rc"
    fi
  else
    IFS= read -r -p "$full_prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
  fi
  val="${val//$'\r'/}"
  if [[ -z "$val" && -n "$default" ]]; then
    val="$default"
  fi
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_read_secret() {
  local prompt="$1" varname="$2" val="" rc=0
  if vl_has_tty; then
    IFS= read -r -s -p "$prompt" val < /dev/tty || rc=$?
    printf '\n' > /dev/tty 2>/dev/null || true
    if (( rc != 0 )); then
      return "$rc"
    fi
  else
    IFS= read -r -s -p "$prompt" val || rc=$?
    if (( rc != 0 )); then
      return "$rc"
    fi
    printf '\n'
  fi
  val="${val//$'\r'/}"
  printf -v "$varname" '%s' "$val"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_dialog_passwordbox() {
  local title="$1" text="$2" varname="$3"
  vl_dialog_password "$title" "$text" || return $?
  printf -v "$varname" '%s' "$VL_DIALOG_RESULT"
  declare -F vl_touch_ui_activity >/dev/null 2>&1 && vl_touch_ui_activity
  return 0
}

vl_pause() {
  [[ "${VOIDLINK_NO_PAUSE:-0}" == "1" ]] && return 0
  local _discard=""
  vl_read_line "$(printf '\n  %bPress Enter to continue%b' "$C_MUTED" "$C_RESET") " _discard || return 1
  return 0
}

# vl_confirm "Question" [yes|EXACT_WORD]
# Default mode accepts y/yes (case-insensitive). Strict mode requires exact word.
vl_confirm() {
  local prompt="$1" strict="${2:-yes}" ans=""
  if [[ "${VOIDLINK_ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ "$strict" == "yes" ]]; then
    vl_read_line "  ${C_EMBER}${prompt}${C_RESET} ${C_MUTED}[y/N]:${C_RESET} " ans || return 1
    ans="${ans//[$' \t\r\n']/}"
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
    return $?
  fi
  vl_read_line "  ${C_WARN}${prompt}${C_RESET}\n  Type ${C_BOLD}${strict}${C_RESET} to confirm (blank cancels): " ans || return 1
  ans="${ans//$'\r'/}"
  ans="${ans#"${ans%%[![:space:]]*}"}"
  ans="${ans%"${ans##*[![:space:]]}"}"
  [[ "$ans" == "$strict" ]]
}

# ---- Optional ncurses dialog integration -------------------------------------

vl_dialog_available() {
  [[ "${VOIDLINK_NO_DIALOG:-0}" == "1" ]] && return 1
  vl_have dialog || return 1
  vl_has_tty || return 1
  [[ -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] || return 1
  vl_ui_measure
  (( VL_COLS >= 40 && VL_LINES >= 12 )) || return 1
  return 0
}

vl_dialog_init_rc() {
  local rcfile="$VL_RUNTIME_DIR/dialogrc"
  if [[ ! -f "$rcfile" ]]; then
    cat > "$rcfile" <<'DIALOGRC'
use_shadow = OFF
use_colors = ON
screen_color = (RED,BLACK,OFF)
dialog_color = (WHITE,BLACK,OFF)
title_color = (RED,BLACK,ON)
border_color = (RED,BLACK,ON)
border2_color = (RED,BLACK,OFF)
button_active_color = (BLACK,RED,ON)
button_inactive_color = (WHITE,BLACK,OFF)
button_key_active_color = (BLACK,RED,ON)
button_key_inactive_color = (RED,BLACK,ON)
button_label_active_color = (BLACK,RED,ON)
button_label_inactive_color = (WHITE,BLACK,OFF)
tag_color = (RED,BLACK,ON)
tag_selected_color = (BLACK,RED,ON)
tag_key_color = (RED,BLACK,ON)
tag_key_selected_color = (BLACK,RED,ON)
item_color = (WHITE,BLACK,OFF)
item_selected_color = (BLACK,RED,ON)
check_color = (RED,BLACK,ON)
check_selected_color = (BLACK,RED,ON)
menubox_color = (WHITE,BLACK,OFF)
menubox_border_color = (RED,BLACK,ON)
menubox_border2_color = (RED,BLACK,OFF)
inputbox_color = (WHITE,BLACK,OFF)
inputbox_border_color = (RED,BLACK,ON)
inputbox_border2_color = (RED,BLACK,OFF)
searchbox_color = (WHITE,BLACK,OFF)
searchbox_title_color = (RED,BLACK,ON)
searchbox_border_color = (RED,BLACK,ON)
searchbox_border2_color = (RED,BLACK,OFF)
position_indicator_color = (RED,BLACK,ON)
uarrow_color = (RED,BLACK,ON)
darrow_color = (RED,BLACK,ON)
itemhelp_color = (RED,BLACK,OFF)
form_active_text_color = (BLACK,RED,ON)
form_text_color = (WHITE,BLACK,ON)
form_item_readonly_color = (RED,BLACK,ON)
DIALOGRC
    chmod 600 "$rcfile" 2>/dev/null || true
  fi
  DIALOGRC="$rcfile"
  export DIALOGRC
}

# Writes dialog result into global VL_DIALOG_RESULT. Returns dialog exit code.
vl_dialog_run() {
  local out="$VL_RUNTIME_DIR/dialog.out"
  : > "$out"
  VL_DIALOG_RESULT=""
  local rc=0
  DIALOGRC="$VL_RUNTIME_DIR/dialogrc" TERM="${TERM:-xterm-256color}" \
    dialog --colors --output-fd 3 "$@" 3>"$out" < /dev/tty > /dev/tty 2>&1 || rc=$?
  if (( rc == 0 )); then
    VL_DIALOG_RESULT="$(cat "$out" 2>/dev/null || true)"
    VL_DIALOG_RESULT="${VL_DIALOG_RESULT//$'\r'/}"
  fi
  rm -f "$out"
  return "$rc"
}

vl_dialog_password() {
  local title="$1" text="$2"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=11
  (( w > 64 )) && w=64
  (( VL_LINES < 14 )) && h=$(( VL_LINES - 2 ))
  vl_dialog_run --backtitle "VOIDLINK // SECURE UPLINK" --title "$title" \
    --insecure --passwordbox "$text" "$h" "$w"
}

vl_dialog_input() {
  local title="$1" text="$2" init="${3-}"
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 4 )) h=10
  (( w > 64 )) && w=64
  vl_dialog_run --backtitle "VOIDLINK // INPUT" --title "$title" \
    --inputbox "$text" "$h" "$w" "$init"
}

# vl_dialog_menu TITLE TEXT TAG DESC [TAG DESC ...]
vl_dialog_menu() {
  local title="$1" text="$2"
  shift 2
  vl_dialog_available || return 125
  vl_dialog_init_rc
  local w=$(( VL_COLS - 2 )) h=$(( VL_LINES - 2 )) list_h
  (( w > 92 )) && w=92
  (( h > 22 )) && h=22
  (( h < 10 )) && h=10
  list_h=$(( h - 7 ))
  (( list_h < 3 )) && list_h=3
  vl_dialog_run --backtitle "VOIDLINK // OPERATIONS" --title "$title" \
    --no-cancel --ok-label "SELECT" --menu "$text" "$h" "$w" "$list_h" "$@"
}
