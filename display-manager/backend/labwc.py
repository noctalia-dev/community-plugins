"""Labwc session selection and profile namespace."""
import os
from pathlib import Path
import re

from .wlr_session import WlrSessionBackend, WlrSessionReader, switch_wlr_panel


def labwc_session():
    desktop = {part.lower() for part in re.split("[:;]", os.environ.get("XDG_CURRENT_DESKTOP", "")) if part}
    pid = os.environ.get("LABWC_PID", "")
    if not (pid.isascii() and pid.isdigit() and 0 < int(pid) < 2**31):
        return None
    if desktop - {"labwc", "wlroots"} and "labwc" not in desktop:
        return None
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if (not runtime or not Path(runtime).is_absolute() or not display
            or Path(display).name != display or display in (".", "..") or os.environ.get("WAYLAND_SOCKET")):
        return None
    return Path(runtime) / display, pid


class LabwcReader(WlrSessionReader):
    id = "labwc"
    label = "Labwc"


class LabwcBackend(WlrSessionBackend, LabwcReader):
    # wlr-randr does not expose DPMS. Require evidence of physical removal.
    require_disconnect = True
    switch_panel = switch_wlr_panel
    profile_file = "profiles-labwc.json"
    timer_env = (*WlrSessionBackend.timer_env, "LABWC_PID", "NOCTALIA_LABWC_EDIT")
