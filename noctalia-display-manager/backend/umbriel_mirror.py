"""Verify Umbriel fullscreen duplication windows before keeping their units."""
import os
import re
import subprocess
import time
import uuid

from .mirror import Mirror, find_mirror
from .rollback_session import external_ipc


APP_ID = "at.yrlf.wl_mirror"
UNIT = re.compile(r"noctalia-umbriel-mirror-[0-9a-f]{32}\.service")


class UmbrielMirror(Mirror):
    def __init__(self, session_path, command, windows):
        super().__init__(session_path, command)
        self.windows = windows

    def running(self, unit):
        return isinstance(unit, str) and UNIT.fullmatch(unit) is not None and super().running(unit)

    def view(self, detected):
        state = self.state()
        if state.get("status") == "starting":
            self.stop(state, "ended")
        return super().view(detected)

    def check(self, plan, active):
        checked = super().check(plan, active)
        if checked and checked["source"].startswith("-"):
            raise ValueError("wl-mirror cannot safely select this source output name")
        return checked

    def launch(self, plan):
        binary = find_mirror()
        if not binary:
            raise ValueError("wl-mirror is not installed")
        tokens = {name: uuid.uuid4().hex for name in plan["targets"]}
        units = {name: f"noctalia-umbriel-mirror-{token}.service" for name, token in tokens.items()}
        titles = {name: f"Noctalia Display Manager Mirror {token}" for name, token in tokens.items()}
        state = {"status": "starting", "source": plan["source"], "units": units}
        self.save(state)
        try:
            for name, unit in units.items():
                external_ipc(
                    self.command, "systemd-run", "--user", "--quiet", "--collect", f"--unit={unit}",
                    "--property=Type=exec", "--property=TimeoutStopSec=3s",
                    f"--setenv=WAYLAND_DISPLAY={os.environ['WAYLAND_DISPLAY']}",
                    f"--setenv=XDG_RUNTIME_DIR={os.environ['XDG_RUNTIME_DIR']}", "--",
                    binary, "--scaling", "fit", "--fullscreen-output", name, "--title", titles[name], plan["source"],
                )
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                windows = self.windows()
                if not isinstance(windows, list) or any(not isinstance(window, dict) for window in windows):
                    raise ValueError("Invalid Umbriel window inventory")
                visible = {(w.get("title"), w.get("output")) for w in windows
                           if w.get("app_id") == APP_ID and w.get("fullscreen") is True and w.get("visible") is True}
                if not all(self.running(unit) for unit in units.values()):
                    raise ValueError("wl-mirror stopped while opening")
                if all((titles[name], name) in visible for name in units):
                    self.save({**state, "status": "running"})
                    return
                time.sleep(.10)
            raise ValueError("wl-mirror did not open visibly on: " + ", ".join(sorted(units)))
        except (OSError, ValueError, subprocess.SubprocessError):
            self.stop(state)
            raise
