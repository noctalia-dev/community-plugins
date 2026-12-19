#!/usr/bin/env python3
"""Prints the pixel size of images from their headers, without decoding them.

Usage: sizes.py <list-file>
The list file holds one absolute path per line. For each path one line is printed:
width<TAB>height<TAB>path, or -<TAB>-<TAB>path when the size cannot be read. Sizes are as
displayed: a JPEG whose EXIF orientation turns it a quarter turn has width and height swapped.
Supports PNG, GIF, JPEG, WebP, BMP and AVIF; anything else prints "-".
"""
import struct
import sys

# Most headers are in the first few KB; a JPEG with a large EXIF block needs more.
FIRST = 64 * 1024
MOST = 2 * 1024 * 1024


def png(b):
    if b[:8] == b"\x89PNG\r\n\x1a\n" and b[12:16] == b"IHDR":
        return struct.unpack(">II", b[16:24])
    return None


def gif(b):
    if b[:6] in (b"GIF87a", b"GIF89a"):
        return struct.unpack("<HH", b[6:10])
    return None


def bmp(b):
    if b[:2] == b"BM" and len(b) >= 26:
        w, h = struct.unpack("<ii", b[18:26])
        return abs(w), abs(h)
    return None


def webp(b):
    if b[:4] != b"RIFF" or b[8:12] != b"WEBP":
        return None
    kind = b[12:16]
    if kind == b"VP8X":
        w = 1 + int.from_bytes(b[24:27], "little")
        h = 1 + int.from_bytes(b[27:30], "little")
        return w, h
    if kind == b"VP8 ":
        w, h = struct.unpack("<HH", b[26:30])
        return w & 0x3FFF, h & 0x3FFF
    if kind == b"VP8L":
        bits = int.from_bytes(b[21:25], "little")
        return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
    return None


def exif_orientation(seg):
    if seg[:6] != b"Exif\x00\x00":
        return 1
    t = seg[6:]
    if t[:2] == b"II":
        e = "<"
    elif t[:2] == b"MM":
        e = ">"
    else:
        return 1
    try:
        off = struct.unpack(e + "I", t[4:8])[0]
        n = struct.unpack(e + "H", t[off:off + 2])[0]
        for i in range(n):
            p = off + 2 + i * 12
            tag, _typ, _cnt = struct.unpack(e + "HHI", t[p:p + 8])
            if tag == 0x0112:
                return struct.unpack(e + "H", t[p + 8:p + 10])[0]
    except (struct.error, IndexError):
        pass
    return 1


def jpeg(b):
    if b[:2] != b"\xff\xd8":
        return None
    i, orient = 2, 1
    while i + 4 <= len(b):
        if b[i] != 0xFF:
            i += 1
            continue
        marker = b[i + 1]
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7 or marker == 0xFF:
            i += 1 if marker == 0xFF else 2
            continue
        length = struct.unpack(">H", b[i + 2:i + 4])[0]
        if marker == 0xE1:
            orient = exif_orientation(b[i + 4:i + 2 + length])
        if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            if i + 9 > len(b):
                return None
            h, w = struct.unpack(">HH", b[i + 5:i + 9])
            return (h, w) if orient in (5, 6, 7, 8) else (w, h)
        i += 2 + length
    return None


def avif(b):
    if b[4:8] != b"ftyp" or b[8:12] not in (b"avif", b"avis", b"mif1", b"heic"):
        return None
    p = b.find(b"ispe")
    if p < 0 or p + 16 > len(b):
        return None
    return struct.unpack(">II", b[p + 8:p + 16])


def size_of(path):
    with open(path, "rb") as f:
        b = f.read(FIRST)
        for reader in (png, gif, jpeg, webp, bmp, avif):
            r = reader(b)
            if r and r[0] > 0 and r[1] > 0:
                return r
        if b[:2] == b"\xff\xd8" and len(b) == FIRST:
            b += f.read(MOST - FIRST)
            r = jpeg(b)
            if r and r[0] > 0 and r[1] > 0:
                return r
    return None


def main():
    if len(sys.argv) != 2:
        print("usage: sizes.py <list-file>", file=sys.stderr)
        return 2
    with open(sys.argv[1], encoding="utf-8", errors="surrogateescape") as f:
        paths = [line.rstrip("\n") for line in f if line.strip()]
    out = []
    for path in paths:
        try:
            r = size_of(path)
        except OSError:
            r = None
        out.append(f"{r[0]}\t{r[1]}\t{path}" if r else f"-\t-\t{path}")
    sys.stdout.write("\n".join(out) + ("\n" if out else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
