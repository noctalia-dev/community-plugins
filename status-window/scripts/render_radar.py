#!/usr/bin/env python3
"""Render a razor-sharp glowing radar/spider stat chart PNG for Status Window.
Draws polygon geometry at 3x supersampling -> Lanczos downsample to exact 1:1 target
dimensions, then renders hinted TrueType labels directly at 1:1 pixels (zero GPU blur)."""

import argparse
import glob
import json
import math
import os
from PIL import Image, ImageDraw, ImageFilter, ImageFont


def hex_to_rgb(h: str, fallback=(0, 224, 255)):
    h = (h or "").strip().lstrip("#")
    if len(h) >= 6:
        try:
            return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))
        except ValueError:
            pass
    return fallback


def load_font(size: int, bold: bool = False):
    var_candidates = [
        "/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf",
        "/usr/share/fonts/google-noto-vf/NotoSansMono[wght].ttf",
    ]
    for path in var_candidates:
        if os.path.exists(path):
            try:
                f = ImageFont.truetype(path, size)
                try:
                    f.set_variation_by_name("Bold" if bold else "Regular")
                except Exception:
                    try:
                        f.set_variation_by_axes([700 if bold else 400, 100])
                    except Exception:
                        pass
                return f
            except OSError:
                continue

    static_candidates = (
        [
            "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/noto/NotoSans-Bold.ttf",
            "/usr/share/fonts/liberation-sans-fonts/LiberationSans-Bold.ttf",
        ]
        if bold
        else [
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
            "/usr/share/fonts/noto/NotoSans-Regular.ttf",
            "/usr/share/fonts/liberation-sans-fonts/LiberationSans-Regular.ttf",
        ]
    )
    for path in static_candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size)
            except OSError:
                continue

    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def polygon_points(cx, cy, radius, n, scale_fn=None):
    pts = []
    for i in range(n):
        angle = -math.pi / 2 + (2 * math.pi * i / n)
        r = radius * (scale_fn(i) if scale_fn else 1.0)
        pts.append((cx + r * math.cos(angle), cy + r * math.sin(angle)))
    return pts


def draw_dashed_polygon(draw, pts, color, width=3, dash=14, gap=10):
    n = len(pts)
    for i in range(n):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % n]
        dx, dy = x2 - x1, y2 - y1
        dist = math.hypot(dx, dy)
        if dist < 1:
            continue
        ux, uy = dx / dist, dy / dist
        pos = 0.0
        while pos < dist:
            end = min(dist, pos + dash)
            draw.line(
                [(x1 + ux * pos, y1 + uy * pos), (x1 + ux * end, y1 + uy * end)],
                fill=color,
                width=width,
            )
            pos += dash + gap


