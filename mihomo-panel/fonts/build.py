#!/usr/bin/env python3
"""Build mihomo.ttf from mihomo.svg. Needs fontTools; not used at runtime."""

import re
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path

HERE = Path(__file__).resolve().parent
EM = 1000

outline = re.search(r'<path d="([^"]+)"', (HERE / "mihomo.svg").read_text()).group(1)
pen = TTGlyphPen(None)
parse_path(outline, TransformPen(Cu2QuPen(pen, max_err=1), (1, 0, 0, -1, 0, EM)))  # SVG is y-down

font = FontBuilder(EM, isTTF=True)
font.setupGlyphOrder([".notdef", "mihomo"])
font.setupCharacterMap({0xE001: "mihomo"})
font.setupGlyf({".notdef": TTGlyphPen(None).glyph(), "mihomo": pen.glyph()})
font.setupHorizontalMetrics({".notdef": (EM, 0), "mihomo": (EM, 0)})
font.setupHorizontalHeader(ascent=EM, descent=0)
font.setupNameTable({"familyName": "Mihomo Panel Logo", "styleName": "Regular", "psName": "MihomoPanelLogo-Regular"})
font.setupOS2(sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0)
font.setupPost()
font.save(HERE / "mihomo.ttf")
