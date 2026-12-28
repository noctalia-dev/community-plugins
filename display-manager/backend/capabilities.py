"""Effective backend capabilities for the panel, presets and recovery service."""
from .interface import OutputReader


def can_toggle(backend: OutputReader):
    return backend.can_edit and getattr(backend, "can_toggle_outputs", False) is True


def can_recover(backend: OutputReader):
    return can_toggle(backend) and callable(getattr(backend, "switch_panel", None))


def vrr_mode(backend: OutputReader):
    if backend.can_edit:
        if getattr(backend, "vrr_policies", ()):
            return "policy"
        if getattr(backend, "can_edit_vrr", False) is True:
            return "toggle"
    return "activity" if getattr(backend, "vrr_activity_only", False) is True else "none"


def can_persist(backend: OutputReader, pending=None):
    if not backend.can_edit:
        return False
    if pending is not None:
        if not pending["changed"]:
            return False  # Window-only duplication is always session-scoped.
        check = getattr(backend, "pending_persistent", None)
        if check is not None:
            return check(pending)
    return getattr(backend, "persistent", False) is True


def capability_view(backend: OutputReader, *, persist=None):
    mode = vrr_mode(backend)
    result = {
        "edit": backend.can_edit,
        "persist": can_persist(backend) if persist is None else backend.can_edit and persist,
        "outputToggle": can_toggle(backend),
        "panelRecovery": can_recover(backend),
        "mirrorMode": backend.mirror_mode,
        "vrrMode": mode,
        "vrrEdit": mode == "toggle",  # Retain the CLI boolean for older clients.
        "vrrPolicies": backend.vrr_policies if mode == "policy" else (),
    }
    if native := getattr(backend, "native_settings", None):
        result.update(nativeSettings=native, nativeSettingsAvailable=backend.native_settings_available)
    return result
