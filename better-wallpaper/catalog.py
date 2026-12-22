"""Scan the gallery off Noctalia's UI thread."""
import json
import os
from pathlib import Path
import sys
import tempfile

from video_frame import poster_path

IMAGE_EXTENSIONS = {
    ".jpg", ".jpeg", ".png", ".webp", ".bmp", ".avif", ".jxl", ".heic", ".heif", ".svg",
}
VIDEO_EXTENSIONS = {".mp4", ".webm", ".mkv", ".mov", ".gif"}


def scan(root, mode, flatten):
    entries = {}
    extensions = set()
    if mode != "video":
        extensions.update(IMAGE_EXTENSIONS)
    if mode != "image":
        extensions.update(VIDEO_EXTENSIONS)
    for directory, dirs, files in os.walk(root):
        for name in files + ([] if flatten else dirs):
            if name.startswith("."):
                continue
            path = Path(directory, name)
            try:
                folder = path.is_dir()
                if (folder and flatten) or (not folder and path.suffix.lower() not in extensions):
                    continue
                video = not folder and path.suffix.lower() in VIDEO_EXTENSIONS
                cache = Path(os.getenv("XDG_CACHE_HOME") or Path.home() / ".cache") / "noctalia/better-wallpaper"
                entries[str(path)] = {
                    "path": str(path), "name": name, "folder": folder,
                    "ext": path.suffix.lower().lstrip("."), "mode": mode,
                    "video": video, "poster": str(poster_path(path, cache)) if video else "",
                    "mtime": int(path.stat().st_mtime),
                }
            except OSError:
                continue
        if not flatten:
            break
        dirs[:] = [name for name in dirs if not name.startswith(".")]
    return list(entries.values())


def rotation(root, video_root, mode, recursive):
    items = []
    if mode in ("image", "mixed"):
        items.extend(scan(root, "image", recursive))
    if mode in ("video", "mixed"):
        items.extend(scan(video_root or root, "video", recursive))
    return [item for item in items if not item["folder"]]


def thumbnails(entries, build=False):
    """Cache gallery-sized copies while keeping the original selection path."""
    from brightness import cache_dir
    root = cache_dir() / "thumbnails"
    if build:
        from PIL import Image, ImageOps
        root.mkdir(parents=True, exist_ok=True)
    for entry in entries:
        if entry["video"] or entry["folder"]:
            continue
        try:
            path = entry["path"]
            dest = poster_path(path, root).with_suffix(".webp")
            if not dest.is_file() and build:
                legacy = dest.with_suffix(".png")
                with Image.open(legacy if legacy.is_file() else path) as image:
                    image.draft("RGB", (320, 180))
                    image.thumbnail((960, 960), Image.Resampling.LANCZOS)
                    oriented = ImageOps.exif_transpose(image)
                    mode = "RGBA" if "A" in oriented.getbands() or "transparency" in oriented.info else "RGB"
                    thumb = ImageOps.fit(oriented.convert(mode), (320, 180), method=Image.Resampling.LANCZOS)
                    with tempfile.TemporaryDirectory(dir=root) as directory:
                        tmp = Path(directory) / "thumb.webp"
                        thumb.save(tmp, format="WEBP", quality=82, method=3)
                        with Image.open(tmp) as check:
                            check.load()
                            if check.size != (320, 180) or check.format != "WEBP":
                                continue
                        tmp.replace(dest)
            if dest.is_file():
                entry["thumbnail"] = str(dest)
        except (OSError, ValueError, SyntaxError):
            continue
    return entries


if __name__ == "__main__" and len(sys.argv) == 5 and sys.argv[4] == "--tag":
    from brightness import annotate
    os.nice(10)
    entries = annotate(scan(sys.argv[1], sys.argv[2], sys.argv[3] == "true"), build=True)
    thumbnails(entries, build=True)
    print(json.dumps({i["path"]: {k: i[k] for k in ("daylight", "thumbnail") if k in i}
                      for i in entries if not i["folder"]}))
elif __name__ == "__main__" and len(sys.argv) in (5, 6):
    items = rotation(sys.argv[1], sys.argv[4], sys.argv[2], sys.argv[3] == "true")
    if len(sys.argv) == 6 and sys.argv[5] != "off":
        from brightness import filter_rotation
        os.nice(10)
        items = filter_rotation(items, sys.argv[5])
    print(json.dumps(items, ensure_ascii=False))
elif __name__ == "__main__":
    from brightness import annotate
    print(json.dumps(thumbnails(annotate(scan(sys.argv[1], sys.argv[2], sys.argv[3] == "true"))), ensure_ascii=False))
