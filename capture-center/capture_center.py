#!/usr/bin/env python3
"""Capture Center companion. Standard library only.

Usage:
  capture_center.py monitor [--no-v4l2-scan]
  capture_center.py stop-sharing ID SERIAL
  capture_center.py preview --socket PATH --target SERIAL [--width W] [--height H] [--no-mirror]

monitor
  Runs `pw-dump --monitor`, keeps the PipeWire graph in memory, and prints one compact
  JSON snapshot line to stdout whenever the result changes. Nothing is written anywhere
  else.

  A capture is a running link from a source node into an application's input stream:
    Audio/Source*  -> Stream/Input/Audio   microphone
    Video/Source   -> Stream/Input/Video   camera or explicitly marked screen capture
  Apps that open /dev/video* directly, outside PipeWire, are found by scanning /proc.

preview
  Shows the camera in the panel. `gst-launch-1.0` reads the camera through PipeWire (so
  the app already using it keeps working) and writes scaled RGBA frames to this process,
  which serves them to Noctalia's ui.pixelStream over the Unix socket at PATH. The only
  file it creates is that socket, removed on exit. It exits a few seconds after Noctalia
  disconnects (the panel closed), and prints status lines: {"preview": "ready"} and
  {"preview": "error", "detail": ...}.
"""

import errno
import json
import os
import select
import signal
import sys
import time

# The preview's modules (socket, mmap, threading, ...) are imported in preview(), so the
# always-running monitor does not carry them.

SCAN_INTERVAL_S = 3.0
# Coalesce the bursts pw-dump prints when a stream starts or stops.
SETTLE_S = 0.15
RESTART_DELAY_S = 2.0
# A pw-dump batch larger than this is not PipeWire output; drop it rather than grow.
MAX_BATCH_BYTES = 32 * 1024 * 1024

# application.name of the preview's own camera stream, so the monitor never reports it.
PREVIEW_APP_NAME = "capture-center-preview"
# The virtual camera: the node apps pick, and its own stream reading the real camera.
VCAM_NODE_NAME = "capture-center-camera"
VCAM_INPUT_APP_NAME = "capture-center-camera-input"
INTERNAL_APP_NAMES = {PREVIEW_APP_NAME, VCAM_INPUT_APP_NAME}
PIPEWIRE_DAEMONS = {"pipewire", "wireplumber", "pipewire-pulse"}

NODE = "PipeWire:Interface:Node"
LINK = "PipeWire:Interface:Link"
CLIENT = "PipeWire:Interface:Client"
METADATA = "PipeWire:Interface:Metadata"


# ── Graph ────────────────────────────────────────────────────────────────────


# Only the objects and fields a snapshot reads are kept. pw-dump sends every object in
# full (ports, modules, factories, devices, node formats and prop info), and storing all
# of it costs several times the memory of what is used.
KEPT_NODE_CLASSES = ("Audio/Source", "Video/Source", "Stream/Input/")
KEPT_PROPS = frozenset({
    "media.class", "media.role", "node.name", "node.description", "node.nick",
    "object.serial", "client.id", "device.api", "api.v4l2.path", "api.libcamera.path",
    "node.link-group", "stream.monitor", "resample.peaks", "pulse.corked",
    "pipewire.access.portal.app_id",
})
DEFAULT_SOURCE_KEY = "default.audio.source"


def kept_props(p):
    return {k: v for k, v in p.items() if k in KEPT_PROPS or k.startswith("application.")}


def slim(obj, previous):
    """The compact form of a pw-dump object, or None when snapshots never read it."""
    kind, oid = obj.get("type"), obj["id"]
    info = obj.get("info") if isinstance(obj.get("info"), dict) else {}
    p = info.get("props") if isinstance(info.get("props"), dict) else {}
    if kind == NODE:
        if not str(p.get("media.class") or "").startswith(KEPT_NODE_CLASSES):
            return None
        volume = []
        for entry in (info.get("params") or {}).get("Props") or []:
            if isinstance(entry, dict) and entry.get("channelVolumes"):
                volume = [{"channelVolumes": entry["channelVolumes"], "mute": entry.get("mute")}]
                break
        return {"type": kind, "id": oid,
                "info": {"state": info.get("state"), "props": kept_props(p), "params": {"Props": volume}}}
    if kind == LINK:
        return {"type": kind, "id": oid, "info": {
            "state": info.get("state"),
            "output-node-id": info.get("output-node-id"),
            "input-node-id": info.get("input-node-id"),
        }}
    if kind == CLIENT:
        return {"type": kind, "id": oid, "info": {"props": kept_props(p)}}
    if kind == METADATA:
        # Only the "default" metadata (the default devices) matters. Updates may carry just
        # the changed keys, and a null value removes one.
        name = (obj.get("props") or {}).get("metadata.name")
        if name is None and previous is not None:
            name = "default"  # only the default metadata is ever kept
        if name != "default":
            return None
        entries = previous["metadata"] if previous is not None else []
        for entry in obj.get("metadata") or []:
            if isinstance(entry, dict) and entry.get("subject") == 0 and entry.get("key") == DEFAULT_SOURCE_KEY:
                value = entry.get("value")
                entries = [] if value is None else [{"subject": 0, "key": DEFAULT_SOURCE_KEY, "value": value}]
        return {"type": kind, "id": oid, "props": {"metadata.name": "default"}, "metadata": entries}
    return None