def render_radar(items, out_path, mode="manhwa_cyan", accent_hex="#00E0FF", web_hex="#56E8FF",
                 text_hex="#FFFFFF", muted_hex="#96DAF8", width=410, height=278):
    n = len(items)
    if n < 3:
        return

    # 3x supersample for silky anti-aliased polygon geometry -> exact Lanczos downsample to width x height
    SS = 3
    W, H = width * SS, height * SS
    cx, cy = W / 2.0, H / 2.0 + 4 * SS
    radius = 91 * SS

    accent = hex_to_rgb(accent_hex, (0, 224, 255))
    core = tuple(min(255, int(c + (255 - c) * 0.65)) for c in accent)
    text_rgb = hex_to_rgb(text_hex, (255, 255, 255))
    muted_rgb = hex_to_rgb(muted_hex, (150, 218, 248))
    web_rgb = hex_to_rgb(web_hex, accent) if mode != "noctalia" else text_rgb
    fill_alpha = 84 if mode == "noctalia" else 96

    eff_vals = []
    base_vals = []
    has_growth = False
    for it in items:
        v = float(it.get("value", 1))
        p = float(it.get("progress", 0)) / 30.0
        eff = max(0.0, v + p)
        bv = float(it.get("baseValue", v))
        bp = float(it.get("baseProgress", p * 30.0)) / 30.0
        base = max(0.0, bv + bp)
        eff_vals.append(eff)
        base_vals.append(base)
        if eff - base > 0.08:
            has_growth = True

    max_val = max(eff_vals + base_vals) if eff_vals else 1.0
    # Smooth log1p scaling anchored at base stat 1.0 so one high stat (e.g. SSS daily)
    # clearly leads without crushing lower axes into a microscopic center dot.
    log_denom = math.log1p(max(4.0, max(0.0, max_val - 1.0) * 1.25))

    def norm(v):
        ratio = min(1.0, math.log1p(max(0.0, v - 1.0)) / log_denom)
        return 0.22 + 0.76 * ratio

    geom = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    draw = ImageDraw.Draw(geom)

    # 1. Concentric 4-tier polygon web rings
    rings = [0.25, 0.50, 0.75, 1.0]
    for idx, rf in enumerate(rings):
        pts = polygon_points(cx, cy, radius * rf, n)
        is_outer = (idx == len(rings) - 1)
        alpha = 155 if is_outer else 76
        lw = 4 if is_outer else 3
        draw.polygon(pts, outline=(*web_rgb, alpha), width=lw)

    # 2. Radial axis spokes
    outer_pts = polygon_points(cx, cy, radius, n)
    for (vx, vy) in outer_pts:
        draw.line([(cx, cy), (vx, vy)], fill=(*web_rgb, 72), width=3)

    # 3. Optional subtle dashed weekly-baseline ghost polygon
    if has_growth:
        ghost_pts = polygon_points(cx, cy, radius, n, lambda i: norm(base_vals[i]))
        ghost_layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        gd = ImageDraw.Draw(ghost_layer)
        gd.polygon(ghost_pts, fill=(*text_rgb, 24))
        draw_dashed_polygon(gd, ghost_pts, (*text_rgb, 150), width=4, dash=14, gap=10)
        geom.alpha_composite(ghost_layer)

    # 4. Current glowing data polygon
    data_pts = polygon_points(cx, cy, radius, n, lambda i: norm(eff_vals[i]))

    poly_fill = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(poly_fill).polygon(data_pts, fill=(*accent, fill_alpha))
    geom.alpha_composite(poly_fill)

    glow_wide = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gwd = ImageDraw.Draw(glow_wide)
    gwd.polygon(data_pts, outline=(*accent, 235), width=15)
    for (dx, dy) in data_pts:
        gwd.ellipse([dx - 13, dy - 13, dx + 13, dy + 13], fill=(*accent, 240))
    glow_wide = glow_wide.filter(ImageFilter.GaussianBlur(14))
    geom.alpha_composite(glow_wide)

    glow_mid = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gmd = ImageDraw.Draw(glow_mid)
    gmd.polygon(data_pts, outline=(*accent, 255), width=7)
    for (dx, dy) in data_pts:
        gmd.ellipse([dx - 9, dy - 9, dx + 9, dy + 9], fill=(*accent, 255))
    glow_mid = glow_mid.filter(ImageFilter.GaussianBlur(4))
    geom.alpha_composite(glow_mid)

    core_layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    cd = ImageDraw.Draw(core_layer)
    cd.polygon(data_pts, outline=(*core, 255), width=5)
    for (dx, dy) in data_pts:
        cd.ellipse([dx - 7, dy - 7, dx + 7, dy + 7], fill=(*core, 255))
    geom.alpha_composite(core_layer)

    # Downsample crisp anti-aliased geometry to EXACT target 1:1 pixels BEFORE drawing text!
    final_img = geom.resize((width, height), Image.Resampling.LANCZOS)

    # 5. Render hinted TrueType labels directly at exact 1:1 pixels (razor sharp!)
    cx1, cy1 = width / 2.0, height / 2.0 + 4.0
    r1 = 91.0
    font_code = load_font(12 if n >= 7 else 13, bold=True)
    font_val = load_font(12 if n >= 7 else 13, bold=True)
    font_name = load_font(10 if n >= 7 else 11, bold=False)

    label_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    ld = ImageDraw.Draw(label_layer)

    for i, it in enumerate(items):
        angle = -math.pi / 2 + (2 * math.pi * i / n)
        ca, sa = math.cos(angle), math.sin(angle)
        pad_x = 38 if abs(ca) > 0.35 else 20
        pad_y = 22 if abs(sa) > 0.35 else 16
        lx = cx1 + (r1 + pad_x) * ca
        ly = cy1 + (r1 + pad_y) * sa

        code_txt = str(it.get("key", ""))
        val_txt = str(int(it.get("value", 1)))
        name_txt = str(it.get("name", ""))

        cb = ld.textbbox((0, 0), code_txt, font=font_code)
        vb = ld.textbbox((0, 0), val_txt, font=font_val)
        nb = ld.textbbox((0, 0), name_txt, font=font_name)
        cw = cb[2] - cb[0]
        vw = vb[2] - vb[0]
        nw = nb[2] - nb[0]
        gap = 5
        top_w = cw + gap + vw
        top_h = max(cb[3] - cb[1], vb[3] - vb[1])

        tx = round(max(8, min(width - top_w - 8, lx - top_w / 2)))
        ty = round(max(4, min(height - top_h - 16, ly - top_h / 2 - 5)))

        ld.text((tx + 1, ty + 1), code_txt, font=font_code, fill=(0, 8, 22, 160))
        ld.text((tx + cw + gap + 1, ty + 1), val_txt, font=font_val, fill=(0, 8, 22, 160))
        ld.text((tx, ty), code_txt, font=font_code, fill=(*accent, 255))
        ld.text((tx + cw + gap, ty), val_txt, font=font_val, fill=(*text_rgb, 255))

        nx = round(max(8, min(width - nw - 8, tx + (top_w - nw) / 2)))
        ny = ty + top_h + 3
        ld.text((nx, ny), name_txt, font=font_name, fill=(*muted_rgb, 240))

    final_img.alpha_composite(label_layer)

    out_dir = os.path.dirname(os.path.abspath(out_path))
    os.makedirs(out_dir, exist_ok=True)
    tmp_path = out_path + ".tmp.png"
    final_img.save(tmp_path)
    os.replace(tmp_path, out_path)

    for old in glob.glob(os.path.join(out_dir, "radar_*.png")):
        if os.path.abspath(old) != os.path.abspath(out_path):
            try:
                os.remove(old)
            except OSError:
                pass


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data", required=True, help="JSON list of {key, name, value, progress, baseValue, baseProgress}")
    p.add_argument("--out", required=True, help="Output PNG path")
    p.add_argument("--mode", default="manhwa_cyan")
    p.add_argument("--accent", default="#00E0FF")
    p.add_argument("--web", default="#56E8FF")
    p.add_argument("--text", default="#FFFFFF")
    p.add_argument("--muted", default="#96DAF8")
    p.add_argument("--width", type=int, default=410)
    p.add_argument("--height", type=int, default=278)
    args = p.parse_args()

    items = json.loads(args.data)
    render_radar(
        items,
        args.out,
        mode=args.mode,
        accent_hex=args.accent,
        web_hex=args.web,
        text_hex=args.text,
        muted_hex=args.muted,
        width=args.width,
        height=args.height,
    )


if __name__ == "__main__":
    main()
