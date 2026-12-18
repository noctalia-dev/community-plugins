#!/usr/bin/env python3
"""Generate per-app tile color JSON for dux-icons (Edge Match, App Tonal, Ring).

Reads app icon sources from `dux-icons --dump-sources`, detects backing plates
and brand colors with a persistent mtime/size cache, and writes a JSON file
compatible with `dux-icons --tiles FILE`.
"""

from __future__ import annotations

import argparse
import colorsys
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import Any

try:
    from PIL import Image
except ImportError:
    Image = None  # type: ignore[assignment]

CACHE_VERSION = 4
SAMPLE_DIM = 96
SPREAD_BUCKETS = 9
ALPHA_OPAQUE = 250
ALPHA_SHAPE = 128
MIN_SEED_SAT = 0.14
HARMONIZE_MAX_DEG = 15.0
MIN_CONTRAST = 3.0
OWN_APP_PREFIX = "dev.duxlabs."
RASTER_EXTS = {".png", ".jpg", ".jpeg", ".webp"}
SVG_EXTS = {".svg", ".svgz"}


def parse_hex(value: str, fallback: tuple[int, int, int] = (158, 202, 255)) -> tuple[int, int, int]:
    s = (value or "").strip().lstrip("#")
    if len(s) == 6:
        try:
            return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
        except ValueError:
            pass
    return fallback


def to_hex(rgb: tuple[int, int, int]) -> str:
    r, g, b = (max(0, min(255, int(round(c)))) for c in rgb)
    return f"#{r:02x}{g:02x}{b:02x}"


def srgb_channel_to_linear(c: float) -> float:
    x = c / 255.0
    return x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb: tuple[int, int, int]) -> float:
    r, g, b = rgb
    return (
        0.2126 * srgb_channel_to_linear(r)
        + 0.7152 * srgb_channel_to_linear(g)
        + 0.0722 * srgb_channel_to_linear(b)
    )


def contrast_ratio(rgb1: tuple[int, int, int], rgb2: tuple[int, int, int]) -> float:
    l1 = relative_luminance(rgb1)
    l2 = relative_luminance(rgb2)
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def rgb_to_hsl_deg(rgb: tuple[int, int, int]) -> tuple[float, float, float]:
    h, l, s = colorsys.rgb_to_hls(rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0)
    return (h * 360.0, s, l)


def hsl_deg_to_rgb(h_deg: float, s: float, l: float) -> tuple[int, int, int]:
    r, g, b = colorsys.hls_to_rgb((h_deg % 360.0) / 360.0, max(0.0, min(1.0, l)), max(0.0, min(1.0, s)))
    return (int(round(r * 255)), int(round(g * 255)), int(round(b * 255)))


def rgb_to_tone(rgb: tuple[int, int, int]) -> float:
    # CIE L* (0-100) matches Material tone closely for contrast and lightness math.
    y = relative_luminance(rgb)
    if y <= 0.008856:
        return y * 903.3
    return 116.0 * (y ** (1.0 / 3.0)) - 16.0


def tone_to_y(tone: float) -> float:
    t = max(0.0, min(100.0, tone))
    if t <= 8.0:
        return t / 903.3
    return ((t + 16.0) / 116.0) ** 3


def contrast_of_tones(t1: float, t2: float) -> float:
    y1, y2 = tone_to_y(t1), tone_to_y(t2)
    hi, lo = max(y1, y2), min(y1, y2)
    return (hi + 0.05) / (lo + 0.05)


def rgb_at_tone(h_deg: float, sat: float, target_tone: float) -> tuple[int, int, int]:
    # Binary search HSL lightness so the output lands on the requested CIE L* tone.
    lo, hi = 0.0, 1.0
    best = hsl_deg_to_rgb(h_deg, sat, 0.5)
    for _ in range(14):
        mid = (lo + hi) * 0.5
        cand = hsl_deg_to_rgb(h_deg, sat, mid)
        t = rgb_to_tone(cand)
        best = cand
        if t < target_tone:
            lo = mid
        else:
            hi = mid
    return best


