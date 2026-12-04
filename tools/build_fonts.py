#!/usr/bin/env python3
"""Build the SSH app's terminal fonts: LVGL binary fonts in fonts/.

JetBrains Mono Nerd Font Mono (Ghostty's default face plus the Nerd Font
icons). Box drawing, block elements, Braille and the Powerline separators are
drawn by the terminal itself, so they're left out. Only codepoints the font
actually has are passed to lv_font_conv (it refuses empty ranges).

Fallbacks for what JetBrains Mono lacks (the terminal centres them in their
two cells):
  cjk_<size>_N.bin  Noto Sans CJK SC (in parts under LVGL's 1 MB limit): kana, Hangul (the 2,350 KS X 1001
                    syllables), CJK punctuation and full-width forms, and the
                    Han characters of GB 2312 level 1, JIS X 0208 level 1 and
                    Big5 level 1 (simplified, Japanese and traditional text)
  emoji_<size>.bin  Noto Emoji (monochrome; LVGL fonts have no colour)

    uv run --with fonttools tools/build_fonts.py [--src DIR] [--size 20]
        [--cjk FILE.otf] [--emoji FILE.ttf]

Needs node (npx lv_font_conv). --src defaults to ~/Library/Fonts. The
fallbacks are built when their font files are given:
  https://github.com/notofonts/noto-cjk  Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf
  https://github.com/google/fonts        ofl/notoemoji/NotoEmoji[wght].ttf
"""
import argparse, os, subprocess, sys
from fontTools.ttLib import TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "fonts")

TEXT = [(0x20, 0x7E), (0xA0, 0x17F), (0x370, 0x3FF), (0x400, 0x4FF), (0x2000, 0x206F), (0x20A0, 0x20C0),
        (0x2100, 0x214F), (0x2190, 0x21FF), (0x2200, 0x22FF), (0x2300, 0x23FF), (0x2460, 0x24FF),
        (0x25A0, 0x25FF), (0x2600, 0x26FF), (0x2700, 0x27BF), (0x2B00, 0x2BFF), (0xFFFD, 0xFFFD)]
# Nerd Font icons (regular face only; the others fall back to it).
ICONS = [(0xE0A0, 0xE0AF), (0xE0B4, 0xE0D7), (0xE200, 0xE2A9), (0xE300, 0xE3E3), (0xE5FA, 0xE6B7),
         (0xE700, 0xE8EF), (0xEA60, 0xEC1E), (0xED00, 0xF2FF), (0xF300, 0xF381), (0xF400, 0xF533),
         (0xF0001, 0xF1AF0)]
SKIP = [(0x2500, 0x259F), (0x2800, 0x28FF), (0xE0B0, 0xE0B3)]

FACES = [("regular", "Regular", True), ("bold", "Bold", False), ("italic", "Italic", False),
         ("bold_italic", "BoldItalic", False)]


def runs(cps):
    out, start, prev = [], None, None
    for c in sorted(cps):
        if start is None:
            start = prev = c
        elif c == prev + 1:
            prev = c
        else:
            out.append((start, prev))
            start = prev = c
    if start is not None:
        out.append((start, prev))
    return ",".join(f"0x{a:X}" if a == b else f"0x{a:X}-0x{b:X}" for a, b in out)


def legacy_set(codec, lead, trail):
    """The characters a double-byte legacy encoding has in a lead-byte range."""
    out = set()
    for a in range(lead[0], lead[1] + 1):
        for b in range(trail[0], trail[1] + 1):
            try:
                ch = bytes([a, b]).decode(codec)
            except UnicodeDecodeError:
                continue
            if len(ch) == 1:
                out.add(ord(ch))
    return out


