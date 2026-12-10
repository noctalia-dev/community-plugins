"""Read-only KScreen inventory for Plasma Wayland."""
import json
import os
from pathlib import Path
import re
import shutil

from .interface import MirrorMode
from .polling import PollingOutputReader
from .process import command
from .state import TRANSFORMS, geometry_size


ROTATION_NAMES = {1: "Normal", 2: "_90", 4: "_180", 8: "_270", 16: "Flipped",
                  32: "Flipped90", 64: "Flipped180", 128: "Flipped270"}
ROTATION_VALUES = {key: TRANSFORMS[name] for key, name in ROTATION_NAMES.items()}
VRR_POLICIES = {0: "never", 1: "always", 2: "automatic"}
DESKTOPS = {"kde", "plasma", "plasmawayland"}


def kde_session():
    desktops = {part.lower() for part in re.split("[:;]", os.environ.get("XDG_CURRENT_DESKTOP", "")) if part}
    if desktops:
        if not desktops & DESKTOPS:
            return None
    elif os.environ.get("XDG_SESSION_DESKTOP", "").lower() not in DESKTOPS:
        return None
    if os.environ.get("XDG_SESSION_TYPE", "").lower() != "wayland" or os.environ.get("WAYLAND_SOCKET"):
        return None
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if (not runtime or not Path(runtime).is_absolute() or not display
            or Path(display).name != display or display in (".", "..")):
        return None
    return Path(runtime) / display


def mode_id(value):
    return str(value) if type(value) is int or isinstance(value, str) else None


def normalize(config):
    if not isinstance(config, dict) or not isinstance(config.get("outputs"), list):
        raise ValueError("Invalid KScreen output inventory")
    outputs, names_by_id, replicas = {}, {}, {}
    for raw in config["outputs"]:
        if not isinstance(raw, dict) or type(raw.get("connected")) is not bool:
            raise ValueError("Invalid KScreen output state")
        if not raw["connected"]:
            continue
        name = raw.get("name")
        if not isinstance(name, str) or not name or name in outputs:
            raise ValueError("Invalid or duplicate KScreen output name")
        if not isinstance(raw.get("modes"), list):
            raise ValueError(f"Incomplete KScreen modes: {name}")
        enabled = raw.get("enabled")
        if enabled is None:
            # Current libkscreen omits enabled for outputs with no Disable capability.
            priority = raw.get("priority")
            enabled = priority > 0 if type(priority) is int else bool(raw.get("currentModeId"))
        if type(enabled) is not bool:
            raise ValueError(f"Invalid KScreen enabled state: {name}")
        modes, seen, current = [], set(), None
        preferred_modes = raw.get("preferredModes") or []
        preferred = {mode_id(value) for value in preferred_modes} if isinstance(preferred_modes, list) else set()
        current_id = mode_id(raw.get("currentModeId"))
        for mode in raw["modes"]:
            if not isinstance(mode, dict) or not isinstance(mode.get("size"), dict):
                raise ValueError(f"Invalid KScreen mode: {name}")
            width, height, hz = mode["size"].get("width"), mode["size"].get("height"), mode.get("refreshRate")
            identifier = mode_id(mode.get("id"))
            if (type(width) is not int or type(height) is not int or not (width > 0 and height > 0)
                    or type(hz) not in (int, float) or not 0 <= hz <= 10000
                    or identifier is None or identifier in seen):
                raise ValueError(f"Invalid or duplicate KScreen mode: {name}")
            if enabled and identifier == current_id:
                current = len(modes)
            seen.add(identifier)
            modes.append({"width": width, "height": height, "refresh_rate": round(hz * 1000),
                          "is_preferred": identifier in preferred})
        logical = None
        if enabled:
            pos, scale, rotation = raw.get("pos"), raw.get("scale", 1), raw.get("rotation")
            if (not isinstance(pos, dict) or type(pos.get("x")) is not int or type(pos.get("y")) is not int
                    or type(scale) not in (float, int) or not 0 < scale <= 100):
                raise ValueError(f"Invalid KScreen output geometry: {name}")
            rotation = rotation if type(rotation) is int else None
            logical = {"x": pos["x"], "y": pos["y"], "scale": scale, "transform": ROTATION_NAMES.get(rotation),
                       "width": 0, "height": 0}
            if current is not None:
                logical.update(geometry_size(modes[current], scale, ROTATION_VALUES.get(rotation)))
        output_id = mode_id(raw.get("id"))
        if output_id is not None:
            if output_id in names_by_id:
                raise ValueError(f"Duplicate KScreen output ID: {output_id}")
            names_by_id[output_id] = name
        replicas[name] = mode_id(raw.get("replicationSource"))
        vrr = raw.get("vrrPolicy")
        outputs[name] = {"name": name, "enabled": enabled, "powered": None, "logical": logical,
                         "current_mode": current, "modes": modes, "vrr_supported": False, "vrr_enabled": None,
                         "kde_vrr_policy": VRR_POLICIES.get(vrr) if type(vrr) is int else None}
    for name, source in replicas.items():
        source_name = names_by_id.get(source)
        if source_name and source_name != name:
            outputs[name]["kde_replication_source"] = source_name
    return outputs


class KdeReader(PollingOutputReader):
    id = "kde"
    can_edit = False
    native_settings = "kde"
    profile_file = None
    mirror_mode: MirrorMode = "none"

    def __init__(self, path):
        self.session_key = f"kde:{path}"
        self.native_settings_available = shutil.which("kcmshell6") is not None

    def outputs(self):
        # Force the Wayland inventory, not an XWayland or test backend.
        return normalize(json.loads(command("env", "-u", "KSCREEN_BACKEND", "QT_QPA_PLATFORM=wayland",
                                            "kscreen-doctor", "--json")))

    def mirror_view(self, detected):
        return {"status": "idle", "available": False, "targets": []}
