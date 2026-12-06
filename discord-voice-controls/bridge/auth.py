"""Authorization through Discord StreamKit, and the stored access token.

Discord only grants the voice RPC scopes to allow-listed applications, so we
use StreamKit's public client id and token broker, like OBS overlays do. The
token is stored in the plugin data directory and only sent to the local
Discord client.
"""

from __future__ import annotations

import json
import urllib.request
from pathlib import Path

from cdn import USER_AGENT
from storage import read_json, write_private

CLIENT_ID = "207646673902501888"
SCOPES = ["rpc", "rpc.voice.read", "rpc.voice.write"]
TOKEN_URL = "https://streamkit.discord.com/overlay/token"
AUTHORIZE_TIMEOUT = 300


def exchange_code(code: str) -> str:
    request = urllib.request.Request(
        TOKEN_URL,
        data=json.dumps({"code": code}).encode(),
        headers={"Content-Type": "application/json", "User-Agent": USER_AGENT},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=15) as response:
        token = json.loads(response.read()).get("access_token")
    if not isinstance(token, str) or not token:
        raise ValueError("StreamKit returned no access token")
    return token


class TokenStore:
    """`token.json` in the plugin data directory (mode 0600)."""

    def __init__(self, path: Path) -> None:
        self.path = path

    def load(self) -> str | None:
        data = read_json(self.path)
        token = data.get("access_token") if isinstance(data, dict) else None
        return token if isinstance(token, str) and token else None

    def save(self, token: str) -> None:
        write_private(self.path, {"access_token": token})

    def clear(self) -> None:
        self.save("")
