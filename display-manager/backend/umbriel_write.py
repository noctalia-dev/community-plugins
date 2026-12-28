"""Opt-in Umbriel editing through wlr-output-management and a managed TOML include."""
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile
import time

from .config_editor import atomic, read
from .outputs import check_replacement, losing_outputs
from .process import command
from .rollback_session import SessionReplaced, external_ipc
from .mirror import WindowMirrorBackend
from .umbriel_mirror import UmbrielMirror
from .state import geometry, identity, matches, mode_value, snapshot, validate_layout
from .umbriel import UmbrielBackend, read_reply
from .verification import wait_for
from .wlr_randr import arguments
from .wlr_session import switch_wlr_panel
from .umbriel_vrr import POLICIES, VRR_KEYS, policy_snapshot, set_policy, vrr_changes

try:
    import tomllib
except ImportError:  # Python 3.10 still supports session-only updates.
    tomllib = None

MARKER = "# Managed by Display Manager (Umbriel)"
MANAGED_KEYS = {"enabled", "mode", "position", "scale", "transform", "vrr"}


def writable_session(path):
    runtime, display = os.environ.get("XDG_RUNTIME_DIR"), os.environ.get("WAYLAND_DISPLAY")
    if not runtime or not display or Path(display).name != display or os.environ.get("WAYLAND_SOCKET"):
        return False
    # Both protocols must address the same session; never guess for a custom socket.
    expected = Path(runtime) / f"umbriel-{display}.sock"
    return os.environ.get("NOCTALIA_UMBRIEL_EDIT") == "1" and Path(path) == expected


def policy(state):
    result = {"enabled": state["enabled"]}
    if state["enabled"]:
        result.update(mode=state["mode"], position=[state["x"], state["y"]],
                      scale=state["scale"], transform=state["transform"])
    return result


def layout_only(state):
    return {key: value for key, value in state.items() if key not in (*VRR_KEYS, "vrr")}


def managed_fields(name, state, before, policies):
    fields = {} if matches({name: layout_only(state)}, before) else policy(state)
    if name in policies:
        fields["vrr"] = policies[name]["vrrPolicy"]
    return fields


def load_managed(path):
    if tomllib is None:
        raise ValueError("Saving Umbriel configuration requires Python 3.11 or newer")
    if path.is_symlink() or not path.is_file() or path.stat().st_uid != os.getuid():
        raise ValueError("Choose an existing dedicated Umbriel TOML include, not a symlink")
    source = read(path)
    if source.splitlines()[:1] != [MARKER]:
        raise ValueError("The Umbriel include is not marked as managed by Display Manager")
    data = tomllib.loads(source)
    output = data.get("output", {})
    if set(data) - {"output"} or not isinstance(output, dict):
        raise ValueError("The managed Umbriel include may contain only output settings")
    for fields in output.values():
        if not isinstance(fields, dict) or set(fields) - MANAGED_KEYS:
            raise ValueError("The managed Umbriel include contains unrelated settings")
    return source, output


def render_managed(output):
    lines = [MARKER]
    for name, fields in sorted(output.items()):
        lines.extend(("", "[output." + json.dumps(name, ensure_ascii=False) + "]"))
        for key, value in fields.items():
            lines.append(f"{key} = {json.dumps(value, ensure_ascii=False, allow_nan=False)}")
    text = "\n".join(lines) + "\n"
    tomllib.loads(text)
    return text


