"""Sway output inventory and session-only display transactions over native IPC."""
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import re
import subprocess

from .interface import MirrorMode
from .outputs import has_replacement
from .process import command
from .rollback_session import external_ipc
from .state import TRANSFORMS, identity, matches, mode_value, snapshot, validate_layout


# Sway interprets command strings. Only literal connector names go into output commands.
CONNECTOR = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.:-]*\Z")
MODE = re.compile(r"[0-9]+x[0-9]+@[0-9]+\.[0-9]{3}\Z")
STANDARD_SOCKET = re.compile(r"sway-ipc\.[0-9]+\.[0-9]+\.sock\Z")
TRANSFORM_KEYS = {value: key for key, value in TRANSFORMS.items()}


def sway_socket():
    desktops = {name.lower() for name in os.environ.get("XDG_CURRENT_DESKTOP", "").split(":") if name}
    if "scroll" in desktops or os.environ.get("SCROLLSOCK"):
        return None  # Scroll has not been independently qualified.
    if desktops and "sway" not in desktops:
        return None  # Ignore inherited sockets from a different desktop session.
    path = os.environ.get("SWAYSOCK")
    if path and re.fullmatch(r"scroll-ipc\.[0-9]+\.[0-9]+\.sock", Path(path).name):
        return None  # A Scroll alias must not fall through to Sway.
    if path and Path(path).is_absolute() and ("sway" in desktops or STANDARD_SOCKET.fullmatch(Path(path).name)):
        return path
    return None


def int_field(value, minimum=None):
    if type(value) is not int or (minimum is not None and value < minimum):
        raise ValueError("Invalid Sway mode or output geometry")
    return value


def mode_fields(raw):
    if not isinstance(raw, dict):
        raise ValueError("Invalid Sway output mode")
    return {"width": int_field(raw.get("width"), 1), "height": int_field(raw.get("height"), 1),
            "refresh_rate": int_field(raw.get("refresh"), 0),
            "is_preferred": raw.get("preferred") is True or raw.get("is_preferred") is True}


def normalize(inventory):
    if not isinstance(inventory, list):
        raise ValueError("Invalid Sway output inventory")
    outputs = {}
    for raw in inventory:
        if not isinstance(raw, dict) or not isinstance(raw.get("name"), str) or not raw["name"]:
            raise ValueError("Invalid Sway output name")
        if raw.get("non_desktop") is True:
            continue
        name = raw["name"]
        if name in outputs:
            raise ValueError(f"Duplicate Sway output: {name}")
        enabled = raw.get("active")
        powered = raw.get("power", raw.get("dpms", enabled))
        if type(enabled) is not bool or type(powered) is not bool or not isinstance(raw.get("modes"), list):
            raise ValueError(f"Incomplete Sway output state: {name}")
        modes = [mode_fields(mode) for mode in raw["modes"]]
        current, custom, logical = None, False, None
        if enabled:
            rect, scale, transform = raw.get("rect"), raw.get("scale"), raw.get("transform")
            if (not isinstance(rect, dict) or type(scale) not in (int, float)
                    or not 0 < scale <= 100 or not math.isfinite(scale) or not isinstance(transform, str)):
                raise ValueError(f"Invalid Sway output geometry: {name}")
            logical = {key: int_field(rect.get(key), 0 if key in ("width", "height") else None)
                       for key in ("x", "y", "width", "height")}
            logical.update(scale=scale, transform=TRANSFORM_KEYS.get(transform))
            if raw.get("current_mode") is not None:
                selected = mode_fields(raw["current_mode"])
                current = next((i for i, mode in enumerate(modes) if mode_value(mode) == mode_value(selected)), None)
                if current is None:
                    custom = True
                    current = len(modes)
                    modes.append(selected)
        features = raw.get("features") or {}
        if not isinstance(features, dict):
            features = {}
        sync = raw.get("adaptive_sync_status")
        outputs[name] = {"name": name, **{k: None if raw.get(k) == "Unknown" else raw.get(k)
                                           for k in ("make", "model", "serial")},
                         "enabled": enabled, "powered": powered, "modes": modes, "logical": logical,
                         "current_mode": current, "is_custom_mode": custom,
                         "vrr_supported": features.get("adaptive_sync") is True or sync == "enabled",
                         "vrr_enabled": sync == "enabled"}
    return outputs


def output_command(name, state):
    if not CONNECTOR.fullmatch(name):
        raise ValueError(f"Sway output name is not safe for a literal command: {name}")
    if not state["enabled"]:
        return f"output {name} disable"
    mode, transform, scale, x, y = (state[k] for k in ("mode", "transform", "scale", "x", "y"))
    if (not MODE.fullmatch(mode) or transform not in TRANSFORM_KEYS or type(scale) not in (int, float)
            or not .25 <= scale <= 10 or type(x) is not int or type(y) is not int):
        raise ValueError(f"Invalid Sway output settings for {name}")
    settings = f"output {name} enable mode {mode}Hz scale {scale} transform {transform} position {x} {y}"
    if type(state.get("vrr")) is bool:
        settings += " adaptive_sync " + ("on" if state["vrr"] else "off")
    return settings


