#!/usr/bin/env python3
"""Sends lifecycle signals to the running lyrics surfaces.

Usage: window-control.py <theme|reload|stop|stop-desktop>

The floating kitty window and every desktop widget companion write their own
PID file and are found through those files only: the process is verified
through /proc before a signal is sent. A stale PID can belong to an unrelated
process after a reboot, and SIGUSR2/SIGTERM would affect it. For a desktop
companion the socket path is checked too (`<socket>.pid` -> `<socket>` in the
command line), so a stale PID reused by another lyrics-carousel process is
never signalled.

`stop` targets only the kitty window; `stop-desktop` only the desktop widget
companions (the kitty window keeps running). `theme` and `reload` reach every
surface that is open.
"""

from __future__ import annotations

import glob
import os
import signal
import sys

# The plugin directory must stay clean: importing the sibling `paths` module
# would leave a bin/__pycache__ inside the deployed copy.
sys.dont_write_bytecode = True

from paths import data_dir, pid_path

SIGNALS = {
    "theme": signal.SIGUSR2,
    "reload": signal.SIGUSR1,
    "stop": signal.SIGTERM,
    "stop-desktop": signal.SIGTERM,
}


def read_pid(path: str) -> int | None:
    """PID stored in one pid file, or None when it is missing/invalid."""
    try:
        with open(path, encoding="utf-8") as handle:
            value = handle.read().strip()
    except OSError:
        return None
    try:
        pid = int(value)
    except ValueError:
        return None
    return pid if pid > 1 else None


def desktop_pid_files() -> list[str]:
    """PID files of the desktop widget companions (`<socket>.pid`).

    The socket carries the frame size in its name
    (`desktop-900x520.sock.pid`), so more than one size can be open at once.
    """
    return sorted(glob.glob(os.path.join(data_dir(), "desktop-*.sock.pid")))


def pid_files(command: str) -> list[str]:
    """PID files a command has to reach, in a stable order."""
    desktop = desktop_pid_files()
    if command == "stop-desktop":
        return desktop
    window = pid_path()
    window_files = [window] if os.path.exists(window) else []
    if command == "stop":
        return window_files
    return window_files + desktop


def pid_file_marker(path: str) -> str | None:
    """Command-line marker required for a PID file.

    Desktop companions keep their PID next to the socket they serve
    (`<socket>.pid`): the socket path must appear in their command line. The
    window PID file has no marker: it is identified by the script name only.
    """
    if path.endswith(".sock.pid"):
        return path[: -len(".pid")]
    return None


def is_lyrics_process(pid: int, marker: str | None = None) -> bool:
    """True only when /proc still identifies the expected lyrics process."""
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as handle:
            parts = [
                part.decode("utf-8", "replace")
                for part in handle.read().split(b"\0")
                if part
            ]
    except OSError:
        return False
    if not parts:
        return False
    if not any(
        os.path.basename(part) == "lyrics-carousel"
        or part.endswith("/bin/lyrics-carousel")
        for part in parts
    ):
        return False
    if marker is not None and marker not in parts:
        return False
    return True


def send(command: str) -> int:
    """Sends one supported signal; success without a surface is intentional."""
    signal_number = SIGNALS.get(command)
    if signal_number is None:
        print(f"unknown command: {command}", file=sys.stderr)
        return 2
    status = 0
    for path in pid_files(command):
        pid = read_pid(path)
        if pid is None or not is_lyrics_process(pid, pid_file_marker(path)):
            continue
        try:
            os.kill(pid, signal_number)
        except ProcessLookupError:
            continue
        except OSError as error:
            print(f"could not signal {pid}: {error}", file=sys.stderr)
            status = 1
    return status


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(
            "usage: window-control.py <theme|reload|stop|stop-desktop>",
            file=sys.stderr,
        )
        return 2
    return send(argv[1])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
