"""Mango session selection and conservative wlroots preview."""
import os
from pathlib import Path
import re

from .wlr_session import AwakeWlrSessionBackend, WlrSessionReader, owned_socket_identity


SIGNATURE = re.compile(r"mango-[1-9][0-9]*\.sock\Z")


def mango_session():
    desktop = {part.lower() for part in re.split("[:;]", os.environ.get("XDG_CURRENT_DESKTOP", "")) if part}
    if desktop - {"mango", "wlroots"} and "mango" not in desktop:
        return None
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if (not runtime or not Path(runtime).is_absolute() or not display or Path(display).name != display
            or display in (".", "..") or os.environ.get("WAYLAND_SOCKET")):
        return None
    root = Path(runtime)
    signature = os.environ.get("MANGO_INSTANCE_SIGNATURE")
    ipc_socket = Path(signature) if signature else None
    if ipc_socket is not None:
        if ipc_socket.parent != root or not SIGNATURE.fullmatch(ipc_socket.name):
            return None
    elif "mango" not in desktop:
        return None
    return root / display, ipc_socket


class MangoReader(WlrSessionReader):
    id = "mango"
    label = "Mango"

    def __init__(self, socket, ipc_socket):
        self.ipc_socket = ipc_socket
        super().__init__(socket, ipc_socket or "inventory")


class MangoBackend(AwakeWlrSessionBackend, MangoReader):
    profile_file = "profiles-mango.json"
    timer_env = (*AwakeWlrSessionBackend.timer_env, "MANGO_INSTANCE_SIGNATURE", "NOCTALIA_MANGO_EDIT")

    def socket_identity(self):
        if self.ipc_socket is None:
            raise ValueError("An inherited Mango IPC socket is required to edit displays")
        return (*super().socket_identity(), *owned_socket_identity(self.ipc_socket, self.label))