class SwayBackend:
    id = "sway"
    label = "Sway"
    ipc_client = "swaymsg"
    can_edit = True
    can_toggle_outputs = True
    can_edit_vrr = True
    persistent = False
    profile_file = "profiles-sway.json"
    mirror_mode: MirrorMode = "none"
    timer_env = ("SWAYSOCK", "XDG_CURRENT_DESKTOP", "XDG_RUNTIME_DIR", "WAYLAND_DISPLAY", "PATH")

    def __init__(self, path):
        self.session_key = path
        self.socket_path = path
        self.preview_identities = None

    def bind_runtime(self, path):
        pass

    def check_ready(self):
        pass

    def ipc(self, operation, *args):
        return json.loads(external_ipc(command, self.ipc_client, "-s", self.socket_path, "-r", "-t", operation, "--", *args))

    def outputs(self):
        return normalize(self.ipc("get_outputs"))

    def switch_panel(self, name, enable, detected):
        if not CONNECTOR.fullmatch(name):
            raise ValueError("Invalid panel connector")
        self.run_commands([f"output {name} " + ("enable" if enable else "disable")])

    @contextmanager
    def hotplug_events(self):
        argv = [self.ipc_client, "-s", self.socket_path, "-r", "-m", "-t", "subscribe", "--", '["output"]']
        with subprocess.Popen(argv, stdout=subprocess.PIPE, text=True) as process:
            try:
                yield process.stdout
                if process.poll() is not None and process.wait() != 0:
                    raise ValueError(f"{self.label} output subscription ended with an error")
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()

    def events(self):
        with self.hotplug_events() as stream:
            for line in stream:
                event = json.loads(line)
                if isinstance(event, dict) and isinstance(event.get("change"), str):
                    print("outputs", flush=True)

    def prepare_layout(self, desired, group, before, edits):
        if group:
            raise ValueError(f"Display duplication is unavailable on {self.label}")
        for name in edits:
            state = desired[name]
            if state["enabled"] and not .25 <= state["scale"] <= 10:
                raise ValueError(f"{self.label} scale must be between 0.25 and 10")
        validate_layout(desired)

    def changed(self, before, desired):
        return [name for name, state in desired.items() if not matches({name: state}, before)]

    def validate_targets(self, changes, detected, *, restoring=False):
        for name, state in changes.items():
            output = detected[name]
            if output["enabled"] and (output["current_mode"] is None or output["is_custom_mode"]):
                raise ValueError(f"Cannot safely restore the current mode of {name}")
            if output["enabled"] and not output["powered"] and not restoring:
                raise ValueError(f"Wake {name} before editing its display settings")
            if state["enabled"]:
                modes = {mode_value(mode) for mode in output["modes"] if mode["refresh_rate"] > 0}
                if state["mode"] not in modes:
                    raise ValueError(f"Mode is no longer advertised by {name}")
            output_command(name, state)

    def run_commands(self, commands):
        if not commands:
            return
        reply = self.ipc("command", "; ".join(commands))
        if (not isinstance(reply, list) or len(reply) != len(commands)
                or any(not isinstance(item, dict) or item.get("success") is not True for item in reply)):
            raise ValueError(f"{self.label} did not accept every display command")

    def apply(self, wanted, current, touched, *, best_effort=False):
        changes = {name: wanted[name] for name in touched}
        if not changes:
            return []
        detected = self.outputs()
        actual = snapshot(detected)
        if set(actual) != set(current) or not matches(current, actual):
            raise ValueError(f"{self.label} outputs changed before applying the layout")
        self.validate_targets(changes, detected, restoring=best_effort)
        merged = {**actual, **wanted}
        validate_layout(merged)
        old_ids = {name: identity(output) for name, output in detected.items()}
        if not best_effort and self.preview_identities is not None and old_ids != self.preview_identities:
            raise ValueError(f"{self.label} display hardware changed before preview")
        active_changes = {name: state for name, state in changes.items() if state["enabled"]}
        inactive_changes = {name: state for name, state in changes.items() if not state["enabled"]}
        self.run_commands([output_command(name, state) for name, state in active_changes.items()])
        # Never disable existing heads until their replacements are enabled and read back.
        if inactive_changes:
            after = self.outputs()
            if ({name: identity(output) for name, output in after.items()} != old_ids
                    or not matches(active_changes, snapshot(after))
                    or not has_replacement(after, merged)):
                raise ValueError(f"{self.label} could not verify an active display before disabling an output")
            self.run_commands([output_command(name, state) for name, state in inactive_changes.items()])
        return []

    def stage_config(self, changes, persisted, detected):
        self.validate_targets(changes, detected)
        self.preview_identities = {name: identity(output) for name, output in detected.items()}
        return [], {}

    def config_matches(self, files):
        return not files

    def persist(self, pending, record):
        # Keep current runtime settings without editing or reloading the user's config.
        return {name: pending["desired"][name] for name in pending["changed"]}

    def after_restore_files(self, pending):
        pass

    def adjust_restore(self, wanted, pending):
        pass

    def duplication(self, detected):
        return None

    def check_group(self, group, enabled):
        if group:
            raise ValueError(f"Display duplication is unavailable on {self.label}")
        return None

    def mirror_view(self, detected):
        return {"status": "idle", "available": False, "targets": []}

    def apply_window_mirror(self, group, detected):
        raise ValueError(f"Display duplication is unavailable on {self.label}")

    def stop_window_mirror(self):
        raise ValueError(f"Display duplication is unavailable on {self.label}")