def apply_batch(objects, batch):
    """Applies one pw-dump batch. A removed object arrives as {"id": n, "info": null}."""
    for obj in batch if isinstance(batch, list) else []:
        if not isinstance(obj, dict) or obj.get("id") is None:
            continue
        oid = obj["id"]
        kept = None if "type" not in obj else slim(obj, objects.get(oid))
        if kept is None:
            objects.pop(oid, None)
        else:
            objects[oid] = kept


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
    the preview companion, and the virtual camera's own input."""
    return (
        "node.link-group" in p
        or p.get("stream.monitor") is True
        or p.get("resample.peaks") is True
        or p.get("application.name") in INTERNAL_APP_NAMES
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


def find_vcam_node(objects):
    for node in objects.values():
        p = props(node)
        if node.get("type") == NODE and p.get("node.name") == VCAM_NODE_NAME and p.get("media.class") == "Video/Source":
            return node
    return None


def vcam_in_demand(objects, vcam_id):
    """Whether anything reads the virtual camera: an app, or the panel's preview."""
    for link in objects.values():
        info = link.get("info") or {}
        if link.get("type") != LINK or info.get("output-node-id") != vcam_id or info.get("state") != "active":
            continue
        sink = objects.get(info.get("input-node-id"))
        if props(sink).get("media.class") == "Stream/Input/Video" and (sink.get("info") or {}).get("state") == "running":
            return True
    return False


def snapshot(objects, direct_camera, vcam=None):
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
            if is_camera_source(op):
                camera.add(app, out["id"])
            elif op.get("media.role") == "Screen" and type(op.get("object.serial")) is int:
                # Unknown video sources must never become targets for pw-cli destroy.
                screen.add(app, out["id"])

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
        elif (media_class == "Video/Source" and is_camera_source(p)
              and p.get("node.name") and p["node.name"] != VCAM_NODE_NAME):
            cameras.append({
                "id": node["id"],
                "name": p.get("node.name"),
                "serial": p.get("object.serial"),
                "description": p.get("node.description") or p.get("node.name") or str(node["id"]),
                "path": p.get("api.v4l2.path"),
                "state": (node.get("info") or {}).get("state"),
                "heldDirectly": held_directly(p, held),
            })
    sources.sort(key=lambda s: s["description"].lower())
    cameras.sort(key=lambda c: c["id"])

    shares = screen.result()
    for app in shares:
        app["streams"] = [{"id": oid, "serial": props(objects[oid])["object.serial"]}
                          for oid in app.pop("sources")]
    result = {
        "camera": {"apps": camera.result(), "devices": cameras},
        "mic": {"apps": mic.result(), "sources": sources, "default": default},
        "screen": {"apps": shares},
    }
    if vcam is not None:
        result["camera"]["virtual"] = vcam
    return result


def stop_sharing(oid, serial):
    """Revalidate the active stream immediately before acting. PipeWire reuses node IDs."""
    import subprocess

    objects = {}
    apply_batch(objects, json.loads(subprocess.check_output(["pw-dump"])))
    for app in snapshot(objects, [])["screen"]["apps"]:
        if {"id": oid, "serial": serial} in app["streams"]:
            return subprocess.call(["pw-cli", "destroy", str(oid)])
    print("The selected screen share is no longer active", file=sys.stderr)
    return 1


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


# ── Virtual camera control (in the monitor) ─────────────────────────────────

# After the last reader of the virtual camera leaves, the real camera stays on this long,
# so a quick reconnect (an app switching devices, the menu reopening) does not cycle it.
VCAM_STOP_GRACE_S = 2.0
# A crashed or failed camera helper is restarted after this long.
VCAM_RESPAWN_S = 5.0
# After the real camera fails to start, wait this long before trying it again.
VCAM_INPUT_RETRY_S = 5.0
# While the camera is on, how often to check whether the menu picked another camera.
VCAM_SOURCE_CHECK_S = 0.5


def read_framing(path):
    """The framing file the panel writes: {"zoom", "x", "y", "source"}; {} if unreadable."""
    try:
        with open(path, encoding="utf-8") as f:
            value = json.load(f)
    except (OSError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


class VirtualCamera:
    """Runs `capture_center.py vcam`, which publishes the virtual camera, and turns the
    real camera on behind it only while something reads it. The helper is a separate
    process because it loads GStreamer: a fault there never stops the indicators."""

    def __init__(self, framing_path):
        self.framing_path = framing_path
        self.pid = None
        self.cmd_fd = None
        self.out_fd = None
        self.pending = b""
        self.last_detail = None
        self.ready = False
        self.reported = False
        self.fatal = False
        self.error = None
        self.input_serial = None  # the real camera the helper reads, when one is on
        self.live = False
        self.idle_since = None
        self.retry_at = 0.0
        self.spawn_at = 0.0
        self.source_check_at = 0.0
        self.wanted = False
        self.framing_mtime = None
        self.source_name = None

    # Helper process.

    def spawn(self, now):
        if self.pid is not None or self.fatal or now < self.spawn_at:
            return
        cmd_r, cmd_w = os.pipe()
        out_r, out_w = os.pipe()
        try:
            self.pid = os.posix_spawn(
                sys.executable, [sys.executable, "-I", os.path.abspath(__file__), "vcam", "--framing", self.framing_path], os.environ,
                file_actions=[
                    (os.POSIX_SPAWN_DUP2, cmd_r, 0),
                    (os.POSIX_SPAWN_DUP2, out_w, 1),
                    # Tracebacks land with the status lines; the last one becomes the error.
                    (os.POSIX_SPAWN_DUP2, out_w, 2),
                ],
                setsigdef=(signal.SIGPIPE,),
            )
        except OSError as error:
            os.close(cmd_w)
            os.close(out_r)
            self.error = f"virtual camera: {error.strerror or error}"
            self.spawn_at = now + VCAM_RESPAWN_S
            return
        finally:
            os.close(cmd_r)
            os.close(out_w)
        self.cmd_fd, self.out_fd = cmd_w, out_r
        self.pending, self.last_detail, self.ready, self.reported = b"", None, False, False

    def close(self):
        """Stops the helper; returns its exit code like reap()."""
        if self.cmd_fd is not None:
            os.close(self.cmd_fd)  # EOF tells the helper to exit
        if self.out_fd is not None:
            os.close(self.out_fd)
        code = reap(self.pid) if self.pid is not None else None
        self.pid = self.cmd_fd = self.out_fd = None
        self.ready = self.live = self.wanted = False
        self.input_serial = self.idle_since = None
        return code

    def send(self, line):
        try:
            os.write(self.cmd_fd, (line + "\n").encode())
            return True
        except OSError:
            return False  # the helper is gone; its output reaching EOF restarts it

    def read(self, now):
        """Handles the helper's status lines. Returns True when the published state changed."""
        try:
            chunk = os.read(self.out_fd, 4096)
        except OSError:
            chunk = b""
        if not chunk:
            detail = self.last_detail
            code = self.close()
            self.spawn_at = now + VCAM_RESPAWN_S
            if not self.fatal and code is not None and code < 0:
                self.error = f"The virtual camera helper was stopped (signal {-code}); restarting it"
            elif not self.fatal and not self.reported:
                # A crash leaves its traceback's last line; a reported error is already set.
                self.error = (detail if code else None) or "The virtual camera stopped; restarting it"
            return True
        changed = False
        *lines, self.pending = (self.pending + chunk).split(b"\n")
        self.pending = self.pending[-4096:]
        for raw in lines:
            line = raw.decode("utf-8", "replace").strip()
            try:
                status = json.loads(line)
            except ValueError:
                status = None
            if not isinstance(status, dict) or "vcam" not in status:
                if line:
                    self.last_detail = line[:300]
                continue
            kind, detail = status.get("vcam"), status.get("detail")
            if kind == "ready":
                self.ready, self.error = True, None
            elif kind == "live":
                self.live, self.error = True, None
            elif kind == "input-error":
                # The real camera failed; the helper has stopped reading it.
                self.input_serial, self.live = None, False
                self.error = str(detail or "The camera failed")
                self.retry_at = now + VCAM_INPUT_RETRY_S
            elif kind == "error":
                self.error, self.reported = str(detail or "The virtual camera failed"), True
                self.fatal = self.fatal or status.get("fatal") is True
            changed = True
        return changed

    # Decisions.

    def source(self, cameras):
        """Pin even the automatic first choice so hotplug cannot redirect an active call."""
        try:
            mtime = os.stat(self.framing_path).st_mtime_ns
        except OSError:
            mtime = None
        if mtime != self.framing_mtime:
            self.framing_mtime = mtime
            name = read_framing(self.framing_path).get("source")
            if isinstance(name, str) and name:
                self.source_name = name
        if self.source_name is None and cameras:
            self.source_name = cameras[0]["name"]
        if not self.source_name:
            return None
        for camera in cameras:
            if camera["name"] == self.source_name:
                return camera
        return None

    def update(self, objects, cameras, now):
        """Turns the real camera on or off for the current graph. Returns True when the
        published state changed."""
        self.spawn(now)
        before = self.info()
        node = find_vcam_node(objects)
        wanted = node is not None and self.ready and vcam_in_demand(objects, node["id"])
        self.wanted = wanted
        source = self.source(cameras)
        # Never open a camera an app holds outside PipeWire (see held_directly).
        usable = source is not None and not source["heldDirectly"] and isinstance(source["serial"], int)
        if self.retry_at and now >= self.retry_at:
            self.retry_at = 0.0
        if wanted and usable:
            self.idle_since = None
            if self.input_serial != source["serial"] and not self.retry_at:
                if self.send(f"start {source['serial']}"):
                    self.input_serial, self.live = source["serial"], False
        elif self.input_serial is not None:
            if not usable:
                self.stop()
            else:
                self.idle_since = self.idle_since or now
                if now - self.idle_since >= VCAM_STOP_GRACE_S:
                    self.stop()
        return self.info() != before

    def stop(self):
        self.send("stop")
        self.input_serial, self.live, self.idle_since = None, False, None

    def expire(self, now):
        """Runs the timers that need no graph: restarting the helper, ending a retry wait,
        and turning off a camera nothing has read for the grace period."""
        self.spawn(now)
        if self.retry_at and now >= self.retry_at:
            self.retry_at = 0.0
        if self.idle_since is not None and now - self.idle_since >= VCAM_STOP_GRACE_S:
            self.stop()
        if now >= self.source_check_at:
            # A camera picked in the menu changes no PipeWire object, only the framing
            # file; the update() that follows reads it.
            self.source_check_at = now + VCAM_SOURCE_CHECK_S

    def next_wakeup(self):
        """When update() has something time-based to do, else None."""
        times = []
        if self.idle_since is not None:
            times.append(self.idle_since + VCAM_STOP_GRACE_S)
        if self.pid is None and not self.fatal:
            times.append(self.spawn_at)
        if self.retry_at:
            times.append(self.retry_at)
        if self.wanted or self.input_serial is not None:
            times.append(self.source_check_at)
        return min(times) if times else None

    def info(self, objects=None):
        node = find_vcam_node(objects) if objects is not None else None
        entry = {"ready": self.ready, "live": self.live, "error": self.error}
        if node is not None:
            entry["id"] = node["id"]
            entry["serial"] = props(node).get("object.serial")
        if self.source_name:
            entry["source"] = self.source_name
        return entry


# ── Monitor loop ─────────────────────────────────────────────────────────────


def emit(payload, last):
    line = json.dumps(payload, separators=(",", ":"), sort_keys=True)
    if line != last:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()
    return line


def read_batches(fd, state):
    """Reads what pw-dump has written and yields each complete batch, decoded."""
    chunk = os.read(fd, 65536)
    if not chunk:
        raise EOFError
    *lines, state["pending"] = (state["pending"] + chunk).split(b"\n")
    for line in lines:
        # Each batch is a JSON array whose brackets sit alone at column 0.
        if line == b"[":
            state["batch"], state["size"] = [line], 1
        elif state["batch"] is not None:
            state["batch"].append(line)
            state["size"] += len(line) + 1
            if line == b"]":
                raw, state["batch"] = b"\n".join(state["batch"]), None
                try:
                    yield json.loads(raw)
                except ValueError:
                    pass
            elif state["size"] > MAX_BATCH_BYTES:
                state["batch"] = None
    if len(state["pending"]) > MAX_BATCH_BYTES:
        state["pending"], state["batch"] = b"", None


def spawn_pw_dump():
    """Starts `pw-dump --monitor` and returns (pid, read end of its stdout). posix_spawn
    rather than subprocess, whose import alone is about a tenth of this process's memory."""
    read_fd, write_fd = os.pipe()
    devnull = os.open(os.devnull, os.O_RDWR)
    try:
        pid = os.posix_spawnp(
            "pw-dump", ["pw-dump", "--monitor", "--no-colors"], os.environ,
            file_actions=[
                (os.POSIX_SPAWN_DUP2, devnull, 0),
                (os.POSIX_SPAWN_DUP2, write_fd, 1),
                (os.POSIX_SPAWN_DUP2, devnull, 2),
            ],
            # Python ignores SIGPIPE; pw-dump must not, or it outlives a closed pipe.
            setsigdef=(signal.SIGPIPE,),
        )
    except OSError:
        os.close(read_fd)
        raise
    finally:
        os.close(write_fd)
        os.close(devnull)
    return pid, read_fd


def reap(pid):
    """Stops a child and waits for it, killing it if it ignores SIGTERM for 2 s. Returns its
    exit code (negative for a signal), or None if it could not be collected."""
    for sig, grace in ((signal.SIGTERM, 2.0), (signal.SIGKILL, None)):
        try:
            done, status = os.waitpid(pid, os.WNOHANG)
            if done:
                return os.waitstatus_to_exitcode(status)
            os.kill(pid, sig)
        except ChildProcessError:
            return None
        end = time.monotonic() + (grace or 5.0)
        while time.monotonic() < end:
            try:
                done, status = os.waitpid(pid, os.WNOHANG)
                if done:
                    return os.waitstatus_to_exitcode(status)
            except ChildProcessError:
                return None
            time.sleep(0.02)
    return None


def watch_pipewire(scan_v4l2, direct, last, vcam):
    """One pw-dump session: emits snapshots until PipeWire goes away. Returns (direct, last)."""
    objects, ready = {}, False
    # Without the /proc scan there is nothing to wake up for but pw-dump.
    interval = SCAN_INTERVAL_S if scan_v4l2 else 3600.0
    next_scan = time.monotonic() + interval
    pid, fd = spawn_pw_dump()
    try:
        state = {"pending": b"", "batch": None, "size": 0}
        dirty_since, eof = None, False
        while not eof:
            now = time.monotonic()
            deadline = next_scan if dirty_since is None else min(next_scan, dirty_since + SETTLE_S)
            watched = [fd]
            if vcam is not None:
                wakeup = vcam.next_wakeup()
                if wakeup is not None:
                    deadline = min(deadline, wakeup)
                if vcam.out_fd is not None:
                    watched.append(vcam.out_fd)
            readable, _, _ = select.select(watched, [], [], max(0.0, deadline - now))
            if vcam is not None and vcam.out_fd is not None and vcam.out_fd in readable:
                if vcam.read(time.monotonic()):
                    dirty_since = dirty_since or time.monotonic()
            if fd in readable:
                try:
                    for batch in read_batches(fd, state):
                        apply_batch(objects, batch)
                        ready = True
                        dirty_since = dirty_since or time.monotonic()
                except EOFError:
                    eof = True

            now = time.monotonic()
            if now >= next_scan:
                next_scan = now + interval
                found = scan_direct_camera() if scan_v4l2 else []
                if found != direct:
                    direct = found
                    dirty_since = dirty_since or now
            if vcam is not None and vcam.next_wakeup() is not None and now >= vcam.next_wakeup():
                vcam.expire(now)
                if ready:
                    dirty_since = 0.0  # publish right away; that runs vcam.update()
            if dirty_since is not None and (eof or now - dirty_since >= SETTLE_S):
                dirty_since = None
                if ready:
                    snap = snapshot(objects, direct)
                    if vcam is not None:
                        vcam.update(objects, snap["camera"]["devices"], now)
                        snap["camera"]["virtual"] = vcam.info(objects)
                    last = emit(snap, last)
    finally:
        os.close(fd)
        reap(pid)
    return direct, last


def monitor(scan_v4l2, framing_path=None):
    last = None
    direct = scan_direct_camera() if scan_v4l2 else []
    vcam = VirtualCamera(framing_path) if framing_path else None
    try:
        monitor_loop(scan_v4l2, direct, last, vcam)
    finally:
        if vcam is not None:
            vcam.close()


def monitor_loop(scan_v4l2, direct, last, vcam):
    while True:
        try:
            direct, last = watch_pipewire(scan_v4l2, direct, last, vcam)
            # PipeWire went away (restart, logout); report it and reconnect.
            last = emit({"error": "PipeWire connection lost"}, last)
        except OSError as error:
            if error.errno == errno.EPIPE:
                raise  # Noctalia closed our stdout: the entry stopped
            last = emit({"error": f"pw-dump: {error.strerror or error}"}, last)
        except Exception as error:  # noqa: BLE001 - keep reporting instead of dying silently
            last = emit({"error": f"Capture Center monitor: {type(error).__name__}: {error}"}, last)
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


def argparse_module():
    import argparse as module
    return module


def load_preview_modules():
    global argparse, array, fcntl, mmap, socket, struct, subprocess, threading
    import argparse
    import array
    import fcntl
    import mmap
    import socket
    import struct
    import subprocess
    import threading


def say(payload):
    try:
        sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
        sys.stdout.flush()
    except OSError:
        pass


def gst_has_element(name):
    try:
        return subprocess.run(["gst-inspect-1.0", "--exists", name], stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5,
                              check=False).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def remove_stale_sockets(directory):
    """Removes the sockets of companions that were killed before they could clean up. A
    socket file whose path no live socket is bound to (per /proc/net/unix) is stale."""
    try:
        with open("/proc/net/unix", encoding="utf-8", errors="replace") as f:
            bound = {fields[7].rstrip("\n") for fields in (line.split(None, 7) for line in f) if len(fields) == 8}
        names = os.listdir(directory)
    except OSError:
        return
    for name in names:
        path = os.path.join(directory, name)
        if name.startswith("preview-") and name.endswith(".sock") and path not in bound:
            try:
                os.unlink(path)
            except OSError:
                pass


class StartError(Exception):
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
        self.stderr_head = b""
        argv = [
            "gst-launch-1.0", "-q",
            "pipewiresrc", f"target-object={target}", "client-name=capture-center-preview",
            "stream-properties=props,application.name=capture-center-preview,node.dont-fallback=true,node.dont-reconnect=true",
        ]
        # videoconvertscale (GStreamer 1.22+) converts and scales in one pass, so no full
        # size RGBA copy of each camera frame is made: about half of gst-launch's memory.
        if gst_has_element("videoconvertscale"):
            argv += ["!", "videoconvertscale"]
        else:
            argv += ["!", "videoconvert", "!", "videoscale"]
        if mirror:
            argv += ["!", "videoflip", "method=horizontal-flip"]
        argv += [
            "!", f"video/x-raw,format=RGBA,width={width},height={height},pixel-aspect-ratio=1/1",
            "!", "fdsink", "fd=1", "sync=false",
        ]
        # Bound before the camera starts, so the socket is there by the time "ready" is.
        try:
            self.server = self.listen()
        except OSError as error:
            raise StartError(f"preview socket: {error.strerror or error}") from error
        try:
            self.child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                          stderr=subprocess.PIPE, bufsize=0)
        except OSError as error:
            self.close_server()
            raise StartError(f"gst-launch-1.0: {error.strerror or error}") from error

    def drain_stderr(self):
        """Reads gst-launch's stderr all along, so a chatty pipeline never blocks on a full
        pipe; the first 4 KiB (where an error starts) are kept for the error report."""
        fd = self.child.stderr.fileno()
        while True:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                return
            if not chunk:
                return
            if len(self.stderr_head) < 4096:
                self.stderr_head = (self.stderr_head + chunk)[:4096]

    def capture(self):
        """Keeps only the newest frame; the shell paces delivery, so older ones are dropped.
        Two buffers take turns, so no frame is allocated while the preview runs."""
        stream = self.child.stdout
        spare = bytearray(self.frame_size)
        while not self.stopped.is_set():
            got = 0
            with memoryview(spare) as view:
                while got < self.frame_size:
                    n = stream.readinto(view[got:])
                    if not n:
                        break
                    got += n
            if got < self.frame_size:
                break
            with self.condition:
                first = self.latest is None
                self.latest, spare = spare, (self.latest if self.latest is not None else bytearray(self.frame_size))
                self.version += 1
                self.condition.notify_all()
            if first:
                say({"preview": "ready"})
        if not self.stopped.is_set():
            # gst-launch exits right after its error message; wait for it to be read.
            self.stderr_reader.join(timeout=2)
            detail = self.stderr_head.decode("utf-8", "replace").strip()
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
                        # Copied under the lock: the capture thread refills the other buffer,
                        # never this one, until the lock is released.
                        buffer[:] = self.latest
                        sent = self.version
                    if not attached:
                        header = struct.pack("<IIII", MSG_BUFFER, 0, self.width, self.height)
                        rights = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [memfd]))]
                        client.sendmsg([header], rights)
                        attached = True
                    client.send(struct.pack("<II", MSG_FRAME, 0))
        finally:
            os.close(memfd)

    def listen(self):
        # Only this user's Noctalia may connect: the socket is 0600 inside a 0700 directory,
        # and the peer's uid is checked again on accept.
        os.makedirs(os.path.dirname(self.path), mode=0o700, exist_ok=True)
        remove_stale_sockets(os.path.dirname(self.path))
        server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            server.bind(self.path)
            os.chmod(self.path, 0o600)
            server.listen(1)
            server.settimeout(0.25)
        except OSError:
            server.close()
            raise
        return server

    def close_server(self):
        self.server.close()
        try:
            os.unlink(self.path)
        except FileNotFoundError:
            pass

    def serve(self):
        server = self.server
        try:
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
            self.close_server()

    def run(self):
        self.stderr_reader = threading.Thread(target=self.drain_stderr, daemon=True)
        self.stderr_reader.start()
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
    except StartError as error:
        say({"preview": "error", "detail": str(error)})
        return 1
    signal.signal(signal.SIGTERM, lambda *_: session.stop())
    session.run()
    return 0


