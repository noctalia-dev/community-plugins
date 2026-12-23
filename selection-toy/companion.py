#!/usr/bin/env python3
"""Transparent RGBA companion for Noctalia's per-output pixelStream canvases."""

import array
import fcntl
import json
import math
import mmap
import os
import re
import socket
import struct
import sys
import threading
import time


BUFFER_ID = 0
HELLO = 1
REQUEST = 2
BUFFER = 1
FRAME = 2
DATA_DIR, OUTPUTS_PATH = sys.argv[1:3]


def safe_name(value):
    return re.sub(r"[^A-Za-z0-9_.-]", "_", value)


def read_outputs():
    try:
        with open(OUTPUTS_PATH, "r", encoding="utf-8") as file:
            outputs = json.load(file)
        if isinstance(outputs, list):
            return outputs
    except (OSError, ValueError):
        pass
    return []


def read_state(path):
    try:
        with open(path, "r", encoding="utf-8") as file:
            return json.load(file)
    except (OSError, ValueError):
        return {}


def rgba(color):
    return bytes(color)


def color_with_alpha(value, alpha):
    try:
        raw = str(value).lstrip("#")
        if len(raw) != 6:
            raise ValueError
        red, green, blue = (int(raw[i:i + 2], 16) for i in (0, 2, 4))
        return rgba((red, green, blue, max(0, min(255, int(alpha)))))
    except (TypeError, ValueError):
        return rgba((136, 205, 255, max(0, min(255, int(alpha)))))


