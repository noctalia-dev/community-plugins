"""Niri IPC, KDL persistence and window-based duplication."""
import hashlib
import json
import os
import socket
import subprocess
import time

from .config_editor import Config, root_config
from .mirror import WindowMirrorBackend
from .niri_mirror import NiriMirror
from .niri_config_evidence import can_verify, config_events, confirm_reload, journal_path, reload_current
from .outputs import has_replacement
from .process import SocketBudget, command
from .rollback_session import SessionReplaced, session_pinned, verify_connected
from .verification import wait_for
from .state import TRANSFORMS, identity, matches, snapshot, validate_layout


def ipc(request):
    path = os.environ["NIRI_SOCKET"]
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        budget = SocketBudget(connection, 5)
        budget.connect(path)
        verify_connected(connection, path)
        budget.sendall(json.dumps(request).encode() + b"\n")
        raw = budget.readline(2 * 1024 * 1024)
        if not raw.endswith(b"\n"):
            raise ValueError("Niri returned an incomplete or oversized IPC reply")
        reply = json.loads(raw)
    if not isinstance(reply, dict) or "Ok" not in reply:
        raise ValueError(f"Niri refused the IPC request: {reply}")
    return reply["Ok"]


def outputs():
    if session_pinned():
        return ipc("Outputs")["Outputs"]
    return json.loads(command("niri", "msg", "-j", "outputs"))


def output_action(verb, *args):
    # Niri 25.11+ uses externally tagged serde enums, not CLI argument strings.
    if verb in ("on", "off"):
        return verb.title()
    if verb == "position":
        return {"Position": {"position": {"Specific": {"x": args[-2], "y": args[-1]}}}}
    if verb == "scale":
        return {"Scale": {"scale": {"Specific": args[0]}}}
    if verb == "transform":
        transform = next((key for key, value in TRANSFORMS.items() if value == args[0]), None)
        if transform is None:
            raise ValueError(f"Unknown Niri transform: {args[0]}")
        return {"Transform": {"transform": transform.removeprefix("_")}}
    if verb == "mode":
        size, refresh = args[0].split("@")
        width, height = map(int, size.split("x"))
        return {"Mode": {"mode": {"Specific": {"width": width, "height": height, "refresh": float(refresh)}}}}
    raise ValueError(f"Unknown Niri output command: {verb}")


def output_command(name, *args):
    if not session_pinned():
        return command("niri", "msg", "output", name, *map(str, args))
    reply = ipc({"Output": {"output": name, "action": output_action(*args)}})
    if reply != {"OutputConfigChanged": "Applied"}:
        raise ValueError(f"Niri did not apply the output request for {name}: {reply}")


def mirror_command(*args):
    if not session_pinned():
        return command(*args)
    if args[:3] == ("niri", "msg", "-j") and args[3] in ("windows", "workspaces"):
        kind = args[3].title()
        return json.dumps(ipc(kind)[kind])
    if args[:5] == ("niri", "msg", "action", "move-window-to-monitor", "--id"):
        reply = ipc({"Action": {"MoveWindowToMonitor": {"id": int(args[5]), "output": args[6]}}})
        if reply != "Handled":
            raise ValueError("Niri did not move the mirror window")
        return ""
    return command(*args)


