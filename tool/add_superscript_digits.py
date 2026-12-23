"""Добавляет в шрифт бланков верхние индексы ⁰ ⁵ ⁶ ⁷ ⁸ ⁹.

ЗАЧЕМ. В Golos Text есть только ¹ ² ³ ⁴: единица «×10⁹/л» в общем анализе
крови печаталась квадратом вместо девятки. Знаки строятся из цифр того же
шрифта (уменьшены и подняты до высоты ¹ ² ³), поэтому выглядят родными.
Повторный запуск ничего не меняет.

    python tool/add_superscript_digits.py fonts/GolosText.ttf fonts/GolosText-Bold.ttf
"""

import copy
import sys

from fontTools.ttLib import TTFont
from fontTools.ttLib.tables import otTables
from fontTools.ttLib.tables._g_l_y_f import GlyphCoordinates
from fontTools.ttLib.tables.ttProgram import Program

SCALE, RAISE = 0.565, 385
DIGITS = {0x2070: "0", 0x2075: "5", 0x2076: "6", 0x2077: "7", 0x2078: "8", 0x2079: "9"}


def add(path):
    font = TTFont(path)
    font.ensureDecompiled()  # таблицы сверяют число знаков — читаем до добавления
    cmap, glyf, hmtx = font.getBestCmap(), font["glyf"], font["hmtx"]
    todo = {u: cmap[ord(d)] for u, d in DIGITS.items() if u not in cmap}
    if not todo:
        return print(path, "- знаки уже есть")
    order = list(font.getGlyphOrder())
    hvar = font["HVAR"].table if "HVAR" in font else None
    if hvar is not None and hvar.AdvWidthMap is None:
        # Без карты ширины берутся по номеру знака — новым их взять негде.
        hvar.AdvWidthMap = otTables.VarIdxMap()
        hvar.AdvWidthMap.mapping = {g: i for i, g in enumerate(order)}
    for code, src in todo.items():
        name = "uni%04X" % code
        glyph = copy.deepcopy(glyf[src])
        assert not glyph.isComposite(), src
        glyph.coordinates = GlyphCoordinates(
            [(round(x * SCALE), round(y * SCALE + RAISE)) for x, y in glyph.coordinates]
        )
        glyph.program = Program()
        glyph.program.fromBytecode(b"")
        glyf[name] = glyph
        glyph.recalcBounds(glyf)
        hmtx[name] = (round(hmtx[src][0] * SCALE), glyph.xMin)
        if "vmtx" in font:
            height, top = font["vmtx"][src]
            origin = top + glyf[src].yMax
            font["vmtx"][name] = (height, origin - glyph.yMax)
        if "gvar" in font:
            variations = copy.deepcopy(font["gvar"].variations.get(src, []))
            for v in variations:
                v.coordinates = [
                    None if c is None else (round(c[0] * SCALE), round(c[1] * SCALE))
                    for c in v.coordinates
                ]
            font["gvar"].variations[name] = variations
        if hvar is not None:
            hvar.AdvWidthMap.mapping[name] = hvar.AdvWidthMap.mapping[src]
        for table in font["cmap"].tables:
            if table.isUnicode():
                table.cmap[code] = name
    font.save(path)
    print(path, "- добавлено знаков:", len(todo))


for p in sys.argv[1:]:
    add(p)