def cjk_set():
    want = set()
    for a, b in [(0x3000, 0x303F), (0x3040, 0x309F), (0x30A0, 0x30FF), (0x31F0, 0x31FF), (0xFF00, 0xFFEF),
                 (0x3130, 0x318F), (0x3200, 0x32FF)]:
        want.update(range(a, b + 1))
    want |= legacy_set("gb2312", (0xB0, 0xD7), (0xA1, 0xFE))       # GB 2312 level 1 Hanzi (3,755)
    want |= legacy_set("euc_jp", (0xB0, 0xCF), (0xA1, 0xFE))       # JIS X 0208 level 1 kanji (2,965)
    want |= legacy_set("big5", (0xA4, 0xC6), (0x40, 0xFE))         # Big5 level 1 (5,401)
    want |= legacy_set("euc_kr", (0xB0, 0xC8), (0xA1, 0xFE))       # KS X 1001 Hangul (2,350)
    return want


EMOJI = [(0x2190, 0x21FF), (0x2300, 0x23FF), (0x2460, 0x24FF), (0x25A0, 0x27BF), (0x2900, 0x297F),
         (0x2B00, 0x2BFF), (0x3030, 0x3030), (0x303D, 0x303D), (0x3297, 0x3299), (0x1F000, 0x1FAFF)]


# LVGL (without LV_FONT_FMT_TXT_LARGE, as tab5os builds it) addresses at most
# 1 MB of glyph bitmaps per font: bigger fallbacks are split into parts
# (name_<size>_1.bin, _2, ...) that the terminal chains.
MAX_FONT_BYTES = 960 * 1024


def build_fallback(ttf, size, name, want, bpp):
    cps = sorted(want & set(TTFont(ttf, fontNumber=0).getBestCmap().keys()))
    parts = 1
    while True:
        outs = []
        per = (len(cps) + parts - 1) // parts
        for i in range(parts):
            chunk = cps[i * per:(i + 1) * per]
            out = os.path.join(OUT, f"{name}_{size}.bin" if parts == 1 else f"{name}_{size}_{i + 1}.bin")
            cmd = ["npx", "-y", "lv_font_conv@1.5.3", "--size", str(size), "--bpp", str(bpp), "--format", "bin",
                   "--no-compress", "--font", ttf, "-r", runs(chunk), "-o", out]
            subprocess.run(cmd, check=True)
            outs.append((out, len(chunk)))
        if all(os.path.getsize(o) <= MAX_FONT_BYTES for o, _ in outs):
            break
        for o, _ in outs:
            os.remove(o)
        parts += 1
    for o, n in outs:
        print(f"{os.path.basename(o):28} {n:5} glyphs {os.path.getsize(o):8} bytes")


# Symbols the faces, CJK and emoji fonts lack, from Noto Sans Symbols 2,
# Noto Sans Symbols and Noto Sans Math (first font that has a glyph wins).
# TUIs draw with these: Claude Code's ⎿ ✻ ✢ ⏵ ⧉, spinners ◐ ◑, ★ ✦ ⬢ ...
SYMBOLS = [(0x2000, 0x206F), (0x2190, 0x21FF), (0x2200, 0x22FF), (0x2300, 0x23FF), (0x2460, 0x24FF),
           (0x25A0, 0x25FF), (0x2600, 0x26FF), (0x2700, 0x27BF), (0x27C0, 0x27FF), (0x2900, 0x2AFF),
           (0x2B00, 0x2BFF), (0x1F780, 0x1F8FF)]
DRAWN = [(0x2500, 0x259F), (0x2800, 0x28FF), (0xE0B0, 0xE0B3)]      # the terminal draws these
# Text-style forms wanted even where Noto Emoji has a glyph: its ⏺ ⏵ ⏸ are
# buttons in a rounded square (Claude Code's ⏺ bullet read as a box). The app
# puts sym_<size> ahead of emoji in the fallback chain.
PREFER = [(0x23E9, 0x23FA)]


