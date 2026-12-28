"""Scroll's native IPC adapter; shares Sway's safe display transaction."""
import os
from pathlib import Path
import re

from .sway import SwayBackend


STANDARD_SOCKET = re.compile(r"scroll-ipc\.[0-9]+\.[0-9]+\.sock\Z")


def scroll_socket():
    desktops = {part.lower() for part in re.split("[:;]", os.environ.get("XDG_CURRENT_DESKTOP", "")) if part}
    if desktops - {"wlroots", "scroll"} and "scroll" not in desktops:
        return None
    if path := os.environ.get("SCROLLSOCK"):
        # Scroll sets this for both its standard and custom socket paths.
        return path if Path(path).is_absolute() else None
    # Scroll exports its same socket through SWAYSOCK for compatibility.
    # A nonstandard alias without SCROLLSOCK does not identify the compositor.
    path = os.environ.get("SWAYSOCK")
    if path and Path(path).is_absolute() and STANDARD_SOCKET.fullmatch(Path(path).name):
        return path
    return None


class ScrollBackend(SwayBackend):
    id = "scroll"
    label = "Scroll"
    ipc_client = "scrollmsg"
    profile_file = "profiles-scroll.json"
    timer_env = ("SCROLLSOCK", *SwayBackend.timer_env)

    def __init__(self, path):
        super().__init__(path)
        # Keep rollback and runtime state isolated even if a custom socket path is reused.
        self.session_key = f"scroll:{path}"
