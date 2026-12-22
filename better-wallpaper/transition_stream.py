"""Present the original Noctalia wallpaper shaders over its pixel-stream API."""
from array import array
import ctypes
import fcntl
import json
import math
import mmap
import os
from pathlib import Path
import random
import socket
import struct
import sys
import tempfile
import time

from PIL import Image, ImageColor, ImageOps

from transition_gl import Renderer

HELLO = struct.pack("<II", 1, 1)
REQUEST = struct.pack("<II", 2, 0)
FRAME = struct.pack("<II", 2, 0)


def rgba(value):
    return tuple(component / 255 for component in ImageColor.getcolor(value, "RGBA"))


def source(path, fallback):
    if not path or path.startswith("color:"):
        return rgba(path.removeprefix("color:") or fallback)
    with Image.open(path) as image:
        return ImageOps.exif_transpose(image).convert("RGBA")


def transition_parameters(effect, seed, smoothness, aspect):
    rng = random.Random(seed)
    params = {"smoothness": smoothness, "aspectRatio": aspect}
    if effect == "wipe":
        params["direction"] = rng.randrange(4)
    if effect in {"disc", "honeycomb", "vortex", "pixel", "diamond", "golden"}:
        for axis in ("X", "Y"):
            params["center" + axis] = rng.uniform(0.2, 0.8)
    if effect == "stripes":
        params["stripeCount"] = round(rng.uniform(4, 24))
    if effect in {"stripes", "golden", "melt"}:
        params["angle"] = rng.uniform(0, 360)
    cell_ranges = {"honeycomb": (0.02, 0.06), "pixel": (0.02, 0.05), "diamond": (0.0345, 0.069)}
    if effect in cell_ranges:
        params["cellSize"] = rng.uniform(*cell_ranges[effect])
    return params


def dimensions(size):
    width, height = size
    ratio = min(1, 4096 / width, 4096 / height, math.sqrt(4194304 / (width * height)))
    return max(1, int(width * ratio)), max(1, int(height * ratio))


def stream_frames(connection, renderer, duration, notify=False):
    connection.settimeout(2)
    if connection.recv(8) != HELLO:
        return
    width, height = renderer.width, renderer.height
    size = width * height * 4
    fd = os.memfd_create("better-wallpaper-transition", os.MFD_ALLOW_SEALING)
    try:
        os.ftruncate(fd, size)
        fcntl.fcntl(fd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK)
        declaration = struct.pack("<IIII", 1, 0, width, height)
        # Send BUFFER after the first REQUEST, before the corresponding FRAME.
        with mmap.mmap(fd, size) as buffer:
            pixels = (ctypes.c_ubyte * size).from_buffer(buffer)
            try:
                start = None
                frame_time = 0.0
                while connection.recv(8) == REQUEST:
                    if start is None:
                        connection.sendmsg([declaration], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array("i", [fd]))])
                        start = time.monotonic()
                        frame_time = start
                    elif notify:
                        # The next request acknowledges upload of the previous frame.
                        print("shown", flush=True)
                        notify = False
                    time.sleep(max(0, frame_time - time.monotonic()))
                    now = time.monotonic()
                    fraction = min(1, (now - start) / duration)
                    # Noctalia v5.8 uses EaseInOutCubic for Wallpaper.
                    eased = 4 * fraction**3 if fraction < 0.5 else 1 - (-2 * fraction + 2)**3 / 2
                    renderer.draw(eased, pixels)
                    connection.sendall(FRAME)
                    if fraction == 1:
                        break
                    frame_time = now + 1 / 60
            finally:
                del pixels
    finally:
        os.close(fd)


def main(job):
    geometry = job["geometry"]
    width, height = dimensions(geometry["size"])
    fill = job["fill"]
    images = [source(job[key], fill) for key in ("previous", "current")]
    params = transition_parameters(job["effect"], job["seed"], job["smoothness"], width / height)
    renderer = Renderer(width, height, job["effect"], images, rgba(fill), geometry, params)
    with tempfile.TemporaryDirectory(prefix="bwall-", dir="/tmp") as directory:
        address = str(Path(directory) / "frame.sock")
        with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as listener:
            listener.bind(address)
            listener.listen(1)
            listener.settimeout(3)
            print("ready " + address, flush=True)
            connection, _ = listener.accept()
            with connection:
                stream_frames(connection, renderer, max(0.001, job["duration"] / 1000), True)


if __name__ == "__main__":
    try:
        main(json.loads(sys.argv[1]))
    except (OSError, ValueError, RuntimeError) as error:
        print(f"error {error}", flush=True)
    finally:
        print("done", flush=True)
