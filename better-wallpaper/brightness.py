"""Classify wallpaper candidates locally. Share stable tags between thumbnails and rotation."""
import os
from pathlib import Path
import sqlite3
import subprocess
import time

from PIL import Image, ImageStat, UnidentifiedImageError


def score(path):
    with Image.open(path) as image:
        image.draft("RGB", (64, 64))
        image.thumbnail((64, 64), Image.Resampling.BILINEAR)
        if "A" in image.getbands() or "transparency" in image.info:
            rgba = image.convert("RGBA")
            image = Image.alpha_composite(Image.new("RGBA", rgba.size, "#808080"), rgba)
        # Green contributes more to perceived brightness than blue. Include
        # broad highlights so bright skies matter more than isolated stars.
        luma = image.convert("RGB").convert("L", (.2126, .7152, .0722, 0))
        mean = ImageStat.Stat(luma).mean[0]
        hist = luma.histogram()
        limit = sum(hist) * .85
        count = 0
        for level, n in enumerate(hist):
            count += n
            if count >= limit:
                return round(.8 * mean + .2 * level, 2)


def measure(items, cache, seconds=6):
    cache.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + seconds
    measured = []
    with sqlite3.connect(cache / "brightness-v1.sqlite", timeout=2) as db:
        db.execute("CREATE TABLE IF NOT EXISTS scores(path TEXT PRIMARY KEY, stamp INTEGER, size INTEGER, value REAL)")
        for item in items:
            path = Path(item["path"])
            try:
                stat = path.stat()
                key = str(path), stat.st_mtime_ns, stat.st_size
                row = db.execute("SELECT value FROM scores WHERE path=? AND stamp=? AND size=?", key).fetchone()
                if row is not None:
                    value = row[0]
                elif time.monotonic() >= deadline:
                    continue
                else:
                    source = path
                    if item["video"]:
                        source = Path(item["poster"])
                        if not source.is_file():
                            from video_frame import poster
                            source = poster(str(path), cache)
                    try:
                        value = score(source)
                    except (UnidentifiedImageError, Image.DecompressionBombError):
                        value = None
                    db.execute("INSERT OR REPLACE INTO scores VALUES(?,?,?,?)", (*key, value))
                    db.commit()
                if value is not None:
                    measured.append((value, item))
            except (OSError, ValueError, subprocess.SubprocessError):
                continue
    return measured


def tag(value):
    if value < 116:
        return "night"
    if value > 130:
        return "day"
    return "both"


def choose(measured, mode):
    allowed = {"both", "day" if mode == "light" else "night"}
    return [item for value, item in measured if tag(value) in allowed]


def cache_dir():
    return Path(os.getenv("XDG_CACHE_HOME") or Path.home() / ".cache") / "noctalia/better-wallpaper"


def annotate(items, build=False):
    # Video posters are generated separately by the gallery's priority queue.
    candidates = [item for item in items if not item["folder"] and
                  (not item["video"] or Path(item["poster"]).is_file())]
    try:
        for value, item in measure(candidates, cache_dir(), 60 if build else 0):
            item["daylight"] = tag(value)
    except (OSError, sqlite3.Error):
        pass
    return items


def filter_rotation(items, mode):
    if mode == "off":
        return items
    if mode not in ("light", "dark"):
        return []
    try:
        # Backfill files added without opening the gallery.
        measured = measure(items, cache_dir())
    except (OSError, sqlite3.Error):
        return []
    return choose(measured, mode)
