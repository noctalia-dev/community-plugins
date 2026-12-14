"""Paths, private file writes, and the single-instance lock."""

from __future__ import annotations

import fcntl
import json
import os
import signal
import tempfile
import time
from pathlib import Path
from typing import Any


def runtime_dir() -> Path:
    base = os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/noctalia-{os.getuid()}"
    return Path(base) / "noctalia-mouizahmed-discord-voice-controls"


def cache_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(base) / "noctalia" / "mouizahmed-discord-voice-controls"


def private_dir(path: Path) -> Path:
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path, 0o700)
    return path


def write_private(path: Path, payload: Any) -> None:
    private_dir(path.parent)
    fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None



def take_instance_lock() -> int:
    """Hold an exclusive lock; terminate a stale bridge that still owns it."""

    directory = private_dir(runtime_dir())
    fd = os.open(directory / "bridge.lock", os.O_RDWR | os.O_CREAT, 0o600)
    for attempt in range(40):
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            os.ftruncate(fd, 0)
            os.write(fd, str(os.getpid()).encode())
            return fd
        except BlockingIOError:
            if attempt in (0, 20):
                try:
                    pid = int(os.pread(fd, 32, 0).decode() or "0")
                    if pid > 0 and pid != os.getpid():
                        os.kill(pid, signal.SIGTERM if attempt == 0 else signal.SIGKILL)
                except (ValueError, ProcessLookupError, PermissionError):
                    pass
            time.sleep(0.1)
    raise RuntimeError("another bridge instance holds the lock")
