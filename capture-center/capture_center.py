#!/usr/bin/env python3
"""Capture Center companion. Standard library only.

Usage:
  capture_center.py monitor [--no-v4l2-scan]
  capture_center.py preview --socket PATH --target SERIAL [--width W] [--height H] [--no-mirror]

monitor
  Runs `pw-dump --monitor`, keeps the PipeWire graph in memory, and prints one compact
  JSON snapshot line to stdout whenever the result changes. Nothing is written anywhere
  else.

  A capture is a running link from a source node into an application's input stream:
    Audio/Source*  -> Stream/Input/Audio   microphone
    Video/Source   -> Stream/Input/Video   camera, or screen sharing when the source is
                                           not a camera device (portal screencast streams)
  Apps that open /dev/video* directly, outside PipeWire, are found by scanning /proc.

preview
  Shows the camera in the panel. `gst-launch-1.0` reads the camera through PipeWire (so
  the app already using it keeps working) and writes scaled RGBA frames to this process,
  which serves them to Noctalia's ui.pixelStream over the Unix socket at PATH. The only
  file it creates is that socket, removed on exit. It exits a few seconds after Noctalia
  disconnects (the panel closed), and prints status lines: {"preview": "ready"} and
  {"preview": "error", "detail": ...}.
"""

import argparse
import array
import fcntl
import json
import mmap
import os
import selectors
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

SCAN_INTERVAL_S = 3.0
# Coalesce the bursts pw-dump prints when a stream starts or stops.
SETTLE_S = 0.15
RESTART_DELAY_S = 2.0

# application.name of the preview's own camera stream, so the monitor never reports it.
PREVIEW_APP_NAME = "capture-center-preview"
PIPEWIRE_DAEMONS = {"pipewire", "wireplumber", "pipewire-pulse"}

NODE = "PipeWire:Interface:Node"
LINK = "PipeWire:Interface:Link"
CLIENT = "PipeWire:Interface:Client"
METADATA = "PipeWire:Interface:Metadata"


# ── Graph ────────────────────────────────────────────────────────────────────


def apply_batch(objects, batch):
    """Applies one pw-dump batch. A removed object arrives as {"id": n, "info": null}."""
    for obj in batch:
        oid = obj.get("id")
        if oid is None:
            continue
        if "type" not in obj:
            objects.pop(oid, None)
        elif obj["type"] == METADATA and oid in objects and obj.get("metadata") is not None:
            # Metadata updates may carry only the changed keys; a null value removes one.
            merged = {(e.get("subject"), e.get("key")): e for e in objects[oid].get("metadata") or []}
            for entry in obj["metadata"]:
                key = (entry.get("subject"), entry.get("key"))
                if entry.get("value") is None:
                    merged.pop(key, None)
                else:
                    merged[key] = entry
            obj["metadata"] = list(merged.values())
            objects[oid] = obj
        else:
            objects[oid] = obj


def props(obj):
    info = (obj or {}).get("info") or {}
    return info.get("props") or {}


def is_camera_source(p):
    return (
        "device.api" in p
        or "api.v4l2.path" in p
        or "api.libcamera.path" in p
        or p.get("media.role") == "Camera"
    )


def is_internal_stream(p):
    """Plumbing that is not an application: filter chains and loopbacks, peak meters,
    and the preview companion."""
    return (
        "node.link-group" in p
        or p.get("stream.monitor") is True
        or p.get("resample.peaks") is True
        or p.get("application.name") == PREVIEW_APP_NAME
    )


def volume_of(node):
    params = ((node.get("info") or {}).get("params") or {}).get("Props") or []
    for entry in params:
        volumes = entry.get("channelVolumes") if isinstance(entry, dict) else None
        if volumes:
            # channelVolumes is linear; wpctl and mixers show the cubic scale.
            cubic = (sum(volumes) / len(volumes)) ** (1 / 3)
            return round(cubic * 100), entry.get("mute") is True
    return None, None


