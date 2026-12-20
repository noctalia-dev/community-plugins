#!/usr/bin/env python3
"""Standalone Hypridle display hooks for a single DDC/CI monitor."""
import fcntl
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time

RUNTIME = Path(os.environ["XDG_RUNTIME_DIR"])
PENDING = RUNTIME / "lock-dpms.pending"
SAVED = RUNTIME / "lock-dpms.brightness"
CONFIG = Path.home() / ".config/hypr/hypridle.conf"


def command(*args):
    try:
        return subprocess.run(args, check=True, capture_output=True, text=True, timeout=5).stdout.strip()
    except (OSError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return None


def locked():
    session = os.getenv("XDG_SESSION_ID") or "auto"
    return command("loginctl", "show-session", session, "-p", "LockedHint", "--value")


def settings():
    match = re.search(r"^# idle-display (\d+) (off|\d+)$", CONFIG.read_text(), re.MULTILINE)
    if not match:
        raise ValueError("Missing idle-display settings")
    return int(match[1]), None if match[2] == "off" else int(match[2])


def set_level(level):
    return command("ddcutil", "setvcp", "10", str(level)) is not None


def dim(percent):
    if percent is None or SAVED.exists():
        return
    fields = (command("ddcutil", "getvcp", "10", "--terse") or "").split()
    if len(fields) != 5 or fields[2] != "C" or not all(value.isdigit() for value in fields[3:]):
        return
    current, maximum = map(int, fields[3:])
    target = round(maximum * percent / 100)
    if 0 <= target < current <= maximum:
        SAVED.write_text(str(current))
        set_level(target)


def restore():
    if SAVED.exists() and set_level(int(SAVED.read_text())):
        SAVED.unlink()


def arm():
    delay, percent = settings()
    token = secrets.token_hex(16)
    PENDING.write_text(token)
    subprocess.Popen([sys.executable, __file__, "timer", token, str(delay)],
                     start_new_session=True, stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    dim(percent)


def dispatch(action, token=None):
    if action == "timer":
        if not PENDING.exists() or PENDING.read_text() != token:
            return
        PENDING.unlink()
        action = "idle"
    if action == "idle":
        if locked() == "yes":
            command("wlopm", "--off", "*")
    elif action in ("wake", "unlock"):
        PENDING.unlink(missing_ok=True)
        command("wlopm", "--on", "*")
        if action == "unlock" or locked() == "no":
            restore()
    elif action == "lock":
        if command("noctalia", "msg", "session", "lock") is None:
            return
        arm()
    elif action == "dim":
        if locked() == "yes" and not PENDING.exists():
            arm()
    else:
        raise ValueError("Unknown display action")


if __name__ == "__main__":
    os.umask(0o077)
    action = sys.argv[1]
    if action == "timer":
        time.sleep(int(sys.argv[3]))
    with (RUNTIME / "lock-dpms.lock").open("a") as mutex:
        fcntl.flock(mutex, fcntl.LOCK_EX)
        dispatch(action, sys.argv[2] if action == "timer" else None)