# ── Virtual camera (its own process) ─────────────────────────────────────────

# What apps receive: 720p, the most common call resolution and the M1 FaceTime camera's
# full sensor. Zoom crops the real camera and scales the crop back up to this.
VCAM_WIDTH, VCAM_HEIGHT, VCAM_FPS = 1280, 720, 30
ZOOM_MIN, ZOOM_MAX = 1.0, 3.0
FRAMING_POLL_S = 0.05


def even(n):
    return int(n) // 2 * 2


def crop_box(width, height, zoom, cx, cy):
    """(left, right, top, bottom) to cut from a width x height frame: a 16:9 window 1/zoom
    the size of the widest one the frame holds, centred at (cx, cy) as far as it fits."""
    zoom = min(max(float(zoom), ZOOM_MIN), ZOOM_MAX)
    base_w = min(width, height * VCAM_WIDTH / VCAM_HEIGHT)
    crop_w = max(2, even(base_w / zoom))
    crop_h = max(2, even(crop_w * VCAM_HEIGHT / VCAM_WIDTH))
    crop_h = min(crop_h, even(height))
    left = even(min(max(cx * width - crop_w / 2, 0), width - crop_w))
    top = even(min(max(cy * height - crop_h / 2, 0), height - crop_h))
    return left, width - left - crop_w, top, height - top - crop_h