def harmonize_hue(hue_deg: float, key_deg: float) -> float:
    diff = ((key_deg - hue_deg + 540.0) % 360.0) - 180.0
    step = min(abs(diff) * 0.5, HARMONIZE_MAX_DEG)
    direction = 1.0 if diff >= 0 else -1.0
    return (hue_deg + step * direction) % 360.0


def guard_toward(tone: float, against: float, direction: float) -> float:
    t = tone
    while contrast_of_tones(t, against) < MIN_CONTRAST:
        if direction < 0:
            if t <= 10.0:
                break
            t = max(t - 2.0, 10.0)
        else:
            if t >= 96.0:
                break
            t = min(t + 2.0, 96.0)
    return t


def guard_tone(tone: float, against: float, dark: bool) -> float:
    direction = -1.0 if (against > tone or (against == tone and dark)) else 1.0
    return guard_toward(tone, against, direction)


def guard_either(tone: float, against: float, dark: bool) -> float:
    first = guard_tone(tone, against, dark)
    if contrast_of_tones(first, against) >= MIN_CONTRAST:
        return first
    other_dir = -1.0 if first > against else 1.0
    second = guard_toward(tone, against, other_dir)
    if contrast_of_tones(second, against) > contrast_of_tones(first, against):
        return second
    return first


def tile_entry_from_rgb(tile_rgb: tuple[int, int, int]) -> dict[str, Any]:
    h, s, _ = rgb_to_hsl_deg(tile_rgb)
    tone = rgb_to_tone(tile_rgb)
    glyph_tone = 20.0 if tone >= 60.0 else 90.0
    glyph_rgb = rgb_at_tone(h, min(s, 0.20), glyph_tone)
    back_rgb = rgb_at_tone(h, s, max(tone - 12.0, 6.0))
    return {
        "tile": to_hex(tile_rgb),
        "glyph": to_hex(glyph_rgb),
        "back": to_hex(back_rgb),
    }


def color_distance(a: tuple[int, int, int], b: tuple[int, int, int]) -> float:
    return math.sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def rounded_outline(radius: float):
    def fn(phi: float) -> float:
        c, s = math.cos(phi), math.sin(phi)
        if c == 0:
            return 1.0
        if s / c <= 1.0 - radius:
            return 1.0 / c
        k = 1.0 - radius
        b = k * (c + s)
        disc = max(0.0, b * b - 2.0 * k * k + radius * radius)
        return b + math.sqrt(disc)
    return fn


TILE_OUTLINES = {
    "circle": lambda _phi: 1.0,
    "squircle": lambda phi: (math.cos(phi) ** 4 + math.sin(phi) ** 4) ** -0.25,
    "rounded": rounded_outline(14.0 / 32.0),
    "square": lambda phi: 1.0 / math.cos(phi) if math.cos(phi) > 1e-6 else 1.0,
}


def fit_reach(reach: float, spread: list[float], shape: str) -> float:
    outline = TILE_OUTLINES.get(shape)
    if outline is None or not spread:
        return reach
    best = 0.0
    count = len(spread)
    for idx, val in enumerate(spread):
        phi = (idx / count) * (math.pi / 4.0)
        best = max(best, val / outline(phi))
    return best


def rasterize_icon(path: str, rsvg_bin: str | None, tmp_dir: str) -> Any:
    if Image is None:
        return None
    ext = Path(path).suffix.lower()
    if ext in RASTER_EXTS:
        try:
            with Image.open(path) as img:
                rgba = img.convert("RGBA")
                rgba.thumbnail((SAMPLE_DIM, SAMPLE_DIM), Image.Resampling.BILINEAR)
                return rgba
        except Exception:
            return None

    if ext in SVG_EXTS and rsvg_bin:
        out_png = os.path.join(tmp_dir, f"ic_{abs(hash(path))}.png")
        try:
            res = subprocess.run(
                [rsvg_bin, "-w", str(SAMPLE_DIM), "-h", str(SAMPLE_DIM), path, "-o", out_png],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=8,
                check=False,
            )
            if res.returncode != 0 or not os.path.exists(out_png):
                return None
            with Image.open(out_png) as img:
                return img.convert("RGBA")
        except Exception:
            return None
        finally:
            try:
                if os.path.exists(out_png):
                    os.remove(out_png)
            except OSError:
                pass
    return None


