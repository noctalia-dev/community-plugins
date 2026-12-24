"""Classify connected outputs separately from editable layout snapshots."""


def internal(name):
    return name.startswith(("eDP-", "LVDS-", "DSI-"))


def enabled(output):
    # Niri has no enabled flag. Incomplete readback must not trigger a wake.
    return (output.get("enabled", False) or output.get("current_mode") is not None
            or output.get("logical") is not None)


def has_layout(output):
    index = output.get("current_mode")
    logical = output.get("logical")
    return (type(index) is int and 0 <= index < len(output.get("modes", ()))
            and isinstance(logical, dict) and all(k in logical for k in ("x", "y", "scale", "width", "height")))


def status(output):
    if not enabled(output):
        return "disabled"
    if output.get("powered") is False:
        return "asleep"
    if (output.get("enabled") is False or not has_layout(output)
            or output["logical"]["width"] <= 0 or output["logical"]["height"] <= 0):
        return "incomplete"
    if output.get("mirror") or output.get("kde_replication_source"):
        return "mirrored"
    return "active"


def usable(output):
    return status(output) == "active"


def describe(detected):
    # UI-only annotations must not leak into saved profiles or IPC comparisons.
    return {name: {**output, "isInternal": internal(name), "outputStatus": status(output)}
            for name, output in detected.items()}


def independent(state):
    return state["enabled"] and not state.get("mirror")


def losing_outputs(before, desired):
    return {name for name, state in before.items()
            if independent(state) and name in desired and not independent(desired[name])}


def has_replacement(detected, desired, *, planned=False):
    """A proposed enable or unmirror can pass preflight, never live verification."""
    for name, state in desired.items():
        if name not in detected or not independent(state):
            continue
        current = status(detected[name])
        if current == "active" or (planned and current in ("disabled", "mirrored")):
            return True
    return False


def check_replacement(detected, before, desired, *, planned=False):
    if losing_outputs(before, desired) and not has_replacement(detected, desired, planned=planned):
        raise ValueError("Could not verify a usable replacement display")