def apply_states(wanted, current, touched, *, best_effort=False, record_step=None, read_outputs=None):
    read_outputs = read_outputs or outputs
    failures = []
    owned_enabled = {}

    def record_power_on(name, original):
        # Niri acknowledges the output action before the idle callback applies it.
        # Briefly wait for readback instead of assuming that On chose our final mode.
        def probe():
            output = read_outputs().get(name)
            if output is None or identity(output) != original:
                raise ValueError(f"Niri output changed while enabling {name}")
            active = snapshot({name: output})[name]
            return active if active["enabled"] and "transform" in active else None

        active = wait_for(probe, attempts=5, interval=.05)
        if not active:
            raise ValueError(f"Could not verify the enabled layout of {name}")
        owned_enabled[name] = active
        record_step(name, active)

    def apply(name, *args):
        try:
            if record_step:
                # Record before IPC. A killed helper or lost reply can still have
                # applied the command; undo it only if readback matches the recorded value.
                fields = {"x": args[-2], "y": args[-1]} if args[0] == "position" else (
                    {args[0]: args[1]} if args[0] in ("mode", "scale", "transform") else {})
                if fields:
                    if name in owned_enabled:
                        # Do not adopt extra readback fields from another tool.
                        # This candidate describes only our known state + this write.
                        candidate = {**owned_enabled[name], **fields}
                        record_step(name, candidate)
                    else:
                        candidate = None
                        record_step(name, fields)
                else:
                    candidate = None
                if args[0] == "on":
                    detected = read_outputs()
                    output = detected.get(name)
                    if output is None or snapshot({name: output})[name]["enabled"]:
                        raise ValueError(f"Niri output changed before enabling {name}")
                    original = identity(output)
                    record_step(name, {"enabled": True})
            output_command(name, *args)
            if record_step:
                if args[0] == "on":
                    record_power_on(name, original)
                elif candidate is not None:
                    owned_enabled[name] = candidate
        except SessionReplaced:
            raise
        except (ValueError, OSError, subprocess.SubprocessError) as exc:
            if not best_effort:
                raise
            failures.append(f"{name}: {exc}")

    changed = [name for name in touched if name in current and name in wanted]
    active = [name for name in changed if wanted[name]["enabled"]]
    with_geometry = [name for name in active if any(wanted[name].get(k) != current[name].get(k)
                                                     for k in ("x", "y", "width", "height"))]
    park = max((s["x"] + s["width"] for s in (*wanted.values(), *current.values()) if s["enabled"]),
               default=0)
    park += 1024
    for name in active:
        if not current[name]["enabled"]:
            apply(name, "on")
    disabling = {name for name in changed if current[name]["enabled"] and not wanted[name]["enabled"]}
    for name in changed:
        if name not in disabling:
            continue
        try:
            if not has_replacement(read_outputs(), wanted):
                raise ValueError("could not verify a replacement display before turning this one off")
        except SessionReplaced:
            raise
        except (ValueError, OSError, subprocess.SubprocessError) as exc:
            if not best_effort:
                raise
            failures.append(f"{name}: {exc}")
            continue
        apply(name, "off")
    if sum(state["enabled"] for state in wanted.values()) > 1:
        for name in with_geometry:
            apply(name, "position", "set", "--", park, 0)
            park += max(current[name].get("width", 0), wanted[name]["width"]) + 1024
    for name in active:
        target, old = wanted[name], current[name]
        for key in ("mode", "scale", "transform"):
            if key in target and target[key] != old.get(key):
                apply(name, key, target[key])
        if name in with_geometry:
            apply(name, "position", "set", "--", target["x"], target["y"])
    return failures


def fingerprints(config):
    return {str(path): hashlib.sha256(source.encode()).hexdigest() for path, source in config.sources.items()}


def persistent_edits(states, before):
    """Keep only changed KDL properties; a newly enabled output has no live baseline."""
    result = {}
    for name, state in states.items():
        previous = before[name]
        if state["enabled"] != previous["enabled"]:
            # Enabling a disabled head is a structural change; keep the full approved
            # layout so existing properties cannot make the reloaded layout differ.
            result[name] = {key: state[key] for key in ("enabled", "mode", "scale", "transform", "x", "y")
                            if key in state}
            continue
        if not state["enabled"]:
            continue
        values = {key: state[key] for key in ("mode", "scale", "transform")
                  if key in state and state[key] != previous.get(key)}
        # KDL represents both axes in a single node.
        if any(state.get(key) != previous.get(key) for key in ("x", "y")):
            values.update(x=state["x"], y=state["y"])
        if values:
            result[name] = values
    return result


