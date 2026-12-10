"""Normalized output and layout model shared by all compositors."""
import math


TRANSFORMS = dict(zip(
    ("Normal", "_90", "_180", "_270", "Flipped", "Flipped90", "Flipped180", "Flipped270"),
    ("normal", "90", "180", "270", "flipped", "flipped-90", "flipped-180", "flipped-270"),
))


# Niri's serde output uses "90", "180", and "270"; the other adapters
# normalize those to the Rust variant spellings before reaching this layer.
TRANSFORM_NAMES = {**TRANSFORMS, **{key[1:]: value for key, value in TRANSFORMS.items() if key.startswith("_")}}


def mode_value(mode):
    rate = mode["refresh_rate"]
    return f'{mode["width"]}x{mode["height"]}@{rate // 1000}.{rate % 1000:03}'


def snapshot(detected):
    result = {}
    for name, output in detected.items():
        logical = output.get("logical")
        index = output.get("current_mode")
        if logical is None or index is None:
            result[name] = {"enabled": False}
            continue
        state = {"enabled": True, "mode": mode_value(output["modes"][index]),
                 **{key: logical[key] for key in ("x", "y", "scale", "width", "height")}}
        transform = TRANSFORM_NAMES.get(logical.get("transform"))
        if transform:
            state["transform"] = transform
        if "vrrPolicy" in output:
            state.update({key: output[key] for key in ("vrrPolicy", "vrrOverride", "vrrSelector")})
        elif output.get("vrr_supported") and not output.get("vrrPolicyBackend"):
            state["vrr"] = output.get("vrr_enabled", False)
        if "mirror" in output:
            state["mirror"] = output["mirror"]
        result[name] = state
    return result


def geometry(state, modes):
    width, height = modes[state["mode"]]
    if state.get("transform") in {"90", "270", "flipped-90", "flipped-270"}:
        width, height = height, width
    state.update(width=math.floor(width / state["scale"] + .5),
                 height=math.floor(height / state["scale"] + .5))


def geometry_size(mode, scale, transform):
    key = mode_value(mode)
    state = {"mode": key, "scale": scale, "transform": transform}
    geometry(state, {key: (mode["width"], mode["height"])})
    return {field: state[field] for field in ("width", "height")}

def validate_layout(states):
    active = [(name, state) for name, state in states.items() if state["enabled"] and not state.get("mirror")]
    if not active:
        raise ValueError("Keep at least one display enabled")
    for index, (name, a) in enumerate(active):
        if any(not -(2**31) <= a[k] < 2**31 for k in ("x", "y")):
            raise ValueError(f"Position out of range: {name}")
        for other, b in active[index+1:]:
            if (a["x"] < b["x"] + b["width"] and b["x"] < a["x"] + a["width"]
                    and a["y"] < b["y"] + b["height"] and b["y"] < a["y"] + a["height"]):
                raise ValueError(f"Displays overlap: {name}, {other}")


def target_states(detected, edits, *, check_layout=True):
    if not isinstance(edits, dict) or not edits or any(not isinstance(edit, dict) for edit in edits.values()):
        raise ValueError("Select at least one matching display")
    before = snapshot(detected)
    desired = {name: dict(state) for name, state in before.items()}
    for name, edit in edits.items():
        if name not in detected:
            raise ValueError(f"Display disconnected: {name}")
        if set(edit) - {"enabled", "mode", "scale", "x", "y", "transform", "vrr", "vrrPolicy"}:
            raise ValueError(f"Unsupported display setting for {name}")
        if type(edit.get("enabled", True)) is not bool:
            raise ValueError("Invalid enabled value")
        old = before[name]
        if old["enabled"] and "transform" not in old:
            raise ValueError(f"Cannot safely change the existing mode or transform of {name}")
        if not edit.get("enabled", True):
            if detected[name].get("is_custom_mode"):
                raise ValueError(f"Cannot safely restore the custom mode of {name} after disabling it")
            desired[name] = {"enabled": False}
            continue
        modes = detected[name]["modes"]
        preferred = next((mode for mode in modes if mode["is_preferred"]), modes[0] if modes else None)
        if not preferred:
            raise ValueError(f"No available modes: {name}")
        lookup = {mode_value(mode): (mode["width"], mode["height"]) for mode in modes}
        right = max((item["x"] + item["width"] for item in before.values() if item["enabled"]), default=0)
        state = {"enabled": True, "mode": old.get("mode", mode_value(preferred)), "scale": 1,
                 "x": right, "y": 0, "transform": "normal", **old, **edit}
        if state["mode"] not in lookup:
            raise ValueError(f"Invalid mode for {name}")
        if type(state["scale"]) not in (int, float) or not 0 < state["scale"] <= 10:
            raise ValueError(f"Invalid scale for {name}")
        if any(type(state[key]) is not int for key in ("x", "y")):
            raise ValueError(f"Coordinates must be integers: {name}")
        if any(not -(2**31) <= state[key] < 2**31 for key in ("x", "y")):
            raise ValueError(f"Position out of range: {name}")
        if state["transform"] not in TRANSFORMS.values():
            raise ValueError(f"Unknown transform for {name}")
        if "vrr" in edit and (type(edit["vrr"]) is not bool or not detected[name].get("vrr_supported")):
            raise ValueError(f"VRR unavailable for {name}")
        if "vrrPolicy" in edit and ("vrrPolicy" not in old or not isinstance(edit["vrrPolicy"], str)):
            raise ValueError(f"VRR policy unavailable for {name}")
        if detected[name].get("is_custom_mode") and state["mode"] != old.get("mode"):
            raise ValueError(f"Cannot replace a custom mode safely: {name}")
        try:
            geometry(state, lookup)
        except OverflowError as exc:
            raise ValueError(f"Scale is too small for {name}") from exc
        desired[name] = state
    if check_layout:
        validate_layout(desired)
    return before, desired