def solve_3x3(mat: list[list[float]], rhs: list[float]) -> tuple[float, float, float] | None:
    # Gaussian elimination with partial pivoting for 3x3 normal equations.
    a = [row[:] + [rhs[i]] for i, row in enumerate(mat)]
    for col in range(3):
        pivot = max(range(col, 3), key=lambda r: abs(a[r][col]))
        if abs(a[pivot][col]) < 1e-9:
            return None
        a[col], a[pivot] = a[pivot], a[col]
        div = a[col][col]
        for j in range(col, 4):
            a[col][j] /= div
        for r in range(3):
            if r != col:
                factor = a[r][col]
                for j in range(col, 4):
                    a[r][j] -= factor * a[col][j]
    return (a[0][3], a[1][3], a[2][3])


def fit_color_plane(samples: list[tuple[float, float, int, int, int]]) -> tuple[tuple[float, float, float], tuple[float, float, float], tuple[float, float, float]] | None:
    if len(samples) < 6:
        return None
    n = float(len(samples))
    sx = sum(p[0] for p in samples)
    sy = sum(p[1] for p in samples)
    sxx = sum(p[0] * p[0] for p in samples)
    sxy = sum(p[0] * p[1] for p in samples)
    syy = sum(p[1] * p[1] for p in samples)
    # Tiny ridge regularization keeps degenerate/collinear bands well-conditioned.
    mat = [
        [n + 1e-4, sx, sy],
        [sx, sxx + 1e-3, sxy],
        [sy, sxy, syy + 1e-3],
    ]
    planes = []
    for ch in (2, 3, 4):
        rhs = [
            sum(p[ch] for p in samples),
            sum(p[0] * p[ch] for p in samples),
            sum(p[1] * p[ch] for p in samples),
        ]
        sol = solve_3x3(mat, rhs)
        if sol is None:
            return None
        planes.append(sol)
    return (planes[0], planes[1], planes[2])


def plane_inliers(
    samples: list[tuple[float, float, int, int, int]],
    planes: tuple[tuple[float, float, float], tuple[float, float, float], tuple[float, float, float]],
    max_dist: float,
) -> list[tuple[float, float, int, int, int]]:
    pr, pg, pb = planes
    out = []
    limit_sq = max_dist * max_dist
    for p in samples:
        x, y, r, g, b = p
        er = r - (pr[0] + pr[1] * x + pr[2] * y)
        eg = g - (pg[0] + pg[1] * x + pg[2] * y)
        eb = b - (pb[0] + pb[1] * x + pb[2] * y)
        if er * er + eg * eg + eb * eb <= limit_sq:
            out.append(p)
    return out