class NiriBackend(WindowMirrorBackend):
    id = "niri"
    can_edit = True
    can_toggle_outputs = True
    can_edit_vrr = False
    vrr_activity_only = True
    profile_file = "profiles.json"
    timer_env = ("NIRI_SOCKET", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR")

    def __init__(self, socket):
        self.session_key = socket

    @property
    def persistent(self):
        try:
            return can_verify(self.session_key, root_config())
        except (OSError, ValueError, RuntimeError):
            return False

    def pending_persistent(self, pending):
        return bool(pending.get("files"))

    def bind_runtime(self, path):
        self.mirror = NiriMirror(path, mirror_command)

    def check_ready(self):
        pass

    def switch_panel(self, name, enable, detected):
        output_command(name, "on" if enable else "off")

    def events(self):
        os.execvp("niri", ["niri", "msg", "--json", "event-stream"])

    def outputs(self):
        # Niri IPC reports instantaneous VRR activity, not the configured policy.
        # Keep this out of snapshots and stored layouts so ordinary previews don't
        # confuse an idle on-demand display with a configured Off policy.
        return {name: {**output, "vrrPolicyBackend": True} for name, output in outputs().items()}

    def prepare_layout(self, desired, group, before, edits):
        if any("vrr" in edit or "vrrPolicy" in edit for edit in edits.values()):
            raise ValueError("Niri VRR can only be observed: its original policy cannot be verified for rollback")
        validate_layout(desired)

    def changed(self, before, desired):
        return [name for name, state in desired.items() if state != before[name]]

    def apply(self, wanted, current, touched, *, best_effort=False):
        return apply_states(wanted, current, touched, best_effort=best_effort)

    def apply_preview(self, wanted, current, touched, record_step):
        return apply_states(wanted, current, touched, record_step=record_step, read_outputs=self.outputs)

    def apply_recovery(self, wanted, current, touched, record_step):
        return apply_states(wanted, current, touched, best_effort=True, record_step=record_step, read_outputs=self.outputs)

    def stage_config(self, changes, persisted, detected):
        if not changes:
            return [], {}
        root = root_config()
        if not can_verify(self.session_key, root):
            return [], {}  # Session-only when the compositor's active path cannot be verified.
        config = Config(root)
        updates, approvals = config.plan(persistent_edits(persisted, snapshot(detected)), detected)
        config.validate(updates)
        return approvals, fingerprints(config)

    def config_matches(self, files):
        root = root_config()
        return can_verify(self.session_key, root) and fingerprints(Config(root)) == files

    def persist(self, pending, record):
        changed = {name: pending["desired"][name] for name in pending["changed"]}
        if not self.pending_persistent(pending):
            return changed
        root = root_config()
        config = Config(root)
        if fingerprints(config) != pending["files"]:
            raise ValueError("Configuration changed during preview")

        def verified_outputs():
            detected = self.outputs()
            if {name: identity(output) for name, output in detected.items()} != pending["identities"]:
                raise ValueError("Niri displays changed during save")
            return detected

        updates, approvals = config.plan(persistent_edits(pending["persisted"], pending["before"]), verified_outputs())
        if approvals != pending["approvals"]:
            raise ValueError("Configuration destination changed")

        with config_events(self.session_key) as (pid, stream):
            if journal_path(pid, root) is None:
                raise ValueError("The running Niri instance has not confirmed this configuration path")

            after = None

            def record_verified(writes):
                nonlocal after
                if journal_path(pid, root) is None:
                    raise ValueError("The active Niri configuration path changed before writing")
                verified_outputs()
                record(writes)
                # Config.commit records the backups immediately before replacing the KDL.
                # Older Niri watchers may report success before the last directory fsync.
                after = time.monotonic_ns() // 1000

            config.commit(updates, pending["id"], record_verified)
            reload_current(self.session_key, pid)
            if after is None:
                raise ValueError("The configuration write was not recorded")
            confirm_reload(stream, pid, root, after)
            expected = {str(path): hashlib.sha256(updates.get(path, original).encode()).hexdigest()
                        for path, original in config.sources.items()}
            if fingerprints(Config(root)) != expected or not matches(pending["desired"], snapshot(verified_outputs())):
                raise ValueError("The reloaded configuration differs from the preview")
        return changed

    def after_restore_files(self, pending):
        pass

    def adjust_restore(self, wanted, pending):
        pass
