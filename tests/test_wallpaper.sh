#!/usr/bin/env bash
# VOIDLINK wallpaper: real install/apply/persist/uninstall flow against a fake
# termux-wallpaper bridge (no Android required) + asset integrity checks.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/voidlink-wallpaper.XXXXXXXX")"
chmod 700 "$WORK"
PASS=0 FAIL=0 TOTAL=0 CURRENT=""
t_begin() { CURRENT="$1"; TOTAL=$((TOTAL + 1)); }
t_ok() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$CURRENT"; }
t_fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s — %s\n' "$CURRENT" "${1:-failed}" >&2; }
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT

export HOME="$WORK/home"
mkdir -p "$HOME" "$WORK/bin"
chmod 700 "$HOME"
export VOIDLINK_APP_DIR="$REPO_ROOT"
export VOIDLINK_DATA_DIR="$HOME/.local/share/voidlink"
export VL_FAKE_LOG="$WORK/termux-wallpaper.log"
export VL_FAKE_LAST="$WORK/termux-wallpaper-last.png"
: > "$VL_FAKE_LOG"

cat > "$WORK/bin/termux-wallpaper" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$VL_FAKE_LOG"
[[ "${1:-}" == "-f" ]] || { printf 'unsupported args\n' >&2; exit 9; }
[[ -f "${2:-}" ]] || { printf 'missing file\n' >&2; exit 8; }
magic="$(head -c 8 "$2" | od -An -tx1 | tr -d ' \n')"
[[ "$magic" == "89504e470d0a1a0a" ]] || { printf 'not a png\n' >&2; exit 7; }
cp -f "$2" "$VL_FAKE_LAST"
EOF
chmod 700 "$WORK/bin/termux-wallpaper"

# shellcheck source=../lib/wallpaper.sh
source "$REPO_ROOT/lib/wallpaper.sh"

echo "== Wallpaper asset integrity =="
t_begin "assets/voidlink-wallpaper.png is a real 768x1376 PNG >10 KiB"
asset="$REPO_ROOT/assets/voidlink-wallpaper.png"
dims="$(head -c 24 "$asset" 2>/dev/null | od -An -tu1 | tr '\n' ' ')"
w="$(printf '%s\n' "$dims" | awk '{print $17*16777216+$18*65536+$19*256+$20}')"
h="$(printf '%s\n' "$dims" | awk '{print $21*16777216+$22*65536+$23*256+$24}')"
size="$(wc -c < "$asset" 2>/dev/null | tr -d ' ')"
if vl_wallpaper_verify_png "$asset" && [[ "$w" == "768" && "$h" == "1376" ]] && (( size > 10240 )); then
  t_ok
else
  t_fail "w=${w:-?} h=${h:-?} size=${size:-?} verify=$(vl_wallpaper_verify_png "$asset" && echo ok || echo bad)"
fi

t_begin "vl_wallpaper_verify_png rejects truncated/non-PNG files"
printf 'not a png' > "$WORK/bad.png"
if ! vl_wallpaper_verify_png "$WORK/bad.png" && ! vl_wallpaper_verify_png "$WORK/missing.png"; then t_ok; else t_fail "accepted invalid input"; fi

echo "== Wallpaper install / apply / persistence =="
t_begin "install stages a 0644 copy and calls termux-wallpaper -f <path>"
dest="$(vl_wallpaper_path)"
if PATH="$WORK/bin:$PATH" vl_wallpaper_install >/dev/null 2>&1 \
  && [[ -f "$dest" ]] && [[ "$(stat -c %a "$dest")" == "644" ]] \
  && cmp -s "$asset" "$dest" && cmp -s "$dest" "$VL_FAKE_LAST" \
  && grep -q -- "-f $dest" "$VL_FAKE_LOG"; then
  t_ok
else
  t_fail "dest=$dest mode=$(stat -c %a "$dest" 2>/dev/null) log=$(cat "$VL_FAKE_LOG" 2>/dev/null)"
fi

t_begin "Termux:Boot hook is installed executable and re-applies the stable path"
boot="$HOME/.termux/boot/00-voidlink-wallpaper"
if [[ -x "$boot" ]] && [[ "$(stat -c %a "$boot")" == "700" ]] && grep -qF "$dest" "$boot" \
  && grep -q "termux-wallpaper -f" "$boot"; then
  t_ok
else
  t_fail "boot=$boot mode=$(stat -c %a "$boot" 2>/dev/null)"
fi

t_begin "install is idempotent (same destination, no duplicate hooks)"
before="$(wc -l < "$VL_FAKE_LOG")"
if PATH="$WORK/bin:$PATH" vl_wallpaper_install >/dev/null 2>&1 \
  && [[ "$(find "$HOME/.termux/boot" -maxdepth 1 -type f | wc -l)" == "1" ]] \
  && (( $(wc -l < "$VL_FAKE_LOG") > before )); then
  t_ok
else
  t_fail "boot files=$(find "$HOME/.termux/boot" -maxdepth 1 -type f | wc -l)"
fi

t_begin "missing Termux:API fails loudly with an actionable hint (no false success)"
out="$(PATH="/usr/bin:/bin" vl_wallpaper_install 2>&1)" && rc=0 || rc=$?
if (( rc != 0 )) && [[ "$out" == *"pkg install termux-api"* ]]; then t_ok; else t_fail "rc=$rc out=$out"; fi

t_begin "uninstall removes the installed copy and boot hook"
vl_wallpaper_uninstall >/dev/null 2>&1
if [[ ! -f "$dest" && ! -e "$boot" ]]; then t_ok; else t_fail "dest=$([[ -f $dest ]] && echo present) boot=$([[ -e $boot ]] && echo present)"; fi

printf '\nWALLPAPER SUMMARY: %d passed, %d failed (total: %d)\n' "$PASS" "$FAIL" "$TOTAL"
(( FAIL == 0 ))
