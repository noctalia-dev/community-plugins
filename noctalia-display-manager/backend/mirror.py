"""Manage the fullscreen windows for a display duplication group."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid

from .config_editor import atomic, read
from .state import eligible, validate_plan
from .rollback_session import external_ipc


def find_mirror():
    binary = shutil.which("wl-mirror")
    if binary:
        return binary
    fallback = Path.home() / ".local/bin/wl-mirror"
    if fallback.is_file() and os.access(fallback, os.X_OK):
        return str(fallback)
    return None


def active_names(detected):
    return {name for name, output in detected.items() if output.get("logical") is not None}


class Mirror:
    def __init__(self, session_path, command):
        self.state_path = session_path / "mirror.json"
        self.command = command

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
        try:
            return self.command("systemctl", "--user", "is-active", unit).strip() == "active"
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
        units = state.get("units", {})
        active = active_names(detected)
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
        if not find_mirror():
            raise ValueError("wl-mirror is not installed")
        if not os.environ.get("WAYLAND_DISPLAY"):
            raise ValueError("No Wayland display is available to wl-mirror")
        return plan

    def positions(self, titles):
        windows = json.loads(self.command("niri", "msg", "-j", "windows"))
        workspaces = json.loads(self.command("niri", "msg", "-j", "workspaces"))
        output_by_id = {item["id"]: item.get("output") for item in workspaces}
        return {window["title"]: (window["id"], output_by_id.get(window.get("workspace_id")))
                for window in windows if window.get("title") in titles}

    def apply(self, plan, detected):
        plan = self.check(plan, active_names(detected))
        if plan == self.plan(detected):
            return
        self.stop(self.state())
        if plan:
            self.launch(plan)

    def launch(self, plan):
        binary = find_mirror()
        tokens = {name: uuid.uuid4().hex for name in plan["targets"]}
        units = {name: f"noctalia-display-mirror-{token}.service" for name, token in tokens.items()}
        titles = {name: f"Noctalia Display Manager Mirror {token}" for name, token in tokens.items()}
        state = {"status": "running", "source": plan["source"], "units": units}
        self.save(state)
        try:
            for name, unit in units.items():
                external_ipc(
                    self.command, "systemd-run", "--user", "--quiet", "--collect", f"--unit={unit}",
                    "--property=Type=exec", "--property=TimeoutStopSec=3s",
                    f"--setenv=WAYLAND_DISPLAY={os.environ['WAYLAND_DISPLAY']}",
                    f"--setenv=XDG_RUNTIME_DIR={os.environ['XDG_RUNTIME_DIR']}",
                    binary, "--scaling", "fit", "--fullscreen-output", name, "--title", titles[name], plan["source"],
                )
            deadline = time.monotonic() + 3
            waiting = set(units)
            moved = set()
            while waiting and time.monotonic() < deadline:
                positions = self.positions(titles.values())
                for name in sorted(waiting):
                    window_id, output = positions.get(titles[name], (None, None))
                    if output == name:
                        waiting.remove(name)
                    elif output and name not in moved:
                        self.command("niri", "msg", "action", "move-window-to-monitor", "--id", str(window_id), name)
                        moved.add(name)
                    if not self.running(units[name]):
                        raise ValueError(f"wl-mirror stopped while opening on {name}")
                if waiting:
                    time.sleep(.10)
            if waiting:
                raise ValueError("wl-mirror did not open on: " + ", ".join(sorted(waiting)))
        except (OSError, ValueError, subprocess.SubprocessError):
            self.stop(state)
            raise
