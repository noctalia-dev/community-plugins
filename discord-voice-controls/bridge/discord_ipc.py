"""Framing for Discord's local RPC socket (`discord-ipc-N`)."""

from __future__ import annotations

import asyncio
import json
import logging
import os
import socket
import struct
from pathlib import Path
from typing import Any

OP_HANDSHAKE, OP_FRAME, OP_CLOSE, OP_PING, OP_PONG = range(5)
MAX_PAYLOAD = 8 * 1024 * 1024

log = logging.getLogger("noctalia-discord")


class RpcError(Exception):
    pass


class DiscordIPC:
    def __init__(self) -> None:
        self.reader: asyncio.StreamReader | None = None
        self.writer: asyncio.StreamWriter | None = None

    @staticmethod
    def candidates() -> list[Path]:
        dirs: list[Path] = []
        runtime = os.environ.get("XDG_RUNTIME_DIR")
        if runtime:
            root = Path(runtime)
            dirs += [
                root,
                root / "app" / "com.discordapp.Discord",
                root / "app" / "dev.vencord.Vesktop",
                root / "app" / "com.discordapp.DiscordCanary",
                root / ".flatpak" / "dev.vencord.Vesktop" / "xdg-run",
                root / "snap.discord",
            ]
        for var in ("TMPDIR", "TMP", "TEMP"):
            if os.environ.get(var):
                dirs.append(Path(os.environ[var]))
        dirs.append(Path("/tmp"))
        seen: set[Path] = set()
        out: list[Path] = []
        for directory in dirs:
            for index in range(10):
                path = directory / f"discord-ipc-{index}"
                if path not in seen:
                    seen.add(path)
                    out.append(path)
        return out

    async def connect(self) -> Path | None:
        for path in self.candidates():
            if not path.exists():
                continue
            try:
                reader, writer = await asyncio.open_unix_connection(str(path))
            except OSError:
                continue
            # Refuse sockets owned by other users (e.g. planted in /tmp).
            sock = writer.get_extra_info("socket")
            try:
                creds = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
                _, uid, _ = struct.unpack("3i", creds)
            except (OSError, AttributeError, struct.error):
                uid = -1
            if uid == os.geteuid():
                self.reader, self.writer = reader, writer
                return path
            log.warning("rejected %s (peer uid %s)", path, uid)
            writer.close()
        return None

    async def send(self, op: int, payload: dict[str, Any]) -> None:
        if not self.writer:
            raise ConnectionError("not connected")
        data = json.dumps(payload, separators=(",", ":")).encode()
        self.writer.write(struct.pack("<II", op, len(data)) + data)
        await self.writer.drain()

    async def receive(self) -> tuple[int, dict[str, Any]]:
        if not self.reader:
            raise ConnectionError("not connected")
        op, length = struct.unpack("<II", await self.reader.readexactly(8))
        if length > MAX_PAYLOAD:
            raise ValueError("oversized RPC frame")
        payload = json.loads(await self.reader.readexactly(length))
        return op, payload if isinstance(payload, dict) else {}

    async def close(self) -> None:
        writer, self.reader, self.writer = self.writer, None, None
        if writer:
            writer.close()
            try:
                await writer.wait_closed()
            except OSError:
                pass
