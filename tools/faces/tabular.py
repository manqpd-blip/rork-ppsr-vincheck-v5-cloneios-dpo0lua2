"""Freeze the board face's figures to a single advance.

Oswald's digits range from 0.384 to 0.543 em. The notch measures text by
character count against one advance per face, so proportional figures would
make every card-number measurement an estimate. Widening each digit to the
widest one and re-centring its outline makes the figures genuinely tabular, so
the measurement is exact rather than conservative.
"""

import sys

from fontTools.ttLib import TTFont

DIGITS = "0123456789"


def make_tabular(path):
    font = TTFont(path)
    cmap = font.getBestCmap()
    hmtx = font["hmtx"]
    glyf = font["glyf"]

    names = [cmap[ord(d)] for d in DIGITS]
    target = max(hmtx[n][0] for n in names)

    for name in names:
        advance, lsb = hmtx[name]
        shift = (target - advance) // 2
        glyph = glyf[name]
        if glyph.numberOfContours > 0:
            coordinates, end_points, flags = glyph.getCoordinates(glyf)
            for index in range(len(coordinates)):
                x, y = coordinates[index]
                coordinates[index] = (x + shift, y)
            glyph.coordinates = coordinates
            glyph.recalcBounds(glyf)
        hmtx[name] = (target, lsb + shift)

    font.save(path)

    reread = TTFont(path)
    upem = reread["head"].unitsPerEm
    widths = {reread["hmtx"][cmap[ord(d)]][0] / upem for d in DIGITS}
    print(f"{path}: digit advances {sorted(widths)}")


if __name__ == "__main__":
    make_tabular(sys.argv[1])
