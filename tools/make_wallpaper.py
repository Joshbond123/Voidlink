#!/usr/bin/env python3
"""Render assets/voidlink-wallpaper.png (768x1376) with no third-party packages.

The artwork mirrors the TUI identity: obsidian background, a faint circuit grid,
crimson traces, ice-cyan nodes and the VOIDLINK lockup. The middle band is left
deliberately dark and low-contrast so a Termux terminal overlay stays readable.

Usage: python3 tools/make_wallpaper.py [out.png]
"""
import os
import struct
import sys
import zlib

W, H = 768, 1376

BG_TOP = (7, 8, 10)
BG_BOTTOM = (12, 15, 19)
GRID = (20, 25, 31)
GRID_MAJOR = (30, 37, 45)
CRIMSON = (255, 23, 68)
CRIMSON_DIM = (120, 14, 34)
ICE = (0, 229, 255)
TEXT = (232, 234, 237)
MUTED = (120, 132, 145)
EMBER = (255, 138, 60)

FONT = {
    "A": ("01110", "10001", "10001", "11111", "10001", "10001", "10001"),
    "B": ("11110", "10001", "10001", "11110", "10001", "10001", "11110"),
    "D": ("11110", "10001", "10001", "10001", "10001", "10001", "11110"),
    "E": ("11111", "10000", "10000", "11110", "10000", "10000", "11111"),
    "H": ("10001", "10001", "10001", "11111", "10001", "10001", "10001"),
    "I": ("11111", "00100", "00100", "00100", "00100", "00100", "11111"),
    "K": ("10001", "10010", "10100", "11000", "10100", "10010", "10001"),
    "L": ("10000", "10000", "10000", "10000", "10000", "10000", "11111"),
    "M": ("10001", "11011", "10101", "10101", "10001", "10001", "10001"),
    "N": ("10001", "11001", "10101", "10011", "10001", "10001", "10001"),
    "O": ("01110", "10001", "10001", "10001", "10001", "10001", "01110"),
    "P": ("11110", "10001", "10001", "11110", "10000", "10000", "10000"),
    "R": ("11110", "10001", "10001", "11110", "10100", "10010", "10001"),
    "S": ("01111", "10000", "10000", "01110", "00001", "00001", "11110"),
    "T": ("11111", "00100", "00100", "00100", "00100", "00100", "00100"),
    "U": ("10001", "10001", "10001", "10001", "10001", "10001", "01110"),
    "V": ("10001", "10001", "10001", "10001", "10001", "01010", "00100"),
    "X": ("10001", "10001", "01010", "00100", "01010", "10001", "10001"),
    "0": ("01110", "10001", "10011", "10101", "11001", "10001", "01110"),
    "3": ("11110", "00001", "00001", "01110", "00001", "00001", "11110"),
    ".": ("00000", "00000", "00000", "00000", "00000", "01100", "01100"),
    " ": ("00000", "00000", "00000", "00000", "00000", "00000", "00000"),
}


def make_canvas():
    px = bytearray(W * H * 3)
    for y in range(H):
        t = y / (H - 1)
        r = round(BG_TOP[0] + (BG_BOTTOM[0] - BG_TOP[0]) * t)
        g = round(BG_TOP[1] + (BG_BOTTOM[1] - BG_TOP[1]) * t)
        b = round(BG_TOP[2] + (BG_BOTTOM[2] - BG_TOP[2]) * t)
        row = bytearray((r, g, b) * W)
        px[y * W * 3:(y + 1) * W * 3] = row
    return px


def blend(px, x, y, color, alpha):
    if x < 0 or y < 0 or x >= W or y >= H or alpha <= 0:
        return
    if alpha > 1:
        alpha = 1.0
    i = (y * W + x) * 3
    px[i] = round(px[i] * (1 - alpha) + color[0] * alpha)
    px[i + 1] = round(px[i + 1] * (1 - alpha) + color[1] * alpha)
    px[i + 2] = round(px[i + 2] * (1 - alpha) + color[2] * alpha)