def default_target(objects, key):
    for obj in objects.values():
        if obj.get("type") == METADATA and (obj.get("props") or {}).get("metadata.name") == "default":
            for entry in obj.get("metadata") or []:
                value = entry.get("value")
                if entry.get("subject") == 0 and entry.get("key") == key and isinstance(value, dict):
                    return value.get("name")
    return None


def app_for(objects, node):
    """Application identity for a stream node, filling gaps from its owning client."""
    p = props(node)
    c = props(objects.get(p.get("client.id")))

    def pick(key):
        return p.get(key) if p.get(key) is not None else c.get(key)

    name = pick("application.name") or p.get("node.description") or p.get("node.name") or "?"
    binary = pick("application.process.binary")
    try:
        pid = int(pick("application.process.id"))
    except (TypeError, ValueError):
        pid = None
    return {
        "key": f"pid:{pid}" if pid else f"name:{name.lower()}",
        "name": name,
        "binary": binary,
        "pid": pid,
        "icon": pick("application.icon-name") or pick("pipewire.access.portal.app_id") or binary or name.lower(),
    }


class AppSet:
    def __init__(self):
        self.apps = {}

    def add(self, app, source=None):
        existing = self.apps.setdefault(app["key"], dict(app, sources=set()))
        if source is not None:
            existing["sources"].add(source)

    def result(self):
        apps = sorted(self.apps.values(), key=lambda a: a["name"].lower())
        return [dict(a, sources=sorted(a["sources"])) for a in apps]


def held_directly(p, held):
    """Whether an app holds this camera's /dev/video* outside PipeWire."""
    if p.get("api.v4l2.path"):
        return p["api.v4l2.path"] in held
    # libcamera does not name the /dev/video* nodes it uses, so any direct holder counts.
    return bool(held) and "api.libcamera.path" in p


def snapshot(objects, direct_camera):
    camera, mic, screen = AppSet(), AppSet(), AppSet()

    for link in objects.values():
        # Only active links carry media; paused, negotiating, or failed ones do not.
        if link.get("type") != LINK or not link.get("info") or link["info"].get("state") != "active":
            continue
        out = objects.get(link["info"].get("output-node-id"))
        sink = objects.get(link["info"].get("input-node-id"))
        if out is None or sink is None:
            continue
        ip, op = props(sink), props(out)
        in_class, out_class = ip.get("media.class") or "", op.get("media.class") or ""
        if not in_class.startswith("Stream/Input/") or is_internal_stream(ip):
            continue
        # A corked stream (a muted call, a paused recorder) holds the device but is not capturing.
        if (sink.get("info") or {}).get("state") != "running" or ip.get("pulse.corked") is True:
            continue
        app = app_for(objects, sink)
        if in_class == "Stream/Input/Audio" and out_class.startswith("Audio/Source"):
            mic.add(app, out["id"])
        elif in_class == "Stream/Input/Video" and out_class == "Video/Source":
            (camera if is_camera_source(op) else screen).add(app, out["id"])

    held = set()
    for app in direct_camera:
        held.update(app["devices"])
        camera.add({k: v for k, v in app.items() if k != "devices"})

    default_source = default_target(objects, "default.audio.source")
    sources, cameras, default = [], [], None
    for node in objects.values():
        if node.get("type") != NODE:
            continue
        p = props(node)
        media_class = p.get("media.class")
        if media_class in ("Audio/Source", "Audio/Source/Virtual"):
            volume, muted = volume_of(node)
            entry = {
                "id": node["id"],
                "name": p.get("node.name"),
                "description": p.get("node.description") or p.get("node.nick") or p.get("node.name") or str(node["id"]),
                "isDefault": p.get("node.name") is not None and p.get("node.name") == default_source,
                "volume": volume,
                "muted": muted,
            }
            sources.append(entry)
            if entry["isDefault"]:
                default = entry
        elif media_class == "Video/Source" and is_camera_source(p):
            cameras.append({
                "id": node["id"],
                "serial": p.get("object.serial"),
                "description": p.get("node.description") or p.get("node.name") or str(node["id"]),
                "path": p.get("api.v4l2.path"),
                "state": (node.get("info") or {}).get("state"),
                "heldDirectly": held_directly(p, held),
            })
    sources.sort(key=lambda s: s["description"].lower())
    cameras.sort(key=lambda c: c["id"])

    return {
        "camera": {"apps": camera.result(), "devices": cameras},
        "mic": {"apps": mic.result(), "sources": sources, "default": default},
        "screen": {"apps": screen.result()},
    }