class UmbrielWritableBackend(WindowMirrorBackend, UmbrielBackend):
    can_edit = True
    can_toggle_outputs = True
    switch_panel = switch_wlr_panel
    profile_file = "profiles-umbriel.json"
    can_edit_vrr = False
    vrr_policies = POLICIES
    timer_env = ("NOCTALIA_UMBRIEL_EDIT", "NOCTALIA_UMBRIEL_MANAGED_FILE", "UMBRIEL_SOCKET",
                 "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR", "PATH")

    def __init__(self, path):
        super().__init__(path)
        configured = os.environ.get("NOCTALIA_UMBRIEL_MANAGED_FILE")
        self.managed = Path(configured) if configured else None
        self.persistent = self.managed is not None
        if self.managed and (not self.managed.is_absolute() or self.managed.suffix != ".toml"
                             or self.managed.name == "config.toml"):
            raise ValueError("Set NOCTALIA_UMBRIEL_MANAGED_FILE to a dedicated absolute .toml include")

    def bind_runtime(self, path):
        self.mirror = UmbrielMirror(path, command, self.windows)

    @contextmanager
    def hotplug_events(self):
        with self.request({"cmd": "subscribe", "events": ["outputs"]}) as (connection, _):
            yield connection

    def windows(self):
        return self.ipc("windows").get("ok")

    def check_ready(self):
        pass

    def policy_ipc(self, verb, args):
        return self.ipc(verb, args, allow_error=True, timeout=.4)

    def outputs(self):
        outputs = super().outputs()
        candidates = [o for o in outputs.values() if o["enabled"] and o["vrr_supported"]]
        for output in outputs.values():
            output["vrrPolicyBackend"] = True
        if not candidates:
            return outputs
        try:
            response = self.policy_ipc("config-get", ["output"])
            if response.get("err") == "unknown config key: output":
                config = {}
            else:
                config = response.get("ok", {}).get("value")
            if not isinstance(config, dict):
                return outputs
            for output in candidates:
                config_name = output.get("config_name")
                if config_name and sum((item.get("config_name") or "").lower() == config_name.lower()
                                       for item in outputs.values()) != 1:
                    continue
                try:
                    state = policy_snapshot(config, self.policy_ipc, output["name"], output.get("config_name"))
                    output.update(state)
                except (ValueError, OSError):
                    continue
        except (ValueError, OSError):
            pass  # Layout can still be inspected when the policy query is unavailable.
        return outputs

    def prepare_layout(self, desired, group, before, edits):
        for name, edit in edits.items():
            state = desired[name]
            prior = before[name]
            if "vrr" in edit:
                raise ValueError("The boolean VRR switch is read-only on Umbriel; select a VRR policy")
            if "vrrPolicy" in edit:
                if not state["enabled"] or "vrrSelector" not in prior or edit["vrrPolicy"] not in POLICIES:
                    raise ValueError(f"VRR policy is unavailable for {name}")
                if edit["vrrPolicy"] != prior["vrrPolicy"]:
                    if self.managed and prior["vrrOverride"]:
                        raise ValueError(f"An existing runtime override controls VRR on {name}")
                    state["vrrOverride"] = True
            if state["enabled"]:
                if not .25 <= state["scale"] <= 4:
                    raise ValueError("Umbriel scale must be between 0.25 and 4")
                # The Wayland protocol uses 24.8 fixed-point scale.
                state["scale"] = round(state["scale"] * 256) / 256
                modes = {state["mode"]: tuple(map(int, state["mode"].split("@", 1)[0].split("x")))}
                geometry(state, modes)
        validate_layout(desired)

    def changed(self, before, desired):
        return [name for name, state in desired.items() if not matches({name: state}, before)]

    def validate_targets(self, desired, touched, detected, *, restoring=False):
        if not restoring and touched and any(o["enabled"] and not o["powered"] for o in detected.values()):
            raise ValueError("Wake the connected displays before changing the Umbriel layout")
        for name in touched:
            state = desired[name]
            output = detected[name]
            if output["enabled"] and output["current_mode"] is None:
                raise ValueError(f"Cannot reliably restore the current mode of {name}")
            if state["enabled"]:
                supported = {mode_value(mode) for mode in output["modes"] if mode["refresh_rate"] > 0}
                if state["mode"] not in supported:
                    raise ValueError(f"Cannot safely apply an unreported mode on {name}")

    def apply(self, wanted, current, touched, *, best_effort=False):
        if not touched:
            return []
        detected = self.outputs()
        observed = snapshot(detected)
        if set(observed) != set(current) or not matches(current, observed):
            raise ValueError("Umbriel outputs changed before applying the layout")
        self.validate_targets(wanted, touched, detected, restoring=best_effort)
        merged = {**observed, **wanted}
        validate_layout(merged)
        initial_ids = {name: identity(output) for name, output in detected.items()}
        policies = vrr_changes(observed, {name: wanted[name] for name in touched
                                         if observed[name]["enabled"]})
        for name, state in policies.items():
            prior = observed[name]
            if prior.get("vrrSelector") != state["vrrSelector"]:
                raise ValueError(f"Umbriel VRR selector changed for {name}")
            set_policy(self.policy_ipc, state["vrrSelector"], state["vrrPolicy"] if state["vrrOverride"] else None)
        if policies:
            detected = self.outputs()
            if {name: identity(output) for name, output in detected.items()} != initial_ids:
                raise ValueError("Umbriel outputs changed during the VRR update")
            observed = snapshot(detected)
        # Updating a native policy can cause Umbriel to reapply output config.
        # Preserve layout decisions for the other outputs too, without rewriting their policies.
        desired_layout = {**current, **wanted}
        layout_edits = [name for name, state in desired_layout.items()
                        if not matches({name: layout_only(state)}, observed)]
        if layout_edits:
            self.validate_targets(desired_layout, layout_edits, detected, restoring=best_effort)
            validate_layout(desired_layout)
            argv = arguments(desired_layout, layout_edits)
            external_ipc(command, "wlr-randr", "--dryrun", *argv)
            if losing_outputs(observed, desired_layout):
                fresh = self.outputs()
                if ({name: identity(o) for name, o in fresh.items()} != initial_ids
                        or not matches(observed, snapshot(fresh))):
                    raise ValueError("Umbriel outputs changed after the dry run")
                check_replacement(fresh, observed, desired_layout, planned=True)
            external_ipc(command, "wlr-randr", *argv)
        return []

    def managed_candidate(self, changes, before, policies):
        source, prior = load_managed(self.managed)
        updated = {name: values.copy() for name, values in prior.items()}
        for name, state in changes.items():
            selector = state.get("vrrSelector", name)
            fields = managed_fields(name, state, before, policies)
            if fields:
                updated.setdefault(selector, {}).update(fields)
        candidate = render_managed(updated)
        with tempfile.TemporaryDirectory(prefix="display-manager-umbriel-") as temporary:
            path = Path(temporary) / "display.toml"
            path.write_text(candidate, encoding="utf-8")
            result = json.loads(command("umbriel", "config", "validate", "-c", str(path), "--json"))
            if result.get("valid") is not True or result.get("diagnostics"):
                raise ValueError("Umbriel refused the proposed managed configuration")
        return source, candidate

    def stage_config(self, changes, persisted, detected):
        if not shutil.which("wlr-randr"):
            raise ValueError("Install wlr-randr before editing Umbriel displays")
        self.validate_targets(snapshot(detected), changes, detected)
        self.validate_targets(changes, changes, detected)
        if not self.managed or not changes:
            return [], {}
        before = snapshot(detected)
        source, _ = self.managed_candidate(changes, before, vrr_changes(before, changes))
        return [], {str(self.managed): hashlib.sha256(source.encode()).hexdigest()}

    def config_matches(self, files):
        if not self.managed:
            return not files
        source, _ = load_managed(self.managed)
        return files == {str(self.managed): hashlib.sha256(source.encode()).hexdigest()}

    def config_value(self, name, key, *, timeout=.25):
        selector = "output." + json.dumps(name, ensure_ascii=False) + "." + key
        with self.request({"cmd": "config-get", "args": [selector]}, timeout=timeout) as (_, stream):
            response = read_reply(stream)
            value = response.get("ok") if response else None
            if not isinstance(value, dict) or value.get("override") or "value" not in value:
                raise ValueError(f"Umbriel configuration is overridden or unreadable: {selector}")
            return value["value"]

    def persist(self, pending, record):
        changes = {name: pending["desired"][name] for name in pending["changed"]}
        if not self.managed:
            return changes  # Explicitly session-only.
        if not self.config_matches(pending["files"]):
            raise ValueError("The Umbriel managed file changed during preview")
        policies = vrr_changes(pending["before"], changes)
        source, candidate = self.managed_candidate(changes, pending["before"], policies)
        if pending["files"] != {str(self.managed): hashlib.sha256(source.encode()).hexdigest()}:
            raise ValueError("The Umbriel managed file changed during validation")
        mode = self.managed.stat().st_mode & 0o777
        backup = self.managed.with_name(f".{self.managed.name}.display-manager-{pending['id']}.bak")
        if backup.exists() or backup.is_symlink():
            raise ValueError("Umbriel backup destination already exists")
        atomic(backup, source, mode)
        record({str(self.managed): {"backup": str(backup), "new": candidate, "permissions": mode}})
        if self.managed.is_symlink() or read(self.managed) != source:
            raise ValueError("The Umbriel managed file changed before saving")
        atomic(self.managed, candidate, mode)
        expected = {name: state.copy() for name, state in pending["desired"].items()}
        for name, state in policies.items():
            set_policy(self.policy_ipc, state["vrrSelector"], None)
            expected[name]["vrrOverride"] = False
        deadline = time.monotonic() + 2

        def effective_config():
            try:
                effective = all(time.monotonic() < deadline and
                                self.config_value(state.get("vrrSelector", name), key,
                                                  timeout=min(.25, max(.01, deadline - time.monotonic()))) == value
                                for name, state in changes.items()
                                for key, value in managed_fields(name, state, pending["before"], policies).items())
            except SessionReplaced:
                raise
            except (ValueError, OSError):
                effective = False
            if not effective:
                return False
            detected = self.outputs()
            if {name: identity(output) for name, output in detected.items()} != pending["identities"]:
                raise ValueError("Umbriel displays changed while loading the include")
            return matches(expected, snapshot(detected))

        if wait_for(effective_config, attempts=8, interval=.15, deadline=deadline, delay_first=True):
            return changes
        raise ValueError("Umbriel did not load the include or another setting takes precedence")

    def after_restore_files(self, pending):
        if pending.get("writes"):
            time.sleep(.35)

    def adjust_restore(self, wanted, pending):
        candidates = vrr_changes(pending.get("before", {}), pending.get("desired", {}))
        if not candidates:
            return
        observed = snapshot(self.outputs())
        for name, new in candidates.items():
            if name not in wanted or name not in observed:
                continue
            found = observed[name]
            old = wanted[name]
            # If another client changed the override since our preview, leave that policy alone.
            # A removed override after managed-save failure is still part of our transaction.
            if (found.get("vrrOverride") and
                    (found.get("vrrPolicy"), found.get("vrrSelector")) not in
                    ((new.get("vrrPolicy"), new.get("vrrSelector")),
                     (old.get("vrrPolicy"), old.get("vrrSelector")))):
                for key in VRR_KEYS:
                    old.pop(key, None)
