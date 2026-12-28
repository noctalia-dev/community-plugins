"""Session-only wlroots transactions through wlr-randr."""
import json
import os
from pathlib import Path
import stat

from .interface import MirrorMode, OutputManagerActive
from .polling import PollingOutputReader
from .outputs import check_replacement
from .process import command
from .rollback_session import external_ipc
from .state import geometry, identity, matches, mode_value, snapshot, target_states, validate_layout
from .wlr_randr import arguments, normalize


def owned_socket_identity(path, label):
    info = path.stat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
        raise ValueError(f"The {label} session socket is not owned by this user")
    return info.st_dev, info.st_ino


def kanshi_running():
    # Conservative: another instance owned by the user may already own the outputs.
    # Read only process names for this UID; never stop another manager.
    uid = os.getuid()
    for entry in Path("/proc").iterdir():
        if not entry.name.isascii() or not entry.name.isdigit():
            continue
        try:
            if entry.stat().st_uid == uid and (entry / "comm").read_text().strip() == "kanshi":
                return True
        except (OSError, UnicodeError):
            continue
    return False


def switch_wlr_panel(backend, name, enable, detected):
    # No config, VRR policy or mirror changes during automatic recovery.
    _, desired = target_states(detected, {name: {"enabled": enable}})
    if enable and not any(mode["refresh_rate"] > 0 and mode_value(mode) == desired[name]["mode"]
                          for mode in detected[name]["modes"]):
        raise ValueError("Panel has no usable preferred mode")
    args = arguments(desired, [name])
    if kanshi_running():
        raise OutputManagerActive("Kanshi is managing the displays")
    external_ipc(command, "wlr-randr", "--dryrun", *args)
    if backend.outputs() != detected or kanshi_running():
        raise ValueError("Display state or manager changed after the dry run")
    external_ipc(command, "wlr-randr", *args)


class WlrSessionReader(PollingOutputReader):
    id = "wlroots"
    label = "Wayland"
    can_edit = False
    profile_file = None
    mirror_mode: MirrorMode = "none"

    def __init__(self, socket, session_token):
        self.socket = socket
        self.session_key = f"{self.id}:{socket}:{session_token}"

    def outputs(self):
        return normalize(json.loads(external_ipc(command, "wlr-randr", "--json")))

    def mirror_view(self, detected):
        return {"status": "idle", "available": False, "targets": []}


class WlrSessionBackend(WlrSessionReader):
    can_edit = True
    can_toggle_outputs = True
    can_edit_vrr = False
    persistent = False
    timer_env = ("WAYLAND_DISPLAY", "XDG_RUNTIME_DIR", "XDG_CURRENT_DESKTOP", "PATH")

    def __init__(self, socket, session_token):
        super().__init__(socket, session_token)
        # A timer from a replaced compositor must not scope into its successor.
        self.session_key += ":" + ":".join(map(str, self.socket_identity()))

    def bind_runtime(self, path):
        pass

    def check_ready(self):
        pass

    def socket_identity(self):
        return owned_socket_identity(self.socket, self.label)

    def prepare_layout(self, desired, group, before, edits):
        if group:
            raise ValueError(f"Display duplication is unavailable on {self.label}")
        for name, edit in edits.items():
            state = desired[name]
            if "vrr" in edit:
                raise ValueError(f"VRR edits are not available for {self.label}")
            if state["enabled"]:
                if not .25 <= state["scale"] <= 10:
                    raise ValueError(f"{self.label} scale must be between 0.25 and 10")
                state["scale"] = round(state["scale"] * 256) / 256
                mode = state["mode"]
                geometry(state, {mode: tuple(map(int, mode.split("@")[0].split("x")))})
        validate_layout(desired)

    def changed(self, before, desired):
        return [name for name, state in desired.items() if not matches({name: state}, before)]

    def validate_inventory(self, detected):
        pass

    def validate_targets(self, detected, changes):
        self.validate_inventory(detected)
        for name, state in changes.items():
            output = detected[name]
            if output["enabled"] and output["current_mode"] is None:
                raise ValueError(f"Cannot safely restore the unreported current mode of {name}")
            if state["enabled"]:
                modes = {mode_value(mode) for mode in output["modes"] if mode["refresh_rate"] > 0}
                if state["mode"] not in modes or "transform" not in state:
                    raise ValueError(f"Cannot safely apply that mode or transform to {name}")

    def stage_config(self, changes, persisted, detected):
        if kanshi_running():
            raise ValueError(f"Kanshi is running. Pause it before editing {self.label} display settings.")
        self.validate_targets(detected, changes)
        self.preview_ids = {name: identity(output) for name, output in detected.items()}
        self.preview_socket = self.socket_identity()
        return [], {"labwcSocket": ":".join(map(str, self.preview_socket))}

    def apply(self, wanted, current, touched, *, best_effort=False):
        if not touched:
            return []
        if kanshi_running():
            raise OutputManagerActive("Kanshi is managing the displays")
        socket = self.socket_identity()
        if not best_effort and getattr(self, "preview_socket", socket) != socket:
            raise ValueError(f"The {self.label} session changed during preview")
        detected = self.outputs()
        actual = snapshot(detected)
        ids = {name: identity(output) for name, output in detected.items()}
        if (set(actual) != set(current) or not matches(current, actual)
                or (not best_effort and getattr(self, "preview_ids", ids) != ids)):
            raise ValueError(f"{self.label} displays changed before applying the layout")
        changes = {name: wanted[name] for name in touched}
        self.validate_targets(detected, changes)
        validate_layout({**actual, **wanted})
        argv = arguments(wanted, touched)
        external_ipc(command, "wlr-randr", "--dryrun", *argv)
        fresh = self.outputs()
        if kanshi_running():
            raise OutputManagerActive("Kanshi is managing the displays")
        if (socket != self.socket_identity() or {name: identity(output) for name, output in fresh.items()} != ids
                or not matches(actual, snapshot(fresh))):
            raise ValueError(f"{self.label} display state changed after the dry run")
        check_replacement(fresh, actual, actual | wanted, planned=True)
        external_ipc(command, "wlr-randr", *argv)
        return []

    def config_matches(self, files):
        return (files == {"labwcSocket": ":".join(map(str, self.socket_identity()))}
                and not kanshi_running())

    def persist(self, pending, record):
        if not self.config_matches(pending["files"]):
            raise ValueError(f"The {self.label} session or output manager changed; the plugin did not keep the layout")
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

    def apply_window_mirror(self, group, detected):
        raise ValueError(f"Display duplication is unavailable on {self.label}")

    def stop_window_mirror(self):
        raise ValueError(f"Display duplication is unavailable on {self.label}")


class AwakeWlrSessionBackend(WlrSessionBackend):
    """Only edit heads already on when the compositor conflates sleep with disable."""

    can_toggle_outputs = False

    def validate_inventory(self, detected):
        if not detected or not all(output["enabled"] for output in detected.values()):
            raise ValueError(f"Wake or enable all connected {self.label} displays before editing their layout")

    def prepare_layout(self, desired, group, before, edits):
        if any(desired[name]["enabled"] != before[name]["enabled"] for name in edits):
            raise ValueError(f"Output enable/disable is not available in the {self.label} backend")
        super().prepare_layout(desired, group, before, edits)
