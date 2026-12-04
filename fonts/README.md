# Terminal fonts

`term_20_*.bin` are LVGL binary fonts (4 bpp, 20 px) made by `tools/build_fonts.py`
from **JetBrains Mono Nerd Font Mono** (Nerd Fonts v3), the face Ghostty uses by default:

- Text glyphs: JetBrains Mono, SIL Open Font License 1.1 (`OFL.txt`).
- Icons (regular face only): the Nerd Fonts icon sets, under their own licenses: Font Awesome Free (SIL OFL 1.1 / CC BY 4.0), Material Design Icons (Apache 2.0), Codicons (CC BY 4.0), Devicons, Octicons, Seti UI, Powerline Extra, Weather Icons and Font Logos (MIT or OFL). See https://github.com/ryanoasis/nerd-fonts/blob/master/license-audit.md.

Box drawing, block elements, Braille and the Powerline separators aren't in these files: the terminal draws them.

Fallbacks for characters JetBrains Mono doesn't have (same size and depth; the terminal centres wide characters in their two cells):

- `cjk_20_1.bin`, `cjk_20_2.bin`, `cjk_20_3.bin` (1.9 MB together, 10,367 glyphs; in three parts because LVGL addresses at most 1 MB of bitmaps per font): **Noto Sans CJK SC** 2.004, SIL Open Font License 1.1 (`OFL-NotoSansCJK.txt`). Kana, CJK punctuation, full-width forms, the 2,350 common Hangul syllables (KS X 1001) and the Han characters of GB 2312 level 1, JIS X 0208 level 1 and Big5 level 1. Han characters use the simplified-Chinese glyph forms.
- `emoji_20.bin` (306 KB, 1,406 glyphs): **Noto Emoji** 3.002 (monochrome), SIL Open Font License 1.1 (`OFL-NotoEmoji.txt`). LVGL fonts have one colour, so emoji take the text colour; sequences (ZWJ families, flags, skin tones) show their parts.

- `sym_20.bin` (~215 KB, 1,934 glyphs): the symbols the fonts above lack (arrows, math, technical, geometric shapes, dingbats; what TUIs like Claude Code draw with: ⎿ ✻ ✢ ⏵ ⧉ ◐ ★ ✦ ⬢), from **Noto Sans Symbols 2**, **Noto Sans Symbols** (Copyright 2022 The Noto Project Authors, https://github.com/notofonts/symbols) and **Noto Sans Math** (Copyright 2022 The Noto Project Authors, https://github.com/notofonts/math), all SIL Open Font License 1.1 (`OFL-NotoSymbols.txt`). Build: `--symbols NotoSansSymbols2-Regular.ttf NotoSansSymbols-Regular.ttf NotoSansMath-Regular.ttf` (after the other fonts: it takes only what they lack).

Rebuild: `uv run --with fonttools tools/build_fonts.py --only-fallbacks --cjk NotoSansCJKsc-Regular.otf --emoji 'NotoEmoji[wght].ttf'`.
