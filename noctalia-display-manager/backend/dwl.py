"""Explicit dwl session selection for the stock wlroots output manager."""
import os
from pathlib import Path
import re

from .wlr_session import AwakeWlrSessionBackend, WlrSessionReader


def dwl_session():
    current = {part.lower() for part in re.split("[:;]", os.environ.get("XDG_CURRENT_DESKTOP", "")) if part}
    if current - {"dwl", "wlroots"}:
        return None
    if "dwl" not in current and os.environ.get("XDG_SESSION_DESKTOP", "").lower() != "dwl":
        return None
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if (not runtime or not Path(runtime).is_absolute() or not display or Path(display).name != display
            or display in (".", "..") or os.environ.get("WAYLAND_SOCKET")):
        return None
    return Path(runtime) / display


class DwlReader(WlrSessionReader):
    id = "dwl"
    label = "dwl"


class DwlBackend(AwakeWlrSessionBackend, DwlReader):
    # The stock compositor's full apply updates the asleep state of every head.
    # Do not send inactive heads through that batch or edit config.h.
    profile_file = "profiles-dwl.json"
    timer_env = (*AwakeWlrSessionBackend.timer_env, "XDG_SESSION_DESKTOP", "NOCTALIA_DWL_EDIT")
