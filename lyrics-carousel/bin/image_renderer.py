"""ImageRenderer class: draws the carousel as an image and sends it to kitty."""

from __future__ import annotations

import math
import os
import subprocess
import sys

# realpath: the module may be reached through a symbolic link and its
# siblings (graphics) live in the real directory.
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

from graphics import GraphicsRenderer, load_font, terminal_cells, text_width  # noqa: E402

try:
    from PIL import Image, ImageChops, ImageDraw
except ImportError:  # pragma: no cover
    Image = None

FALLBACK_FONT = "/usr/share/fonts/TTF/DejaVuSansMono.ttf"

# Frames per second of the image. At rest (karaoke and animated background)
# 30 are enough; while the carousel scrolls it goes up to 60, which is when
# the eye notices the stutter. The frame signature avoids resending it.
IMAGE_FPS = 30
MOTION_FPS = 60

# Marker shapes of the active line (`marker_style`). They are vectorial
# Pillow primitives, not font glyphs: `♪` does not exist in every typeface
# and the marker would silently disappear.
MARKER_STYLES = 6


def mmss(seconds):
    """Seconds -> mm:ss."""
    seconds = max(0, int(seconds or 0))
    return f"{seconds // 60:02d}:{seconds % 60:02d}"


def line_has_word_timing(line, text):
    """True if the line carries usable per-character/word timings.

    Mirrors the lyrics plugin's `lineHasWordTiming`: timings must be present,
    aligned 1:1 with the rendered text, monotonic and covering time. Without
    them the line falls back to line-mode (no progressive karaoke fill).
    """
    chars = getattr(line, "chars", None)
    if not isinstance(chars, list) or len(chars) < 2:
        return False
    if len(chars) < len(text or ""):
        return False
    prev = None
    for value in chars[: len(text or "")]:
        try:
            current = float(value)
        except (TypeError, ValueError):
            return False
        if prev is not None and current < prev:
            return False
        prev = current
    if prev is None:
        return False
    try:
        first = float(chars[0])
    except (TypeError, ValueError):
        return False
    return prev > first