def draw_grid(px):
    step = 48
    for x in range(0, W, step):
        major = (x // step) % 4 == 0
        color = GRID_MAJOR if major else GRID
        alpha = 0.5 if major else 0.32
        for y in range(H):
            blend(px, x, y, color, alpha)
            blend(px, x + 1, y, color, alpha * 0.4)
    for y in range(0, H, step):
        major = (y // step) % 4 == 0
        color = GRID_MAJOR if major else GRID
        alpha = 0.5 if major else 0.32
        for x in range(W):
            blend(px, x, y, color, alpha)
            blend(px, x, y + 1, color, alpha * 0.4)


def draw_traces(px):
    """Deterministic circuit traces: orthogonal runs with node dots."""
    seeds = [
        (0, 240, 1, 0, 288, CRIMSON_DIM),
        (768, 336, -1, 0, 240, CRIMSON_DIM),
        (48, 720, 0, 1, 192, GRID_MAJOR),
        (720, 624, 0, 1, 288, GRID_MAJOR),
        (96, 1056, 1, 0, 384, CRIMSON_DIM),
        (672, 1248, -1, 0, 240, GRID_MAJOR),
    ]
    for sx, sy, dx, dy, length, color in seeds:
        x, y = sx, sy
        for i in range(length):
            blend(px, x, y, color, 0.55)
            blend(px, x, y + 1, color, 0.25)
            if i % 24 == 0:
                for oy in range(-3, 4):
                    for ox in range(-3, 4):
                        if ox * ox + oy * oy <= 9:
                            blend(px, x + ox, y + oy, ICE, 0.16)
            x += dx
            y += dy
            if x < 0 or x >= W or y < 0 or y >= H:
                break


def draw_line(px, x0, y0, x1, y1, color, width, alpha):
    dx = abs(x1 - x0)
    dy = -abs(y1 - y0)
    sx = 1 if x0 < x1 else -1
    sy = 1 if y0 < y1 else -1
    err = dx + dy
    half = width / 2.0
    while True:
        r = int(half) + 1
        for oy in range(-r, r + 1):
            for ox in range(-r, r + 1):
                if ox * ox + oy * oy <= half * half + 0.5:
                    blend(px, x0 + ox, y0 + oy, color, alpha)
        if x0 == x1 and y0 == y1:
            break
        e2 = 2 * err
        if e2 >= dy:
            err += dy
            x0 += sx
        if e2 <= dx:
            err += dx
            y0 += sy


def fill_circle(px, cx, cy, radius, color, alpha):
    for oy in range(-radius, radius + 1):
        for ox in range(-radius, radius + 1):
            if ox * ox + oy * oy <= radius * radius:
                blend(px, cx + ox, cy + oy, color, alpha)


def stroke(px, points, color, width, alpha, closed=False):
    pts = list(points) + ([points[0]] if closed else [])
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        draw_line(px, x0, y0, x1, y1, color, width, alpha)


def draw_wolf(px):
    """Crimson wolf head sigil — the same mark the TUI draws with box glyphs."""
    cx = W // 2
    # Widest contour first (glow), then the crisp crimson stroke on top.
    contour = [
        (cx - 150, 150),   # left ear tip
        (cx - 176, 330),   # left cheek
        (cx - 140, 400),   # left jaw
        (cx - 64, 452),    # chin
        (cx, 470),         # muzzle point
        (cx + 64, 452),
        (cx + 140, 400),
        (cx + 176, 330),
        (cx + 150, 150),   # right ear tip
        (cx + 96, 236),    # right inner ear base
        (cx + 44, 300),    # forehead
        (cx - 44, 300),
        (cx - 96, 236),
    ]
    for width, color, alpha in ((30, CRIMSON_DIM, 0.16), (14, CRIMSON, 0.92), (5, (255, 120, 140), 0.5)):
        stroke(px, contour, color, width, alpha, closed=True)
    # Inner ears.
    for width, color, alpha in ((10, CRIMSON_DIM, 0.5), (4, CRIMSON, 0.75)):
        stroke(px, [(cx - 150, 150), (cx - 120, 262)], color, width, alpha)
        stroke(px, [(cx + 150, 150), (cx + 120, 262)], color, width, alpha)
    # Ice eyes inside crimson sockets, ember muzzle between them.
    for ex in (cx - 72, cx + 72):
        fill_circle(px, ex, 336, 26, CRIMSON_DIM, 0.55)
        fill_circle(px, ex, 336, 17, ICE, 0.95)
        fill_circle(px, ex, 336, 7, (255, 255, 255), 0.9)
    stroke(px, [(cx, 372), (cx - 18, 414), (cx + 18, 414)], EMBER, 5, 0.95, closed=True)
    # Nose bridge and brow ridge keep the head reading as a wolf, not a cat.
    stroke(px, [(cx, 306), (cx, 366)], CRIMSON, 4, 0.8)
    stroke(px, [(cx - 104, 296), (cx - 30, 322)], CRIMSON, 5, 0.85)
    stroke(px, [(cx + 104, 296), (cx + 30, 322)], CRIMSON, 5, 0.85)
    # Scan rule under the sigil.
    for x in range(cx - 220, cx + 220):
        blend(px, x, 520, CRIMSON, 0.35)
        blend(px, x, 521, CRIMSON_DIM, 0.2)


def draw_text(px, text, cx, top, scale, color, alpha=1.0, tracking=1):
    glyph_w = 5 * scale
    gap = tracking * scale
    total = len(text) * glyph_w + max(0, len(text) - 1) * gap
    x = cx - total // 2
    for ch in text:
        glyph = FONT.get(ch)
        if glyph is None:
            x += glyph_w + gap
            continue
        for gy, row in enumerate(glyph):
            for gx, bit in enumerate(row):
                if bit != "1":
                    continue
                for sy in range(scale):
                    for sx in range(scale):
                        blend(px, x + gx * scale + sx, top + gy * scale + sy, color, alpha)
        x += glyph_w + gap


def draw_frame(px):
    for x in range(W):
        for y in (0, 1, H - 2, H - 1):
            blend(px, x, y, CRIMSON, 0.18)
    for y in range(H):
        for x in (0, 1, W - 2, W - 1):
            blend(px, x, y, CRIMSON, 0.10)


def draw_scanlines(px):
    for y in range(0, H, 4):
        for x in range(W):
            i = (y * W + x) * 3
            px[i] = max(0, px[i] - 3)
            px[i + 1] = max(0, px[i + 1] - 3)
            px[i + 2] = max(0, px[i + 2] - 3)


def png_bytes(px):
    raw = bytearray()
    stride = W * 3
    for y in range(H):
        raw.append(0)
        raw.extend(px[y * stride:(y + 1) * stride])
    comp = zlib.compress(bytes(raw), 9)

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", comp) + chunk(b"IEND", b""))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "assets", "voidlink-wallpaper.png")
    px = make_canvas()
    draw_grid(px)
    draw_traces(px)
    draw_wolf(px)
    draw_text(px, "VOIDLINK", W // 2, 540, 8, TEXT)
    draw_text(px, "OPENHANDS SANDBOX UPLINK", W // 2, 612, 2, MUTED, tracking=2)
    draw_text(px, "TERMUX", W // 2 - 120, 660, 2, CRIMSON, alpha=0.85)
    draw_text(px, "V3.0.0", W // 2 + 120, 660, 2, MUTED)
    draw_frame(px)
    draw_scanlines(px)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as fh:
        fh.write(png_bytes(px))
    os.chmod(out, 0o644)
    print(f"wrote {out} ({W}x{H}, {os.path.getsize(out)} bytes)")


if __name__ == "__main__":
    main()