def rounded_span(left, top, right, bottom, radius, y):
    radius = max(0, min(radius, (right - left) // 2, (bottom - top) // 2))
    inset = 0
    if radius > 0:
        if y < top + radius:
            dy = radius - (y - top) - 0.5
            inset = math.ceil(radius - math.sqrt(max(0, radius * radius - dy * dy)))
        elif y > bottom - radius:
            dy = radius - (bottom - y) - 0.5
            inset = math.ceil(radius - math.sqrt(max(0, radius * radius - dy * dy)))
    return left + inset, right - inset


def paint_rounded_rect(frame, width, height, left, top, right, bottom, radius, color, stroke=0):
    left = max(0, int(left))
    top = max(0, int(top))
    right = min(width - 1, int(right))
    bottom = min(height - 1, int(bottom))
    radius = max(0, int(radius))
    stroke = max(0, int(stroke))
    if left > right or top > bottom:
        return

    inner_left = left + stroke
    inner_top = top + stroke
    inner_right = right - stroke
    inner_bottom = bottom - stroke
    inner_radius = max(0, radius - stroke)

    for y in range(top, bottom + 1):
        outer_start, outer_end = rounded_span(left, top, right, bottom, radius, y)
        if outer_start > outer_end:
            continue
        if stroke == 0 or inner_left > inner_right or inner_top > inner_bottom or y < inner_top or y > inner_bottom:
            start = (y * width + outer_start) * 4
            end = (y * width + outer_end + 1) * 4
            frame[start:end] = color * (outer_end - outer_start + 1)
            continue

        cut_start, cut_end = rounded_span(
            inner_left, inner_top, inner_right, inner_bottom, inner_radius, y
        )
        if cut_start > cut_end:
            start = (y * width + outer_start) * 4
            end = (y * width + outer_end + 1) * 4
            frame[start:end] = color * (outer_end - outer_start + 1)
            continue
        if cut_start > outer_start:
            start = (y * width + outer_start) * 4
            end = (y * width + min(cut_start, outer_end + 1)) * 4
            frame[start:end] = color * ((end - start) // 4)
        if cut_end < outer_end:
            start = (y * width + max(cut_end + 1, outer_start)) * 4
            end = (y * width + outer_end + 1) * 4
            frame[start:end] = color * ((end - start) // 4)


def draw(frame, width, height, state_path, last_signature):
    state = read_state(state_path)
    changed = float(state.get("changed", 0) or 0) / 1000
    age = max(0, time.time() - changed)
    active = bool(state.get("active", False))
    fade_ms = max(0, float(state.get("fade_ms", 900) or 0))
    fade_seconds = fade_ms / 1000

    if state.get("clear") or not state:
        signature = ("clear",)
    elif not active and (fade_seconds == 0 or age > fade_seconds):
        signature = ("clear",)
    else:
        fade_step = 0 if active else int(age * 20)
        signature = (
            active,
            state.get("x0"),
            state.get("y0"),
            state.get("x1"),
            state.get("y1"),
            changed,
            fade_step,
            state.get("corner_radius", 14),
            state.get("border_color", "#88CDFF"),
            state.get("fill_color", "#489DFF"),
            state.get("border_width", 3),
            state.get("fill_opacity", 0.18),
            state.get("glow_enabled", True),
            state.get("glow_radius", 12),
            state.get("glow_opacity", 0.24),
        )

    if signature == last_signature:
        return last_signature

    frame[:] = bytes(width * height * 4)
    if signature == ("clear",):
        return signature

    x0 = int(max(0, min(1, float(state.get("x0", 0)))) * (width - 1))
    y0 = int(max(0, min(1, float(state.get("y0", 0)))) * (height - 1))
    x1 = int(max(0, min(1, float(state.get("x1", 0)))) * (width - 1))
    y1 = int(max(0, min(1, float(state.get("y1", 0)))) * (height - 1))
    left, right = sorted((x0, x1))
    top, bottom = sorted((y0, y1))
    if right - left < 2 and bottom - top < 2:
        right = min(width - 1, left + 2)
        bottom = min(height - 1, top + 2)

    fade = 1.0 if active else max(0.0, 1.0 - age / fade_seconds)
    border_width = max(1, min(20, int(state.get("border_width", 3))))
    corner_radius = max(0, min(80, int(state.get("corner_radius", 14))))
    fill_opacity = max(0.0, min(0.8, float(state.get("fill_opacity", 0.18))))
    border_color = str(state.get("border_color", "#88CDFF"))
    fill_color = str(state.get("fill_color", "#489DFF"))
    border = color_with_alpha(border_color, 242 * fade)
    fill = color_with_alpha(fill_color, 255 * fill_opacity * fade)

    paint_rounded_rect(frame, width, height, left, top, right, bottom, corner_radius, fill)

    glow_radius = max(0, min(48, int(state.get("glow_radius", 12))))
    glow_opacity = max(0.0, min(0.8, float(state.get("glow_opacity", 0.24))))
    if state.get("glow_enabled", True) and glow_radius > 0 and glow_opacity > 0:
        layers = 4
        for layer in range(layers, 0, -1):
            expansion = max(1, int(glow_radius * layer / layers))
            alpha = 255 * glow_opacity * fade * (layers - layer + 1) / (layers * 5)
            glow = color_with_alpha(border_color, alpha)
            paint_rounded_rect(
                frame,
                width,
                height,
                left - expansion,
                top - expansion,
                right + expansion,
                bottom + expansion,
                corner_radius + expansion,
                glow,
                max(1, glow_radius // layers),
            )

    paint_rounded_rect(
        frame, width, height, left, top, right, bottom, corner_radius, border, border_width
    )
    return signature


def serve_client(client, fd, mapping, width, height, state_path):
    sent_buffer = False
    last_signature = None
    while True:
        packet = client.recv(64)
        if not packet:
            return
        if len(packet) < 8:
            return
        message, _version = struct.unpack_from("<II", packet)
        if message == HELLO:
            continue
        if message != REQUEST:
            return
        if not sent_buffer:
            descriptor = array.array("i", [fd])
            client.sendmsg(
                [struct.pack("<IIII", BUFFER, BUFFER_ID, width, height)],
                [(socket.SOL_SOCKET, socket.SCM_RIGHTS, descriptor)],
            )
            sent_buffer = True
        last_signature = draw(mapping, width, height, state_path, last_signature)
        client.send(struct.pack("<II", FRAME, BUFFER_ID))


def serve_output(name, width, height):
    if width <= 0 or height <= 0 or width > 4096 or height > 4096 or width * height > 4_194_304:
        print(f"unsupported output size for {name}: {width}x{height}", flush=True)
        return

    slug = safe_name(name)
    socket_path = os.path.join(DATA_DIR, f"selection-{slug}.sock")
    state_path = os.path.join(DATA_DIR, f"selection-{slug}.json")
    try:
        os.unlink(socket_path)
    except FileNotFoundError:
        pass

    frame_size = width * height * 4
    fd = os.memfd_create(f"noctalia-selection-{slug}", os.MFD_ALLOW_SEALING)
    os.ftruncate(fd, frame_size)
    fcntl.fcntl(fd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK)
    mapping = mmap.mmap(fd, frame_size, access=mmap.ACCESS_WRITE)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    server.bind(socket_path)
    os.chmod(socket_path, 0o600)
    server.listen(1)

    try:
        while True:
            client, _ = server.accept()
            try:
                serve_client(client, fd, mapping, width, height, state_path)
            except (ConnectionError, OSError):
                pass
            finally:
                client.close()
    finally:
        server.close()
        mapping.close()
        os.close(fd)
        try:
            os.unlink(socket_path)
        except FileNotFoundError:
            pass


def main():
    os.makedirs(DATA_DIR, exist_ok=True)
    started = set()
    print("selection companion ready", flush=True)

    while True:
        for output in read_outputs():
            if not isinstance(output, dict):
                continue
            name = output.get("name")
            if not isinstance(name, str) or not name or name in started:
                continue
            width = int(output.get("width", 1920))
            height = int(output.get("height", 1080))
            thread = threading.Thread(
                target=serve_output, args=(name, width, height), daemon=True
            )
            thread.start()
            started.add(name)
        time.sleep(0.5)


if __name__ == "__main__":
    main()
