"""Reusable wlr-randr 0.5 output inventory and batch argument mapping."""
import math

from .state import TRANSFORMS, geometry_size


TRANSFORM_KEYS = {value: key for key, value in TRANSFORMS.items()}


def arguments(layout, names):
    args = []
    for name in names:
        state = layout[name]
        args.extend(("--output", name, "--on" if state["enabled"] else "--off"))
        if state["enabled"]:
            args.extend(("--mode", state["mode"] + "Hz", "--pos", f"{state['x']},{state['y']}",
                         "--scale", str(state["scale"]), "--transform", state["transform"]))
    return args


def normalize(inventory):
    if not isinstance(inventory, list):
        raise ValueError("Invalid wlr-randr output inventory")
    outputs = {}
    for raw in inventory:
        if not isinstance(raw, dict) or not isinstance(raw.get("name"), str) or not raw["name"]:
            raise ValueError("Invalid wlr-randr output name")
        name = raw["name"]
        if name in outputs:
            raise ValueError(f"Duplicate wlr-randr output: {name}")
        enabled, reported = raw.get("enabled"), raw.get("modes")
        if type(enabled) is not bool or not isinstance(reported, list):
            raise ValueError(f"Incomplete wlr-randr output: {name}")
        modes, current = [], None
        for item in reported:
            if not isinstance(item, dict):
                raise ValueError(f"Invalid wlr-randr mode: {name}")
            width, height, hz = item.get("width"), item.get("height"), item.get("refresh")
            if (type(width) is not int or type(height) is not int or not (0 < width and 0 < height)
                    or type(hz) not in (int, float) or not 0 <= hz <= 10000):
                raise ValueError(f"Invalid wlr-randr mode: {name}")
            if enabled and item.get("current") is True:
                if current is not None:
                    raise ValueError(f"Multiple current modes: {name}")
                current = len(modes)
            modes.append({"width": width, "height": height, "refresh_rate": round(hz * 1000),
                          "is_preferred": item.get("preferred") is True})
        logical = None
        if enabled:
            pos, scale, transform = raw.get("position"), raw.get("scale"), raw.get("transform")
            if (not isinstance(pos, dict) or any(type(pos.get(axis)) is not int for axis in ("x", "y"))
                    or type(scale) not in (int, float) or not 0 < scale <= 100
                    or not math.isfinite(scale) or not isinstance(transform, str)):
                raise ValueError(f"Invalid wlr-randr output geometry: {name}")
            logical = {"x": pos["x"], "y": pos["y"], "scale": scale, "transform": TRANSFORM_KEYS.get(transform),
                       "width": 0, "height": 0}
            if current is not None:
                mode = modes[current]
                size = geometry_size(mode, scale, transform)
                logical.update(size)
        # The protocol reports the currently enabled head and adaptive-sync state;
        # it does not carry DPMS or reliably distinguish disabled VRR from unsupported.
        outputs[name] = {"name": name, **{k: raw.get(k) for k in ("make", "model", "serial")},
                         "enabled": enabled, "powered": None, "modes": modes, "logical": logical,
                         "current_mode": current, "vrr_supported": False,
                         "vrr_enabled": raw.get("adaptive_sync")}
    return outputs