class ImageRenderer:
    """Renders the carousel with Pillow and displays it with the kitty protocol.

    Advantages over text mode:
      * the active line is drawn at a different size (active_scale),
      * scrolling happens at the pixel level,
      * any typeface is supported, not just monospaced ones.
    """

    # How strongly the accent shows in the tone of what has not been sung
    # yet (the karaoke): 45% of the accent over the background.
    KARAOKE_PENDING = 0.45

    def __init__(self, app, geometry=None, sink=None):
        self.app = app
        # The kitty protocol is the default sink. The desktop widget passes
        # a pixel stream server (same `supported`/`present` shape) and a
        # fixed geometry: it has no terminal to ask for cells or pixels.
        self.gfx = sink if sink is not None else GraphicsRenderer()
        self.geometry = geometry
        self.fonts = {}
        self.font_files = {}
        self.last_signature = None
        self._measure_draw = None
        self._signature = None
        self.frames = 0
        self.sends = 0

    # -- typefaces ------------------------------------------------------

    def font_file(self, family: str) -> str:
        if family in self.font_files:
            return self.font_files[family]
        path = ""
        try:
            result = subprocess.run(
                ["fc-match", "-f", "%{file}", family],
                capture_output=True,
                text=True,
                timeout=3,
                check=False,
            )
            if result.returncode == 0:
                path = (result.stdout or "").strip().splitlines()[0:1]
                path = path[0] if path else ""
        except (OSError, subprocess.SubprocessError, IndexError):
            path = ""
        if not path or not os.path.isfile(path):
            path = FALLBACK_FONT
        self.font_files[family] = path
        return path

    def font(self, family: str, size: float):
        # The size is stored in quarter-pixels: the text grows continuously
        # (without 1 px steps) and the cache does not grow without bound,
        # because the range of possible sizes is small.
        key = (family, int(round(size * 4)))
        font = self.fonts.get(key)
        if font is None:
            font = load_font(self.font_file(family), key[1] / 4.0)
            self.fonts[key] = font
        return font

    def invalidate_fonts(self):
        """Clears the font cache (after a font_family/font_size change)."""
        self.fonts.clear()
        self.font_files.clear()

    def invalidate_frame(self):
        """Forces the next render to repaint even if the lyrics did not move."""
        self.last_signature = None

    # -- drawing utilities ---------------------------------------------

    @staticmethod
    def _mix(color, background, factor):
        return (
            int(background[0] + (color[0] - background[0]) * factor),
            int(background[1] + (color[1] - background[1]) * factor),
            int(background[2] + (color[2] - background[2]) * factor),
        )

    @staticmethod
    def _lerp(first, second, factor):
        """Interpolates from `first` (factor 0) to `second` (factor 1).

        `_mix` blends a color over the background and the factor says how
        strong the color is; here the factor is the progress of a
        transition, so the order of the colors is the order in which they
        are seen on screen.
        """
        factor = max(0.0, min(1.0, factor))
        return (
            int(first[0] + (second[0] - first[0]) * factor),
            int(first[1] + (second[1] - first[1]) * factor),
            int(first[2] + (second[2] - first[2]) * factor),
        )

    def _karaoke_pending(self, accent, background):
        """The dimmed tone of what has not been sung yet (the karaoke).

        This is the color used to draw the part of the main line that has
        not been sung yet. The line that is about to become the main one
        has to arrive at this tone, otherwise it darkens abruptly once it
        becomes the main line.
        """
        return self._mix(accent, background, self.KARAOKE_PENDING)

    def fit_text(self, text, max_width, size, family):
        """Trims the text so it fits in the available width."""
        font = self.font(family, size)
        if font is None:
            return text
        if text_width(self._measure_draw, text, font) <= max_width:
            return text
        cut = len(text)
        while cut > 1:
            cut -= 1
            candidate = text[:cut] + "…"
            if text_width(self._measure_draw, candidate, font) <= max_width:
                return candidate
        return "…"

    def _draw_centered(self, draw, text, center_y, size, color, family):
        font = self.font(family, size)
        if font is None:
            return 0.0
        width = text_width(draw, text, font)
        x = (draw.im.size[0] - width) / 2
        draw.text((x, center_y), text, font=font, fill=color, anchor="lm")
        return width

    @staticmethod
    def _image_from(draw):
        """The full image that `draw` is drawing on.

        ImageDraw does not keep the image: `draw.im` is the internal core
        (it is useful to know the size, but not to compose layers). The
        whole image is needed to crop and paste the sung portion, so the
        real one is looked up first.
        """
        for attribute in ("_image", "image", "im"):
            candidate_image = getattr(draw, attribute, None)
            if candidate_image is not None and hasattr(candidate_image, "crop"):
                return candidate_image
        return None

    def _draw_karaoke(
        self, draw, text, center_y, size, sung, unsung, amount, family, alpha=255
    ):
        """Fills the sung part of the line from left to right, pixel by pixel.

        `amount` is the number of sung characters, with decimals. The
        progress is interpolated inside the current glyph, so the fill
        does not jump from letter to letter but follows the real rhythm of
        the lyrics: a long syllable takes longer to fill, which is what
        made it look like it recognized the song speed.

        The brightness is the text's own: the sung part is filled with the
        accent color and what is missing goes in a dimmed tone. There is no
        blurred halo around it (it was a shadow that also cost 3.2 ms per
        frame and made the carousel drop below 60 fps).

        The edge of the fill fades out with an alpha ramp: the sung text
        blends into the missing one instead of cutting sharply, and the
        eye follows the light as it advances.

        `alpha` is the opacity of the line (derived from its distance to
        the center): without it, the outgoing line arrived opaque at the
        handover and turned translucent all at once when the drawing path
        changed.
        """
        font = self.font(family, size)
        if font is None:
            return
        base = self._image_from(draw)
        if base is None:
            return
        total = text_width(draw, text, font)
        x = (base.size[0] - total) / 2
        length = len(text)
        fill_color = unsung if alpha >= 255 else unsung + (max(0, int(alpha)),)
        draw.text((x, center_y), text, font=font, fill=fill_color, anchor="lm")
        if length <= 0:
            return
        amount = max(0.0, min(float(length), amount))
        if amount <= 0.0:
            return
        if amount >= length:
            sung_px = total
        else:
            steps = max(1, int(amount))
            sung_px = 0.0
            for index in range(steps):
                sung_px += text_width(draw, text[index], font)
            if steps < length:
                sung_px += (amount - steps) * text_width(draw, text[steps], font)
        if sung_px <= 0.0:
            return

        # The line's box: without a blurred halo the large margin is not
        # needed, just a few pixels so the glyph antialiasing is not cut
        # off.
        left, top, right, bottom = draw.textbbox(
            (x, center_y), text, font=font, anchor="lm"
        )
        pad = 4
        box = (
            max(0, int(left) - pad),
            max(0, int(top) - pad),
            min(base.size[0], int(math.ceil(right)) + pad),
            min(base.size[1], int(math.ceil(bottom)) + pad),
        )
        width = box[2] - box[0]
        height = box[3] - box[1]
        if width <= 0 or height <= 0:
            return

        # Sung edge, in pixels inside the line's box.
        limit = max(1, min(width, int(math.ceil(sung_px + x - box[0]))))

        def paint_layer(color):
            """The whole phrase on a layer cropped to the line."""
            layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
            ImageDraw.Draw(layer).text(
                (x - box[0], center_y - box[1]),
                text,
                font=font,
                fill=color,
                anchor="lm",
            )
            if alpha < 255:
                # The layer inherits the opacity of the line: otherwise the
                # outgoing line would arrive opaque at the handover and
                # turn translucent all at once when the drawing path
                # changed.
                factor = max(0.0, min(1.0, alpha / 255.0))
                layer.putalpha(
                    layer.getchannel("A").point(lambda value: int(value * factor))
                )
            return layer

        # The sung portion is cropped with crop (one extra pixel changes
        # nothing): this way the edge of the fill falls inside the current
        # glyph and the progress is continuous instead of jumping from word
        # to word.
        clip_box = (0, 0, limit, height)
        full_image = paint_layer(sung)
        sharp_image = full_image.crop(clip_box)

        # The brightness of the text: only the sung part, in its color,
        # without a blurred shadow around it. The halo was a shadow that
        # also cost 3.2 ms per frame (two GaussianBlur calls) and made it
        # drop below 60 fps.
        ramp = max(2, int(size * 0.5))

        # The edge of the fill is smoothed: an alpha ramp over the last
        # columns blends the sung text with the part that has not been
        # sung yet, instead of cutting the color sharply (a vertical
        # slice of light). The ramp falls off towards the limit: the sung
        # color fades as it reaches the edge. With the ramp reversed the
        # red lit up exactly at the end and cut off abruptly.
        if limit > 0:
            soft_mask = Image.new("L", (limit, height), 255)
            ramp_span = min(ramp, limit)
            ramp_values = [
                int(255 * (ramp_span - idx) / float(ramp_span)) for idx in range(ramp_span)
            ]
            ramp_column = Image.new("L", (ramp_span, 1))
            ramp_column.putdata(ramp_values)
            ramp_column = ramp_column.resize((ramp_span, height), Image.Resampling.NEAREST)
            soft_mask.paste(ramp_column, (limit - ramp_span, 0))
            sharp_image.putalpha(ImageChops.multiply(sharp_image.getchannel("A"), soft_mask))

        base.alpha_composite(sharp_image, (box[0], box[1]))

    def _draw_left(self, draw, text, x, y, size, color, family, anchor="lm"):
        font = self.font(family, size)
        if font is None:
            return
        draw.text((x, y), text, font=font, fill=color, anchor=anchor)

    def _draw_right(self, draw, text, right_x, y, size, color, family):
        font = self.font(family, size)
        if font is None:
            return
        width = text_width(draw, text, font)
        draw.text((right_x - width, y), text, font=font, fill=color, anchor="lm")

    def _draw_header(self, draw, xpix, top, size, family, background):
        """Draws the title/artist header and returns the new top of the lyrics.

        `header_pos` moves the two text lines as a block (0 left, 1 centered,
        2 right); the separator always spans the width of the window, so the
        header does not look lopsided when the text is not on the left.
        """
        app = self.app
        theme = app.theme
        try:
            position = int(app.cfg.get("header_pos", 0)) % 3
        except (TypeError, ValueError):
            position = 0
        margin = size * 1.6
        title = app.track.title or app.tr("nothing_playing")
        artist = app.track.artist or ""
        rows = [(title, top, size * 0.95, theme.bright)]
        if artist:
            rows.append(("— " + artist, top + size * 1.2, size * 0.8, theme.faint))
        for text, y, text_size, color in rows:
            if position == 1:
                self._draw_centered(draw, text, y, text_size, color, family)
            elif position == 2:
                self._draw_right(draw, text, xpix - margin, y, text_size, color, family)
            else:
                self._draw_left(draw, text, margin, y, text_size, color, family)
        rule_y = top + size * 2.0
        draw.rectangle(
            [margin, rule_y, xpix - margin, rule_y + max(1, size * 0.05)],
            fill=self._mix(theme.faint, background, 0.35),
        )
        return rule_y + size * 0.9

    # -- layout ---------------------------------------------------------

    def _layout(self, focus, center_y, size, scale):
        """Returns the positions (vertical center) of the lines around focus.

        In the "down" direction the upcoming lines enter from the top (as
        in text mode) and the past ones leave through the bottom; in "up"
        it is the other way around.
        """
        app = self.app
        above = app.cfg["visible_above"]
        below = app.cfg["visible_below"]
        down = app.cfg["direction"] == "down"
        small_h = size * 1.32
        big_h = size * scale * 1.32
        gap = size * 0.30 * max(1, app.cfg["spacing"])
        positions = {}
        positions[focus] = center_y

        if down:
            # Upcoming lines go above, lines already passed go below.
            cursor = center_y - big_h / 2 - gap - small_h / 2
            for index in range(focus + 1, focus + 1 + above):
                positions[index] = cursor
                cursor -= small_h + gap
            cursor = center_y + big_h / 2 + gap + small_h / 2
            for index in range(focus - 1, focus - 1 - below, -1):
                positions[index] = cursor
                cursor += small_h + gap
        else:
            cursor = center_y - big_h / 2 - gap - small_h / 2
            for index in range(focus - 1, focus - 1 - above, -1):
                positions[index] = cursor
                cursor -= small_h + gap
            cursor = center_y + big_h / 2 + gap + small_h / 2
            for index in range(focus + 1, focus + 1 + below):
                positions[index] = cursor
                cursor += small_h + gap
        return positions

    # -- main render ----------------------------------------------------

    def render(self):
        app = self.app
        if Image is None or not self.gfx.supported:
            return False
        if self.geometry is not None:
            cols, rows, xpix, ypix = self.geometry
        else:
            cols, rows, xpix, ypix = terminal_cells()
        if xpix <= 0 or ypix <= 0 or cols <= 0 or rows <= 0:
            return False

        cfg = app.cfg
        theme = app.theme
        accent = theme.accent_color(cfg)
        family = cfg["font_family"]
        size = float(cfg["font_size"])
        scale = float(cfg["active_scale"])
        position = app.position()
        duration = app.track.duration if app.track else 0.0

        self.frames += 1
        signature = self._frame_signature(accent) + (cols, rows, xpix, ypix)
        if signature == self.last_signature:
            return True
        self.last_signature = signature

        # NATIVE RENDER (full resolution): maximum quality.
        # Without the visualizer the draw is fast (~20ms). No downscale = perfect sharpness.
        image = Image.new("RGBA", (xpix, ypix), (0, 0, 0, 0))
        draw = ImageDraw.Draw(image)
        self._measure_draw = draw
        background = theme.background

        # -- header
        top = size * 1.9
        bottom = ypix - size * 1.9
        if cfg["header"]:
            top = self._draw_header(draw, xpix, top, size, family, background)

        # Reserve bottom space so hints and the time bar never overlap.
        hints_lines = []
        hints_height = 0.0
        if cfg["hints"]:
            hints_lines = self._hint_lines(draw, xpix, size, family)
            hints_height = len(hints_lines) * size * 0.95 + size * 0.45
        footer_y = None
        if cfg["footer"]:
            footer_y = ypix - hints_height - size * 1.15
            bottom = min(bottom, footer_y - size * 1.1)
        elif cfg["hints"]:
            bottom = min(bottom, ypix - hints_height - size * 0.7)

        # -- lyrics
        center_y = (top + bottom) / 2
        instrumental = self._instrumental_enabled(app, position)
        active_index, _, _ = app.scroll_state(position)
        if app.state == "lyrics" and app.lines:
            self._draw_lyrics(
                draw, center_y, size, scale, family, accent, position,
                top, bottom, hide_index=active_index if instrumental else None,
            )
            if instrumental:
                self._draw_instrumental(
                    draw, center_y, size * 1.1, family, accent,
                )
        elif app.state == "empty" and instrumental:
            self._draw_instrumental(draw, center_y, size * 1.1, family, accent)
        else:
            self._draw_state(draw, center_y, size, family)

        # -- footer
        if cfg["footer"]:
            self._draw_footer(
                draw, xpix, ypix, size, family, accent, position, duration, y=footer_y,
            )
        if cfg["hints"]:
            self._draw_hints(
                draw, size, family, xpix=xpix, ypix=ypix, lines=hints_lines,
            )

        self.sends += 1
        return self.gfx.present(image, cols, rows)

    def _frame_signature(self, accent):
        """Frame signature: if it does not change, the image is not sent again."""
        app = self.app
        cfg = app.cfg
        position = app.position()
        index, focus, progress = app.scroll_state(position)
        parts = [
            index, focus, round(progress * MOTION_FPS), app.state, app.track.title,
            app.track.artist, int(position) if cfg["footer"] else 0,
            accent, cfg["font_family"], cfg["font_size"], cfg["active_scale"],
            cfg["visible_above"], cfg["visible_below"], cfg["direction"],
            cfg["karaoke"], getattr(app, "karaoke_brain", True), cfg["marker"], cfg["header"], cfg["footer"],
            cfg["hints"], cfg["spacing"], cfg["ghost"],
            cfg.get("marker_style", 0), cfg.get("header_pos", 0),
            cfg.get("pin", False),
            cfg.get("instrumental_marks", True),
            cfg.get("instrumental_icon", 0),
            cfg.get("instrumental_custom", False),
            cfg.get("instrumental_text", ""),
            self._instrumental_enabled(app, position),
            round(position * MOTION_FPS),
            # A theme change can keep the accent and alter only the
            # background/foreground: without them the cached signature would
            # suppress the repaint.
            app.theme.background, app.theme.foreground,
        ]
        # The background moves even when the lyrics do not change: its
        # signature is part of the frame signature, otherwise the image
        # would stay frozen between lines.
        visualizer = getattr(app, "visualizer", None)
        if visualizer is not None:
            parts.append(visualizer.signature())
        return tuple(parts)

    def _instrumental_enabled(self, app, position):
        cfg = getattr(app, "cfg", {}) or {}
        if not cfg.get("instrumental_marks", True):
            return False
        # A track without any lyrics has no "last line" to keep: the notes
        # row is the honest placeholder. Loading and idle keep their text.
        if getattr(app, "state", "") == "empty":
            return True
        detector = getattr(app, "instrumental_gap", None)
        if detector is None:
            return False
        try:
            return bool(detector(position))
        except Exception:  # noqa: BLE001
            return False

    def _instrumental_custom_text(self, cfg):
        """Saved custom text that replaces the notes, or an empty string."""
        text = str(cfg.get("instrumental_text") or "").strip()
        if bool(cfg.get("instrumental_custom")) and text:
            return text
        return ""

    def _draw_instrumental(self, draw, center_y, size, family, accent):
        """Draws the notes row (or the saved custom text) of an instrumental.

        The notes are vectorial, like the marker: `♪` does not exist in every
        typeface, and with a font without it the row came out as empty boxes.
        The custom text is drawn with the lyrics typography, which is what the
        user asked for when they typed it.
        """
        cfg = self.app.cfg
        color = self._mix(self.app.theme.faint, accent, 0.45)
        custom = self._instrumental_custom_text(cfg)
        if custom:
            self._draw_centered(draw, custom, center_y, size, color, family)
            return
        try:
            variant = int(cfg.get("instrumental_icon", 0)) % 4
        except (TypeError, ValueError):
            variant = 0
        self._draw_notes_row(draw, center_y, size, variant, color)

    def _draw_notes_row(self, draw, center_y, size, variant, color):
        """Three notes (or dots) centered in the window."""
        center_x = draw.im.size[0] / 2.0
        if variant == 3:  # dots
            radius = max(1.0, size * 0.09)
            gap = size * 0.55
            for index in (-1, 0, 1):
                x = center_x + index * gap
                draw.ellipse(
                    [x - radius, center_y - radius, x + radius, center_y + radius],
                    fill=color,
                )
            return
        gap = size * (1.9 if variant else 1.5)
        for index in (-1, 0, 1):
            x = center_x + index * gap
            self._draw_note(
                draw, x, center_y, size, color,
                double=variant >= 1, beamed=variant >= 2,
            )

    def _draw_note(self, draw, x, center_y, size, color, double=False, beamed=False):
        """One note (single head, or two heads joined by a beam)."""
        thickness = max(1, int(round(size * 0.07)))
        head_w = size * 0.32
        head_h = size * 0.24
        stem_h = size * 0.72
        head_y = center_y + size * 0.18
        stem_top = center_y - stem_h / 2
        offsets = (-size * 0.26, size * 0.26) if double else (0.0,)
        for offset in offsets:
            head_x = x + offset
            draw.ellipse(
                [head_x - head_w / 2, head_y - head_h / 2,
                 head_x + head_w / 2, head_y + head_h / 2],
                fill=color,
            )
            stem_x = head_x + head_w / 2 - thickness / 2
            draw.line(
                [(stem_x, head_y), (stem_x, stem_top)],
                fill=color,
                width=thickness,
            )
        if not double:
            # Single note: the flag hangs from the top of the stem.
            stem_x = x + head_w / 2 - thickness / 2
            draw.line(
                [(stem_x, stem_top), (stem_x + size * 0.22, stem_top + size * 0.2)],
                fill=color,
                width=thickness,
            )
            return
        # Double note: a beam joins both stems (two beams when beamed).
        left_stem = x - size * 0.26 + head_w / 2 - thickness / 2
        right_stem = x + size * 0.26 + head_w / 2 - thickness / 2
        draw.line(
            [(left_stem, stem_top), (right_stem, stem_top)],
            fill=color,
            width=thickness,
        )
        if beamed:
            draw.line(
                [(left_stem, stem_top + size * 0.14),
                 (right_stem, stem_top + size * 0.14)],
                fill=color,
                width=thickness,
            )

    def _draw_lyrics(self, draw, center_y, size, scale, family, accent, position, area_top, area_bottom, hide_index=None):
        app = self.app
        theme = app.theme
        background = theme.background
        index, focus, progress = app.scroll_state(position)
        lines = app.lines
        karaoke_enabled = bool(app.karaoke and app.cfg.get("karaoke"))
        brain_on = bool(getattr(app, "karaoke_brain", True))

        pos_a = self._layout(index, center_y, size, scale)
        pos_b = self._layout(focus, center_y, size, scale)

        visible = set(pos_a) | set(pos_b)
        # Lines leaving (present in pos_a but not in pos_b)
        leaving = set(pos_a.keys()) - set(pos_b.keys())
        # Lines entering (present in pos_b but not in pos_a)
        entering = set(pos_b.keys()) - set(pos_a.keys())
        # Extra margin to avoid cutting text in the middle of painting: the
        # maximum line height (with scale) plus the gap.
        max_line_h = size * scale * 1.32
        gap = size * 0.30 * max(1, app.cfg["spacing"])
        margin = max_line_h + gap
        # Off-screen positions for smooth entering/leaving
        off_top = area_top - max_line_h - gap
        off_bottom = area_bottom + max_line_h + gap
        down = app.cfg["direction"] == "down"
        # Interpolated scale: the leaving line shrinks, the entering one grows.
        for line_index in sorted(visible):
            if line_index < 0 or line_index >= len(lines):
                continue
            if hide_index is not None and line_index == hide_index:
                continue
            line = lines[line_index]
            y_a = pos_a.get(line_index)
            y_b = pos_b.get(line_index)
            if y_a is None:
                # Line ENTERING: comes from off-screen
                if down:
                    y_a = off_top  # In "down", they come from ABOVE
                else:
                    y_a = off_bottom  # In "up", they come from BELOW
                y = y_a + (pos_b[line_index] - y_a) * progress
            elif y_b is None:
                # Line LEAVING: moves towards off-screen
                if down:
                    y_b = off_bottom  # In "down", they go BELOW
                else:
                    y_b = off_top  # In "up", they go ABOVE
                y = pos_a[line_index] + (y_b - pos_a[line_index]) * progress
            else:
                # Line in both: normal interpolation
                y = y_a + (y_b - y_a) * progress
            # Clip to the visible area: do not paint lines that fall outside.
            if y + margin < area_top or y - margin > area_bottom:
                continue

            if line_index == index:
                factor = 1.0 + (scale - 1.0) * (1.0 - progress)
                # The one that stops being the main line: it shrinks back to its normal size.
            elif line_index == focus:
                factor = 1.0 + (scale - 1.0) * progress
                # The one that is about to become the main line: it grows to the main size.
            else:
                factor = 1.0
            line_size = size * factor

            distance = abs(y - center_y)
            span = max(1.0, (area_bottom - area_top) * 0.5)
            fade = max(0.22, 1.0 - (distance / span) ** 1.0)
            # The lines at the edges (the ones entering and leaving the
            # frame) fade out. The two handover lines do not: if they lost
            # their alpha they would vanish abruptly at the start or end
            # of the transition.
            if line_index in entering and line_index != focus:
                fade *= progress
            elif line_index in leaving and line_index != index:
                fade *= 1.0 - progress
            # The alpha of the rest depends only on the distance to the
            # center: the entering line keeps the previous one and the
            # leaving line stays in place until it fills the slot of the
            # already sung ones.
            is_sung = line_index == index
            is_focus = line_index == focus

            text = self.fit_text(
                line.text, draw.im.size[0] - size * 6, size * factor, family
            )

            # Karaoke mode:
            # Brain on (intelligent): progressive per-char glow only for lines with
            # valid word timings, like the lyrics plugin. Lines without usable
            # timings fall back to line-mode (highlighted at once, no progressive
            # fill/glow sweep).
            # Brain off (classic/"boring" mode): progressive karaoke for all lines
            # when karaoke glow is enabled.
            has_word_timing = line_has_word_timing(line, text)
            line_karaoke = False
            if karaoke_enabled:
                if brain_on:
                    line_karaoke = has_word_timing
                else:
                    line_karaoke = True

            if is_sung:
                # The main line that stops being it: from the main color to
                # the color of the already sung lines.
                target = self._mix(theme.past, background, fade)
                color = self._lerp(accent, target, progress)
            elif is_focus:
                # The one about to become the main line: from the white it
                # already had to the main color.
                base_color = self._mix(theme.foreground, background, fade)
                color = self._lerp(base_color, accent, progress)
                if line_karaoke:
                    # With karaoke the main line is drawn in two tones: the
                    # sung part in the accent color and the missing part
                    # dimmed. The entering line has to arrive already at
                    # that dimmed tone: if it arrives at the accent, it
                    # darkens abruptly once it becomes the main line. That
                    # is why, on top of the color transition, there is
                    # another one for darkness: from the level the following
                    # lines have (without darkening) to the pending tone.
                    color = self._lerp(
                        color, self._karaoke_pending(accent, background), progress
                    )
            else:
                base = theme.foreground if line_index > index else theme.past
                color = self._mix(base, background, fade)
            # Apply the transition alpha to the color (RGBA)
            color = color + (int(fade * 255),)

            marker = app.cfg["marker"] and is_sung
            if marker:
                self._draw_marker(
                    draw, text, y, line_size, app.cfg.get("marker_style", 0),
                    family, accent,
                )

            # Progressive per-char karaoke for the active sung line.
            if is_sung and line_karaoke:
                end = line.start + (line.duration or 4.0)
                next_start = app.next_timed_start(line_index)
                if next_start is not None and next_start > line.start:
                    end = next_start if not line.duration else min(end, next_start)
                amount = app.karaoke_amount(line, text, position, end)
                sung_text = accent
                pending_text = self._karaoke_pending(accent, background)
                if progress > 0.0:
                    # The line that stops being the main one fades towards
                    # the color of the already sung ones: when it ends it
                    # looks the same as its neighbours, with no color jump.
                    target = self._mix(theme.past, background, fade)
                    sung_text = self._lerp(accent, target, progress)
                    pending_text = self._lerp(pending_text, target, progress)
                self._draw_karaoke(
                    draw,
                    text,
                    y,
                    line_size,
                    sung_text,
                    pending_text,
                    amount,
                    family,
                    int(fade * 255),
                )
            elif is_sung and karaoke_enabled and brain_on and not has_word_timing:
                # Line-mode (no usable word timings): highlight the whole active
                # line at once, with no progressive glow/fill sweep.
                solid = self._lerp(accent, self._mix(theme.past, background, fade), progress)
                solid = solid + (int(fade * 255),)
                self._draw_centered(draw, text, y, line_size, solid, family)
            else:
                self._draw_centered(draw, text, y, line_size, color, family)

    def _draw_marker(self, draw, text, center_y, size, style, family, color):
        """Draws the active-line marker with Pillow primitives.

        `marker_style` picks one of the six shapes. They are vectorial on
        purpose: a font glyph would look different with every typeface and
        `♪` is missing in many of them, so the marker would disappear
        without a word. The marker sits to the left of the line, glued to
        it, and keeps its size when the line grows.
        """
        font = self.font(family, size)
        if font is None:
            return
        try:
            index = int(style) % MARKER_STYLES
        except (TypeError, ValueError):
            index = 0
        width = text_width(draw, text, font)
        right = (draw.im.size[0] - width) / 2 - size * 0.35
        box_width = size * 0.42
        left = right - box_width
        height = size * 0.62
        top = center_y - height / 2
        bottom = center_y + height / 2
        thickness = max(1, int(round(size * 0.09)))
        if index == 0:  # chevron: two strokes, like the old ">"
            draw.line(
                [(left, top), (right, center_y), (left, bottom)],
                fill=color,
                width=thickness,
                joint="curve",
            )
        elif index == 1:  # bullet
            draw.ellipse([right - height, top, right, bottom], fill=color)
        elif index == 2:  # bar
            bar = max(2, int(round(size * 0.16)))
            draw.rectangle([right - bar, top, right, bottom], fill=color)
        elif index == 3:  # note: head, stem and flag
            head = height * 0.56
            head_left = left
            head_top = bottom - head
            draw.ellipse(
                [head_left, head_top, head_left + head, bottom], fill=color
            )
            stem_x = head_left + head * 0.82
            draw.line(
                [(stem_x, head_top + head * 0.2), (stem_x, top)],
                fill=color,
                width=thickness,
            )
            draw.line(
                [(stem_x, top), (stem_x + height * 0.3, top + height * 0.22)],
                fill=color,
                width=thickness,
            )
        elif index == 4:  # block: a half-filled slab
            draw.rectangle([left, top, left + box_width * 0.55, bottom], fill=color)
        else:  # arrow
            draw.line([(left, center_y), (right, center_y)], fill=color, width=thickness)
            head = height * 0.42
            draw.line(
                [(right - head, top + height * 0.12), (right, center_y)],
                fill=color,
                width=thickness,
            )
            draw.line(
                [(right - head, bottom - height * 0.12), (right, center_y)],
                fill=color,
                width=thickness,
            )

    def _draw_state(self, draw, center_y, size, family):
        app = self.app
        theme = app.theme
        if app.state == "loading":
            message = app.tr("searching_lyrics")
            detail = (app.track.title + " — " + app.track.artist).strip(" —")
        elif app.state == "empty":
            message = app.tr("no_lyrics_title")
            detail = app.tr("try_another_source")
        else:
            message = app.tr("nothing_playing")
            detail = app.tr("open_player")
        self._draw_centered(draw, message, center_y, size, theme.faint, family)
        self._draw_centered(draw, detail, center_y + size * 1.6, size * 0.9, theme.bright, family)

    def _draw_footer(self, draw, xpix, ypix, size, family, accent, position, duration, y=None):
        app = self.app
        theme = app.theme
        if y is None:
            y = ypix - size * 1.6
        left = mmss(position)
        right = mmss(duration) if duration > 0 else "--:--"
        ratio = max(0.0, min(1.0, position / duration)) if duration > 0 else 0.0
        margin = size * 1.6
        bar_x0 = margin + size * 3.2
        bar_x1 = xpix - margin - size * 3.2
        bar_width = max(10, bar_x1 - bar_x0)
        self._draw_left(draw, left, margin, y, size * 0.9, theme.faint, family)
        self._draw_right(draw, right, xpix - margin, y, size * 0.9, theme.faint, family)
        filled = int(bar_width * ratio)
        color = self._mix(theme.past, theme.background, 0.6)
        draw.rectangle([bar_x0, y - size * 0.18, bar_x1, y + size * 0.18], fill=color)
        if filled > 0:
            draw.rectangle(
                [bar_x0, y - size * 0.18, bar_x0 + filled, y + size * 0.18], fill=accent
            )

    def _wrap_hints(self, text, font, limit):
        """Splits the shortcut list into as many lines as it needs."""
        lines = []
        current = ""
        for word in text.split():
            candidate = word if current == "" else current + " " + word
            if current == "" or text_width(self._measure_draw, candidate, font) <= limit:
                current = candidate
            else:
                lines.append(current)
                current = word
        if current:
            lines.append(current)
        return lines

    def _hint_lines(self, draw, xpix, size, family):
        app = self.app
        candidates = app.texts.get("hints") or [""]
        self._measure_draw = draw
        limit = max(1.0, xpix - size * 3.2)
        font_size = size * 0.8
        font = self.font(family, font_size)
        text = candidates[0]
        if font is None:
            return [text]
        return self._wrap_hints(text, font, limit)

    def _draw_hints(self, draw, size, family, xpix=None, ypix=None, lines=None):
        app = self.app
        theme = app.theme
        if xpix is None or ypix is None:
            px, py = app.terminal_pixels()
            if xpix is None:
                xpix = px
            if ypix is None:
                ypix = py
        if lines is None:
            lines = self._hint_lines(draw, xpix, size, family)
        # The full list is wrapped instead of replaced by a shorter subset:
        # every shortcut stays visible, and every row is centered.
        font_size = size * 0.8
        color = self._mix(theme.faint, theme.background, 0.7)
        y = ypix - size * 0.5
        for row in reversed(lines):
            self._draw_centered(draw, row, y, font_size, color, family)
            y -= size * 0.95

