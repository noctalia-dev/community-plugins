"""Prepare a full-screen image for Better Wallpaper's Wayland layer."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile

from PIL import Image, ImageOps


def prepare(path, mode, size, bounds=None):
    with Image.open(path) as original:
        image = ImageOps.exif_transpose(original).convert("RGBA")
    target = Image.new("RGBA", size)
    if mode == "stretch":
        return image.resize(size, Image.Resampling.LANCZOS)
    if mode == "crop":
        return ImageOps.fit(image, size, Image.Resampling.LANCZOS)
    if mode == "span" and bounds:
        x, y, width, height, left, top, desktop_width, desktop_height = bounds
        # Crop in source coordinates, then resample only this output.
        scale = max(desktop_width / image.width, desktop_height / image.height)
        origin_x = (image.width - desktop_width / scale) / 2
        origin_y = (image.height - desktop_height / scale) / 2
        region = (
            origin_x + (x - left) / scale, origin_y + (y - top) / scale,
            origin_x + (x - left + width) / scale, origin_y + (y - top + height) / scale,
        )
        return image.resize(size, Image.Resampling.LANCZOS, box=region)
    if mode == "fit":
        image = ImageOps.contain(image, size, Image.Resampling.LANCZOS)
    if mode == "repeat":
        for y in range(0, size[1], image.height):
            for x in range(0, size[0], image.width):
                target.paste(image, (x, y))
        return target
    target.paste(image, ((size[0] - image.width) // 2, (size[1] - image.height) // 2))
    return target


def cached_render(path, cache, geometry):
    source = Path(path)
    stat = source.stat()
    key = hashlib.sha256(json.dumps([path, stat.st_mtime_ns, stat.st_size, geometry]).encode()).hexdigest()
    cache = Path(cache)
    cache.mkdir(parents=True, exist_ok=True)
    destination = cache / (key + ".png")
    if not destination.exists():
        image = prepare(source, geometry["mode"], tuple(geometry["size"]), geometry.get("bounds"))
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as stream:
            temp = Path(stream.name)
        try:
            image.save(temp, format="PNG", compress_level=1)
            temp.replace(destination)
        finally:
            temp.unlink(missing_ok=True)
    return destination


if __name__ == "__main__":
    try:
        print(cached_render(sys.argv[1], sys.argv[2], json.loads(sys.argv[3])))
    except (OSError, ValueError) as error:
        sys.exit(str(error))