# ── Direct V4L2 users ────────────────────────────────────────────────────────


def scan_direct_camera():
    """Processes holding /dev/video* open, other than PipeWire (reported from the graph)."""
    own = os.getpid()
    found = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit() or int(entry) == own:
            continue
        fd_dir = f"/proc/{entry}/fd"
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue  # gone, or another user's process
        devices = set()
        for fd in fds:
            try:
                target = os.readlink(f"{fd_dir}/{fd}")
            except OSError:
                continue
            if target.startswith("/dev/video"):
                devices.add(target)
        if not devices:
            continue
        try:
            with open(f"/proc/{entry}/comm", encoding="utf-8", errors="replace") as f:
                comm = f.read().strip()
        except OSError:
            continue
        if comm in PIPEWIRE_DAEMONS:
            continue
        pid = int(entry)
        # `devices` marks the held cameras, which the panel keeps its preview off: a second
        # opener through PipeWire can stall the device for this app (seen with apple-isp).
        found.append({"key": f"pid:{pid}", "name": comm, "binary": comm, "pid": pid, "icon": comm,
                      "devices": sorted(devices)})
    found.sort(key=lambda a: a["pid"])
    return found


# ── Monitor loop ─────────────────────────────────────────────────────────────


def emit(payload, last):
    line = json.dumps(payload, separators=(",", ":"), sort_keys=True)
    if line != last:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()
    return line


def monitor(scan_v4l2):
    last = None
    direct = scan_direct_camera() if scan_v4l2 else []
    next_scan = time.monotonic() + SCAN_INTERVAL_S

    while True:
        objects = {}
        ready = False
        try:
            child = subprocess.Popen(
                ["pw-dump", "--monitor", "--no-colors"],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            )
        except OSError as error:
            last = emit({"error": f"pw-dump: {error.strerror}"}, last)
            time.sleep(RESTART_DELAY_S)
            continue

        selector = selectors.DefaultSelector()
        selector.register(child.stdout, selectors.EVENT_READ)
        pending, batch, dirty_since = b"", None, None
        eof = False
        while not eof:
            now = time.monotonic()
            deadline = next_scan if dirty_since is None else min(next_scan, dirty_since + SETTLE_S)
            for _key, _mask in selector.select(timeout=max(0.0, deadline - now)):
                chunk = os.read(child.stdout.fileno(), 65536)
                if not chunk:
                    eof = True
                    break
                pending += chunk
                *lines, pending = pending.split(b"\n")
                for raw in lines:
                    line = raw.decode("utf-8", "replace")
                    # Each batch is a JSON array whose brackets sit alone at column 0.
                    if line == "[":
                        batch = [line]
                    elif batch is not None:
                        batch.append(line)
                        if line == "]":
                            try:
                                apply_batch(objects, json.loads("\n".join(batch)))
                                ready = True
                            except (ValueError, AttributeError):
                                pass
                            batch = None
                            dirty_since = dirty_since or time.monotonic()

            now = time.monotonic()
            if scan_v4l2 and now >= next_scan:
                next_scan = now + SCAN_INTERVAL_S
                found = scan_direct_camera()
                if found != direct:
                    direct = found
                    dirty_since = dirty_since or now
            elif not scan_v4l2:
                next_scan = now + 3600
            if dirty_since is not None and (eof or now - dirty_since >= SETTLE_S):
                dirty_since = None
                if ready:
                    last = emit(snapshot(objects, direct), last)

        selector.close()
        child.wait()
        # PipeWire went away (restart, logout); report it and reconnect.
        last = emit({"error": "PipeWire connection lost"}, last)
        time.sleep(RESTART_DELAY_S)


