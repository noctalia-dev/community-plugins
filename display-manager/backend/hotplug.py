"""Session-only recovery of a laptop panel after external display removal."""
from contextlib import nullcontext
import os
from pathlib import Path
import subprocess
import sys

from .identity import identifiable, identity
from .polling import watch_inventory
from .outputs import enabled, internal, usable
from .rollback_session import SessionReplaced, capture_endpoints, pinned_endpoints
from .state import snapshot
from .verification import wait_for
from .wlr_session import kanshi_running


def lid_open():
    try:
        return all(path.read_text().strip().split() == ["state:", "open"]
                   for path in Path("/proc/acpi/button/lid").glob("*/state"))
    except OSError:
        return False


def locked():
    # A session launched by the user manager may not have XDG_SESSION_ID.
    try:
        result = subprocess.run(["loginctl", "show-session", os.getenv("XDG_SESSION_ID") or "auto",
                                 "-p", "LockedHint", "--value"], timeout=1, capture_output=True, text=True)
        return result.stdout.strip() == "yes"
    except (OSError, subprocess.TimeoutExpired):
        return False


class Hotplug:
    def __init__(self, session):
        self.session = session
        self.external = {}
        self.rescued = None

    def switch(self, name, enable, before):
        # Recheck immediately before a write, especially before disabling the panel.
        if self.session.detect() != before:
            return None
        self.session.backend.switch_panel(name, enable, before)
        # Some compositors acknowledge the request before applying it.
        def probe():
            after = self.session.detect()
            if name not in after or identity(after[name]) != identity(before[name]):
                raise ValueError(f"Display changed during panel recovery: {name}")
            verified = usable(after[name]) if enable else not enabled(after[name])
            return after if verified else None

        return wait_for(probe, attempts=10, interval=.05)

    def reconcile(self, outputs):
        active = {n for n, o in outputs.items() if enabled(o)}
        if any(not usable(outputs[n]) for n in active):
            return outputs  # Sleeping, mirrored or incomplete inventory.
        external = {n: identity(outputs[n]) for n in active if not internal(n)}
        if self.rescued:
            name, panel, layout = self.rescued
            if (name not in active or identity(outputs[name]) != panel
                    or snapshot({name: outputs[name]})[name] != layout):
                self.rescued = None
            elif not external:
                return outputs
            elif not any(identifiable(outputs[n]) and self.external.get(n) == device
                         for n, device in external.items()):
                self.rescued = None
            else:
                if locked() or kanshi_running():
                    return outputs
                self.rescued = None
                after = self.switch(name, False, outputs)
                if after is None:
                    return self.session.detect()
                if any(enabled(o) for o in after.values()):
                    return after
                # The replacement disappeared during the Off request.
                outputs = after
                active = set()

        if active:
            self.external = external if active == external.keys() else {}
            return outputs

        panels = [n for n in outputs if internal(n)]
        if len(panels) != 1 or not lid_open():
            return outputs
        # Only a disconnected external can later count as a returning screen.
        removed = {n: device for n, device in self.external.items() if n not in outputs}
        if not removed and getattr(self.session.backend, "require_disconnect", False):
            return outputs
        if locked() or kanshi_running():
            return outputs
        self.external = removed
        name = panels[0]
        after = self.switch(name, True, outputs)
        if after is None:
            return self.session.detect()
        self.rescued = name, identity(after[name]), snapshot(after)[name]
        return after

    def check(self):
        with self.session.lock():
            outputs = self.session.detect()
            if self.session.pending():
                # Still notify the UI so it can interrupt a stale preview.
                return outputs
            try:
                return self.reconcile(outputs)
            except SessionReplaced:
                raise
            except (ValueError, OSError, subprocess.SubprocessError) as error:
                # A denied or unverified write must not take down inventory updates.
                self.rescued = None
                print(error, file=sys.stderr)
                return self.session.detect()


def watch(session):
    subscribe = getattr(session.backend, "hotplug_events", nullcontext)
    with (pinned_endpoints({"rollback": {"endpoints": capture_endpoints(session.backend)}}),
          subscribe() as stream):
        watch_inventory(Hotplug(session).check, stream)
