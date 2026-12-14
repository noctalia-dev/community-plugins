# SPDX-License-Identifier: GPL-2.0-only
"""Read and cache small launcher images over the selected ADB connection."""

import base64
import hashlib
from pathlib import Path
import re
import stat
import struct
import tempfile
import zlib


HELPER = Path(__file__).with_name("Assets") / "app-icons.jar"
PACKAGE = re.compile(r"[A-Za-z_][A-Za-z0-9_.]{0,254}")
ICON_PREFIX = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x60\x00\x00\x00\x60"
CACHE_AGE = 7 * 24 * 60 * 60
MAX_ENCODED_ICON = 65536


def valid_icon(png):
    """Accept only bounded, non-interlaced 96 px PNGs from the icon reader."""
    if len(png) > MAX_ENCODED_ICON * 3 // 4 or not png.startswith(ICON_PREFIX):
        return False
    channels = {2: 3, 6: 4}.get(png[25]) if len(png) >= 33 else None
    if not channels or png[24] != 8 or png[26:29] != b"\0\0\0":
        return False
    offset = 8
    data = bytearray()
    while offset + 12 <= len(png):
        size, kind = struct.unpack_from(">I4s", png, offset)
        end = offset + 12 + size
        if end > len(png):
            return False
        contents = png[offset + 8:end - 4]
        crc, = struct.unpack_from(">I", png, end - 4)
        if crc != zlib.crc32(kind + contents):
            return False
        if kind == b"IDAT":
            data.extend(contents)
        elif kind == b"IEND":
            if size or end != len(png):
                return False
            break
        elif not ((kind == b"IHDR" and offset == 8) or (kind, size) in {(b"sRGB", 1), (b"sBIT", channels)}):
            return False
        offset = end
    else:
        return False
    stride = 1 + 96 * channels
    try:
        decoder = zlib.decompressobj()
        pixels = decoder.decompress(data, 96 * stride + 1)
    except zlib.error:
        return False
    return (decoder.eof and not decoder.unused_data and len(pixels) == 96 * stride
            and all(filter_type <= 4 for filter_type in pixels[::stride]))


def cache_directory(data, device):
    return data / "app-icons" / hashlib.sha256(device.encode()).hexdigest()


def cached_icons(directory, packages):
    wanted = set(packages)
    icons = {}
    try:
        files = list(directory.iterdir())
    except OSError:
        return icons
    for path in files:
        match = re.fullmatch(r"(.+)\.[0-9a-f]{16}\.png", path.name)
        if not match or match[1] not in wanted:
            continue
        try:
            info = path.lstat()
            if (not stat.S_ISREG(info.st_mode) or info.st_size > MAX_ENCODED_ICON * 3 // 4
                    or not valid_icon(path.read_bytes())):
                continue
        except OSError:
            continue
        stamp = info.st_mtime
        if match[1] not in icons or stamp > icons[match[1]][1]:
            icons[match[1]] = (path, stamp)
    return icons


def read_icons(adb, serial, packages):
    # Leave room for the content digest and extension in a local filename.
    packages = set(sorted({package for package in packages if len(package) <= 234 and PACKAGE.fullmatch(package)})[:2048])
    if not packages or not HELPER.is_file():
        return {}
    directory = adb(serial, "shell", "mktemp", "-d", "/data/local/tmp/androidconnect-icons.XXXXXXXX")
    if not re.fullmatch(r"/data/local/tmp/androidconnect-icons\.[A-Za-z0-9]{8}", directory):
        return {}
    remote = directory + "/app-icons.jar"
    try:
        adb(serial, "push", HELPER, remote, timeout=10)
        adb(serial, "shell", "chmod", "0400", remote)
        output = adb(serial, "shell", "-T", f"CLASSPATH={remote} app_process / org.androidconnect.icons.AppIconReader",
                     input="\n".join(sorted(packages)) + "\n", timeout=25)
    finally:
        # There is no Android app or service to uninstall. Remove this one-shot
        # helper even if the invocation or transfer fails.
        adb(serial, "shell", f"rm -f {remote}; rmdir {directory}", timeout=3)

    icons = {}
    for line in output.splitlines():
        package, marker, encoded = line.partition("\t")
        if not marker or package not in packages or len(encoded) > MAX_ENCODED_ICON:
            continue
        try:
            png = base64.b64decode(encoded, validate=True)
        except ValueError:
            continue
        if valid_icon(png):
            icons[package] = png
    return icons


def refresh_icons(adb, serial, directory, packages, previous):
    icons = read_icons(adb, serial, packages)
    if not icons:
        return {}
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    result = {}
    for package, png in icons.items():
        # A changed drawable gets a new path so the shell invalidates its image cache.
        digest = hashlib.sha256(png).hexdigest()[:16]
        path = directory / f"{package}.{digest}.png"
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(dir=directory, delete=False) as stream:
                temporary = Path(stream.name)
                stream.write(png)
            temporary.replace(path)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)
        old = previous.get(package)
        if old and old[0] != path:
            old[0].unlink(missing_ok=True)
        result[package] = digest
    return result