# ── Camera preview ───────────────────────────────────────────────────────────

# Pixel stream protocol (Noctalia declarative UI docs, "Companion protocol"): little-endian
# u32 fields over a SOCK_SEQPACKET socket.
MSG_HELLO, MSG_REQUEST = 1, 2  # Noctalia -> companion
MSG_BUFFER, MSG_FRAME = 1, 2  # companion -> Noctalia
PROTOCOL_VERSION = 1

# No client for this long after the last one left (or since start): exit.
PREVIEW_IDLE_EXIT_S = 3.0
PREVIEW_FIRST_CLIENT_S = 10.0
# The camera has this long to deliver the first frame, and later each next one.
PREVIEW_FIRST_FRAME_S = 8.0


def say(payload):
    try:
        sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
        sys.stdout.flush()
    except OSError:
        pass


class Preview:
    def __init__(self, path, target, width, height, mirror):
        self.path = path
        self.width, self.height = width, height
        self.frame_size = width * height * 4
        self.stopped = threading.Event()
        self.condition = threading.Condition()
        self.latest = None
        self.version = 0
        self.error = None
        argv = [
            "gst-launch-1.0", "-q",
            "pipewiresrc", f"target-object={target}", "client-name=capture-center-preview",
            "stream-properties=props,application.name=capture-center-preview",
            "!", "videoconvert", "!", "videoscale",
        ]
        if mirror:
            argv += ["!", "videoflip", "method=horizontal-flip"]
        argv += [
            "!", f"video/x-raw,format=RGBA,width={width},height={height},pixel-aspect-ratio=1/1",
            "!", "fdsink", "fd=1", "sync=false",
        ]
        self.child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def capture(self):
        """Keeps only the newest frame; the shell paces delivery, so older ones are dropped."""
        stream = self.child.stdout
        while not self.stopped.is_set():
            frame = bytearray(self.frame_size)
            view, got = memoryview(frame), 0
            while got < self.frame_size:
                n = stream.readinto(view[got:])
                if not n:
                    break
                got += n
            if got < self.frame_size:
                break
            with self.condition:
                first = self.latest is None
                self.latest = frame
                self.version += 1
                self.condition.notify_all()
            if first:
                say({"preview": "ready"})
        if not self.stopped.is_set():
            detail = self.child.stderr.read(4096).decode("utf-8", "replace").strip()
            self.fail(detail or "The camera stopped")

    def fail(self, detail):
        if self.error is None:
            self.error = detail
            say({"preview": "error", "detail": detail})
        self.stop()

    def stop(self):
        self.stopped.set()
        with self.condition:
            self.condition.notify_all()

    def receive(self, client, deadline=None):
        """One protocol message as (kind, value), or None on timeout, close, or garbage."""
        while not self.stopped.is_set():
            if deadline is not None and time.monotonic() >= deadline:
                return None
            try:
                data, ancillary, flags, _ = client.recvmsg(8, socket.CMSG_SPACE(16))
            except socket.timeout:
                continue
            # Noctalia never sends descriptors; close any before rejecting the message.
            for level, kind, value in ancillary:
                if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                    fds = array.array("i")
                    fds.frombytes(value[: len(value) - len(value) % fds.itemsize])
                    for fd in fds:
                        os.close(fd)
            if len(data) != 8 or ancillary or flags & (socket.MSG_TRUNC | socket.MSG_CTRUNC):
                return None
            return struct.unpack("<II", data)
        return None

    def serve_client(self, client):
        if self.receive(client, deadline=time.monotonic() + 2) != (MSG_HELLO, PROTOCOL_VERSION):
            return
        memfd = os.memfd_create("capture-center-preview", os.MFD_CLOEXEC | os.MFD_ALLOW_SEALING)
        try:
            os.ftruncate(memfd, self.frame_size)
            fcntl.fcntl(memfd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SEAL)
            with mmap.mmap(memfd, self.frame_size) as buffer:
                attached, sent = False, -1
                # Each REQUEST also releases the buffer of the previous FRAME, so one buffer
                # is enough: it is only written between a REQUEST and the FRAME answering it.
                while self.receive(client) == (MSG_REQUEST, 0):
                    with self.condition:
                        # A stalled camera keeps gst-launch alive without frames, and this wait
                        # would never notice the shell leaving; give up so the camera turns off.
                        stall = time.monotonic() + PREVIEW_FIRST_FRAME_S
                        while not self.stopped.is_set() and (self.latest is None or self.version == sent):
                            if time.monotonic() >= stall:
                                self.fail("The camera stopped delivering frames")
                                return
                            self.condition.wait(0.5)
                        if self.stopped.is_set():
                            return
                        frame, sent = self.latest, self.version
                    buffer[:] = frame
                    if not attached:
                        header = struct.pack("<IIII", MSG_BUFFER, 0, self.width, self.height)
                        rights = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [memfd]))]
                        client.sendmsg([header], rights)
                        attached = True
                    client.send(struct.pack("<II", MSG_FRAME, 0))
        finally:
            os.close(memfd)

    def serve(self):
        # Only this user's Noctalia may connect: the socket is 0600 inside a 0700 directory,
        # and the peer's uid is checked again on accept.
        os.makedirs(os.path.dirname(self.path), mode=0o700, exist_ok=True)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            server.bind(self.path)
            os.chmod(self.path, 0o600)
            server.listen(1)
            server.settimeout(0.25)
            started = last_seen = time.monotonic()
            ever_connected = False
            while not self.stopped.is_set():
                now = time.monotonic()
                if self.latest is None and now - started > PREVIEW_FIRST_FRAME_S:
                    self.fail("The camera did not deliver a frame")
                    break
                idle_limit = PREVIEW_IDLE_EXIT_S if ever_connected else PREVIEW_FIRST_CLIENT_S
                if now - last_seen > idle_limit:
                    break
                try:
                    client, _ = server.accept()
                except socket.timeout:
                    continue
                with client:
                    creds = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
                    if struct.unpack("3i", creds)[1] != os.geteuid():
                        continue
                    ever_connected = True
                    client.settimeout(0.25)
                    try:
                        self.serve_client(client)
                    except OSError:
                        pass
                    last_seen = time.monotonic()
        finally:
            server.close()
            try:
                os.unlink(self.path)
            except FileNotFoundError:
                pass

    def run(self):
        reader = threading.Thread(target=self.capture, daemon=True)
        reader.start()
        try:
            self.serve()
        finally:
            self.stop()
            if self.child.poll() is None:
                self.child.terminate()
                try:
                    self.child.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    self.child.kill()
            reader.join(timeout=2)


