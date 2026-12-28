"""Manage the fullscreen windows for a display duplication group."""

from abc import ABC, abstractmethod
import json
import os
from pathlib import Path
import re
import shutil
import time
import uuid

from .config_editor import atomic, read
from .interface import MirrorMode
from .outputs import enabled, usable
from .state import validate_plan
from .rollback_session import SessionReplaced, external_ipc
from .verification import wait_for


def find_mirror():
    binary = shutil.which("wl-mirror")
    if binary:
        return binary
    fallback = Path.home() / ".local/bin/wl-mirror"
    if fallback.is_file() and os.access(fallback, os.X_OK):
        return str(fallback)
    return None


class WindowMirrorBackend:
    """Backend operations shared by adapters that own wl-mirror windows."""
    mirror_mode: MirrorMode = "window"
    mirror: "Mirror"

    def duplication(self, detected):
        return self.mirror.plan(detected)

    def check_group(self, group, enabled):
        return self.mirror.check(group, enabled)

    def mirror_view(self, detected):
        return self.mirror.view(detected)

    def apply_window_mirror(self, group, detected):
        self.mirror.apply(group, detected)

    def stop_window_mirror(self):
        self.mirror.stop(self.mirror.state())


class Mirror(ABC):
    unit_prefix: str
    placement_error = "wl-mirror did not open on"

    def __init__(self, session_path, command):
        self.state_path = session_path / "mirror.json"
        self.command = command
        self.unit_pattern = re.compile(re.escape(self.unit_prefix) + r"[0-9a-f]{32}\.service")

    def state(self):
        if not self.state_path.exists():
            return {"status": "idle"}
        state = json.loads(read(self.state_path))
        if "unit" in state:
            # Activity started by the previous single-target release.
            return {"status": state["status"], "source": state["source"],
                    "units": {state["target"]: state["unit"]}}
        return state

    def save(self, state):
        atomic(self.state_path, json.dumps(state))

    def running(self, unit):
        if not isinstance(unit, str) or not self.unit_pattern.fullmatch(unit):
            return False
        try:
            return self.command("systemctl", "--user", "is-active", unit).strip() == "active"
        except SessionReplaced:
            raise
        except ValueError:
            return False

    def stop_units(self, units):
        active = [unit for unit in units if self.running(unit)]
        if active:
            self.command("systemctl", "--user", "stop", *active)

    def stop(self, state, status="idle"):
        self.stop_units(state.get("units", {}).values())
        self.save({"status": status})

    def view(self, detected):
        state = self.state()
        if state.get("status") == "starting":
            # The session lock excludes a live launch. Recover an interrupted one.
            self.stop(state, "ended")
            state = {"status": "ended"}
        units = state.get("units", {})
        # A sleeping display still owns its existing mirror window.
        active = {name for name, output in detected.items() if enabled(output)}
        if units:
            survivors = {name: unit for name, unit in units.items()
                         if state["source"] in active and name in active and self.running(unit)}
            if survivors != units:
                removed = set(units) - set(survivors)
                self.stop_units(units[name] for name in removed)
                if survivors:
                    state["units"] = survivors
                else:
                    disconnected = state["source"] not in active or not set(units) <= active
                    state = {"status": "disconnected" if disconnected else "ended"}
                self.save(state)
        view = {key: value for key, value in state.items() if key != "units"}
        view["targets"] = sorted(state.get("units", {}))
        view["available"] = find_mirror() is not None
        return view

    def plan(self, detected):
        state = self.view(detected)
        return {"source": state["source"], "targets": state["targets"]} if state["targets"] else None

    def check(self, plan, active):
        if plan is None:
            return None
        plan = validate_plan(plan, active)
        if plan["source"].startswith("-"):
            raise ValueError("wl-mirror cannot safely select this source output name")
        if not find_mirror():
            raise ValueError("wl-mirror is not installed")
        if not os.environ.get("WAYLAND_DISPLAY"):
            raise ValueError("No Wayland display is available to wl-mirror")
        return plan

    @abstractmethod
    def placed_targets(self, titles, moved):
        """Return all targets confirmed in this observation."""
        raise NotImplementedError

    def apply(self, plan, detected):
        plan = self.check(plan, {name for name, output in detected.items() if usable(output)})
        if plan == self.plan(detected):
            return
        self.stop(self.state())
        if plan:
            self.launch(plan)

    def launch(self, plan):
        binary = find_mirror()
        if not binary:
            raise ValueError("wl-mirror is not installed")
        tokens = {name: uuid.uuid4().hex for name in plan["targets"]}
        units = {name: f"{self.unit_prefix}{token}.service" for name, token in tokens.items()}
        titles = {name: f"Display Manager Mirror {token}" for name, token in tokens.items()}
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
            moved = set()
            missing = set(units)

            def ready():
                nonlocal missing
                missing = units.keys() - self.placed_targets(titles, moved)
                for name, unit in units.items():
                    if not self.running(unit):
                        raise ValueError(f"wl-mirror stopped while opening on {name}")
                return not missing

            if not wait_for(ready, attempts=30, interval=.10, deadline=time.monotonic() + 3):
                raise ValueError(f"{self.placement_error}: " + ", ".join(sorted(missing or units)))
            self.save({**state, "status": "running"})
        except Exception:
            self.stop(state)
            raise
