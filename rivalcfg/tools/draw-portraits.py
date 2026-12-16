"""Draw the plugin's symbolic mouse portraits. Build-time dependency: Pycairo."""

import math
from pathlib import Path

import cairo


OUTPUT = Path(__file__).resolve().parents[1] / "portraits"
# Width at the palm, offset of the nose, and the two shell tones.
STYLES = {
    "classic": (23, 0, "#777e8b", "#353b47"),
    "compact": (20, 0, "#9398a3", "#424550"),
    "rival": (24, -3, "#687382", "#303642"),
    "prime": (22, -5, "#727882", "#3b414c"),
    "aerox": (22, 0, "#777f8c", "#363c49"),
    "aerox-ghost": (22, 0, "#faf8f2", "#b7bdc9"),
    "aerox-magenta": (22, 0, "#ee85b4", "#aa4a78"),
    "aerox-violet": (22, 0, "#ac94db", "#736794"),
}


def rgb(hex_value):
    return tuple(int(hex_value[i:i + 2], 16) / 255 for i in (1, 3, 5))


def draw(name, palm, offset, top, bottom):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 128, 160)
    pen = cairo.Context(surface)
    pen.scale(2, 2)
    pen.translate(32, 0)
    pen.move_to(offset, 5)
    pen.curve_to(offset + 17, 5, palm - 1, 16, palm, 45)
    pen.curve_to(palm + 2, 62, 15, 74, 0, 75)
    pen.curve_to(-14, 76, -palm - 1, 65, -palm, 49)
    pen.curve_to(-palm + 2, 22, offset - 16, 5, offset, 5)
    pen.close_path()
    shell = cairo.LinearGradient(-15, 12, 18, 72)
    shell.add_color_stop_rgb(0, *rgb(top))
    shell.add_color_stop_rgb(1, *rgb(bottom))
    pen.set_source(shell)
    pen.fill_preserve()
    pen.set_source_rgba(0.12, 0.13, 0.16, 0.85)
    pen.set_line_width(1.2)
    pen.stroke()

    pen.set_source_rgba(0.07, 0.08, 0.10, 0.65)
    pen.move_to(offset, 5.5)
    pen.line_to(offset, 34)
    pen.stroke()
    pen.set_line_cap(cairo.LINE_CAP_ROUND)
    pen.set_line_width(5.5)
    pen.move_to(offset, 15)
    pen.line_to(offset, 23)
    pen.stroke()
    pen.set_source_rgba(1, 1, 1, 0.45)
    pen.set_line_width(0.8)
    for y in (16, 19, 22):
        pen.move_to(offset - 1.1, y)
        pen.line_to(offset + 1.1, y)
        pen.stroke()

    if name.startswith("aerox"):
        pen.set_source_rgba(0.09, 0.10, 0.12, 0.67)
        for row, count in enumerate((3, 4, 3)):
            for column in range(count):
                x = (column - (count - 1) / 2) * 6
                pen.arc(x, 44 + row * 6, 1.7, 0, math.tau)
                pen.fill()
    surface.write_to_png(str(OUTPUT / f"{name}.png"))


if __name__ == "__main__":
    OUTPUT.mkdir(exist_ok=True)
    for name, style in STYLES.items():
        draw(name, *style)