def preview(args):
    if not (0 < args.width <= 4096 and 0 < args.height <= 4096 and args.width * args.height <= 4194304):
        say({"preview": "error", "detail": "Invalid preview size"})
        return 2
    try:
        session = Preview(args.socket, args.target, args.width, args.height, not args.no_mirror)
    except OSError as error:
        say({"preview": "error", "detail": f"gst-launch-1.0: {error.strerror}"})
        return 1
    signal.signal(signal.SIGTERM, lambda *_: session.stop())
    session.run()
    return 0


def main(argv):
    # Noctalia closes our stdout when the entry reloads; exit quietly then.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    if len(argv) >= 2 and argv[1] == "monitor":
        try:
            monitor(scan_v4l2="--no-v4l2-scan" not in argv[2:])
        except KeyboardInterrupt:
            pass
        return 0
    if len(argv) >= 2 and argv[1] == "preview":
        parser = argparse.ArgumentParser(prog="capture_center.py preview")
        parser.add_argument("--socket", required=True)
        parser.add_argument("--target", required=True, help="camera node serial or name")
        parser.add_argument("--width", type=int, default=640)
        parser.add_argument("--height", type=int, default=360)
        parser.add_argument("--no-mirror", action="store_true")
        return preview(parser.parse_args(argv[2:]))
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
