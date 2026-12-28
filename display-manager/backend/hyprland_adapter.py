"""Hyprland adapter: native mirroring and managed Lua configuration."""
import hashlib

from .config_editor import read
from .hyprland import Hyprland, render
from .outputs import has_replacement
from .interface import MirrorMode
from .state import eligible, identity, matches, snapshot, target_states, validate_layout


class HyprlandBackend:
    id = "hyprland"
    can_edit = True
    can_toggle_outputs = True
    can_edit_vrr = False
    persistent = True
    profile_file = "profiles-hyprland.json"
    mirror_mode: MirrorMode = "native"
    timer_env = ("HYPRLAND_INSTANCE_SIGNATURE", "XDG_CONFIG_HOME", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR")

    def __init__(self, instance):
        self.session_key = str(instance)
        self.hypr = Hyprland(instance)

    def bind_runtime(self, path):
        pass

    def check_ready(self):
        self.hypr.verify_version()

    def switch_panel(self, name, enable, detected):
        self.check_ready()
        _, desired = target_states(detected, {name: {"enabled": enable}})
        self.stage_config({name: desired[name]}, {}, detected)
        if self.outputs() != detected:
            raise ValueError("Hyprland outputs changed during panel recovery")
        self.hypr.apply(desired, [name])

    def events(self):
        for event in self.hypr.event_lines():
            print(event, flush=True)

    def template(self, names):
        self.check_ready()
        states = snapshot(self.outputs())
        return render({name: states[name] for name in names or states})[0]

    def outputs(self):
        return self.hypr.outputs()

    def apply(self, wanted, current, touched, *, best_effort=False):
        disabling = [name for name in touched if not wanted[name]["enabled"]]
        enabling = [name for name in touched if wanted[name]["enabled"]]
        if enabling:
            self.hypr.apply(wanted, enabling)
        if disabling:
            self.hypr.wait_for(lambda: has_replacement(self.outputs(), wanted),
                               "Hyprland could not verify a replacement display")
            self.hypr.apply(wanted, disabling)
        self.hypr.wait_for(lambda: matches(wanted, snapshot(self.outputs())),
                           "Hyprland did not apply the requested display layout")
        return []

    def prepare_layout(self, desired, group, before, edits):
        targets = group["targets"] if group else []
        right = max((state["x"] + state["width"] for name, state in desired.items()
                     if state["enabled"] and name not in targets and not state.get("mirror")), default=0)
        for name, state in desired.items():
            if not state["enabled"]:
                continue
            state["mirror"] = group["source"] if name in targets else ""
            if before.get(name, {}).get("mirror") and not state["mirror"] and not {"x", "y"} <= edits.get(name, {}).keys():
                state["x"], state["y"] = right, 0
                right += state["width"]
        validate_layout(desired)

    def changed(self, before, desired):
        return [name for name, state in desired.items() if not matches({name: state}, before)]

    def stage_config(self, changes, persisted, detected):
        managed, source = self.hypr.config()
        if missing := set(changes) - set(managed):
            raise ValueError("These Hyprland outputs are outside the managed file: " + ", ".join(sorted(missing)))
        return [], {str(self.hypr.path): hashlib.sha256(source.encode()).hexdigest()}

    def config_matches(self, files):
        if self.hypr.path.is_symlink():
            return False
        source = read(self.hypr.path)
        return {str(self.hypr.path): hashlib.sha256(source.encode()).hexdigest()} == files

    def persist(self, pending, record):
        managed, source = self.hypr.config()
        if {str(self.hypr.path): hashlib.sha256(source.encode()).hexdigest()} != pending["files"]:
            raise ValueError("The managed Hyprland display configuration changed during preview")
        changed = {name: pending["desired"][name] for name in pending["changed"]}
        managed.update(changed)

        def verified():
            detected = self.outputs()
            return ({name: identity(output) for name, output in detected.items()} == pending["identities"]
                    and matches(pending["desired"], snapshot(detected)))

        self.hypr.write(managed, source, pending["id"], record, verified)
        return changed

    def after_restore_files(self, pending):
        if pending.get("writes"):
            self.hypr.reload()

    def adjust_restore(self, wanted, pending):
        enabled = {name for name, state in wanted.items() if state["enabled"]}
        group = eligible(pending.get("mirrorBefore"), enabled)
        if group != pending.get("mirrorBefore"):
            self.prepare_layout(wanted, group, pending["before"], {})

    def duplication(self, detected):
        return self.hypr.group(detected)

    def check_group(self, group, enabled):
        return self.hypr.check_group(group, enabled)

    def mirror_view(self, detected):
        group = self.duplication(detected)
        return {"status": "running" if group else "idle", "available": True, "native": True,
                "targets": [], **(group or {})}

    def apply_window_mirror(self, group, detected):
        raise ValueError("Native duplication must go through display preview")

    def stop_window_mirror(self):
        raise ValueError("Native duplication must go through display preview")
