"""Bind delayed rollback to the compositor and endpoints which accepted a preview."""
from contextlib import contextmanager
from contextvars import ContextVar
import os
from pathlib import Path
import socket
import stat
import struct

from .process import SocketBudget, check_deadline


_ENDPOINTS = ContextVar("compositor_endpoints", default=None)


class SessionReplaced(ValueError):
    """The transaction's compositor endpoint no longer identifies its original peer."""


@contextmanager
def pinned_endpoints(pending):
    rollback = pending.get("rollback")
    token = _ENDPOINTS.set(rollback["endpoints"] if rollback is not None else None)
    try:
        yield
    finally:
        _ENDPOINTS.reset(token)


def session_pinned():
    return _ENDPOINTS.get() is not None


def verify_connected(client, path):
    """Check the actual connection that will send the request, not a probe socket."""
    endpoints = _ENDPOINTS.get()
    if endpoints is not None:
        path = os.fspath(path)
        if path not in endpoints:
            raise SessionReplaced(f"No original compositor endpoint for: {path}")
        expected = endpoints[path]
        check_peer(client, path, expected[:2], expected)


def external_ipc(run, *args):
    """Guard opaque CLI or Wayland clients before and after; they own the connection."""
    endpoints = _ENDPOINTS.get()
    if endpoints is not None:
        verify_endpoints(endpoints)
    result = run(*args)
    if endpoints is not None:
        verify_endpoints(endpoints)
    return result


def endpoint_paths(backend):
    """Every endpoint used for output writes (including wlroots/Wayland)."""
    kind = backend.id
    if kind == "niri":
        paths = [backend.session_key]
        if display := os.environ.get("WAYLAND_DISPLAY"):
            paths.append(Path(os.environ["XDG_RUNTIME_DIR"]) / display)
    elif kind == "hyprland":
        paths = [Path(backend.session_key) / ".socket.sock"]
    elif kind in ("sway", "scroll"):
        paths = [backend.socket_path]
    elif kind == "umbriel":
        paths = [backend.session_key, Path(os.environ["XDG_RUNTIME_DIR"]) / os.environ["WAYLAND_DISPLAY"]]
    elif kind == "mango":
        paths = [backend.socket, backend.ipc_socket]
    elif kind in ("labwc", "dwl"):
        paths = [backend.socket]
    else:
        raise ValueError(f"No rollback endpoint defined for {kind}")
    result = [os.fspath(path) for path in paths]
    if not all(Path(path).is_absolute() for path in result):
        raise ValueError("Rollback requires absolute compositor socket paths")
    return result


def socket_signature(path):
    info = Path(path).stat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
        raise SessionReplaced(f"Not a socket owned by the current user: {path}")
    return [info.st_dev, info.st_ino]


def check_peer(client, path, signature, expected):
    # Peer credentials come from the socket which will receive the request.
    size = struct.calcsize("3i")
    pid, uid, _ = struct.unpack("3i", client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, size))
    if uid != os.getuid() or pid <= 0:
        raise SessionReplaced(f"Unexpected compositor socket owner: {path}")
    check_deadline()
    try:
        # Fields after the last ')' begin with field 3; starttime is field 22.
        fields = Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()
        if len(fields) <= 19 or socket_signature(path) != signature:
            raise SessionReplaced(f"Compositor socket changed during lookup: {path}")
        identity = [*signature, pid, int(fields[19])]
    except (FileNotFoundError, ProcessLookupError) as exc:
        raise SessionReplaced(f"Compositor endpoint disappeared: {path}") from exc
    if expected is not None and identity != expected:
        raise SessionReplaced(f"Compositor process was replaced: {path}")
    return identity


def endpoint_identity(path, expected=None):
    signature = socket_signature(path)
    if expected is not None and signature != expected[:2]:
        raise SessionReplaced(f"Compositor socket was replaced: {path}")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        budget = SocketBudget(client, 1)
        budget.connect(path)
        return check_peer(client, path, signature, expected)


def capture_endpoints(backend):
    return {path: endpoint_identity(path) for path in endpoint_paths(backend)}


def verify_endpoints(endpoints):
    if not endpoints:
        raise ValueError("Rollback has no saved compositor endpoints")
    for path, expected in endpoints.items():
        endpoint_identity(path, expected)
