#!/usr/bin/env python3
"""Discord local-RPC bridge for the Noctalia `mouizahmed/discord-voice-controls` plugin.

`bridge/main.py daemon <data-dir>` keeps one RPC session to the local Discord client
(official, Vesktop, Flatpak, ...) and prints newline-delimited JSON to stdout:
`snapshot` events with the full voice state, plus periodic `hb` heartbeats.

Commands arrive as small JSON files dropped into `<runtime>/cmd/`. Luau writes
them with `noctalia.writeFile` + `renameFile`, so a button press costs no
process spawn. The OAuth token never leaves this process.

Modules: `discord_ipc` (socket framing), `auth` (StreamKit token), `inbox`
(commands), `cdn` (avatars and icons), `storage` (paths and the instance lock).
This file holds the voice state and the RPC session.

Python 3.10+ standard library only.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import signal
import sys
import time
from pathlib import Path
from typing import Any

from auth import AUTHORIZE_TIMEOUT, CLIENT_ID, SCOPES, TokenStore, exchange_code
from cdn import avatar_url, fetch_avatar, guild_icon_url
from discord_ipc import OP_CLOSE, OP_FRAME, OP_HANDSHAKE, OP_PING, OP_PONG, DiscordIPC, RpcError
from inbox import Inbox
from storage import cache_dir, private_dir, read_json, take_instance_lock, write_private

# Discord channel types.
CH_DM = 1
CH_GROUP_DM = 3

HEARTBEAT_SECONDS = 5
RECONNECT_SECONDS = 3
CALL_TIMEOUT = 10
MAX_RECENTS = 6
# Cached avatar file names: `<user id>-<avatar hash or "default">.png`.
AVATAR_FILE = re.compile(r"^(\d+)-([A-Za-z0-9_]+)\.png$")
EMIT_COALESCE_SECONDS = 0.04
CHANNEL_EVENTS = (
    "VOICE_STATE_CREATE",
    "VOICE_STATE_UPDATE",
    "VOICE_STATE_DELETE",
    "SPEAKING_START",
    "SPEAKING_STOP",
)

log = logging.getLogger("noctalia-discord")


def clamp_int(value: Any, low: int, high: int, default: int) -> int:
    try:
        number = round(float(value))
    except (TypeError, ValueError):
        return default
    return max(low, min(high, number))


class Bridge:
    def __init__(self, data_dir: Path) -> None:
        self.data_dir = private_dir(data_dir)
        self.tokens = TokenStore(self.data_dir / "token.json")
        self.recents_path = self.data_dir / "recents.json"
        self.ipc = DiscordIPC()
        self.nonce = 0
        self.pending: dict[str, asyncio.Future] = {}
        self.stop = asyncio.Event()
        self.emit_handle: asyncio.TimerHandle | None = None
        self.avatar_jobs: set[str] = set()
        self.guilds: dict[str, dict[str, str]] = {}
        self.tasks: set[asyncio.Task] = set()

        self.status = "starting"
        self.message = ""
        self.user: dict[str, Any] = {}
        self.call: dict[str, Any] | None = None
        self.subscribed_channel: str | None = None
        self.participants: dict[str, dict[str, Any]] = {}
        self.voice = {"mute": False, "deaf": False, "input_volume": 100, "output_volume": 100}
        self.connection = {"state": "DISCONNECTED", "ping": 0}
        recents = read_json(self.recents_path)
        self.recents: list[dict[str, Any]] = [
            r for r in (recents if isinstance(recents, list) else [])
            if isinstance(r, dict) and isinstance(r.get("id"), str)
        ][:MAX_RECENTS]
        # Cached images can disappear (cache cleared, plugin renamed). Drop dead
        # paths so the panel falls back to a glyph, and remember DM avatars so
        # backfill_recent_images() can download them again.
        self.lost_avatars: dict[str, list[str]] = {}
        for recent in self.recents:
            lost = self.lost_avatars.setdefault(recent["id"], [])
            for key in ("avatar", "icon"):
                path = recent.get(key)
                if isinstance(path, str) and path and not Path(path).is_file():
                    recent[key] = ""
                    if key == "avatar":
                        lost.append(Path(path).name)
            avatars = recent.get("avatars")
            kept = []
            for path in avatars if isinstance(avatars, list) else []:
                if isinstance(path, str) and Path(path).is_file():
                    kept.append(path)
                elif isinstance(path, str) and path:
                    lost.append(Path(path).name)
            recent["avatars"] = kept

    # ---------------------------------------------------------------- output

    def write(self, payload: dict[str, Any]) -> None:
        try:
            sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
            sys.stdout.flush()
        except (BrokenPipeError, OSError):
            self.stop.set()

    def emit(self) -> None:
        """Coalesce bursts (speaking events) into one snapshot."""
        if self.emit_handle is None:
            loop = asyncio.get_running_loop()
            self.emit_handle = loop.call_later(EMIT_COALESCE_SECONDS, self._emit_now)

    def _emit_now(self) -> None:
        self.emit_handle = None
        participants = sorted(
            self.participants.values(),
            key=lambda p: (not p["self"], p["name"].casefold()),
        )
        call = None
        if self.call:
            call = dict(self.call)
            call["title"] = self.call_title()
            call["ringing"] = call["kind"] != "guild" and not self.peers()
        self.write({
            "type": "snapshot",
            "status": self.status,
            "message": self.message,
            "user": self.user,
            "call": call,
            "connection": self.connection,
            "participants": participants,
            "voice": self.voice,
            "recents": self.recents,
            "time": int(time.time()),
        })

    def set_status(self, status: str, message: str = "") -> None:
        self.status, self.message = status, message
        self.emit()

    def spawn(self, coro) -> None:
        task = asyncio.create_task(coro)
        self.tasks.add(task)

        def done(t: asyncio.Task) -> None:
            self.tasks.discard(t)
            if not t.cancelled() and t.exception():
                log.warning("task failed: %s", t.exception())
                self.message = str(t.exception())
                self.emit()

        task.add_done_callback(done)

    # ---------------------------------------------------------------- call helpers

    def peers(self) -> list[dict[str, Any]]:
        return [p for p in self.participants.values() if not p["self"]]

    def call_title(self) -> str:
        call = self.call
        if not call:
            return ""
        if call["kind"] == "guild" or call["name"]:
            return call["name"]
        names = [p["name"] for p in sorted(self.peers(), key=lambda p: p["name"].casefold())]
        if names:
            return ", ".join(names[:3]) + (f" +{len(names) - 3}" if len(names) > 3 else "")
        for recent in self.recents:
            if recent["id"] == call["id"]:
                return recent.get("title", "")
        return ""

    def remember_call(self) -> None:
        call = self.call
        if not call:
            return
        title = self.call_title()
        previous = next((r for r in self.recents if r["id"] == call["id"]), None)
        peers = sorted(self.peers(), key=lambda p: p["name"].casefold())
        avatar = peers[0]["avatar"] if call["kind"] == "dm" and peers else ""
        # Group calls show the first two members' faces, overlapping.
        avatars = [p["avatar"] for p in peers if p["avatar"]][:2] if call["kind"] == "group" else []
        entry = {
            "id": call["id"],
            "kind": call["kind"],
            "guild_id": call["guild_id"],
            "title": title or (previous or {}).get("title", ""),
            "subtitle": call["guild_name"] or (previous or {}).get("subtitle", ""),
            "avatar": avatar or (previous or {}).get("avatar", ""),
            "avatars": avatars or (previous or {}).get("avatars", []),
            "icon": call.get("guild_icon") or (previous or {}).get("icon", ""),
            "last": int(time.time()),
        }
        self.recents = [entry] + [r for r in self.recents if r["id"] != call["id"]]
        self.recents = self.recents[:MAX_RECENTS]
        try:
            write_private(self.recents_path, self.recents)
        except OSError as error:
            log.warning("could not save recents: %s", error)

    # ---------------------------------------------------------------- rpc plumbing

    async def rpc(self, cmd: str, args: dict | None = None, evt: str | None = None,
                  timeout: float = CALL_TIMEOUT) -> dict[str, Any]:
        self.nonce += 1
        nonce = str(self.nonce)
        payload: dict[str, Any] = {"cmd": cmd, "nonce": nonce}
        if args is not None:
            payload["args"] = args
        if evt:
            payload["evt"] = evt
        future = asyncio.get_running_loop().create_future()
        self.pending[nonce] = future
        try:
            await self.ipc.send(OP_FRAME, payload)
            return await asyncio.wait_for(future, timeout)
        finally:
            self.pending.pop(nonce, None)

    async def reader_loop(self) -> None:
        while True:
            op, payload = await self.ipc.receive()
            if op == OP_CLOSE:
                raise ConnectionError(payload.get("message") or "Discord closed RPC")
            if op == OP_PING:
                await self.ipc.send(OP_PONG, payload)
                continue
            if op != OP_FRAME:
                continue
            nonce = payload.get("nonce")
            future = self.pending.get(str(nonce)) if nonce is not None else None
            if future and not future.done():
                data = payload.get("data") if isinstance(payload.get("data"), dict) else {}
                if payload.get("evt") == "ERROR":
                    future.set_exception(RpcError(str(data.get("message") or "RPC error")))
                else:
                    future.set_result(data)
            elif payload.get("cmd") == "DISPATCH":
                data = payload.get("data")
                self.on_dispatch(str(payload.get("evt")), data if isinstance(data, dict) else {})

    # ---------------------------------------------------------------- session

    async def run(self) -> None:
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, self.stop.set)
        inbox = Inbox(self.on_command)
        workers = [
            asyncio.create_task(inbox.run()),
            asyncio.create_task(self.heartbeat()),
            asyncio.create_task(self.supervise()),
        ]
        self.emit()
        await self.stop.wait()
        for worker in workers:
            worker.cancel()
        await self.ipc.close()

    async def heartbeat(self) -> None:
        while True:
            self.write({"type": "hb"})
            await asyncio.sleep(HEARTBEAT_SECONDS)

    async def supervise(self) -> None:
        while True:
            try:
                await self.session()
            except asyncio.CancelledError:
                raise
            except Exception as error:  # noqa: BLE001 - reconnect on anything
                log.info("session ended: %s", error)
                self.reset("offline", "" if isinstance(error, FileNotFoundError) else str(error))
            await self.ipc.close()
            await asyncio.sleep(RECONNECT_SECONDS)

    def reset(self, status: str, message: str = "") -> None:
        for future in self.pending.values():
            if not future.done():
                future.set_exception(ConnectionError("Discord disconnected"))
        self.pending.clear()
        self.user = {}
        self.call = None
        self.subscribed_channel = None
        self.participants.clear()
        self.connection = {"state": "DISCONNECTED", "ping": 0}
        self.set_status(status, message)

    async def session(self) -> None:
        path = await self.ipc.connect()
        if not path:
            raise FileNotFoundError("Discord is not running")
        await self.ipc.send(OP_HANDSHAKE, {"v": 1, "client_id": CLIENT_ID})
        op, ready = await self.ipc.receive()
        if op == OP_CLOSE or ready.get("evt") != "READY":
            raise ConnectionError(ready.get("message") or "Discord rejected the handshake")
        log.info("connected to %s", path)

        reader = asyncio.create_task(self.reader_loop())
        try:
            token = self.tokens.load()
            if token:
                self.spawn(self.authenticate(token))
            else:
                self.set_status("auth_required")
            await reader
        finally:
            reader.cancel()

    async def authorize(self) -> None:
        if self.status == "authorizing" or not self.ipc.writer:
            return
        self.set_status("authorizing")
        try:
            data = await self.rpc(
                "AUTHORIZE",
                {"client_id": CLIENT_ID, "scopes": SCOPES, "prompt": "none"},
                timeout=AUTHORIZE_TIMEOUT,
            )
            code = data.get("code")
            if not isinstance(code, str) or not code:
                raise RpcError("Authorization was not completed")
            token = await asyncio.to_thread(exchange_code, code)
        except (RpcError, asyncio.TimeoutError, OSError, ValueError) as error:
            self.set_status("auth_required", str(error) or "Authorization failed")
            return
        await self.authenticate(token)

    async def authenticate(self, token: str) -> None:
        self.set_status("authenticating")
        try:
            data = await self.rpc("AUTHENTICATE", {"access_token": token})
        except RpcError:
            self.tokens.clear()
            self.set_status("auth_required", "expired")
            return
        self.tokens.save(token)
        user = data.get("user") if isinstance(data.get("user"), dict) else {}
        uid = str(user.get("id") or "")
        self.user = {
            "id": uid,
            "name": str(user.get("global_name") or user.get("username") or ""),
            "avatar": "",
        }
        self.ensure_avatar(uid, str(user.get("avatar") or ""), self.user)
        for evt in ("VOICE_CHANNEL_SELECT", "VOICE_SETTINGS_UPDATE", "VOICE_CONNECTION_STATUS"):
            await self.rpc("SUBSCRIBE", {}, evt=evt)
        self.set_status("ready")
        await self.refresh()
        self.spawn(self.backfill_recent_images())

    async def refresh(self) -> None:
        self.apply_voice_settings(await self.rpc("GET_VOICE_SETTINGS"))
        # Discord has no rename events, so a refresh (panel open) re-reads the
        # server too, not just the channel.
        await self.load_selected_channel(refresh_guild=True)

    async def logout(self) -> None:
        self.tokens.clear()
        # Dropping the connection is the only way to discard an RPC auth.
        await self.ipc.close()

    # ---------------------------------------------------------------- channel tracking

    async def load_selected_channel(self, refresh_guild: bool = False) -> None:
        data = await self.rpc("GET_SELECTED_VOICE_CHANNEL")
        if data and data.get("id"):
            await self.enter_channel(data, refresh_guild)
        else:
            await self.leave_channel()

    async def enter_channel(self, data: dict[str, Any], refresh_guild: bool = False) -> None:
        channel_id = str(data["id"])
        channel_type = data.get("type")
        guild_id = str(data.get("guild_id") or "")
        if channel_type == CH_GROUP_DM:
            kind = "group"
        elif channel_type == CH_DM or not guild_id:
            kind = "dm"
        else:
            kind = "guild"

        same = self.call is not None and self.call["id"] == channel_id
        self.call = {
            "id": channel_id,
            "kind": kind,
            "name": str(data.get("name") or ""),
            "guild_id": guild_id,
            "guild_name": self.call["guild_name"] if same and self.call else "",
            "guild_icon": self.call["guild_icon"] if same and self.call else "",
            "since": self.call["since"] if same and self.call else int(time.time()),
        }
        previous_participants = self.participants
        self.participants = {}
        for state in data.get("voice_states") or []:
            if isinstance(state, dict):
                self.upsert_participant(state, previous_participants)
        self.remember_call()
        self.emit()

        if self.subscribed_channel != channel_id:
            await self.unsubscribe_channel()
            for evt in CHANNEL_EVENTS:
                await self.rpc("SUBSCRIBE", {"channel_id": channel_id}, evt=evt)
            self.subscribed_channel = channel_id

        if guild_id and (refresh_guild or not self.call["guild_name"]):
            guild = await self.load_guild(guild_id, fresh=refresh_guild)
            if self.call and self.call["id"] == channel_id:
                self.call["guild_name"] = guild["name"]
                self.call["guild_icon"] = guild["icon"]
                self.remember_call()
                self.emit()

    async def load_guild(self, guild_id: str, fresh: bool = False) -> dict[str, str]:
        """Name and cached icon path for a server (icon is "" when it has none)."""
        cached = self.guilds.get(guild_id)
        if cached is not None and not fresh:
            return cached
        try:
            data = await self.rpc("GET_GUILD", {"guild_id": guild_id})
        except (RpcError, asyncio.TimeoutError):
            return {"name": "", "icon": ""}
        guild = {"name": str(data.get("name") or ""), "icon": ""}
        icon_url = str(data.get("icon_url") or "")
        if icon_url.startswith("https://cdn.discordapp.com/"):
            icon_hash = icon_url.split("?", 1)[0].rsplit("/", 1)[-1].rpartition(".")[0]
            dest = cache_dir() / "guilds" / f"{guild_id}-{icon_hash or 'icon'}.png"
            try:
                if not dest.exists():
                    await asyncio.to_thread(fetch_avatar, guild_icon_url(icon_url), dest)
                guild["icon"] = str(dest)
            except Exception as error:  # noqa: BLE001
                log.info("guild icon %s: %s", guild_id, error)
        self.guilds[guild_id] = guild
        return guild

    async def backfill_recent_images(self) -> None:
        changed = False
        for recent in self.recents:
            for name in self.lost_avatars.pop(recent["id"], []):
                match = AVATAR_FILE.match(name)
                if not match:
                    continue
                uid, avatar_hash = match.groups()
                dest = cache_dir() / "avatars" / name
                try:
                    if not dest.exists():
                        await asyncio.to_thread(
                            fetch_avatar,
                            avatar_url(uid, "" if avatar_hash == "default" else avatar_hash),
                            dest,
                        )
                except Exception as error:  # noqa: BLE001
                    log.info("recent avatar %s: %s", uid, error)
                    continue
                if recent.get("kind") == "group":
                    recent["avatars"] = (recent.get("avatars") or []) + [str(dest)]
                elif not recent.get("avatar"):
                    recent["avatar"] = str(dest)
                changed = True
            if recent.get("kind") != "guild" or recent.get("icon") or not recent.get("guild_id"):
                continue
            guild = await self.load_guild(recent["guild_id"])
            if guild["icon"]:
                recent["icon"] = guild["icon"]
                recent["subtitle"] = recent.get("subtitle") or guild["name"]
                changed = True
        if changed:
            write_private(self.recents_path, self.recents)
            self.emit()

    async def unsubscribe_channel(self) -> None:
        channel_id, self.subscribed_channel = self.subscribed_channel, None
        if not channel_id:
            return
        for evt in CHANNEL_EVENTS:
            try:
                await self.rpc("UNSUBSCRIBE", {"channel_id": channel_id}, evt=evt)
            except (RpcError, asyncio.TimeoutError):
                pass

    async def leave_channel(self) -> None:
        if self.call:
            self.remember_call()
        self.call = None
        self.participants.clear()
        self.connection = {"state": "DISCONNECTED", "ping": 0}
        self.emit()
        await self.unsubscribe_channel()

    def upsert_participant(self, data: dict[str, Any],
                           fallback: dict[str, dict[str, Any]] | None = None) -> None:
        user = data.get("user") if isinstance(data.get("user"), dict) else {}
        state = data.get("voice_state") if isinstance(data.get("voice_state"), dict) else {}
        uid = str(user.get("id") or data.get("user_id") or "")
        if not uid:
            return
        old = self.participants.get(uid) or (fallback or {}).get(uid) or {}
        name = str(
            data.get("nick") or user.get("global_name") or user.get("username")
            or old.get("name") or "Unknown"
        )
        participant = {
            "id": uid,
            "name": name,
            "avatar": old.get("avatar", ""),
            "self": uid == self.user.get("id"),
            "speaking": old.get("speaking", False),
            "mute": bool(state.get("self_mute", old.get("mute", False))),
            "deaf": bool(state.get("self_deaf", old.get("deaf", False))),
            "server_mute": bool(state.get("mute", False)) or bool(state.get("suppress", False)),
            "server_deaf": bool(state.get("deaf", False)),
            "volume": clamp_int(data.get("volume"), 0, 200, old.get("volume", 100)),
            "local_mute": bool(data.get("mute", old.get("local_mute", False))),
        }
        self.participants[uid] = participant
        self.ensure_avatar(uid, str(user.get("avatar") or ""), participant)

    def ensure_avatar(self, uid: str, avatar_hash: str, target: dict[str, Any]) -> None:
        if not uid:
            return
        dest = cache_dir() / "avatars" / f"{uid}-{avatar_hash or 'default'}.png"
        if dest.exists():
            target["avatar"] = str(dest)
            return
        key = str(dest)
        if key in self.avatar_jobs:
            return
        self.avatar_jobs.add(key)

        async def job() -> None:
            try:
                await asyncio.to_thread(fetch_avatar, avatar_url(uid, avatar_hash), dest)
            except Exception as error:  # noqa: BLE001
                log.info("avatar %s: %s", uid, error)
                return
            finally:
                self.avatar_jobs.discard(key)
            for holder in (self.participants.get(uid), self.user if self.user.get("id") == uid else None):
                if holder is not None:
                    holder["avatar"] = key
            if self.call and self.call["kind"] != "guild":
                self.remember_call()
            self.emit()

        self.spawn(job())

    def apply_voice_settings(self, data: dict[str, Any]) -> None:
        inp = data.get("input") if isinstance(data.get("input"), dict) else {}
        out = data.get("output") if isinstance(data.get("output"), dict) else {}
        voice = self.voice
        voice["mute"] = bool(data.get("mute", voice["mute"]))
        voice["deaf"] = bool(data.get("deaf", voice["deaf"]))
        voice["input_volume"] = clamp_int(inp.get("volume"), 0, 100, voice["input_volume"])
        voice["output_volume"] = clamp_int(out.get("volume"), 0, 200, voice["output_volume"])
        self.emit()

    # ---------------------------------------------------------------- events

    def on_dispatch(self, evt: str, data: dict[str, Any]) -> None:
        if evt == "VOICE_CHANNEL_SELECT":
            if data.get("channel_id"):
                self.spawn(self.load_selected_channel())
            else:
                self.spawn(self.leave_channel())
        elif evt == "VOICE_SETTINGS_UPDATE":
            self.apply_voice_settings(data)
        elif evt == "VOICE_CONNECTION_STATUS":
            self.connection = {
                "state": str(data.get("state") or "DISCONNECTED"),
                "ping": clamp_int(data.get("average_ping") or data.get("last_ping"), 0, 99999, 0),
            }
            self.emit()
        elif evt in ("VOICE_STATE_CREATE", "VOICE_STATE_UPDATE"):
            if self.call:
                had_peers = bool(self.peers())
                self.upsert_participant(data)
                if not had_peers and self.peers():
                    self.remember_call()
                self.emit()
        elif evt == "VOICE_STATE_DELETE":
            user = data.get("user") if isinstance(data.get("user"), dict) else {}
            uid = str(user.get("id") or data.get("user_id") or "")
            if self.participants.pop(uid, None) is not None:
                self.emit()
        elif evt in ("SPEAKING_START", "SPEAKING_STOP"):
            participant = self.participants.get(str(data.get("user_id") or ""))
            if participant:
                participant["speaking"] = evt == "SPEAKING_START"
                self.emit()

    # ---------------------------------------------------------------- commands

    async def on_command(self, request: dict[str, Any]) -> None:
        cmd = request["cmd"]
        try:
            await self.dispatch_command(cmd, request)
        except (RpcError, ConnectionError, asyncio.TimeoutError) as error:
            self.message = f"{cmd}: {error}"
            self.emit()

    async def dispatch_command(self, cmd: str, req: dict[str, Any]) -> None:
        if cmd == "authorize":
            self.spawn(self.authorize())
            return
        if cmd == "logout":
            await self.logout()
            return
        if self.status != "ready":
            return
        self.message = ""
        voice = self.voice
        if cmd == "refresh":
            await self.refresh()
        elif cmd in ("toggle_mute", "set_mute"):
            value = not voice["mute"] if cmd == "toggle_mute" else bool(req.get("value"))
            # Unmuting while deafened should behave like Discord's mic button.
            args: dict[str, Any] = {"mute": value}
            if not value and voice["deaf"]:
                args["deaf"] = False
            voice.update(args)
            self.emit()
            self.apply_voice_settings(await self.rpc("SET_VOICE_SETTINGS", args))
        elif cmd in ("toggle_deaf", "set_deaf"):
            value = not voice["deaf"] if cmd == "toggle_deaf" else bool(req.get("value"))
            voice["deaf"] = value
            self.emit()
            self.apply_voice_settings(await self.rpc("SET_VOICE_SETTINGS", {"deaf": value}))
        elif cmd in ("input_volume", "output_volume"):
            limit = 100 if cmd == "input_volume" else 200
            if "delta" in req:
                value = clamp_int(voice[cmd] + float(req["delta"]), 0, limit, voice[cmd])
            else:
                value = clamp_int(req.get("value"), 0, limit, voice[cmd])
            voice[cmd] = value
            self.emit()
            key = "input" if cmd == "input_volume" else "output"
            self.apply_voice_settings(
                await self.rpc("SET_VOICE_SETTINGS", {key: {"volume": value}})
            )
        elif cmd in ("user_volume", "user_mute"):
            uid = str(req.get("user_id") or "")
            participant = self.participants.get(uid)
            if not participant or participant["self"]:
                return
            args = {"user_id": uid}
            if cmd == "user_volume":
                participant["volume"] = args["volume"] = clamp_int(req.get("value"), 0, 200, 100)
            else:
                participant["local_mute"] = args["mute"] = bool(req.get("value"))
            self.emit()
            await self.rpc("SET_USER_VOICE_SETTINGS", args)
        elif cmd == "leave":
            await self.rpc("SELECT_VOICE_CHANNEL", {"channel_id": None})
            await self.leave_channel()
        elif cmd == "join":
            channel_id = str(req.get("channel_id") or "")
            if channel_id:
                data = await self.rpc(
                    "SELECT_VOICE_CHANNEL", {"channel_id": channel_id, "force": True}
                )
                if data.get("id"):
                    await self.enter_channel(data)
        elif cmd == "forget":
            channel_id = str(req.get("channel_id") or "")
            self.recents = [r for r in self.recents if r["id"] != channel_id]
            write_private(self.recents_path, self.recents)
            self.emit()


def main() -> int:
    logging.basicConfig(level=logging.INFO, stream=sys.stderr,
                        format="discord-bridge: %(message)s")
    if len(sys.argv) != 3 or sys.argv[1] != "daemon":
        print("usage: main.py daemon <data-dir>", file=sys.stderr)
        return 2
    take_instance_lock()
    try:
        asyncio.run(Bridge(Path(sys.argv[2])).run())
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