def framing_values(framing):
    def number(key, default, low, high):
        try:
            value = float(framing.get(key, default))
        except (TypeError, ValueError):
            return default
        return min(max(value, low), high) if value == value else default  # NaN -> default
    return number("zoom", 1.0, ZOOM_MIN, ZOOM_MAX), number("x", 0.5, 0.0, 1.0), number("y", 0.5, 0.0, 1.0)


class VcamHelper:
    """Publishes the virtual camera node (appsrc -> pipewiresink) and, between `start` and
    `stop` commands from the monitor, feeds it from the real camera through a live crop."""

    def __init__(self, Gst, framing_path):
        self.Gst = Gst
        self.framing_path = framing_path
        self.framing_mtime = None
        self.framing = (1.0, 0.5, 0.5)
        self.crop = None
        self.crop_size = None
        self.input = None
        self.input_started = 0.0
        self.frames = 0
        self.announced_live = False
        # videoconvertscale is GStreamer 1.22+; older versions convert and scale separately.
        found = Gst.ElementFactory.find("videoconvertscale") is not None
        self.scaler = "videoconvertscale" if found else "videoconvert ! videoscale"
        self.output = Gst.Pipeline.new("capture-center-camera")
        self.src = Gst.ElementFactory.make("appsrc", "src")
        # A passthrough videoconvert answers appsrc's allocation query; asked directly,
        # pipewiresink hands back a buffer pool without caps and GStreamer logs a CRITICAL.
        passthrough = Gst.ElementFactory.make("videoconvert", "passthrough")
        sink = Gst.ElementFactory.make("pipewiresink", "sink")
        if self.src is None or sink is None or passthrough is None:
            raise StartError("The GStreamer PipeWire plugin (pipewiresink) is not installed")
        self.src.set_property("is-live", True)
        self.src.set_property("format", Gst.Format.TIME)
        self.src.set_property("do-timestamp", True)
        # Keep at most two frames, dropping the oldest, so frames never pile up while no
        # app reads them, and a reader never gets a backlog of stale ones.
        self.src.set_property("max-bytes", 0)
        self.src.set_property("max-buffers", 2)
        self.src.set_property("leaky-type", "downstream")
        self.src.set_property("caps", Gst.Caps.from_string(self.caps()))
        sink.set_property("mode", "provide")
        sink.set_property("client-name", VCAM_NODE_NAME)
        properties, _ = Gst.Structure.from_string(
            "props,media.class=Video/Source,media.role=Camera,"
            f"node.name={VCAM_NODE_NAME},node.description=\"Capture Center Camera\"")
        sink.set_property("stream-properties", properties)
        for element in (self.src, passthrough, sink):
            self.output.add(element)
        if not (self.src.link(passthrough) and passthrough.link(sink)):
            raise StartError("Could not build the virtual camera pipeline")
        if self.output.set_state(Gst.State.PLAYING) == Gst.StateChangeReturn.FAILURE:
            raise StartError("Could not create the virtual camera in PipeWire")
        # One frame creates the node's format, so apps can link to it before the camera is on.
        self.push_black()

    def caps(self):
        return f"video/x-raw,format=NV12,width={VCAM_WIDTH},height={VCAM_HEIGHT},framerate={VCAM_FPS}/1"

    def push_black(self):
        luma = VCAM_WIDTH * VCAM_HEIGHT
        self.src.emit("push-buffer", self.Gst.Buffer.new_wrapped(bytes([16]) * luma + bytes([128]) * (luma // 2)))

    def start(self, serial):
        self.stop(black=False)
        Gst = self.Gst
        pipeline = Gst.parse_launch(
            f"pipewiresrc name=camera target-object={int(serial)} client-name={VCAM_INPUT_APP_NAME} "
            f"! videocrop name=crop ! {self.scaler} "
            f"! video/x-raw,format=NV12,width={VCAM_WIDTH},height={VCAM_HEIGHT},pixel-aspect-ratio=1/1 "
            f"! appsink name=frames max-buffers=1 drop=true sync=false emit-signals=true"
        )
        # Never fall back to, or move to, another camera: it may be one an app holds directly.
        properties, _ = Gst.Structure.from_string(
            f"props,application.name={VCAM_INPUT_APP_NAME},node.dont-fallback=true,node.dont-reconnect=true")
        pipeline.get_by_name("camera").set_property("stream-properties", properties)
        pipeline.get_by_name("frames").connect("new-sample", self.on_sample)
        self.crop = pipeline.get_by_name("crop")
        self.input, self.input_started, self.frames, self.announced_live = pipeline, time.monotonic(), 0, False
        # Apply the framing to the new videocrop once the camera's size is known.
        self.framing_mtime, self.crop_size = None, None
        if pipeline.set_state(Gst.State.PLAYING) == Gst.StateChangeReturn.FAILURE:
            self.input_failed("Could not start the camera")

    def on_sample(self, appsink):
        # Streaming thread: hand the frame to the output untouched, with a fresh timestamp.
        sample = appsink.emit("pull-sample")
        if sample is not None:
            buffer = sample.get_buffer().copy()
            buffer.pts = buffer.dts = self.Gst.CLOCK_TIME_NONE
            self.src.emit("push-buffer", buffer)
            self.frames += 1
        return self.Gst.FlowReturn.OK

    def stop(self, black=True):
        if self.input is not None:
            self.input.set_state(self.Gst.State.NULL)
            self.input = self.crop = None
            if black:
                # Apps still connected show black, not the last frame, once the camera is off.
                self.push_black()

    def input_failed(self, detail):
        self.stop()
        say({"vcam": "input-error", "detail": detail})

    def apply_framing(self):
        try:
            mtime = os.stat(self.framing_path).st_mtime_ns if self.framing_path else None
        except OSError:
            mtime = None
        if mtime != self.framing_mtime:
            self.framing_mtime = mtime
            self.framing = framing_values(read_framing(self.framing_path) if mtime else {})
        caps = self.crop.get_static_pad("sink").get_current_caps() if self.crop is not None else None
        if caps is None or caps.get_size() == 0:
            self.framing_mtime = None  # not negotiated yet; try again on the next poll
            return
        shape = caps.get_structure(0)
        ok_w, width = shape.get_int("width")
        ok_h, height = shape.get_int("height")
        if not (ok_w and ok_h) or width < 2 or height < 2:
            return
        box = crop_box(width, height, *self.framing)
        if box != self.crop_size:
            old = self.crop_size or (0, 0, 0, 0)
            self.crop_size = box
            # Shrink edges before growing others, so the streaming thread never sees a
            # crop larger than the frame between two of these calls.
            edges = sorted(zip(("left", "right", "top", "bottom"), box, old), key=lambda e: e[1] > e[2])
            for name, value, _ in edges:
                self.crop.set_property(name, value)

    def poll(self):
        """Watches both pipelines. Returns False when the virtual camera itself failed."""
        Gst = self.Gst
        errors = Gst.MessageType.ERROR | Gst.MessageType.EOS
        message = self.output.get_bus().pop_filtered(errors)
        if message is not None:
            detail = message.parse_error()[0].message if message.type == Gst.MessageType.ERROR else "ended"
            say({"vcam": "error", "detail": f"Virtual camera: {detail}"})
            return False
        if self.input is not None:
            message = self.input.get_bus().pop_filtered(errors)
            if message is not None:
                detail = message.parse_error()[0].message if message.type == Gst.MessageType.ERROR else "The camera stopped"
                self.input_failed(detail)
            elif self.frames and not self.announced_live:
                self.announced_live = True
                say({"vcam": "live"})
            elif not self.frames and time.monotonic() - self.input_started > PREVIEW_FIRST_FRAME_S:
                self.input_failed("The camera did not deliver a frame")
            else:
                self.apply_framing()
        return True

    def close(self):
        self.stop(black=False)
        self.output.set_state(self.Gst.State.NULL)


def vcam(args):
    try:
        import gi
        gi.require_version("Gst", "1.0")
        from gi.repository import GLib, Gst
        Gst.init(None)
    except (ImportError, ValueError) as error:
        say({"vcam": "error", "fatal": True,
             "detail": f"The virtual camera needs PyGObject with GStreamer ({error})"})
        return 1
    try:
        helper = VcamHelper(Gst, args.framing)
    except (StartError, GLib.Error) as error:
        say({"vcam": "error", "detail": str(error)})
        return 1
    say({"vcam": "ready"})
    pending = b""
    try:
        while helper.poll():
            # Commands wake this at once; the timeout only paces framing and error checks.
            timeout = FRAMING_POLL_S if helper.input is not None else 1.0
            readable, _, _ = select.select([0], [], [], timeout)
            if not readable:
                continue
            chunk = os.read(0, 4096)
            if not chunk:
                break  # the monitor closed our stdin: it stopped
            *lines, pending = (pending + chunk).split(b"\n")
            for line in lines:
                command = line.decode("utf-8", "replace").split()
                if command[:1] == ["start"] and len(command) == 2 and command[1].isdigit():
                    try:
                        helper.start(int(command[1]))
                    except GLib.Error as error:
                        helper.input_failed(str(error))
                elif command == ["stop"]:
                    helper.stop()
    finally:
        helper.close()
    return 0


def main(argv):
    if len(argv) == 4 and argv[1] == "stop-sharing":
        return stop_sharing(int(argv[2]), int(argv[3]))
    if len(argv) >= 2 and argv[1] == "monitor":
        # A stop or reload ends this process with SIGTERM, or by closing our stdout. Both
        # unwind through watch_pipewire(), which stops pw-dump on the way out.
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        signal.signal(signal.SIGHUP, lambda *_: sys.exit(0))
        framing = None
        if "--virtual-camera" in argv[2:]:
            index = argv.index("--virtual-camera")
            framing = argv[index + 1] if index + 1 < len(argv) else None
        try:
            monitor(scan_v4l2="--no-v4l2-scan" not in argv[2:], framing_path=framing)
        except KeyboardInterrupt:
            pass
        except BrokenPipeError:
            # Point stdout at /dev/null so the flush at exit does not fail a second time.
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        return 0
    if len(argv) >= 2 and argv[1] == "vcam":
        # Started by the monitor, which keeps our stdin open; EOF there means it stopped.
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        parser = argparse_module().ArgumentParser(prog="capture_center.py vcam")
        parser.add_argument("--framing", default=None, help="framing file the panel writes")
        return vcam(parser.parse_args(argv[2:]))
    if len(argv) >= 2 and argv[1] == "preview":
        load_preview_modules()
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
