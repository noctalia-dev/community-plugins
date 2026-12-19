"""Command inbox: JSON files the widget and panel drop into `<runtime>/cmd/`."""

from __future__ import annotations

import asyncio
import ctypes
import os

from storage import private_dir, read_json, runtime_dir


class Inbox:
    """Watches `<runtime>/cmd` with inotify (polling fallback)."""

    IN_CLOSE_WRITE = 0x08
    IN_MOVED_TO = 0x80

    def __init__(self, on_command) -> None:
        self.path = private_dir(runtime_dir() / "cmd")
        self.on_command = on_command
        self.wake = asyncio.Event()
        for stale in self.path.iterdir():
            stale.unlink(missing_ok=True)

    def _setup_inotify(self) -> bool:
        try:
            libc = ctypes.CDLL(None, use_errno=True)
            fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
            if fd < 0:
                return False
            mask = self.IN_CLOSE_WRITE | self.IN_MOVED_TO
            if libc.inotify_add_watch(fd, str(self.path).encode(), mask) < 0:
                os.close(fd)
                return False
        except (OSError, AttributeError):
            return False

        def readable() -> None:
            try:
                while os.read(fd, 4096):
                    pass
            except BlockingIOError:
                pass
            self.wake.set()

        asyncio.get_running_loop().add_reader(fd, readable)
        return True

    async def run(self) -> None:
        watched = self._setup_inotify()
        while True:
            if watched:
                await self.wake.wait()
                self.wake.clear()
            else:
                await asyncio.sleep(0.08)
            for entry in sorted(self.path.iterdir()):
                if entry.name.startswith(".") or not entry.name.endswith(".json"):
                    continue
                payload = read_json(entry)
                entry.unlink(missing_ok=True)
                if isinstance(payload, dict) and isinstance(payload.get("cmd"), str):
                    await self.on_command(payload)
