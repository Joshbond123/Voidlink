#!/usr/bin/env python3
"""Render real PTY output (captured live via pyte) to PNG using DejaVu Sans Mono.

Used only for visual verification evidence in docs/screenshots. Never feed screens
containing real secrets; callers capture before token entry or after hidden input.
"""
from __future__ import annotations

import codecs
import os
import re
import sys

try:
    import pyte
    from PIL import Image, ImageDraw, ImageFont
except ImportError as exc:  # pragma: no cover
    raise SystemExit(f"term_screenshot requires pyte and pillow: {exc}")

ANSI_16 = [
    (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0),
    (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
    (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0),
    (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255),
]
NAMED = {
    "black": 0, "red": 1, "green": 2, "brown": 3, "blue": 4,
    "magenta": 5, "cyan": 6, "white": 7, "default": 7, "brightblack": 8,
}


def xterm_256(idx: int) -> tuple[int, int, int]:
    if idx < 16:
        return ANSI_16[idx]
    if idx < 232:
        n = idx - 16
        r, g, b = n // 36, (n % 36) // 6, n % 6
        conv = lambda v: 0 if v == 0 else 55 + v * 40
        return (conv(r), conv(g), conv(b))
    gray = 8 + (idx - 232) * 10
    return (gray, gray, gray)


def resolve_color(spec, is_bg: bool, bold: bool = False) -> tuple[int, int, int]:
    if spec in (None, "default"):
        if is_bg:
            return (4, 4, 6)
        return (229, 229, 229) if not bold else (255, 255, 255)
    s = str(spec).lower()
    if s in NAMED:
        idx = NAMED[s]
        if bold and idx < 8 and not is_bg:
            idx += 8
        return ANSI_16[idx]
    if s.startswith("bright") and s[6:] in NAMED:
        return ANSI_16[NAMED[s[6:]] + 8]
    if len(s) == 6:
        try:
            return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
        except ValueError:
            pass
    if s.isdigit():
        return xterm_256(int(s))
    return (4, 4, 6) if is_bg else (229, 229, 229)


class XTermStream(pyte.Stream):
    """UTF-8 decoding stream that, like xterm/Termux, also honors ESC ( 0 / ESC ( B ACS.

    Stock pyte.Stream ignores G0 charset selection whenever use_utf8=True, which turns
    ncurses `dialog` box borders into raw 'q'/'x' letters.
    """

    _acs_re = re.compile(r"\x1b[()][0B]")

    def __init__(self, screen):
        super().__init__(screen)
        self._dec = codecs.getincrementaldecoder("utf-8")("replace")

    def feed(self, data: bytes):
        text = self._dec.decode(data)
        pos = 0
        for m in self._acs_re.finditer(text):
            super().feed(text[pos:m.start()])
            self.use_utf8 = False
            super().feed(m.group(0))
            self.use_utf8 = True
            pos = m.end()
        super().feed(text[pos:])


class TermCapture:
    """File-like sink for pexpect logfile_read that maintains a pyte screen."""

    def __init__(self, cols: int, rows: int):
        self.cols = cols
        self.rows = rows
        self.screen = pyte.Screen(cols, rows)
        self.stream = XTermStream(self.screen)
        self.raw = bytearray()
        self.clean = ""
        self.redraws = 0
        self._ansi_re = re.compile(r"\x1b(?:\[[0-9;?]*[A-Za-z]|\][^\x07]*(?:\x07|\x1b\\)|.)")

    def write(self, data):
        if isinstance(data, str):
            b = data.encode("utf-8", "replace")
        else:
            b = data
        self.raw.extend(b)
        self.redraws += b.count(b"\x1b[2J")
        self.clean += self._ansi_re.sub("", b.decode("utf-8", "replace"))
        self.stream.feed(b)
        return len(data)

    def flush(self):
        return None

    def plain_text(self) -> str:
        return "\n".join(self.screen.display)

    def save_png(self, path: str, font_size: int = 15) -> str:
        font_reg = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
        font_bold = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"
        f_reg = ImageFont.truetype(font_reg, font_size)
        f_bold = ImageFont.truetype(font_bold, font_size)
        cell_w = max(8, round(font_size * 0.61))
        cell_h = round(font_size * 1.28)
        pad = 14
        img_w = self.cols * cell_w + pad * 2
        img_h = self.rows * cell_h + pad * 2
        img = Image.new("RGB", (img_w, img_h), (0, 0, 0))
        draw = ImageDraw.Draw(img)

        for y in range(self.rows):
            line = self.screen.buffer[y]
            for x in range(self.cols):
                ch = line[x]
                data = ch.data or " "
                if ch.reverse:
                    bg = resolve_color(ch.fg, False, ch.bold)
                    fg = resolve_color(ch.bg, True)
                else:
                    bg = resolve_color(ch.bg, True)
                    fg = resolve_color(ch.fg, False, ch.bold)
                x0 = pad + x * cell_w
                y0 = pad + y * cell_h
                if bg != (0, 0, 0):
                    draw.rectangle([x0, y0, x0 + cell_w - 1, y0 + cell_h - 1], fill=bg)
                if data.strip():
                    font = f_bold if ch.bold else f_reg
                    # Slight vertical nudge keeps box-drawing glyphs continuous.
                    draw.text((x0, y0 - 1), data, font=font, fill=fg)

        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        img.save(path)
        return path


if __name__ == "__main__":
    # CLI: render raw captured ANSI file with given cols/rows to PNG
    raw_path, cols, rows, out_path = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    cap = TermCapture(cols, rows)
    with open(raw_path, "rb") as fh:
        cap.write(fh.read())
    print(cap.save_png(out_path))
