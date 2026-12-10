"""Render the display diagram for Noctalia's local pixel stream."""
from array import array
import fcntl
import json
import os
from pathlib import Path
import select
import socket
import struct
import sys
import time

from PIL import Image, ImageDraw, ImageFont


WIDTH, HEIGHT = 496, 192
MESSAGE = struct.Struct("<II")
BUFFER = struct.Struct("<IIII")


def load_font(size):
    try:
        return ImageFont.truetype("DejaVuSans.ttf", size=size)
    except OSError:
        try:
            return ImageFont.load_default(size=size)
        except TypeError:
            return ImageFont.load_default()


NUMBER_FONT = load_font(21)
LABEL_FONT = load_font(11)


def frame(model):
    colors = model["colors"]
    canvas = Image.new("RGBA", (WIDTH, HEIGHT), colors["background"])
    draw = ImageDraw.Draw(canvas)
    for x in range(16, WIDTH, 16):
        for y in range(12, HEIGHT, 16):
            draw.point((x, y), fill=colors["grid"])

    for item in model["items"]:
        x, y, w, h = (item[key] for key in ("x", "y", "width", "height"))
        if w < 2 or h < 2:
            continue
        is_selected, invalid = item["selected"], item.get("invalid", False)
        fill = colors["selected"] if is_selected else colors["tile"]
        text = colors["selected_text"] if is_selected else colors["text"]
        edge = colors["error"] if invalid else colors["primary"] if is_selected else colors["grid"]
        draw.rounded_rectangle((x, y, x + w, y + h), radius=min(9, w // 2, h // 2),
                               fill=fill, outline=edge, width=2 if is_selected else 1)
        number = str(item["number"])
        if w >= 19 and h >= 22:
            label_offset = 7 if h >= 53 and w >= 54 else 0
            draw.text((x + w / 2, y + h / 2 - label_offset), number, fill=text,
                      font=NUMBER_FONT, anchor="mm")
            if label_offset:
                draw.text((x + w / 2, y + h / 2 + 13), item["name"], fill=text,
                          font=LABEL_FONT, anchor="mm")
    return canvas.tobytes()


def session(peer, model):
    peer.settimeout(2)
    if peer.recv(32) != MESSAGE.pack(1, 1):
        return
    fd = os.memfd_create("noctalia-display-layout", os.MFD_ALLOW_SEALING)
    try:
        os.ftruncate(fd, WIDTH * HEIGHT * 4)
        fcntl.fcntl(fd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK)
        peer.sendmsg([BUFFER.pack(1, 0, WIDTH, HEIGHT)],
                     [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array("i", [fd]))])
        peer.settimeout(5)
        previous = None
        while peer.recv(32) == MESSAGE.pack(2, 0):
            while True:
                try:
                    updated = model.read_bytes()
                    if updated != previous:
                        pixels = frame(json.loads(updated))
                        break
                except (FileNotFoundError, ValueError):
                    pass
                # Noctalia holds one request until a newer frame is ready.
                if select.select([peer], [], [], 1 / 45)[0]:
                    return
            os.pwrite(fd, pixels, 0)
            peer.sendall(MESSAGE.pack(2, 0))
            previous = updated
    finally:
        os.close(fd)


def serve(directory):
    model = directory / "layout.json"
    sock = directory / "layout.sock"
    keepalive = directory / "keepalive"
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as listener:
            listener.bind(os.fspath(sock))
            listener.listen(1)
            listener.settimeout(2)
            while model.exists():
                try:
                    peer, _ = listener.accept()
                except TimeoutError:
                    try:
                        if time.time() - keepalive.stat().st_mtime < 8:
                            continue
                    except FileNotFoundError:
                        pass
                    break
                with peer:
                    try:
                        session(peer, model)
                    except (OSError, ValueError):
                        continue
    finally:
        for filename in (sock, model, keepalive, directory / "layout.next"):
            filename.unlink(missing_ok=True)
        try:
            directory.rmdir()
        except OSError:
            pass


def wait_for_socket(directory):
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        if (directory / "layout.sock").is_socket():
            return True
        time.sleep(.05)
    return False


if __name__ == "__main__":
    if sys.argv[1] == "--wait":
        sys.exit(0 if wait_for_socket(Path(sys.argv[2])) else 1)
    if sys.argv[1] != "--probe":
        serve(Path(sys.argv[1]))
