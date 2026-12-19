"""Avatar and server-icon downloads from cdn.discordapp.com."""

from __future__ import annotations

import os
import tempfile
import urllib.request
from pathlib import Path

from storage import private_dir

USER_AGENT = "Noctalia-Discord"
MAX_AVATAR = 2 * 1024 * 1024


def avatar_url(user_id: str, avatar: str) -> str:
    if avatar:
        return f"https://cdn.discordapp.com/avatars/{user_id}/{avatar}.png?size=64"
    try:
        index = (int(user_id) >> 22) % 6
    except ValueError:
        index = 0
    return f"https://cdn.discordapp.com/embed/avatars/{index}.png"


def guild_icon_url(icon_url: str) -> str:
    """RPC hands out .webp; ask the CDN for a static PNG Noctalia can load."""
    base = icon_url.split("?", 1)[0]
    stem, _, _ = base.rpartition(".")
    return f"{stem or base}.png?size=64"


def fetch_avatar(url: str, dest: Path) -> None:
    private_dir(dest.parent)
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=10) as response:
        body = response.read(MAX_AVATAR + 1)
    if len(body) > MAX_AVATAR:
        raise ValueError("avatar too large")
    fd, tmp = tempfile.mkstemp(prefix=f".{dest.name}.", dir=dest.parent)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(body)
        os.replace(tmp, dest)
    finally:
        Path(tmp).unlink(missing_ok=True)
