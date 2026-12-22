"""Cache the first decoded frame and coordinate paused mpv handoffs."""
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def poster_path(path, cache):
    stat = os.stat(path)
    key = hashlib.sha256(os.fsencode(path) + f":{stat.st_size}:{stat.st_mtime_ns}".encode()).hexdigest()
    return Path(cache) / f"first-{key}.jpg"


def poster(path, cache):
    dest = poster_path(path, cache)
    if dest.is_file():
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as directory:
        frame = Path(directory) / "first.jpg"
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-threads", "2", "-i", path,
                        "-frames:v", "1", "-q:v", "2", str(frame)], check=True, timeout=12)
        frame.replace(dest)
    return dest


def preview(path, cache):
    poster_file = poster_path(path, cache)
    dest = poster_file.with_name("strip-v1-" + poster_file.name)
    if dest.is_file():
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as directory:
        strip = Path(directory) / "strip.jpg"
        subprocess.run([
            "nice", "-n", "10", "ffmpeg", "-nostdin", "-v", "error", "-threads", "2",
            "-stream_loop", "-1", "-i", path, "-an", "-sn", "-filter_threads", "1",
            "-vf", "fps=6,scale=320:180:force_original_aspect_ratio=increase,crop=320:180,tile=1x8",
            "-frames:v", "1", "-q:v", "4", str(strip),
        ], check=True, timeout=8)
        strip.replace(dest)
    return dest


def command(connection, stream, *args):
    connection.sendall(json.dumps({"command": args, "request_id": 1}).encode() + b"\n")
    for line in stream:
        reply = json.loads(line)
        if reply.get("request_id") == 1:
            if reply.get("error") != "success":
                raise ValueError(reply.get("error"))
            return reply.get("data")
    raise ConnectionError("mpv disconnected")


def control(address, action, output=None):
    deadline = time.monotonic() + (5 if action == "ready" else 0.5)
    while True:
        try:
            with socket.socket(socket.AF_UNIX) as connection:
                connection.settimeout(0.5)
                connection.connect(address)
                with connection.makefile("rb") as stream:
                    if action == "capture":
                        command(connection, stream, "set_property", "pause", True)
                        try:
                            command(connection, stream, "screenshot-to-file", output, "video")
                        except Exception:
                            command(connection, stream, "set_property", "pause", False)
                            raise
                        return
                    if action == "resume":
                        command(connection, stream, "set_property", "pause", False)
                        return
                    if command(connection, stream, "get_property", "video-out-params"):
                        return
        except (OSError, ValueError):
            if action != "ready" or time.monotonic() >= deadline:
                raise
        if time.monotonic() >= deadline:
            raise TimeoutError("No decoded video frame")
        time.sleep(0.015)


if __name__ == "__main__":
    action, path, *args = sys.argv[1:]
    if action == "preview":
        print(preview(path, args[0]))
    elif action == "tagged-poster":
        from brightness import measure, tag
        frame = poster(path, args[0])
        item = {"path": path, "video": True, "poster": str(frame)}
        data = measure([item], Path(args[0]))
        if data:
            print(tag(data[0][0]))
    elif action == "poster":
        print(poster(path, args[0]))
    else:
        control(path, action, *args)
