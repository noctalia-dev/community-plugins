"""Read-only output inventory from Umbriel's local IPC."""
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import socket
import stat

from .interface import MirrorMode
from .process import SocketBudget, preview_active
from .rollback_session import session_pinned, verify_connected
from .state import TRANSFORMS


MAX_REPLY = 2 * 1024 * 1024
TRANSFORM_KEYS = {value: key for key, value in TRANSFORMS.items()}


def session_socket():
    explicit = os.environ.get("UMBRIEL_SOCKET")
    if explicit:
        if not Path(explicit).is_absolute():
            raise ValueError("UMBRIEL_SOCKET must be an absolute socket path")
        return explicit
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if not runtime or not Path(runtime).is_absolute() or not display or Path(display).name != display:
        return None
    path = Path(runtime) / f"umbriel-{display}.sock"
    try:
        return str(path) if stat.S_ISSOCK(path.stat().st_mode) else None
    except FileNotFoundError:
        return None


def read_reply(stream, *, allow_error=False):
    line = stream.readline(MAX_REPLY + 1)
    if not line:
        return None
    if len(line) > MAX_REPLY or not line.endswith(b"\n"):
        raise ValueError("Invalid Umbriel IPC reply framing")
    result = json.loads(line)
    if not isinstance(result, dict):
        raise ValueError("Invalid Umbriel IPC reply")
    if "err" in result and not allow_error:
        raise ValueError(f"Umbriel IPC: {result['err']}")
    return result


def integer(value, minimum=None):
    if type(value) is not int or (minimum is not None and value < minimum):
        raise ValueError("Invalid Umbriel output dimensions or mode")
    return value


def normalize(inventory):
    if not isinstance(inventory, list):
        raise ValueError("Invalid Umbriel output inventory")
    outputs = {}
    for device in inventory:
        if not isinstance(device, dict) or not isinstance(device.get("name"), str) or not device["name"]:
            raise ValueError("Invalid Umbriel output name")
        name = device["name"]
        if name in outputs:
            raise ValueError(f"Duplicate Umbriel output: {name}")
        enabled, powered = device.get("enabled"), device.get("powered")
        if type(enabled) is not bool or type(powered) is not bool or not isinstance(device.get("modes"), list):
            raise ValueError(f"Incomplete Umbriel output state: {name}")
        modes, current = [], None
        for mode in device["modes"]:
            if not isinstance(mode, dict):
                raise ValueError(f"Invalid Umbriel output mode: {name}")
            if mode.get("current") is True:
                if current is not None:
                    raise ValueError(f"Multiple current modes for Umbriel output: {name}")
                current = len(modes)
            modes.append({"width": integer(mode.get("width"), 1), "height": integer(mode.get("height"), 1),
                          "refresh_rate": integer(mode.get("refresh_mhz"), 0),
                          "is_preferred": mode.get("preferred") is True})
        logical = None
        if enabled:
            position, size, scale = device.get("position"), device.get("logical_size"), device.get("scale")
            if (not isinstance(position, dict) or not isinstance(size, dict)
                    or type(scale) not in (int, float) or not 0 < scale <= 100 or not math.isfinite(scale)):
                raise ValueError(f"Invalid Umbriel output geometry: {name}")
            transform = device.get("transform")
            logical = {"x": integer(position.get("x")), "y": integer(position.get("y")),
                       "width": integer(size.get("width"), 0), "height": integer(size.get("height"), 0),
                       "scale": scale, "transform": TRANSFORM_KEYS.get(transform) if isinstance(transform, str) else None}
        adaptive_sync = device.get("adaptive_sync")
        outputs[name] = {"name": name, **{key: device.get(key) for key in ("make", "model", "serial")},
                         "enabled": enabled, "powered": powered, "logical": logical,
                         "config_name": device.get("config_name"),
                         "modes": modes, "current_mode": current if enabled else None,
                         "vrr_supported": type(adaptive_sync) is bool, "vrr_enabled": adaptive_sync is True}
    return outputs


class UmbrielBackend:
    id = "umbriel"
    profile_file = None
    can_edit = False
    mirror_mode: MirrorMode = "none"
    timer_env: tuple[str, ...] = ()

    def __init__(self, path):
        self.session_key = path

    @contextmanager
    def request(self, payload, *, timeout=5):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            request = json.dumps(payload).encode() + b"\n"
            if preview_active() or session_pinned():
                budget = SocketBudget(connection, timeout)
                budget.connect(self.session_key)
                verify_connected(connection, self.session_key)
                budget.sendall(request)
                # Preview IPC requests consume a single reply; the event
                # subscription uses the regular buffered stream below.
                yield connection, budget
                return
            connection.settimeout(timeout)
            connection.connect(self.session_key)
            connection.sendall(request)
            with connection.makefile("rb") as stream:
                yield connection, stream

    def ipc(self, verb, args=(), *, allow_error=False, timeout=2):
        request = {"cmd": verb}
        if args:
            request["args"] = args
        with self.request(request, timeout=timeout) as (_, stream):
            reply = read_reply(stream, allow_error=allow_error)
            if reply is None:
                raise ValueError("Umbriel disconnected before returning a reply")
            return reply

    def outputs(self):
        with self.request({"cmd": "outputs"}) as (_, stream):
            reply = read_reply(stream)
            if reply is None:
                raise ValueError("Umbriel disconnected before returning outputs")
            return normalize(reply.get("ok"))

    def events(self):
        with self.request({"cmd": "subscribe", "events": ["outputs"]}) as (connection, stream):
            previous = None
            while (event := read_reply(stream)) is not None:
                if event.get("event") != "outputs":
                    continue
                current = normalize(event.get("data"))
                if current != previous:
                    print("outputs", flush=True)
                    previous = current
                connection.settimeout(None)

    def mirror_view(self, detected):
        return {"status": "idle", "available": False, "targets": []}
