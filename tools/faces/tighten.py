"""Tighten the board face's vertical metrics.

Oswald ships an ascent-to-descent of 1.482 em against a cap height of 0.81 —
generous line spacing that is right for headlines and pathological in a 33-point
sliver, where it made the board face the *smallest* of the four in any stacked
look despite having the narrowest figures.

The pills draw capitals, figures and a handful of marks; nothing in that set
descends below the baseline to speak of and nothing rises above the cap. So the
line box is retuned to fit what is actually drawn, with headroom above the cap
rather than above an accent that never appears.
"""

import sys
from pathlib import Path

from fontTools.ttLib import TTFont

# Comfortably above the 0.81 cap height, and below the deepest mark drawn.
ASCENDER = 0.88
DESCENDER = -0.22


def tighten(path):
    font = TTFont(path)
    upem = font["head"].unitsPerEm
    ascender = round(ASCENDER * upem)
    descender = round(DESCENDER * upem)

    hhea = font["hhea"]
    hhea.ascender = ascender
    hhea.descender = descender
    hhea.lineGap = 0

    os2 = font["OS/2"]
    os2.sTypoAscender = ascender
    os2.sTypoDescender = descender
    os2.sTypoLineGap = 0
    # The win metrics clip rather than space, so they stay wide enough to cover
    # the real ink of every glyph in the subset.
    os2.usWinAscent = max(os2.usWinAscent, ascender)
    os2.usWinDescent = max(os2.usWinDescent, abs(descender))

    out = Path(path).with_suffix(".out.ttf")
    font.save(str(out))

    reread = TTFont(str(out))
    upem = reread["head"].unitsPerEm
    line = (reread["hhea"].ascender - reread["hhea"].descender) / upem
    cap = reread["OS/2"].sCapHeight / upem
    print(f"{out}: line height {line:.3f} em, cap height {cap:.3f} em")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <font.ttf>", file=sys.stderr)
        sys.exit(1)
    tighten(sys.argv[1])
