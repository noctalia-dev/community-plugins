"""Bounded, read-only IPC verification. Only an unmet condition is retried."""
import time

from .outputs import has_replacement, losing_outputs
from .process import available_timeout, check_deadline
from .state import identity, matches, snapshot


def wait_for(probe, *, attempts, interval, deadline=None, delay_first=False):
    """Retry only False or None. An empty output inventory can be valid."""
    for attempt in range(attempts):
        check_deadline()
        if attempt or delay_first:
            if deadline is not None and time.monotonic() + interval >= deadline:
                break
            time.sleep(available_timeout(interval))
            check_deadline()
        if deadline is not None and time.monotonic() >= deadline:
            break
        result = probe()
        check_deadline()
        if deadline is not None and time.monotonic() >= deadline:
            break
        if result is not None and result is not False:
            return result
    return None


def verify_layout(read, before, desired, identities, *, restoring=False):
    """Wait for layout convergence, stopping immediately on a hardware change."""
    needs_screen = bool(losing_outputs(before, desired))
    layout = before | desired

    def probe():
        detected = read()
        if not restoring and detected.keys() != identities.keys():
            raise ValueError("Connected displays changed during preview")
        # Rollback owns only the affected heads. Independent hotplug is allowed.
        for name in desired:
            if name not in detected or identity(detected[name]) != identities[name]:
                raise ValueError(f"Display changed during verification: {name}")
        if matches(desired, snapshot(detected)) and (not needs_screen or has_replacement(detected, layout)):
            return detected
        return None

    return wait_for(probe, attempts=5, interval=.05)