def lv_cmap(path):
    """The code points an LVGL binary font (lv_font_conv --format bin) has."""
    import struct
    d = open(path, "rb").read()
    out, i = set(), 0
    while i + 8 <= len(d):
        size, tag = struct.unpack_from("<I4s", d, i)
        if tag == b"cmap":
            for k in range(struct.unpack_from("<I", d, i + 8)[0]):
                off, start, length, _, cnt, typ = struct.unpack_from("<IIHHHB", d, i + 12 + 16 * k)
                base = i + off
                if typ == 0:
                    out.update(start + j for j in range(length) if d[base + j])
                elif typ == 2:
                    out.update(range(start, start + length))
                else:
                    out.update(start + struct.unpack_from("<H", d, base + 2 * j)[0] for j in range(cnt))
        if size == 0:
            break
        i += size
    return out


def build_symbols(ttfs, size, bpp):
    have = set()
    for f in os.listdir(OUT):
        if f.endswith(".bin") and not f.startswith("sym_"):
            have |= lv_cmap(os.path.join(OUT, f))
    want = set()
    for a, b in SYMBOLS:
        want.update(range(a, b + 1))
    for a, b in DRAWN:
        want.difference_update(range(a, b + 1))
    prefer = set()
    for a, b in PREFER:
        prefer.update(range(a, b + 1))
    want -= have - prefer
    out = os.path.join(OUT, f"sym_{size}.bin")
    cmd = ["npx", "-y", "lv_font_conv@1.5.3", "--size", str(size), "--bpp", str(bpp), "--format", "bin",
           "--no-compress"]
    n = 0
    for ttf in ttfs:
        take = sorted(want & set(TTFont(ttf).getBestCmap().keys()))
        want.difference_update(take)
        if take:
            cmd += ["--font", ttf, "-r", runs(take)]
            n += len(take)
    subprocess.run(cmd + ["-o", out], check=True)
    print(f"{os.path.basename(out):28} {n:5} glyphs {os.path.getsize(out):8} bytes")


def build(src, size, face, style, icons):
    ttf = os.path.join(src, f"JetBrainsMonoNerdFontMono-{style}.ttf")
    cmap = set(TTFont(ttf).getBestCmap().keys())
    want = set()
    for a, b in TEXT + (ICONS if icons else []):
        want.update(range(a, b + 1))
    for a, b in SKIP:
        want.difference_update(range(a, b + 1))
    cps = want & cmap
    out = os.path.join(OUT, f"term_{size}_{face}.bin")
    cmd = ["npx", "-y", "lv_font_conv@1.5.3", "--size", str(size), "--bpp", "4", "--format", "bin",
           "--no-compress", "--font", ttf, "-r", runs(cps), "-o", out]
    subprocess.run(cmd, check=True)
    print(f"{os.path.basename(out):28} {len(cps):5} glyphs {os.path.getsize(out):8} bytes")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.expanduser("~/Library/Fonts"))
    ap.add_argument("--size", type=int, default=20)
    ap.add_argument("--cjk", help="NotoSansCJKsc-Regular.otf: build fonts/cjk_<size>.bin")
    ap.add_argument("--emoji", help="NotoEmoji[wght].ttf: build fonts/emoji_<size>.bin")
    ap.add_argument("--symbols", nargs="+", metavar="TTF",
                    help="NotoSansSymbols2-Regular.ttf NotoSansSymbols-Regular.ttf NotoSansMath-Regular.ttf: "
                         "build fonts/sym_<size>.bin (after the other fonts)")
    ap.add_argument("--only-fallbacks", action="store_true")
    ap.add_argument("--bpp", type=int, default=4, help="bits per pixel for the fallbacks")
    a = ap.parse_args()
    os.makedirs(OUT, exist_ok=True)
    if not a.only_fallbacks:
        for face, style, icons in FACES:
            build(a.src, a.size, face, style, icons)
    if a.cjk:
        build_fallback(a.cjk, a.size, "cjk", cjk_set(), a.bpp)
    if a.emoji:
        want = set()
        for lo, hi in EMOJI:
            want.update(range(lo, hi + 1))
        build_fallback(a.emoji, a.size, "emoji", want, a.bpp)
    if a.symbols:
        build_symbols(a.symbols, a.size, a.bpp)