def detect_rim_plate(rim_samples: list[tuple[float, float, int, int, int]]) -> str:
    if len(rim_samples) < 20:
        return ""
    # Seed iterative linear-plane fits from the 3 largest coarse color buckets on the rim.
    bins: dict[tuple[int, int, int], list[tuple[float, float, int, int, int]]] = {}
    for s in rim_samples:
        key = (s[2] >> 4, s[3] >> 4, s[4] >> 4)
        bins.setdefault(key, []).append(s)
    seeds = sorted(bins.values(), key=len, reverse=True)[:3]

    best_inliers: list[tuple[float, float, int, int, int]] = []
    for bucket in seeds:
        avg_r = sum(p[2] for p in bucket) / len(bucket)
        avg_g = sum(p[3] for p in bucket) / len(bucket)
        avg_b = sum(p[4] for p in bucket) / len(bucket)
        planes = ((avg_r, 0.0, 0.0), (avg_g, 0.0, 0.0), (avg_b, 0.0, 0.0))
        members = plane_inliers(rim_samples, planes, 50.0)
        for _ in range(4):
            fitted = fit_color_plane(members)
            if fitted is None:
                break
            next_members = plane_inliers(rim_samples, fitted, 42.0)
            if len(next_members) == len(members):
                break
            members = next_members
        if len(members) > len(best_inliers):
            best_inliers = members

    if len(best_inliers) / float(len(rim_samples)) < 0.62:
        return ""

    # Pick the median-luminance rim pixel so gradients resolve to their natural midpoint.
    best_inliers.sort(key=lambda p: relative_luminance((p[2], p[3], p[4])))
    mid = best_inliers[len(best_inliers) // 2]
    return to_hex((mid[2], mid[3], mid[4]))


def analyze_image(img: Any, color_source: str) -> dict[str, Any]:
    w, h = img.size
    if w < 4 or h < 4:
        return {"seed": "", "plate": "", "reach": 0.0, "spread": []}

    pixels = list(img.get_flattened_data() if hasattr(img, "get_flattened_data") else img.getdata())

    # 1. Measure opaque silhouette bounds (ALPHA_OPAQUE ignores translucent drop shadows).
    min_x, min_y, max_x, max_y = w, h, -1, -1
    opaque_count = 0
    for y in range(h):
        row_off = y * w
        for x in range(w):
            if pixels[row_off + x][3] >= ALPHA_OPAQUE:
                opaque_count += 1
                if x < min_x:
                    min_x = x
                if y < min_y:
                    min_y = y
                if x > max_x:
                    max_x = x
                if y > max_y:
                    max_y = y

    # Fall back to ALPHA_SHAPE for icons with thin/antialiased strokes and no fully opaque body.
    alpha_thresh = ALPHA_OPAQUE
    if max_x < min_x or opaque_count < 16:
        alpha_thresh = ALPHA_SHAPE
        min_x, min_y, max_x, max_y = w, h, -1, -1
        opaque_count = 0
        for y in range(h):
            row_off = y * w
            for x in range(w):
                if pixels[row_off + x][3] >= ALPHA_SHAPE:
                    opaque_count += 1
                    if x < min_x:
                        min_x = x
                    if y < min_y:
                        min_y = y
                    if x > max_x:
                        max_x = x
                    if y > max_y:
                        max_y = y

    if max_x < min_x or opaque_count < 16:
        return {"seed": "", "plate": "", "reach": 0.0, "spread": []}

    cx = (w - 1) * 0.5
    cy = (h - 1) * 0.5
    half = max(w, h) * 0.5
    reach = 0.0
    spread = [0.0] * SPREAD_BUCKETS

    for y in range(min_y, max_y + 1):
        row_off = y * w
        dy = abs(y - cy)
        for x in range(min_x, max_x + 1):
            if pixels[row_off + x][3] >= alpha_thresh:
                dx = abs(x - cx)
                dist = math.hypot(dx, dy) / half
                if dist > reach:
                    reach = dist
                # Map angle folded into [0, pi/4] across SPREAD_BUCKETS slices.
                major, minor = (dx, dy) if dx >= dy else (dy, dx)
                if major > 1e-6:
                    phi = math.atan2(minor, major)
                    bucket = min(SPREAD_BUCKETS - 1, int(phi / (math.pi / 4.0) * SPREAD_BUCKETS))
                    if dist > spread[bucket]:
                        spread[bucket] = dist

    # 2. Measure outer-band fill (square or circle) so logos with transparent interior cutouts still qualify.
    bw = max_x - min_x + 1
    bh = max_y - min_y + 1
    aspect = min(bw, bh) / max(bw, bh)
    bcx = (min_x + max_x) * 0.5
    bcy = (min_y + max_y) * 0.5
    rx = max(1.0, (bw - 1) * 0.5)
    ry = max(1.0, (bh - 1) * 0.5)
    sq_tot = sq_op = rd_tot = rd_op = 0
    for y in range(min_y, max_y + 1):
        row_off = y * w
        ey = abs(y - bcy) / ry
        for x in range(min_x, max_x + 1):
            ex = abs(x - bcx) / rx
            op = 1 if pixels[row_off + x][3] >= ALPHA_OPAQUE else 0
            outer_sq = max(ex, ey)
            if 0.84 <= outer_sq <= 1.0:
                sq_tot += 1
                sq_op += op
            outer_rd = math.hypot(ex, ey)
            if 0.80 <= outer_rd <= 1.0:
                rd_tot += 1
                rd_op += op
    band_fill = max(
        (sq_op / float(sq_tot)) if sq_tot else 0.0,
        (rd_op / float(rd_tot)) if rd_tot else 0.0,
    )

    rim_samples: list[tuple[float, float, int, int, int]] = []
    # Sample slightly inside the opaque boundary to skip antialias fringes and outer drop shadows.
    for y in range(min_y, max_y + 1):
        row_off = y * w
        first_x = -1
        last_x = -1
        for x in range(min_x, max_x + 1):
            if pixels[row_off + x][3] >= ALPHA_OPAQUE:
                if first_x < 0:
                    first_x = x
                last_x = x
        if first_x < 0:
            continue
        ny = (y - cy) / half
        if y <= min_y + 4 or y >= max_y - 4:
            for x in range(first_x + 2, last_x - 1):
                r, g, b, a = pixels[row_off + x]
                if a >= ALPHA_OPAQUE:
                    rim_samples.append(((x - cx) / half, ny, r, g, b))
        else:
            for probe_x in (first_x + 2, first_x + 3, last_x - 2, last_x - 3):
                if first_x <= probe_x <= last_x:
                    r, g, b, a = pixels[row_off + probe_x]
                    if a >= ALPHA_OPAQUE:
                        rim_samples.append(((probe_x - cx) / half, ny, r, g, b))

    plate_hex = ""
    if aspect >= 0.80 and band_fill >= 0.65:
        plate_hex = detect_rim_plate(rim_samples)

    # 3. Quantize opaque interior pixels to pick a seed color (score vs common).
    color_bins: dict[tuple[int, int, int], list[int]] = {}
    for y in range(min_y, max_y + 1):
        row_off = y * w
        for x in range(min_x, max_x + 1):
            r, g, b, a = pixels[row_off + x]
            if a < ALPHA_OPAQUE:
                continue
            key = (r >> 3, g >> 3, b >> 3)
            entry = color_bins.get(key)
            if entry is None:
                color_bins[key] = [r, g, b, 1]
            else:
                entry[0] += r
                entry[1] += g
                entry[2] += b
                entry[3] += 1

    seed_hex = ""
    best_score = -1.0
    total_opaque = sum(v[3] for v in color_bins.values())
    if total_opaque > 0:
        for r_sum, g_sum, b_sum, count in color_bins.values():
            rgb = (int(round(r_sum / count)), int(round(g_sum / count)), int(round(b_sum / count)))
            _, sat, lig = rgb_to_hsl_deg(rgb)
            if sat < MIN_SEED_SAT or lig < 0.08 or lig > 0.94:
                continue
            prop = count / float(total_opaque)
            if color_source == "common":
                score = prop
            else:
                # Favor colorful, prominent brand hues over faint tints.
                score = prop * 0.55 + sat * 0.45 * min(1.0, prop * 8.0)
            if score > best_score:
                best_score = score
                seed_hex = to_hex(rgb)

    return {
        "seed": seed_hex,
        "plate": plate_hex,
        "reach": round(reach, 4),
        "spread": [round(v, 4) for v in spread],
    }


def cap_saturation(sat: float, tile_style: str) -> float:
    if tile_style == "content":
        return sat
    if tile_style == "neutral":
        return min(sat, 0.14)
    return min(sat, 0.42)


def compute_app_tile(
    sample: dict[str, Any],
    primary_rgb: tuple[int, int, int],
    mode: str,
    tile_color: str,
    tile_style: str,
    tile_tone: int,
    app_style: str,
    shape: str,
) -> dict[str, Any]:
    dark = (mode != "light")
    prim_h, prim_s, _ = rgb_to_hsl_deg(primary_rgb)
    seed_hex = sample.get("seed") or ""
    plate_hex = sample.get("plate") or ""
    seed_rgb = parse_hex(seed_hex, primary_rgb) if seed_hex else primary_rgb
    seed_h, seed_s, _ = rgb_to_hsl_deg(seed_rgb)
    seed_tone = rgb_to_tone(seed_rgb)

    # Ring: near-neutral theme tile with a colorful ring in the app's hue.
    if tile_color == "ring":
        base_tone = float(tile_tone) if tile_tone >= 0 else (17.0 if dark else 98.0)
        glyph_tone = 80.0 if dark else 30.0
        against = glyph_tone if app_style == "tinted" else seed_tone
        guarded_tone = guard_tone(base_tone, against, dark)
        tile_rgb = rgb_at_tone(prim_h, min(prim_s, 0.08), guarded_tone)
        entry = tile_entry_from_rgb(tile_rgb)
        if app_style == "tinted":
            entry["glyph"] = to_hex(rgb_at_tone(prim_h, min(prim_s, 0.08), glyph_tone))
        ring_base = 70.0 if dark else 50.0
        ring_sat = 0.65 if seed_hex else min(prim_s, 0.12)
        ring_tone = guard_either(ring_base, guarded_tone, dark)
        entry["ring"] = to_hex(rgb_at_tone(seed_h, ring_sat, ring_tone))
        return entry

    # Edge Match: exact backing plate with reach fit, or unharmonized seed moved off logo tone.
    if tile_color == "edge" and app_style != "tinted":
        if plate_hex:
            plate_rgb = parse_hex(plate_hex, primary_rgb)
            entry = tile_entry_from_rgb(plate_rgb)
            reach_val = fit_reach(float(sample.get("reach") or 0.0), list(sample.get("spread") or []), shape)
            if reach_val > 0:
                entry["reach"] = round(reach_val, 3)
            return entry
        if seed_hex:
            # Cap saturation by actual RGB chroma so dark muted colors never explode into neon when lightened.
            rgb_chroma = (max(seed_rgb) - min(seed_rgb)) / 255.0
            eff_sat = min(seed_s, max(0.20, rgb_chroma * 1.35))
            guarded = guard_either(seed_tone, seed_tone, dark)
            tile_rgb = rgb_at_tone(seed_h, eff_sat, guarded)
            return tile_entry_from_rgb(tile_rgb)

    # App Tonal (and fallback): harmonized toward theme primary hue.
    hue = harmonize_hue(seed_h, prim_h)
    sat = cap_saturation(seed_s, tile_style)
    if app_style == "tinted":
        base_tone = float(tile_tone) if tile_tone >= 0 else (20.0 if dark else 90.0)
        glyph_tone = 80.0 if dark else 30.0
        t_tone = guard_tone(base_tone, glyph_tone, dark)
        tile_rgb = rgb_at_tone(hue, sat, t_tone)
        entry = tile_entry_from_rgb(tile_rgb)
        entry["glyph"] = to_hex(rgb_at_tone(hue, sat, glyph_tone))
        return entry

    base_tone = float(tile_tone) if tile_tone >= 0 else (30.0 if dark else 90.0)
    t_tone = guard_tone(base_tone, seed_tone, dark)
    tile_rgb = rgb_at_tone(hue, sat, t_tone)
    return tile_entry_from_rgb(tile_rgb)


def load_cache(cache_path: Path) -> dict[str, dict[str, Any]]:
    if not cache_path.exists():
        return {}
    try:
        data = json.loads(cache_path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and data.get("version") == CACHE_VERSION and isinstance(data.get("entries"), dict):
            return data["entries"]
    except Exception:
        pass
    return {}


def save_cache(cache_path: Path, entries: dict[str, dict[str, Any]]) -> None:
    try:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({"version": CACHE_VERSION, "entries": entries}, separators=(",", ":"))
        tmp = cache_path.with_suffix(".tmp")
        tmp.write_text(payload, encoding="utf-8")
        os.replace(tmp, cache_path)
    except OSError:
        pass


def dump_sources(dux_bin: str, app_style: str, min_raster: int, inherits: str) -> dict[str, str]:
    argv = [dux_bin, "--dump-sources", "--app-style", app_style]
    if min_raster > 0:
        argv.extend(["--min-raster", str(min_raster)])
    if inherits.strip():
        argv.extend(["--inherits", inherits.strip()])
    res = subprocess.run(argv, capture_output=True, text=True, timeout=30, check=False)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or f"dux-icons --dump-sources exited {res.returncode}")
    data = json.loads(res.stdout)
    raw = data.get("apps") if isinstance(data, dict) else None
    if not isinstance(raw, dict):
        return {}
    return {k: v for k, v in raw.items() if isinstance(k, str) and isinstance(v, str) and not k.startswith(OWN_APP_PREFIX)}


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate per-app --tiles JSON for dux-icons")
    parser.add_argument("--out", required=True, help="Output JSON path for dux-icons --tiles")
    parser.add_argument("--cache", required=True, help="Path to persistent seed cache JSON")
    parser.add_argument("--primary", required=True, help="Primary theme hex color")
    parser.add_argument("--mode", choices=["dark", "light"], default="dark")
    parser.add_argument("--tile-color", choices=["edge", "app", "ring"], required=True)
    parser.add_argument("--tile-style", choices=["tonal", "content", "neutral"], default="tonal")
    parser.add_argument("--color-source", choices=["score", "common"], default="score")
    parser.add_argument("--tile-tone", type=int, default=-1)
    parser.add_argument("--app-style", default="color")
    parser.add_argument("--shape", default="squircle")
    parser.add_argument("--min-raster", type=int, default=0)
    parser.add_argument("--inherits", default="")
    args = parser.parse_args()

    if Image is None:
        print("python-pillow (PIL) is required for Edge Match / App Tonal / Ring modes", file=sys.stderr)
        return 1

    dux_bin = shutil.which("dux-icons")
    if not dux_bin:
        print("dux-icons not found on PATH", file=sys.stderr)
        return 1

    rsvg_bin = shutil.which("rsvg-convert")
    sources = dump_sources(dux_bin, args.app_style, args.min_raster, args.inherits)
    cache_path = Path(args.cache)
    cache = load_cache(cache_path)
    cache_dirty = False

    pending: list[tuple[str, str, str, int, int]] = []
    samples: dict[str, dict[str, Any]] = {}

    for app_name, icon_path in sources.items():
        if not os.path.isabs(icon_path) or not os.path.isfile(icon_path):
            samples[app_name] = {}
            continue
        ext = Path(icon_path).suffix.lower()
        if ext not in RASTER_EXTS and ext not in SVG_EXTS:
            samples[app_name] = {}
            continue
        try:
            st = os.stat(icon_path)
        except OSError:
            samples[app_name] = {}
            continue
        if st.st_size > 8 * 1024 * 1024:
            samples[app_name] = {}
            continue
        cache_key = f"{icon_path}|{args.color_source}"
        hit = cache.get(cache_key)
        if hit and hit.get("size") == st.st_size and hit.get("mtime") == st.st_mtime_ns:
            samples[app_name] = hit
        else:
            pending.append((app_name, icon_path, cache_key, st.st_size, st.st_mtime_ns))

    if pending:
        with tempfile.TemporaryDirectory(prefix="dux-tiles-") as tmp_dir:
            def worker(item: tuple[str, str, str, int, int]):
                app_name, icon_path, cache_key, size, mtime_ns = item
                img = rasterize_icon(icon_path, rsvg_bin, tmp_dir)
                if img is None:
                    return (app_name, cache_key, {"size": size, "mtime": mtime_ns, "seed": "", "plate": "", "reach": 0.0, "spread": []})
                result = analyze_image(img, args.color_source)
                result["size"] = size
                result["mtime"] = mtime_ns
                return (app_name, cache_key, result)

            workers = min(4, max(1, os.cpu_count() or 2))
            with ThreadPoolExecutor(max_workers=workers) as pool:
                for app_name, cache_key, entry in pool.map(worker, pending):
                    samples[app_name] = entry
                    cache[cache_key] = entry
                    cache_dirty = True

    if cache_dirty:
        save_cache(cache_path, cache)

    primary_rgb = parse_hex(args.primary)
    apps_out: dict[str, dict[str, Any]] = {}
    for app_name in sorted(sources.keys()):
        apps_out[app_name] = compute_app_tile(
            sample=samples.get(app_name) or {},
            primary_rgb=primary_rgb,
            mode=args.mode,
            tile_color=args.tile_color,
            tile_style=args.tile_style,
            tile_tone=args.tile_tone,
            app_style=args.app_style,
            shape=args.shape,
        )

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_out = out_path.with_suffix(".tmp")
    tmp_out.write_text(json.dumps({"apps": apps_out}, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp_out, out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