def save_values(state, before, detected):
    result = dict(state)
    if detected.get("is_custom_mode"):
        result.pop("mode", None)
    if state.get("vrr") == before.get("vrr"):
        result.pop("vrr", None)
    return result


def identity(output):
    return [output.get(key) for key in ("name", "make", "model", "serial")]


def matches(expected, actual):
    return all(name in actual and all(
        abs(actual[name].get(key, 0) - value) < 0.001 if key == "scale"
        else actual[name].get(key) == value
        for key, value in state.items() if key not in ("width", "height")
        and not (state.get("mirror") and key in ("x", "y")))
        for name, state in expected.items())


def rollback_layout(before, preview, current, detected, matching, steps=None):
    """Revert final or intermediate values written by this preview, preserving other edits."""
    steps = steps or {}
    absent = object()
    sizes = {"width", "height"}
    policy = {"vrrPolicy", "vrrOverride", "vrrSelector"}
    geometry_fields = {"mode", "scale", "transform"}
    wanted, conflicts = {}, []

    def equal(left, right, keys):
        for key in keys:
            a, b = left.get(key, absent), right.get(key, absent)
            if key == "scale" and type(a) in (int, float) and type(b) in (int, float):
                if abs(a - b) < .001:
                    continue
            if a != b:
                return False
        return True

    for name, original in before.items():
        shown = preview.get(name, original)
        keys = (original.keys() | shown.keys()) - sizes
        changed = keys if not equal(original, shown, {"enabled"}) else {
            key for key in keys if not equal(original, shown, {key})}
        checkpoints = steps.get(name, ())
        changed.update(key for step in checkpoints for key in step.keys() - {"enabled"} - sizes
                       if key in original and not equal(original, step, {key}))
        if not changed:
            continue
        if name not in matching:
            conflicts.append(f"Disconnected or changed: {name}")
            continue
        now = current[name]
        if "enabled" in changed:
            # Power transitions don't have an independent mode or scale when disabled. A
            # newly enabled head with foreign edits stays on rather than dropping those edits.
            if not equal(now, original, keys):
                tracking_on = any(step.get("enabled") is True for step in checkpoints)
                power_step = any(
                    step.get("enabled") is True
                    and keys <= step.keys()
                    and equal(now, step, (now.keys() | step.keys()) - sizes)
                    for step in checkpoints
                )
                # An On attempt alone proves nothing about the auto-selected mode
                # or position. Tracked adapters must have a full checkpoint.
                matches_preview = equal(now, shown, keys) and (original["enabled"] or not tracking_on)
                if power_step or matches_preview:
                    wanted[name] = dict(original)
                else:
                    conflicts.append(f"Preserved newer settings on {name}")
            continue
        if not now["enabled"]:
            conflicts.append(f"Preserved newer settings on {name}")
            continue

        merged = now.copy()
        groups = []
        if changed & policy:
            groups.append(policy)
            changed -= policy
        if "mirror" in changed:
            # A mirrored head may report its source's position while the preview is active.
            # The relation and its independent placement must be restored together.
            groups.append({"mirror", "x", "y"})
            changed -= {"mirror", "x", "y"}
        groups.extend({key} for key in sorted(changed))
        for group in groups:
            compared = group - {"x", "y"} if "mirror" in group and shown.get("mirror") else group
            if equal(now, original, group) or ("mirror" in group and original.get("mirror")
                                                and equal(now, original, group - {"x", "y"})):
                continue
            owned_step = any(compared <= step.keys() and equal(now, step, compared) for step in checkpoints)
            if not equal(now, shown, compared) and not owned_step:
                conflicts.append(f"Preserved newer settings on {name}: " + ", ".join(sorted(group)))
                continue
            for key in group:
                if key in original:
                    merged[key] = original[key]
                else:
                    merged.pop(key, None)
        if merged == now:
            continue
        if not equal(merged, now, geometry_fields):
            modes = {mode_value(mode): (mode["width"], mode["height"]) for mode in detected[name]["modes"]}
            if merged.get("mode") not in modes or "transform" not in merged:
                conflicts.append(f"Cannot restore the changed geometry on {name}: original mode unavailable")
                continue
            geometry(merged, modes)
        wanted[name] = merged
    return wanted, conflicts

def eligible(plan, active):
    if not plan or plan["source"] not in active:
        return None
    targets = [name for name in plan["targets"] if name in active]
    return {"source": plan["source"], "targets": targets} if targets else None


def validate_plan(plan, active):
    if not isinstance(plan, dict):
        raise ValueError("Invalid duplication group")
    source, targets = plan.get("source"), plan.get("targets")
    if not isinstance(source, str) or not isinstance(targets, list) or not targets:
        raise ValueError("Select a source and at least one target display")
    if any(not isinstance(name, str) for name in targets):
        raise ValueError("Invalid duplication target")
    if source in targets or len(targets) != len(set(targets)):
        raise ValueError("Source and target displays must be distinct")
    if not {source, *targets} <= active:
        raise ValueError("Every display in the duplication group must be enabled")
    return {"source": source, "targets": sorted(targets)}
