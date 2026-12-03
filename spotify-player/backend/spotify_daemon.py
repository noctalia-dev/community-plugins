#!/usr/bin/env python3
"""Unified local daemon for the Noctalia Spotify Player plugin.

Supports:
  - Hybrid library/control backends:
      1. Spicetify Local Bridge (WebSocket on /ws) — zero Web API needed.
      2. Official Spotify Web API (OAuth 2.0 PKCE + auto token refresh).
  - Hybrid audio playback engines (selectable in plugin settings):
      1. Spotify Soloist (official headless Spotify Connect daemon -> PipeWire,
         24-bit/44.1 kHz Lossless, zero Electron, local WebSocket/ctl control,
         automatic 90-day build updater).
      2. Official Spotify desktop client (with smart 15s device-registration wait).
      3. Auto (active Connect device -> Soloist -> official Spotify desktop).
  - Full local control via `soloist ctl`, local MPRIS/D-Bus, and Web API fallback.
  - Background parallel cover art cache & synced lyrics (Spicetify -> LRCLIB).

Pure Python 3 standard library — zero third-party packages required.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import html
import json
import os
import re
import secrets
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

SPOTIFY_API = "https://api.spotify.com/v1"
SPOTIFY_AUTH_URL = "https://accounts.spotify.com/authorize"
SPOTIFY_TOKEN_URL = "https://accounts.spotify.com/api/token"
SPOTIFY_SCOPES = " ".join([
    "user-read-playback-state",
    "user-modify-playback-state",
    "user-read-currently-playing",
    "playlist-read-private",
    "playlist-read-collaborative",
    "user-library-read",
    "user-library-modify",
    "user-top-read",
])
MPRIS_BUS = "org.mpris.MediaPlayer2.spotify"
MPRIS_PATH = "/org/mpris/MediaPlayer2"
MPRIS_PLAYER = "org.mpris.MediaPlayer2.Player"
WS_MAGIC = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

COVER_MAX_BYTES = 80 * 1024 * 1024
COVER_MAX_FILE = 4 * 1024 * 1024


def atomic_write_json(path: Path, data: Any, private: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".tmp.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
            fh.flush()
            if private:
                os.fchmod(fh.fileno(), 0o600)
        os.replace(tmp, path)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def parse_lrc(lrc_text: str) -> list[dict[str, Any]]:
    """Parse LRC synced lyrics into sorted [{timeMs, text}] entries."""
    lines: list[dict[str, Any]] = []
    tag_re = re.compile(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]")
    for raw_line in lrc_text.splitlines():
        tags = list(tag_re.finditer(raw_line))
        if not tags:
            continue
        text = tag_re.sub("", raw_line).strip()
        for m in tags:
            mins = int(m.group(1))
            secs = int(m.group(2))
            frac = m.group(3) or "0"
            if len(frac) == 1:
                ms = int(frac) * 100
            elif len(frac) == 2:
                ms = int(frac) * 10
            else:
                ms = int(frac[:3])
            time_ms = (mins * 60 + secs) * 1000 + ms
            lines.append({"timeMs": time_ms, "text": text})
    lines.sort(key=lambda item: item["timeMs"])
    return lines


class CoverCache:
    """Thread-safe local cover image cache for Noctalia ui.image."""

    def __init__(self, cache_dir: Path) -> None:
        self.dir = cache_dir / "covers"
        self.dir.mkdir(parents=True, exist_ok=True)
        self._inflight: set[str] = set()
        self._lock = threading.Lock()
        self._pool = ThreadPoolExecutor(max_workers=6, thread_name_prefix="cover")
        self._last_prune = 0.0

    def _path_for(self, url: str) -> Path:
        digest = hashlib.sha256(url.encode("utf-8")).hexdigest()[:24]
        return self.dir / f"{digest}.img"

    def resolve(
        self,
        url: str | None,
        wait: bool = False,
        on_ready: Any = None,
    ) -> str:
        if not url or not isinstance(url, str):
            return ""
        if url.startswith("file://"):
            p = urllib.parse.unquote(url[7:])
            return p if os.path.isfile(p) else ""
        if os.path.isabs(url) and os.path.isfile(url):
            return url
        if not (url.startswith("http://") or url.startswith("https://")):
            return ""
        dest = self._path_for(url)
        if dest.is_file() and dest.stat().st_size > 0:
            return str(dest)
        if wait:
            self._download(url, dest, on_ready)
            return str(dest) if dest.is_file() and dest.stat().st_size > 0 else ""
        with self._lock:
            if url not in self._inflight:
                self._inflight.add(url)
                self._pool.submit(self._download, url, dest, on_ready)
        return ""

    def _download(self, url: str, dest: Path, on_ready: Any = None) -> None:
        try:
            req = urllib.request.Request(
                url,
                headers={"User-Agent": "NoctaliaSpotifyPlayer/1.0"},
            )
            with urllib.request.urlopen(req, timeout=8) as resp:
                data = resp.read(COVER_MAX_FILE + 1)
            if not data or len(data) > COVER_MAX_FILE:
                return
            fd, tmp = tempfile.mkstemp(dir=str(self.dir), prefix="dl.")
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(data)
                os.replace(tmp, dest)
            finally:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
            if callable(on_ready):
                try:
                    on_ready(url, str(dest))
                except Exception:
                    pass
            self._maybe_prune()
        except Exception:
            pass
        finally:
            with self._lock:
                self._inflight.discard(url)

    def _maybe_prune(self) -> None:
        now = time.time()
        if now - self._last_prune < 300:
            return
        self._last_prune = now
        try:
            entries = []
            total = 0
            for p in self.dir.iterdir():
                if not p.is_file():
                    continue
                st = p.stat()
                total += st.st_size
                entries.append((st.st_mtime, st.st_size, p))
            if total <= COVER_MAX_BYTES:
                return
            entries.sort(key=lambda e: e[0])
            for _, sz, p in entries:
                try:
                    p.unlink()
                    total -= sz
                except OSError:
                    pass
                if total <= COVER_MAX_BYTES * 0.75:
                    break
        except OSError:
            pass


class EventBroadcaster:
    """Lightweight thread-safe pub/sub for real-time NDJSON streaming on /api/events."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._subs: list[tuple[threading.Condition, list[str]]] = []

    def subscribe(self) -> tuple[threading.Condition, list[str]]:
        cond = threading.Condition()
        q: list[str] = []
        sub = (cond, q)
        with self._lock:
            self._subs.append(sub)
        return sub

    def unsubscribe(self, sub: tuple[threading.Condition, list[str]]) -> None:
        with self._lock:
            try:
                self._subs.remove(sub)
            except ValueError:
                pass

    def publish(self, event_type: str, payload: dict[str, Any]) -> None:
        line = json.dumps({"event": event_type, "data": payload}, ensure_ascii=False)
        with self._lock:
            subs = list(self._subs)
        for cond, q in subs:
            with cond:
                if len(q) >= 32:
                    q.pop(0)
                q.append(line)
                cond.notify()


class SoloistWsClient:
    """Persistent pure-stdlib RFC 6455 WebSocket client to Soloist's local WS."""

    def __init__(
        self,
        host: str,
        port: int,
        covers: CoverCache,
        events: EventBroadcaster,
    ) -> None:
        self.host = host
        self.port = port
        self.covers = covers
        self.events = events
        self._lock = threading.Lock()
        self._sock: socket.socket | None = None
        self._stop = False
        self._connected = False
        self._logged_in = False
        self._is_active = False
        self._device_name = ""
        self._snapshot: dict[str, Any] = {}
        self._snapshot_mono = 0.0
        self._smart_shuffle = False
        self._thread: threading.Thread | None = None
        self.on_track_loading: Any = None
        self.on_track_started: Any = None
        self.on_auth_state: Any = None

    def set_smart_shuffle(self, enabled: bool) -> None:
        with self._lock:
            self._smart_shuffle = bool(enabled)

    def is_smart_shuffle(self) -> bool:
        with self._lock:
            return self._smart_shuffle

    def _parse_options_locked(self, opts: dict[str, Any]) -> tuple[bool, str, str]:
        shuf = bool(opts.get("shuffle"))
        modes = opts.get("modes") if isinstance(opts.get("modes"), dict) else {}
        ctx_enh = str(modes.get("context_enhancement") or "NONE").upper()
        native_smart = ctx_enh in ("RECOMMENDATION", "SMART_SHUFFLE")
        if not shuf:
            self._smart_shuffle = False
        elif native_smart:
            self._smart_shuffle = True
        shuf_mode = "smart" if (shuf and (native_smart or self._smart_shuffle)) else ("on" if shuf else "off")
        repeat_map = {"off": "None", "context": "Playlist", "track": "Track"}
        loop = repeat_map.get(str(opts.get("repeat", "off")).lower(), "None")
        return shuf, shuf_mode, loop

    def start(self) -> None:
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop = False
            self._thread = threading.Thread(target=self._run_loop, daemon=True, name="soloist-ws")
            self._thread.start()

    def stop(self) -> None:
        with self._lock:
            self._stop = True
            sock = self._sock
            self._sock = None
            self._connected = False
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass

    def is_connected(self) -> bool:
        with self._lock:
            return self._connected

    def auth_info(self) -> tuple[bool, bool]:
        with self._lock:
            return self._logged_in, self._is_active

    def _project_locked(self) -> dict[str, Any] | None:
        if not self._snapshot:
            return None
        snap = dict(self._snapshot)
        age = max(0.0, time.monotonic() - self._snapshot_mono)
        if snap.get("active") and snap.get("isPlaying"):
            dur = int(snap.get("durationMs") or 0)
            speed = float(snap.get("speed") or 1.0)
            proj = int(snap.get("basePositionMs", 0) + age * 1000.0 * speed)
            snap["positionMs"] = min(proj, dur) if dur > 0 else proj
        return snap

    def get_snapshot(self) -> dict[str, Any] | None:
        with self._lock:
            if not self._connected or not self._snapshot:
                return None
            return self._project_locked()

    def send_command(self, command: str, **params: Any) -> bool:
        msg: dict[str, Any] = {"type": "command", "command": command}
        msg.update(params)
        payload = json.dumps(msg).encode("utf-8")
        with self._lock:
            sock = self._sock
            if sock is None or not self._connected:
                return False
            try:
                self._send_masked_frame(sock, 0x1, payload)
                return True
            except OSError:
                self._connected = False
                self._sock = None
                return False

    def _send_masked_frame(self, sock: socket.socket, opcode: int, data: bytes) -> None:
        mask = os.urandom(4)
        header = bytearray([0x80 | (opcode & 0x0F)])
        length = len(data)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header.extend(struct.pack("!H", length))
        else:
            header.append(0x80 | 127)
            header.extend(struct.pack("!Q", length))
        masked = bytes(b ^ mask[i & 3] for i, b in enumerate(data))
        sock.sendall(bytes(header) + mask + masked)

    def _recv_exact(self, sock: socket.socket, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("EOF")
            buf.extend(chunk)
        return bytes(buf)

    def _read_frame(self, sock: socket.socket) -> tuple[bool, int, bytes]:
        head = self._recv_exact(sock, 2)
        fin = (head[0] & 0x80) != 0
        opcode = head[0] & 0x0F
        masked = (head[1] & 0x80) != 0
        length = head[1] & 0x7F
        if length == 126:
            length = struct.unpack("!H", self._recv_exact(sock, 2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self._recv_exact(sock, 8))[0]
        if length > 8 * 1024 * 1024:
            raise ConnectionError("Frame too large")
        mask = self._recv_exact(sock, 4) if masked else b""
        payload = bytearray(self._recv_exact(sock, length)) if length > 0 else bytearray()
        if masked and length > 0:
            for i in range(length):
                payload[i] ^= mask[i & 3]
        return fin, opcode, bytes(payload)

    def _run_loop(self) -> None:
        while not self._stop:
            sock: socket.socket | None = None
            try:
                sock = socket.create_connection((self.host, self.port), timeout=3.0)
                key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
                req = (
                    f"GET / HTTP/1.1\r\n"
                    f"Host: {self.host}:{self.port}\r\n"
                    f"Upgrade: websocket\r\n"
                    f"Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {key}\r\n"
                    f"Sec-WebSocket-Version: 13\r\n\r\n"
                )
                sock.sendall(req.encode("ascii"))
                resp = b""
                while b"\r\n\r\n" not in resp and len(resp) < 8192:
                    chunk = sock.recv(1024)
                    if not chunk:
                        raise ConnectionError("Handshake EOF")
                    resp += chunk
                if b" 101 " not in resp.split(b"\r\n", 1)[0]:
                    raise ConnectionError("WS upgrade rejected")

                sock.settimeout(None)
                with self._lock:
                    self._sock = sock
                    self._connected = True

                frag_buf = bytearray()
                frag_op: int | None = None
                while not self._stop:
                    fin, opcode, payload = self._read_frame(sock)
                    if opcode == 0x8:
                        break
                    if opcode == 0x9:
                        self._send_masked_frame(sock, 0xA, payload)
                        continue
                    if opcode == 0xA:
                        continue
                    if opcode in (0x1, 0x2):
                        if fin:
                            self._handle_frame(payload.decode("utf-8", errors="replace"))
                        else:
                            frag_op = opcode
                            frag_buf = bytearray(payload)
                    elif opcode == 0x0 and frag_op is not None:
                        frag_buf.extend(payload)
                        if fin:
                            full = bytes(frag_buf)
                            frag_buf.clear()
                            frag_op = None
                            self._handle_frame(full.decode("utf-8", errors="replace"))
            except OSError:
                pass
            except Exception:
                pass
            finally:
                with self._lock:
                    if self._sock is sock:
                        self._sock = None
                    self._connected = False
                if sock is not None:
                    try:
                        sock.close()
                    except OSError:
                        pass
            if not self._stop:
                time.sleep(1.0)

    @staticmethod
    def _anchor_position(pos_obj: dict[str, Any], is_playing: bool, duration_ms: int) -> tuple[int, float]:
        raw_pos = int(pos_obj.get("position_ms") or 0)
        speed = float(pos_obj.get("speed", 1.0 if is_playing else 0.0))
        ts_ms = int(pos_obj.get("timestamp_ms") or 0)
        if speed > 0 and ts_ms > 0:
            now_epoch_ms = int(time.time() * 1000)
            elapsed = max(0, now_epoch_ms - ts_ms)
            # Clamp clock skew to sane bounds (< 6h)
            if elapsed < 6 * 3600 * 1000:
                raw_pos = int(raw_pos + elapsed * speed)
        if duration_ms > 0:
            raw_pos = max(0, min(raw_pos, duration_ms))
        else:
            raw_pos = max(0, raw_pos)
        return raw_pos, speed

    def _on_cover_ready(self, cover_url: str, local_path: str) -> None:
        push_snap = None
        with self._lock:
            if self._snapshot.get("coverUrl") == cover_url:
                self._snapshot["coverPath"] = local_path
                push_snap = self._project_locked()
        if push_snap is not None:
            self.events.publish("now_playing", push_snap)

    def _handle_frame(self, raw: str) -> None:
        try:
            msg = json.loads(raw)
        except ValueError:
            return
        if not isinstance(msg, dict):
            return
        mtype = msg.get("type")
        if mtype == "auth_state":
            logged_in = bool(msg.get("logged_in"))
            is_active = bool(msg.get("is_active"))
            with self._lock:
                self._logged_in = logged_in
                self._is_active = is_active
                if msg.get("device_name"):
                    self._device_name = str(msg["device_name"])
            if callable(self.on_auth_state):
                try:
                    self.on_auth_state(logged_in, is_active)
                except Exception:
                    pass
            return

        if mtype == "volume_changed":
            vol = msg.get("volume")
            if isinstance(vol, (int, float)):
                with self._lock:
                    if self._snapshot:
                        self._snapshot["volume"] = max(0.0, min(1.0, float(vol) / 100.0))
                        snap = self._project_locked()
                    else:
                        snap = None
                if snap is not None:
                    self.events.publish("now_playing", snap)
            return

        if mtype == "options_changed":
            opts = msg.get("options") if isinstance(msg.get("options"), dict) else msg
            if isinstance(opts, dict):
                with self._lock:
                    if self._snapshot:
                        shuf, shuf_mode, loop_mode = self._parse_options_locked(opts)
                        self._snapshot["shuffle"] = shuf
                        self._snapshot["shuffleMode"] = shuf_mode
                        self._snapshot["loop"] = loop_mode
                        snap = self._project_locked()
                    else:
                        snap = None
                if snap is not None:
                    self.events.publish("now_playing", snap)
            return

        if mtype == "position_sync":
            pos_obj = msg.get("position") if isinstance(msg.get("position"), dict) else msg
            if isinstance(pos_obj, dict) and "position_ms" in pos_obj:
                with self._lock:
                    if self._snapshot:
                        dur = int(self._snapshot.get("durationMs") or 0)
                        has_speed = "speed" in pos_obj
                        speed_val = float(pos_obj.get("speed", 1.0 if self._snapshot.get("isPlaying") else 0.0))
                        # If Soloist transitioned out of buffering into playing, speed > 0 confirms playing!
                        if has_speed:
                            self._snapshot["speed"] = speed_val
                            if speed_val > 0:
                                self._snapshot["isPlaying"] = True
                                self._snapshot["status"] = "Playing"
                            elif speed_val == 0 and self._snapshot.get("rawStatus") != "buffering":
                                self._snapshot["isPlaying"] = False
                                self._snapshot["status"] = "Paused"
                        pos_ms, eff_speed = self._anchor_position(
                            pos_obj,
                            bool(self._snapshot.get("isPlaying")),
                            dur,
                        )
                        self._snapshot["basePositionMs"] = pos_ms
                        self._snapshot["positionMs"] = pos_ms
                        self._snapshot["speed"] = eff_speed
                        self._snapshot_mono = time.monotonic()
                        snap = self._project_locked()
                    else:
                        snap = None
                if snap is not None:
                    self.events.publish("now_playing", snap)
            return

        if mtype == "playback_changed":
            # playback_changed is a status-only delta ({"type":"playback_changed","status":"playing"|"paused"|"buffering"|"idle"})
            # without an `item` payload — never wipe _snapshot on it!
            status_raw = str(msg.get("status") or "").lower()
            with self._lock:
                if status_raw == "idle":
                    self._snapshot = {"active": False, "isPlaying": False, "status": "Stopped"}
                    self._snapshot_mono = time.monotonic()
                    snap = dict(self._snapshot)
                elif self._snapshot and self._snapshot.get("active"):
                    self._snapshot["rawStatus"] = status_raw
                    if status_raw == "playing":
                        self._snapshot["isPlaying"] = True
                        self._snapshot["status"] = "Playing"
                        self._snapshot["speed"] = 1.0
                    elif status_raw == "paused":
                        cur = self._project_locked()
                        if cur is not None:
                            self._snapshot["basePositionMs"] = cur["positionMs"]
                            self._snapshot["positionMs"] = cur["positionMs"]
                            self._snapshot_mono = time.monotonic()
                        self._snapshot["isPlaying"] = False
                        self._snapshot["status"] = "Paused"
                        self._snapshot["speed"] = 0.0
                    # For "buffering", keep current position & wait for position_sync
                    snap = self._project_locked() if status_raw in ("playing", "paused") else None
                else:
                    snap = None
            if snap is not None:
                self.events.publish("now_playing", snap)
            return

        if mtype == "playback_state":
            item = msg.get("item") if isinstance(msg.get("item"), dict) else None
            is_active = bool(msg.get("is_active", True))
            if not item or not item.get("uri"):
                snap = {"active": False, "isPlaying": False, "status": "Stopped"}
                with self._lock:
                    self._is_active = is_active
                    self._snapshot = snap
                    self._snapshot_mono = time.monotonic()
                self.events.publish("now_playing", snap)
                return

            dec = item.get("decorations") if isinstance(item.get("decorations"), dict) else {}
            ident = dec.get("identity") if isinstance(dec.get("identity"), dict) else {}
            vis = dec.get("visual_identity") if isinstance(dec.get("visual_identity"), dict) else {}
            covers_list = vis.get("cover") if isinstance(vis.get("cover"), list) else []
            cover_url = ""
            for pref in ("default", "large", "small"):
                for c in covers_list:
                    if isinstance(c, dict) and c.get("size") == pref and c.get("url"):
                        cover_url = str(c["url"])
                        break
                if cover_url:
                    break
            if not cover_url and covers_list and isinstance(covers_list[0], dict):
                cover_url = str(covers_list[0].get("url") or "")

            parent = dec.get("parent") if isinstance(dec.get("parent"), dict) else {}
            p_ent = parent.get("entity") if isinstance(parent.get("entity"), dict) else {}
            p_dec = p_ent.get("decorations") if isinstance(p_ent.get("decorations"), dict) else {}
            p_id = p_dec.get("identity") if isinstance(p_dec.get("identity"), dict) else {}
            album_name = str(p_id.get("name") or "")

            creators = dec.get("creators") if isinstance(dec.get("creators"), list) else []
            artist_names: list[str] = []
            for cr in creators:
                if not isinstance(cr, dict):
                    continue
                ent = cr.get("entity") if isinstance(cr.get("entity"), dict) else cr
                cdec = ent.get("decorations") if isinstance(ent.get("decorations"), dict) else {}
                cid = cdec.get("identity") if isinstance(cdec.get("identity"), dict) else {}
                if cid.get("name"):
                    artist_names.append(str(cid["name"]))

            pb = dec.get("playback") if isinstance(dec.get("playback"), dict) else {}
            duration_ms = int(pb.get("duration_ms") or 0)
            pos_obj = msg.get("position") if isinstance(msg.get("position"), dict) else {}
            status_raw = str(msg.get("status") or "").lower()
            pos_speed = float(pos_obj.get("speed") or 0.0)
            is_playing = status_raw == "playing" or pos_speed > 0
            opts = msg.get("options") if isinstance(msg.get("options"), dict) else {}
            uri = str(item.get("uri") or "")
            # Auto-skip tracks the user removed from queue the instant Soloist starts loading them
            if uri and callable(self.on_track_loading):
                try:
                    if self.on_track_loading(uri, status_raw):
                        self.send_command("skip_next")
                        return
                except Exception:
                    pass
            vol = float(msg.get("volume", 85)) / 100.0
            cover_path = self.covers.resolve(cover_url, wait=False, on_ready=self._on_cover_ready)

            prev_uri = ""
            with self._lock:
                dev_name = self._device_name or "Noctalia"
                prev_uri = str(self._snapshot.get("uri") or "")
                prev = self._snapshot if prev_uri == uri else {}
                prev_proj = self._project_locked() if prev else None
                shuf, shuf_mode, loop_mode = self._parse_options_locked(opts)
                artists_str = ", ".join(artist_names) or str(prev.get("artists") or "")
                eff_duration = duration_ms if duration_ms > 0 else int(prev.get("durationMs") or 0)
                eff_cover_url = cover_url or str(prev.get("coverUrl") or "")
                eff_cover_path = cover_path or (
                    str(prev.get("coverPath") or "") if eff_cover_url == prev.get("coverUrl") else ""
                )
                pos_ms, eff_speed = self._anchor_position(pos_obj, is_playing, eff_duration)
                # While buffering the same track, don't jump back to 0 if position is missing/0
                if status_raw == "buffering" and pos_ms == 0 and prev_proj is not None:
                    pos_ms = int(prev_proj.get("positionMs") or 0)
                snap = {
                    "active": True,
                    "isPlaying": is_playing,
                    "status": "Playing" if is_playing else "Paused",
                    "rawStatus": status_raw,
                    "speed": eff_speed,
                    "trackId": uri.split(":")[-1] if uri else "",
                    "uri": uri,
                    "title": str(ident.get("name") or prev.get("title") or ""),
                    "artists": artists_str,
                    "album": album_name or str(prev.get("album") or ""),
                    "durationMs": eff_duration,
                    "basePositionMs": pos_ms,
                    "positionMs": pos_ms,
                    "coverUrl": eff_cover_url,
                    "coverPath": eff_cover_path,
                    "volume": max(0.0, min(1.0, vol)),
                    "shuffle": shuf,
                    "shuffleMode": shuf_mode,
                    "loop": loop_mode,
                    "deviceName": dev_name,
                    "deviceType": "Speaker",
                    "source": "soloist",
                }
                self._is_active = is_active
                self._snapshot = snap
                self._snapshot_mono = time.monotonic()

            if uri and uri != prev_uri and callable(self.on_track_started):
                try:
                    self.on_track_started(uri, artists_str)
                except Exception:
                    pass

            if status_raw != "buffering":
                self.events.publish("now_playing", snap)


class SoloistManager:
    """Supervises a user-installed headless Spotify Soloist binary (PipeWire, Lossless)."""

    def __init__(
        self,
        data_dir: Path,
        cache_dir: Path,
        ws_port: int,
        covers: CoverCache,
        events: EventBroadcaster,
        device_name: str = "Noctalia",
        api_key: str = "",
    ) -> None:
        self.data_dir = data_dir / "soloist"
        self.cache_dir = cache_dir / "soloist"
        self.meta_path = data_dir / "soloist_meta.json"
        self.local_bin = Path.home() / ".local" / "bin" / "soloist"
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self.ws_port = ws_port
        self.ws_addr = f"127.0.0.1:{ws_port}"
        self.device_name = device_name.strip() or "Noctalia"
        self._lock = threading.Lock()
        self._proc: subprocess.Popen[str] | None = None
        self._last_line = ""
        self._login_failed = False
        self._started_mono = 0.0
        self._meta: dict[str, Any] = read_json(self.meta_path) or {}
        self.ws = SoloistWsClient("127.0.0.1", ws_port, covers, events)
        if api_key.strip():
            self.save_api_key(api_key.strip())

    def binary_path(self) -> str | None:
        if self.local_bin.is_file() and os.access(self.local_bin, os.X_OK):
            return str(self.local_bin)
        found = shutil.which("soloist")
        return found

    def is_installed(self) -> bool:
        return self.binary_path() is not None

    def has_api_key(self) -> bool:
        cred_dir = self.data_dir / "credentials"
        if cred_dir.is_dir():
            for p in cred_dir.iterdir():
                if p.is_file() and p.stat().st_size > 0:
                    return True
        return bool(self._meta.get("has_api_key"))

    def is_running(self) -> bool:
        with self._lock:
            return self._proc is not None and self._proc.poll() is None

    def get_version(self) -> str:
        bin_path = self.binary_path()
        if not bin_path:
            return ""
        try:
            res = subprocess.run(
                [bin_path, "--version"],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=3.0,
                check=False,
            )
            return res.stdout.strip().splitlines()[0] if res.stdout.strip() else ""
        except Exception:
            return ""

    def save_api_key(self, api_key: str) -> bool:
        key = api_key.strip()
        if not key:
            return False
        bin_path = self.binary_path()
        if not bin_path:
            return False
        key_hash = hashlib.sha256(key.encode("utf-8")).hexdigest()[:16]
        if self._meta.get("api_key_hash") == key_hash and self.has_api_key():
            return True
        try:
            res = subprocess.run(
                [bin_path, "setup-api-key", "--data-dir", str(self.data_dir)],
                input=key + "\n",
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=8.0,
                check=False,
            )
            if res.returncode == 0:
                self._meta["has_api_key"] = True
                self._meta["api_key_hash"] = key_hash
                atomic_write_json(self.meta_path, self._meta, private=True)
                return True
        except Exception:
            pass
        return False

    def ctl(self, *args: str, timeout: float = 4.0) -> tuple[bool, str]:
        bin_path = self.binary_path()
        if not bin_path or not self.is_running():
            return False, "Soloist is not running"
        cmd = [bin_path, "ctl", "--data-dir", str(self.data_dir), "--ws", self.ws_addr, *args]
        try:
            res = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=timeout,
                check=False,
            )
            return res.returncode == 0, res.stdout.strip()
        except Exception as exc:
            return False, str(exc)

    def ctl_status(self) -> dict[str, Any]:
        ok, out = self.ctl("status", timeout=2.0)
        if not ok:
            return {"ok": False, "raw": out}
        low = out.lower()
        paired = "logged in: yes" in low or "logged in: true" in low
        if "logged in: no" in low or "logged in: false" in low:
            paired = False
        active = "active: yes" in low or "active: true" in low
        return {"ok": True, "paired": paired, "active": active, "raw": out}

    def ctl_now(self) -> dict[str, Any] | None:
        ok, out = self.ctl("now", "--json", timeout=2.5)
        if not ok or not out:
            return None
        try:
            data = json.loads(out)
            return data if isinstance(data, dict) else None
        except ValueError:
            return None

    def info(self) -> dict[str, Any]:
        with self._lock:
            running = self._proc is not None and self._proc.poll() is None
            last_line = self._last_line
        version = str(self._meta.get("version") or "")
        if not version and self.is_installed():
            version = self.get_version()
            if version:
                self._meta["version"] = version
                atomic_write_json(self.meta_path, self._meta, private=True)
        ws_connected = self.ws.is_connected()
        ws_logged_in, ws_active = self.ws.auth_info()
        if running and ws_connected:
            paired = ws_logged_in
            status_text = f"ws: connected ({self.ws_addr}), logged in: {'yes' if paired else 'no'}, active: {'yes' if ws_active else 'no'}"
        else:
            ctl_st = self.ctl_status() if running else {"ok": False, "paired": False, "raw": ""}
            paired = bool(ctl_st.get("paired"))
            status_text = str(ctl_st.get("raw") or "")
        return {
            "installed": self.is_installed(),
            "running": running,
            "hasApiKey": self.has_api_key(),
            "paired": paired,
            "wsConnected": ws_connected,
            "statusText": status_text,
            "deviceName": self.device_name,
            "wsAddr": self.ws_addr,
            "version": version,
            "lastLine": last_line,
        }

    def configure(
        self,
        device_name: str | None = None,
        api_key: str | None = None,
    ) -> bool:
        changed = False
        if api_key and api_key.strip():
            old_hash = self._meta.get("api_key_hash")
            if self.save_api_key(api_key.strip()) and self._meta.get("api_key_hash") != old_hash:
                changed = True
        with self._lock:
            if device_name is not None:
                clean = device_name.strip() or "Noctalia"
                if clean != self.device_name:
                    self.device_name = clean
                    changed = True
            was_running = self._proc is not None and self._proc.poll() is None
        if changed and was_running:
            self.stop()
            self.start()
        return changed

    def start(self) -> dict[str, Any]:
        bin_path = self.binary_path()
        if not bin_path:
            raise RuntimeError(
                "Spotify Soloist binary was not found on PATH or at ~/.local/bin/soloist. "
                "Install it following https://developer.spotify.com/documentation/soloist."
            )
        if not self.has_api_key():
            raise RuntimeError("Spotify Soloist API Key is not set in plugin settings.")
        with self._lock:
            if self._proc is not None and self._proc.poll() is None:
                return self.info()

        cmd = [
            bin_path,
            "--device-name",
            self.device_name,
            "--data-dir",
            str(self.data_dir),
            "--cache-dir",
            str(self.cache_dir),
            "--initial-volume",
            "85",
            "--ws",
            self.ws_addr,
        ]
        with self._lock:
            self._last_line = "Starting Spotify Soloist..."
            self._login_failed = False
            self._started_mono = time.monotonic()
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
            self._proc = proc

        threading.Thread(target=self._watch_output, args=(proc,), daemon=True).start()
        self.ws.start()
        return self.info()

    def needs_login_restart(self) -> bool:
        if not self.is_running():
            return False
        logged_in, _ = self.ws.auth_info()
        if logged_in:
            return False
        with self._lock:
            failed = self._login_failed
            age = time.monotonic() - self._started_mono if self._started_mono > 0 else 0.0
        return failed or (self.ws.is_connected() and age >= 3.0) or age >= 6.0

    def restart(self) -> dict[str, Any]:
        self.stop()
        time.sleep(0.4)
        return self.start()

    def _watch_output(self, proc: subprocess.Popen[str]) -> None:
        assert proc.stdout is not None
        try:
            for raw in proc.stdout:
                line = raw.strip()
                if not line:
                    continue
                low = line.lower()
                with self._lock:
                    self._last_line = line[:240]
                    if "login failed" in low:
                        self._login_failed = True
        except Exception:
            pass

    def stop(self) -> None:
        self.ws.stop()
        with self._lock:
            proc = self._proc
            self._proc = None
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2.5)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass


class SpicetifyBridge:
    """Minimal RFC 6455 WebSocket bridge to the Spicetify extension inside Spotify."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._conn: socket.socket | None = None
        self._client_info: dict[str, Any] = {}
        self._pending: dict[str, tuple[threading.Event, dict[str, Any]]] = {}
        self._connected_at = 0.0

    def is_connected(self) -> bool:
        with self._lock:
            return self._conn is not None

    def info(self) -> dict[str, Any]:
        with self._lock:
            return {
                "connected": self._conn is not None,
                "connectedAt": self._connected_at,
                "client": dict(self._client_info),
            }

    def accept_websocket(self, sock: socket.socket, headers: Any) -> None:
        ws_key = headers.get("Sec-WebSocket-Key", "").strip()
        if not ws_key:
            return
        accept = base64.b64encode(
            hashlib.sha1((ws_key + WS_MAGIC).encode("ascii")).digest()
        ).decode("ascii")
        handshake = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n"
            "\r\n"
        )
        sock.sendall(handshake.encode("ascii"))
        sock.settimeout(None)

        with self._lock:
            old = self._conn
            self._conn = sock
            self._connected_at = time.time()
            self._client_info = {}
        if old is not None:
            try:
                old.close()
            except OSError:
                pass

        try:
            while True:
                opcode, payload = self._read_frame(sock)
                if opcode is None or opcode == 0x8:
                    break
                if opcode == 0x9:
                    self._send_frame(sock, 0xA, payload)
                    continue
                if opcode in (0x1, 0x2):
                    self._handle_message(payload.decode("utf-8", errors="replace"))
        except OSError:
            pass
        finally:
            with self._lock:
                if self._conn is sock:
                    self._conn = None
                    self._client_info = {}
                for req_id, (ev, box) in list(self._pending.items()):
                    box["error"] = "Spicetify bridge disconnected"
                    ev.set()
                    self._pending.pop(req_id, None)
            try:
                sock.close()
            except OSError:
                pass

    def _recv_exact(self, sock: socket.socket, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("EOF")
            buf.extend(chunk)
        return bytes(buf)

    def _read_frame(self, sock: socket.socket) -> tuple[int | None, bytes]:
        head = self._recv_exact(sock, 2)
        b0, b1 = head[0], head[1]
        opcode = b0 & 0x0F
        masked = (b1 & 0x80) != 0
        length = b1 & 0x7F
        if length == 126:
            length = struct.unpack("!H", self._recv_exact(sock, 2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self._recv_exact(sock, 8))[0]
        if length > 16 * 1024 * 1024:
            raise ConnectionError("Frame too large")
        mask = self._recv_exact(sock, 4) if masked else b""
        payload = bytearray(self._recv_exact(sock, length)) if length > 0 else bytearray()
        if masked and length > 0:
            for i in range(length):
                payload[i] ^= mask[i & 3]
        return opcode, bytes(payload)

    def _send_frame(self, sock: socket.socket, opcode: int, data: bytes) -> None:
        header = bytearray([0x80 | (opcode & 0x0F)])
        length = len(data)
        if length < 126:
            header.append(length)
        elif length < 65536:
            header.append(126)
            header.extend(struct.pack("!H", length))
        else:
            header.append(127)
            header.extend(struct.pack("!Q", length))
        sock.sendall(bytes(header) + data)

    def _handle_message(self, raw: str) -> None:
        try:
            msg = json.loads(raw)
        except ValueError:
            return
        if not isinstance(msg, dict):
            return
        if msg.get("type") == "hello":
            with self._lock:
                self._client_info = {
                    "version": msg.get("version", ""),
                    "user": msg.get("user", ""),
                    "product": msg.get("product", ""),
                }
            return
        req_id = msg.get("id")
        if not isinstance(req_id, str):
            return
        with self._lock:
            entry = self._pending.pop(req_id, None)
        if entry is not None:
            ev, box = entry
            if msg.get("ok"):
                box["result"] = msg.get("result")
            else:
                box["error"] = str(msg.get("error") or "Bridge request failed")
            ev.set()

    def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 8.0) -> Any:
        req_id = secrets.token_hex(8)
        ev = threading.Event()
        box: dict[str, Any] = {}
        payload = json.dumps({"id": req_id, "method": method, "params": params or {}}).encode("utf-8")
        with self._lock:
            conn = self._conn
            if conn is None:
                raise RuntimeError("Spicetify bridge is not connected")
            self._pending[req_id] = (ev, box)
            try:
                self._send_frame(conn, 0x1, payload)
            except OSError as exc:
                self._pending.pop(req_id, None)
                self._conn = None
                raise RuntimeError(f"Spicetify bridge write failed: {exc}") from exc
        if not ev.wait(timeout):
            with self._lock:
                self._pending.pop(req_id, None)
            raise TimeoutError(f"Spicetify bridge timed out on '{method}'")
        if "error" in box:
            raise RuntimeError(box["error"])
        return box.get("result")


class MprisController:
    """Direct local D-Bus MPRIS controller for the running Spotify desktop app."""

    @staticmethod
    def is_running() -> bool:
        try:
            res = subprocess.run(
                ["busctl", "--user", "status", MPRIS_BUS],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=1.5,
                check=False,
            )
            return res.returncode == 0
        except Exception:
            return False

    @staticmethod
    def call(method: str, sig: str = "", *args: str) -> bool:
        cmd = ["busctl", "--user", "call", MPRIS_BUS, MPRIS_PATH, MPRIS_PLAYER, method]
        if sig:
            cmd.append(sig)
            cmd.extend(args)
        try:
            res = subprocess.run(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=2.0,
                check=False,
            )
            return res.returncode == 0
        except Exception:
            return False

    @staticmethod
    def set_prop(prop: str, sig: str, value: str) -> bool:
        cmd = ["busctl", "--user", "set-property", MPRIS_BUS, MPRIS_PATH, MPRIS_PLAYER, prop, sig, value]
        try:
            res = subprocess.run(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=2.0,
                check=False,
            )
            return res.returncode == 0
        except Exception:
            return False

    @staticmethod
    def get_prop(prop: str) -> Any:
        cmd = ["busctl", "--user", "--json=short", "get-property", MPRIS_BUS, MPRIS_PATH, MPRIS_PLAYER, prop]
        try:
            res = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2.0,
                check=False,
            )
            if res.returncode != 0:
                return None
            return json.loads(res.stdout).get("data")
        except Exception:
            return None

    def get_controls(self) -> dict[str, Any]:
        if not self.is_running():
            return {"running": False, "volume": 1.0, "shuffle": False, "loop": "None"}
        vol = self.get_prop("Volume")
        shuf = self.get_prop("Shuffle")
        loop = self.get_prop("LoopStatus")
        return {
            "running": True,
            "volume": float(vol) if isinstance(vol, (int, float)) else 1.0,
            "shuffle": bool(shuf) if isinstance(shuf, bool) else False,
            "loop": str(loop) if isinstance(loop, str) else "None",
        }

    def seek_ms(self, position_ms: int, track_id: str | None = None) -> bool:
        pos_us = max(0, int(position_ms)) * 1000
        if not track_id:
            meta = self.get_prop("Metadata")
            if isinstance(meta, dict):
                tid_obj = meta.get("mpris:trackid")
                if isinstance(tid_obj, dict):
                    track_id = tid_obj.get("data")
                elif isinstance(tid_obj, str):
                    track_id = tid_obj
        if track_id and track_id.startswith("/"):
            return self.call("SetPosition", "ox", track_id, str(pos_us))
        cur_us = self.get_prop("Position")
        if isinstance(cur_us, (int, float)):
            return self.call("Seek", "x", str(pos_us - int(cur_us)))
        return False

    def open_uri(self, uri: str) -> bool:
        return self.call("OpenUri", "s", uri)

    def quit(self) -> bool:
        if not self.is_running():
            return True
        if shutil.which("busctl"):
            try:
                subprocess.run(
                    ["busctl", "--user", "call", MPRIS_BUS, MPRIS_PATH, "org.mpris.MediaPlayer2", "Quit"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=3.0,
                    check=False,
                )
            except Exception:
                pass
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                if not self.is_running():
                    return True
                time.sleep(0.25)
        if shutil.which("pkill"):
            try:
                subprocess.run(
                    ["pkill", "-TERM", "-x", "spotify"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=2.0,
                    check=False,
                )
            except Exception:
                pass
            deadline = time.monotonic() + 2.5
            while time.monotonic() < deadline:
                if not self.is_running():
                    return True
                time.sleep(0.25)
            try:
                subprocess.run(
                    ["pkill", "-KILL", "-x", "spotify"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=2.0,
                    check=False,
                )
            except Exception:
                pass
        return not self.is_running()


class SpotifyWebApiClient:
    """Official Spotify Web API client with built-in OAuth 2.0 PKCE auth."""

    def __init__(self, data_dir: Path, port: int) -> None:
        self.data_dir = data_dir
        self.port = port
        self.token_path = data_dir / "webapi_tokens.json"
        self.config_path = data_dir / "webapi_config.json"
        self._user_id = ""
        self._lock = threading.Lock()
        self._tokens: dict[str, Any] = read_json(self.token_path) or {}
        self._cfg: dict[str, Any] = read_json(self.config_path) or {}
        self._pending_auth: dict[str, Any] | None = None
        self._rate_limit_until = 0.0

    @property
    def redirect_uri(self) -> str:
        return f"http://127.0.0.1:{self.port}/auth/callback"

    def set_client_id(self, client_id: str) -> None:
        cid = client_id.strip()
        with self._lock:
            if cid and cid != self._cfg.get("client_id"):
                self._cfg["client_id"] = cid
                atomic_write_json(self.config_path, self._cfg, private=True)

    def get_client_id(self) -> str:
        with self._lock:
            return str(self._cfg.get("client_id") or "").strip()

    def is_authenticated(self) -> bool:
        with self._lock:
            return bool(self._tokens.get("refresh_token") or self._tokens.get("access_token"))

    def logout(self) -> None:
        with self._lock:
            self._tokens = {}
            try:
                self.token_path.unlink()
            except OSError:
                pass

    def start_pkce_auth(self, client_id: str | None = None) -> dict[str, Any]:
        if client_id:
            self.set_client_id(client_id)
        cid = self.get_client_id()
        if not cid:
            raise RuntimeError("Spotify Client ID is not configured")
        verifier = base64.urlsafe_b64encode(secrets.token_bytes(48)).decode("ascii").rstrip("=")
        challenge = base64.urlsafe_b64encode(
            hashlib.sha256(verifier.encode("ascii")).digest()
        ).decode("ascii").rstrip("=")
        state = secrets.token_urlsafe(16)
        with self._lock:
            self._pending_auth = {
                "verifier": verifier,
                "state": state,
                "client_id": cid,
                "created_at": time.time(),
            }
        params = urllib.parse.urlencode({
            "client_id": cid,
            "response_type": "code",
            "redirect_uri": self.redirect_uri,
            "code_challenge_method": "S256",
            "code_challenge": challenge,
            "state": state,
            "scope": SPOTIFY_SCOPES,
        })
        auth_url = f"{SPOTIFY_AUTH_URL}?{params}"
        opened = False
        try:
            subprocess.Popen(
                ["xdg-open", auth_url],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            opened = True
        except Exception:
            try:
                opened = webbrowser.open(auth_url)
            except Exception:
                opened = False
        return {"authUrl": auth_url, "redirectUri": self.redirect_uri, "opened": opened}

    def finish_pkce_callback(self, code: str, state: str) -> tuple[bool, str]:
        with self._lock:
            pending = self._pending_auth
            self._pending_auth = None
        if not pending or pending.get("state") != state:
            return False, "Invalid or expired OAuth state. Please start login again from Noctalia."
        body = urllib.parse.urlencode({
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": self.redirect_uri,
            "client_id": pending["client_id"],
            "code_verifier": pending["verifier"],
        }).encode("utf-8")
        req = urllib.request.Request(
            SPOTIFY_TOKEN_URL,
            data=body,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=12) as resp:
                token_data = json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            err_body = exc.read().decode("utf-8", errors="replace")
            return False, f"Spotify token exchange failed ({exc.code}): {err_body}"
        except Exception as exc:
            return False, f"Token exchange failed: {exc}"

        expires_in = int(token_data.get("expires_in", 3600))
        saved = {
            "access_token": token_data.get("access_token", ""),
            "refresh_token": token_data.get("refresh_token", ""),
            "expires_at": time.time() + expires_in,
            "client_id": pending["client_id"],
            "scope": token_data.get("scope", ""),
        }
        with self._lock:
            self._tokens = saved
            atomic_write_json(self.token_path, saved, private=True)
        return True, "Spotify connected! You can close this tab and return to Noctalia."

    def _get_access_token(self) -> str:
        with self._lock:
            tokens = dict(self._tokens)
        access = tokens.get("access_token")
        expires_at = float(tokens.get("expires_at") or 0)
        if access and time.time() < expires_at - 45:
            return access
        refresh = tokens.get("refresh_token")
        cid = tokens.get("client_id") or self.get_client_id()
        if not refresh or not cid:
            raise RuntimeError("Not authenticated with Spotify Web API")
        body = urllib.parse.urlencode({
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": cid,
        }).encode("utf-8")
        req = urllib.request.Request(
            SPOTIFY_TOKEN_URL,
            data=body,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=12) as resp:
                data = json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"Token refresh failed ({exc.code}): {detail}") from exc
        new_tokens = {
            "access_token": data["access_token"],
            "refresh_token": data.get("refresh_token") or refresh,
            "expires_at": time.time() + int(data.get("expires_in", 3600)),
            "client_id": cid,
            "scope": data.get("scope") or tokens.get("scope", ""),
        }
        with self._lock:
            self._tokens = new_tokens
            atomic_write_json(self.token_path, new_tokens, private=True)
        return new_tokens["access_token"]

    def request(
        self,
        method: str,
        path: str,
        query: dict[str, Any] | None = None,
        json_body: Any = None,
    ) -> Any:
        now = time.time()
        if now < self._rate_limit_until:
            wait_s = max(1, int(self._rate_limit_until - now))
            raise RuntimeError(f"Spotify API rate-limited; retry in {wait_s}s")

        token = self._get_access_token()
        url = f"{SPOTIFY_API}{path}"
        if query:
            qs = urllib.parse.urlencode({k: v for k, v in query.items() if v is not None})
            if qs:
                url = f"{url}?{qs}"
        headers = {
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
        }
        data = None
        if json_body is not None:
            data = json.dumps(json_body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        elif method in ("PUT", "POST"):
            data = b""

        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=12) as resp:
                raw = resp.read()
                if resp.status == 204 or not raw or not raw.strip():
                    return {}
                text = raw.decode("utf-8", errors="replace").strip()
                try:
                    return json.loads(text)
                except ValueError:
                    return {"ok": True, "raw": text}
        except urllib.error.HTTPError as exc:
            if exc.code == 429:
                retry_after = exc.headers.get("Retry-After", "10")
                try:
                    delay = max(1, int(retry_after))
                except ValueError:
                    delay = 10
                self._rate_limit_until = time.time() + delay
                raise RuntimeError(f"Spotify API rate-limited; retry in {delay}s") from exc
            err_text = exc.read().decode("utf-8", errors="replace")
            try:
                err_msg = json.loads(err_text).get("error", {}).get("message") or err_text
            except ValueError:
                err_msg = err_text or f"HTTP {exc.code}"
            raise RuntimeError(f"Spotify API {exc.code}: {err_msg}") from exc

    def list_devices_checked(self) -> tuple[bool, list[dict[str, Any]]]:
        try:
            data = self.request("GET", "/me/player/devices")
            return True, list(data.get("devices") or [])
        except Exception:
            return False, []

    def list_devices(self) -> list[dict[str, Any]]:
        _, devs = self.list_devices_checked()
        return devs

    def get_player_state(self) -> dict[str, Any]:
        try:
            data = self.request("GET", "/me/player")
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}

    @staticmethod
    def _norm_track(raw: dict[str, Any] | None) -> dict[str, Any] | None:
        if not isinstance(raw, dict):
            return None
        uri = raw.get("uri") or ""
        if not uri:
            return None
        artists = raw.get("artists") or []
        artist_names = [a.get("name", "") for a in artists if isinstance(a, dict) and a.get("name")]
        album_obj = raw.get("album") if isinstance(raw.get("album"), dict) else {}
        images = album_obj.get("images") or raw.get("images") or []
        cover_url = ""
        if images:
            sorted_imgs = sorted(images, key=lambda img: abs((img.get("width") or 300) - 300))
            cover_url = sorted_imgs[0].get("url", "")
        return {
            "id": raw.get("id") or uri.split(":")[-1],
            "uri": uri,
            "name": raw.get("name") or "",
            "artists": ", ".join(artist_names),
            "album": album_obj.get("name") or "",
            "albumUri": album_obj.get("uri") or "",
            "durationMs": int(raw.get("duration_ms") or 0),
            "coverUrl": cover_url,
            "explicit": bool(raw.get("explicit")),
        }

    def get_playlists(self) -> list[dict[str, Any]]:
        playlists: list[dict[str, Any]] = []
        offset = 0
        for _ in range(3):
            data = self.request("GET", "/me/playlists", {"limit": 50, "offset": offset})
            items = data.get("items") or []
            for pl in items:
                if not isinstance(pl, dict):
                    continue
                images = pl.get("images") or []
                cover_url = images[0].get("url", "") if images else ""
                tracks_meta = pl.get("items") or pl.get("tracks") or {}
                total = tracks_meta.get("total", 0) if isinstance(tracks_meta, dict) else 0
                owner = pl.get("owner") if isinstance(pl.get("owner"), dict) else {}
                playlists.append({
                    "id": pl.get("id", ""),
                    "uri": pl.get("uri", ""),
                    "name": pl.get("name") or "Untitled",
                    "owner": owner.get("display_name") or owner.get("id") or "",
                    "total": int(total),
                    "coverUrl": cover_url,
                })
            if not data.get("next") or len(items) < 50:
                break
            offset += 50
        return playlists

    def get_playlist_tracks(self, playlist_id: str, limit: int = 50, offset: int = 0) -> dict[str, Any]:
        data = None
        for suffix in ("items", "tracks"):
            try:
                data = self.request(
                    "GET",
                    f"/playlists/{urllib.parse.quote(playlist_id)}/{suffix}",
                    {"limit": min(limit, 50), "offset": offset},
                )
                break
            except RuntimeError as exc:
                if suffix == "items" and ("404" in str(exc) or "400" in str(exc)):
                    continue
                raise
        assert isinstance(data, dict)
        tracks: list[dict[str, Any]] = []
        for entry in data.get("items") or []:
            if not isinstance(entry, dict):
                continue
            raw_track = entry.get("item") or entry.get("track")
            norm = self._norm_track(raw_track)
            if norm:
                tracks.append(norm)
        return {
            "tracks": tracks,
            "total": int(data.get("total") or len(tracks)),
            "offset": offset,
            "hasMore": bool(data.get("next")),
        }

    def get_user_id(self) -> str:
        if self._user_id:
            return self._user_id
        try:
            data = self.request("GET", "/me")
            if isinstance(data, dict) and data.get("id"):
                self._user_id = str(data["id"])
        except Exception:
            pass
        return self._user_id

    def get_liked_tracks(self, limit: int = 50, offset: int = 0) -> dict[str, Any]:
        data = self.request("GET", "/me/tracks", {"limit": min(limit, 50), "offset": offset})
        tracks: list[dict[str, Any]] = []
        for entry in data.get("items") or []:
            if not isinstance(entry, dict):
                continue
            norm = self._norm_track(entry.get("track"))
            if norm:
                tracks.append(norm)
        uid = self.get_user_id()
        return {
            "tracks": tracks,
            "total": int(data.get("total") or len(tracks)),
            "offset": offset,
            "hasMore": bool(data.get("next")),
            "contextUri": f"spotify:user:{uid}:collection" if uid else "",
        }

    @staticmethod
    def _normalize_track_uri(uri_or_id: str) -> str:
        s = str(uri_or_id or "").strip()
        if not s:
            return ""
        if s.startswith("spotify:track:"):
            return s
        if ":" not in s:
            return f"spotify:track:{s}"
        return s

    @staticmethod
    def _extract_track_id(uri_or_id: str) -> str:
        s = str(uri_or_id or "").strip()
        if s.startswith("spotify:track:"):
            return s.split(":")[-1]
        return s

    def check_saved_tracks(self, uris: list[str]) -> dict[str, bool]:
        norm_uris: list[str] = []
        seen: set[str] = set()
        for raw in uris:
            u = self._normalize_track_uri(raw)
            if u and u.startswith("spotify:track:") and u not in seen:
                seen.add(u)
                norm_uris.append(u)
        result: dict[str, bool] = {}
        for i in range(0, len(norm_uris), 40):
            chunk = norm_uris[i : i + 40]
            try:
                data = self.request("GET", "/me/library/contains", {"uris": ",".join(chunk)})
            except RuntimeError as exc:
                if "404" in str(exc) or "400" in str(exc):
                    ids = [self._extract_track_id(u) for u in chunk]
                    data = self.request("GET", "/me/tracks/contains", {"ids": ",".join(ids)})
                else:
                    raise
            if isinstance(data, list):
                for u, flag in zip(chunk, data):
                    result[u] = bool(flag)
        return result

    def set_track_saved(self, uri_or_id: str, saved: bool) -> None:
        uri = self._normalize_track_uri(uri_or_id)
        if not uri or not uri.startswith("spotify:track:"):
            raise RuntimeError("Invalid Spotify track URI")
        method = "PUT" if saved else "DELETE"
        try:
            self.request(method, "/me/library", {"uris": uri})
        except RuntimeError as exc:
            if "404" in str(exc) or "400" in str(exc):
                tid = self._extract_track_id(uri)
                self.request(method, "/me/tracks", {"ids": tid})
            else:
                raise

    @staticmethod
    def _norm_artist(raw: dict[str, Any] | None) -> dict[str, Any] | None:
        if not isinstance(raw, dict):
            return None
        aid = raw.get("id") or ""
        uri = raw.get("uri") or ""
        if not aid or not uri:
            return None
        images = raw.get("images") or []
        cover_url = ""
        if images:
            sorted_imgs = sorted(images, key=lambda img: abs((img.get("width") or 300) - 300))
            cover_url = sorted_imgs[0].get("url", "")
        return {
            "id": aid,
            "uri": uri,
            "name": raw.get("name") or "",
            "coverUrl": cover_url,
        }

    @staticmethod
    def _norm_album(raw: dict[str, Any] | None) -> dict[str, Any] | None:
        if not isinstance(raw, dict):
            return None
        alid = raw.get("id") or ""
        uri = raw.get("uri") or ""
        if not alid or not uri:
            return None
        artists = raw.get("artists") or []
        artist_names = [a.get("name", "") for a in artists if isinstance(a, dict) and a.get("name")]
        images = raw.get("images") or []
        cover_url = ""
        if images:
            sorted_imgs = sorted(images, key=lambda img: abs((img.get("width") or 300) - 300))
            cover_url = sorted_imgs[0].get("url", "")
        rel_date = str(raw.get("release_date") or "")
        return {
            "id": alid,
            "uri": uri,
            "name": raw.get("name") or "",
            "artists": ", ".join(artist_names),
            "albumType": str(raw.get("album_type") or "album"),
            "releaseDate": rel_date,
            "year": rel_date[:4] if len(rel_date) >= 4 else rel_date,
            "totalTracks": int(raw.get("total_tracks") or 0),
            "coverUrl": cover_url,
        }

    def search(self, query: str, limit: int = 10, rich: bool = False) -> dict[str, Any]:
        req_limit = max(1, min(limit, 10))
        if rich:
            data = self.request(
                "GET",
                "/search",
                {"q": query, "type": "track,artist,album", "limit": req_limit},
            )
            raw_tracks = (data.get("tracks") or {}).get("items") or []
            raw_artists = (data.get("artists") or {}).get("items") or []
            raw_albums = (data.get("albums") or {}).get("items") or []
            return {
                "tracks": [t for t in (self._norm_track(x) for x in raw_tracks) if t],
                "artists": [a for a in (self._norm_artist(x) for x in raw_artists) if a][:6],
                "albums": [al for al in (self._norm_album(x) for x in raw_albums) if al][:8],
            }
        data = self.request("GET", "/search", {"q": query, "type": "track", "limit": req_limit})
        raw_tracks = (data.get("tracks") or {}).get("items") or []
        tracks = [t for t in (self._norm_track(x) for x in raw_tracks) if t]
        return {"tracks": tracks, "artists": [], "albums": []}

    def get_artist_details(self, artist_id: str, artist_name: str = "") -> dict[str, Any]:
        raw_artist = self.request("GET", f"/artists/{urllib.parse.quote(artist_id)}")
        artist = self._norm_artist(raw_artist) or {"id": artist_id, "uri": f"spotify:artist:{artist_id}", "name": artist_name, "coverUrl": ""}
        name = artist.get("name") or artist_name

        # Fetch albums & singles/releases
        albums_data = self.request(
            "GET",
            f"/artists/{urllib.parse.quote(artist_id)}/albums",
            {"include_groups": "album,single", "limit": 10},
        )
        raw_albums = albums_data.get("items") or []
        albums = [al for al in (self._norm_album(x) for x in raw_albums) if al]
        albums.sort(key=lambda a: a.get("releaseDate") or "", reverse=True)

        # Fetch popular tracks via search (2026 Dev Mode blocks /artists/{id}/top-tracks with 403)
        tracks: list[dict[str, Any]] = []
        if name:
            try:
                sr = self.request(
                    "GET",
                    "/search",
                    {"q": f'artist:"{name}"', "type": "track", "limit": 10},
                )
                for raw_t in (sr.get("tracks") or {}).get("items") or []:
                    norm = self._norm_track(raw_t)
                    if norm:
                        tracks.append(norm)
            except Exception:
                pass
        return {"artist": artist, "tracks": tracks, "albums": albums}

    def get_album_details(self, album_id: str) -> dict[str, Any]:
        raw = self.request("GET", f"/albums/{urllib.parse.quote(album_id)}")
        album = self._norm_album(raw) or {"id": album_id, "uri": f"spotify:album:{album_id}", "name": "", "artists": "", "coverUrl": ""}
        raw_tracks = (raw.get("tracks") or {}).get("items") or []
        tracks: list[dict[str, Any]] = []
        for rt in raw_tracks:
            if not isinstance(rt, dict):
                continue
            # Album track items omit nested album object; attach parent album info
            enriched = dict(rt)
            enriched["album"] = {
                "name": album.get("name", ""),
                "uri": album.get("uri", ""),
                "images": raw.get("images") or [],
            }
            norm = self._norm_track(enriched)
            if norm:
                tracks.append(norm)
        return {"album": album, "tracks": tracks}

    def get_queue(self) -> dict[str, Any]:
        data = self.request("GET", "/me/player/queue")
        current = self._norm_track(data.get("currently_playing"))
        queue = [t for t in (self._norm_track(x) for x in (data.get("queue") or [])) if t]
        return {"current": current, "queue": queue[:50]}

    def add_to_queue(self, uri: str, device_id: str | None = None) -> None:
        query: dict[str, Any] = {"uri": uri}
        if device_id:
            query["device_id"] = device_id
        self.request("POST", "/me/player/queue", query)

    def transfer_playback(self, device_id: str, play: bool = False) -> None:
        self.request("PUT", "/me/player", None, {"device_ids": [device_id], "play": play})

    def play(
        self,
        uri: str | None = None,
        context_uri: str | None = None,
        device_id: str | None = None,
        album_uri: str | None = None,
        uris: list[str] | None = None,
    ) -> None:
        query = {"device_id": device_id} if device_id else None
        effective_context = context_uri
        is_collection = isinstance(effective_context, str) and effective_context.endswith(":collection")
        clean_uris = [str(u) for u in (uris or []) if isinstance(u, str) and u.startswith("spotify:track:")]
        if not effective_context and not clean_uris and uri and uri.startswith("spotify:track:") and album_uri:
            effective_context = album_uri

        body: dict[str, Any] = {}
        if is_collection and clean_uris:
            # Spotify Web API rejects spotify:user:<id>:collection as context_uri;
            # play the Liked Songs track list directly so Shuffle stays strictly inside Liked Songs.
            if uri and uri.startswith("spotify:track:") and uri not in clean_uris:
                clean_uris = [uri, *clean_uris[:99]]
            body["uris"] = clean_uris[:100]
            if uri and uri.startswith("spotify:track:"):
                body["offset"] = {"uri": uri}
        elif effective_context:
            body["context_uri"] = effective_context
            if uri and uri.startswith("spotify:track:"):
                body["offset"] = {"uri": uri}
        elif clean_uris:
            body["uris"] = clean_uris[:100]
            if uri and uri.startswith("spotify:track:") and uri in body["uris"]:
                body["offset"] = {"uri": uri}
        elif uri:
            if uri.startswith("spotify:track:"):
                body["uris"] = [uri]
            else:
                body["context_uri"] = uri

        try:
            self.request("PUT", "/me/player/play", query, body if body else None)
        except RuntimeError as exc:
            if is_collection and not clean_uris and ("400" in str(exc) or "403" in str(exc) or "404" in str(exc)):
                liked = self.get_liked_tracks(limit=50, offset=0)
                fallback_uris = [str(t["uri"]) for t in liked.get("tracks") or [] if t.get("uri")]
                if uri and uri.startswith("spotify:track:") and uri not in fallback_uris:
                    fallback_uris = [uri, *fallback_uris]
                if fallback_uris:
                    fb_body: dict[str, Any] = {"uris": fallback_uris[:100]}
                    if uri and uri.startswith("spotify:track:"):
                        fb_body["offset"] = {"uri": uri}
                    self.request("PUT", "/me/player/play", query, fb_body)
                    return
            if device_id and ("403" in str(exc) or "404" in str(exc)):
                self.transfer_playback(device_id, play=False)
                time.sleep(0.4)
                if "uris" in body and len(body["uris"]) == 1 and uri and uri.startswith("spotify:track:"):
                    tid = uri.split(":")[-1]
                    try:
                        tr = self.request("GET", f"/tracks/{urllib.parse.quote(tid)}")
                        alb = (tr.get("album") or {}).get("uri") if isinstance(tr, dict) else None
                        if alb:
                            body = {"context_uri": alb, "offset": {"uri": uri}}
                    except Exception:
                        pass
                self.request("PUT", "/me/player/play", query, body if body else None)
            else:
                raise


class LyricsService:
    """Fetches and caches synced LRC / plain lyrics (Spicetify -> LRCLIB)."""

    def __init__(self, cache_dir: Path) -> None:
        self.dir = cache_dir / "lyrics"
        self.dir.mkdir(parents=True, exist_ok=True)

    def _cache_file(self, artist: str, title: str) -> Path:
        key = f"{artist.lower().strip()}||{title.lower().strip()}"
        digest = hashlib.sha256(key.encode("utf-8")).hexdigest()[:24]
        return self.dir / f"{digest}.json"

    def get_lyrics(
        self,
        title: str,
        artist: str,
        album: str = "",
        duration_ms: int = 0,
        track_id: str = "",
        bridge: SpicetifyBridge | None = None,
    ) -> dict[str, Any]:
        title = title.strip()
        artist = artist.strip()
        if not title:
            return {"synced": False, "lines": [], "plain": "", "source": ""}

        cpath = self._cache_file(artist, title)
        cached = read_json(cpath)
        if isinstance(cached, dict) and (cached.get("lines") or cached.get("plain")):
            return cached

        if bridge is not None and bridge.is_connected() and track_id:
            try:
                sp = bridge.call("lyrics", {"trackId": track_id}, timeout=4.0)
                if isinstance(sp, dict) and sp.get("lines"):
                    res = {
                        "synced": bool(sp.get("synced")),
                        "lines": sp["lines"],
                        "plain": "\n".join(l.get("text", "") for l in sp["lines"]),
                        "source": "Spotify",
                    }
                    atomic_write_json(cpath, res)
                    return res
            except Exception:
                pass

        res = self._fetch_lrclib(title, artist, album, duration_ms)
        if res.get("lines") or res.get("plain"):
            atomic_write_json(cpath, res)
        return res

    def _fetch_lrclib(self, title: str, artist: str, album: str, duration_ms: int) -> dict[str, Any]:
        params: dict[str, Any] = {"track_name": title, "artist_name": artist}
        if album:
            params["album_name"] = album
        if duration_ms > 0:
            params["duration"] = int(round(duration_ms / 1000.0))

        data = self._http_json("https://lrclib.net/api/get?" + urllib.parse.urlencode(params))
        if isinstance(data, dict):
            parsed = self._extract_lrclib_record(data)
            if parsed:
                return parsed

        q = f"{artist} {title}".strip()
        items = self._http_json(
            "https://lrclib.net/api/search?" + urllib.parse.urlencode({"q": q})
        )
        if isinstance(items, list) and items:
            target_sec = duration_ms / 1000.0 if duration_ms > 0 else 0
            best = None
            best_score = -1e9
            for rec in items:
                if not isinstance(rec, dict):
                    continue
                has_sync = bool(rec.get("syncedLyrics"))
                has_plain = bool(rec.get("plainLyrics"))
                if not has_sync and not has_plain:
                    continue
                score = 100.0 if has_sync else 10.0
                if target_sec > 0 and isinstance(rec.get("duration"), (int, float)):
                    score -= abs(float(rec["duration"]) - target_sec)
                if score > best_score:
                    best_score = score
                    best = rec
            if best:
                parsed = self._extract_lrclib_record(best)
                if parsed:
                    return parsed

        return {"synced": False, "lines": [], "plain": "", "source": ""}

    @staticmethod
    def _extract_lrclib_record(rec: dict[str, Any]) -> dict[str, Any] | None:
        synced_raw = rec.get("syncedLyrics") or ""
        plain_raw = rec.get("plainLyrics") or ""
        if synced_raw:
            lines = parse_lrc(synced_raw)
            if lines:
                return {
                    "synced": True,
                    "lines": lines,
                    "plain": plain_raw or "\n".join(l["text"] for l in lines),
                    "source": "LRCLIB",
                }
        if plain_raw:
            lines = [{"timeMs": -1, "text": ln} for ln in plain_raw.splitlines()]
            return {
                "synced": False,
                "lines": lines,
                "plain": plain_raw,
                "source": "LRCLIB",
            }
        return None

    @staticmethod
    def _http_json(url: str) -> Any:
        req = urllib.request.Request(
            url,
            headers={"User-Agent": "NoctaliaSpotifyPlayer/1.0 (https://noctalia.dev)"},
        )
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception:
            return None


class SpotifyDaemonState:
    def __init__(
        self,
        data_dir: Path,
        cache_dir: Path,
        port: int,
        mode: str,
        client_id: str,
        playback_engine: str = "soloist",
        soloist_name: str = "Noctalia",
        soloist_api_key: str = "",
        auto_launch_spotify: bool = True,
    ) -> None:
        self.data_dir = data_dir
        self.cache_dir = cache_dir
        self.port = port
        self.mode = mode  # "auto" | "spicetify" | "webapi"
        self.playback_engine = playback_engine  # "soloist" | "spotify_desktop" | "auto"
        self.auto_launch_spotify = auto_launch_spotify
        self.covers = CoverCache(cache_dir)
        self.events = EventBroadcaster()
        self.bridge = SpicetifyBridge()
        self.mpris = MprisController()
        self.webapi = SpotifyWebApiClient(data_dir, port)
        self.soloist = SoloistManager(
            data_dir=data_dir,
            cache_dir=cache_dir,
            ws_port=(port + 1 if port > 0 else 19732),
            covers=self.covers,
            events=self.events,
            device_name=soloist_name,
            api_key=soloist_api_key,
        )
        self.lyrics = LyricsService(cache_dir)
        if client_id:
            self.webapi.set_client_id(client_id)
        self.server: ThreadingHTTPServer | None = None

        self._np_lock = threading.Lock()
        self._np_snapshot: dict[str, Any] = {}
        self._np_fetched_at = 0.0
        self._removed_lock = threading.Lock()
        self._removed_queue_uris: dict[str, int] = {}
        self._last_auto_skip_uri = ""
        self._last_auto_skip_ts = 0.0
        self._smart_lock = threading.Lock()
        self._smart_seen_uris: set[str] = set()
        self._smart_injected_uris: list[str] = []
        self._smart_tracks_counter = 0
        self._smart_injecting = False
        self._radio_gen = 0
        self._activate_lock = threading.Lock()
        self._activating_soloist = False
        self._last_activate_ok_ts = 0.0

        self.soloist.ws.on_track_loading = self._should_auto_skip_removed
        self.soloist.ws.on_track_started = self._on_track_started_smart_shuffle
        self.soloist.ws.on_auth_state = self._on_soloist_auth_state

        self.maybe_autostart_soloist()
        if port > 0:
            self.ensure_soloist_active_async(initial_delay=1.5, allow_spotify_fallback=True)

    def maybe_autostart_soloist(self) -> None:
        if (
            self.playback_engine in ("soloist", "auto")
            and self.soloist.is_installed()
            and self.soloist.has_api_key()
            and not self.soloist.is_running()
        ):
            try:
                self.soloist.start()
            except Exception:
                pass

    def invalidate_now_playing(self) -> None:
        with self._np_lock:
            self._np_fetched_at = 0.0

    def active_backend(self) -> str:
        if self.mode == "spicetify":
            return "spicetify" if self.bridge.is_connected() else "none"
        if self.mode == "webapi":
            return "webapi" if self.webapi.is_authenticated() else "none"
        if self.bridge.is_connected():
            return "spicetify"
        if self.webapi.is_authenticated():
            return "webapi"
        return "none"

    def enrich_covers(self, items: list[dict[str, Any]], wait_first: int = 0) -> list[dict[str, Any]]:
        for idx, item in enumerate(items):
            url = item.get("coverUrl") or ""
            item["coverPath"] = self.covers.resolve(url, wait=(idx < wait_first))
        return items

    def status_payload(self) -> dict[str, Any]:
        return {
            "ok": True,
            "port": self.port,
            "mode": self.mode,
            "playbackEngine": self.playback_engine,
            "autoLaunchSpotify": self.auto_launch_spotify,
            "activeBackend": self.active_backend(),
            "spicetify": self.bridge.info(),
            "soloist": self.soloist.info(),
            "webapi": {
                "authenticated": self.webapi.is_authenticated(),
                "hasClientId": bool(self.webapi.get_client_id()),
                "redirectUri": self.webapi.redirect_uri,
            },
            "mpris": self.mpris.get_controls(),
        }

    # ── Smart Device Resolution & Wait ────────────────────────────────────────

    def _find_matching_device(
        self,
        devices: list[dict[str, Any]],
        engine: str,
    ) -> dict[str, Any] | None:
        if not devices:
            return None
        sol_name = self.soloist.device_name.lower()

        if engine == "soloist":
            for d in devices:
                if str(d.get("name", "")).lower() == sol_name:
                    return d
            return None

        if engine == "spotify_desktop":
            for d in devices:
                if (
                    str(d.get("type", "")).lower() == "computer"
                    and str(d.get("name", "")).lower() != sol_name
                ):
                    return d
            for d in devices:
                if d.get("is_active") and str(d.get("name", "")).lower() != sol_name:
                    return d
            return None

        # auto: active -> soloist -> computer -> first available
        for d in devices:
            if d.get("is_active"):
                return d
        for d in devices:
            if str(d.get("name", "")).lower() == sol_name:
                return d
        for d in devices:
            if str(d.get("type", "")).lower() == "computer":
                return d
        return devices[0]

    def _launch_desktop_spotify(self) -> bool:
        if self.mpris.is_running():
            return True
        if shutil.which("gtk-launch"):
            subprocess.Popen(
                ["gtk-launch", "spotify"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        if shutil.which("spotify"):
            subprocess.Popen(
                ["spotify"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        return False

    def _wait_for_device(self, engine: str, timeout_sec: float = 15.0) -> str | None:
        deadline = time.monotonic() + timeout_sec
        while time.monotonic() < deadline:
            devices = self.webapi.list_devices()
            match = self._find_matching_device(devices, engine)
            if match and match.get("id"):
                return str(match["id"])
            time.sleep(0.75)
        return None

    def _on_soloist_auth_state(self, logged_in: bool, is_active: bool) -> None:
        if logged_in and not is_active and self.playback_engine in ("soloist", "auto") and self.port > 0:
            self.ensure_soloist_active_async(initial_delay=0.8, allow_spotify_fallback=True, force=True)

    def _wait_for_soloist_login(self, timeout_sec: float = 8.0) -> bool:
        deadline = time.monotonic() + max(1.0, timeout_sec)
        while time.monotonic() < deadline:
            logged_in, _ = self.soloist.ws.auth_info()
            if logged_in:
                return True
            if self.soloist._login_failed:
                return False
            time.sleep(0.35)
        logged_in, _ = self.soloist.ws.auth_info()
        return logged_in

    def _try_headless_activate_soloist(self, wait_sec: float = 12.0) -> tuple[bool, str | None]:
        """Try to activate Soloist ('Noctalia') silently without launching Spotify desktop."""
        if not self.webapi.is_authenticated():
            return False, None

        # If Soloist failed initial login at boot (before Wi-Fi/VPN came up), restart it now!
        logged_in, _ = self.soloist.ws.auth_info()
        if not logged_in:
            if not self.soloist.is_running():
                self.soloist.start()
            elif self.soloist.needs_login_restart():
                self.soloist.restart()
            if not self._wait_for_soloist_login(timeout_sec=min(8.0, max(3.0, wait_sec))):
                # One more restart attempt if login failed transiently
                self.soloist.restart()
                self._wait_for_soloist_login(timeout_sec=6.0)

        # Ask Soloist itself to assert active Connect device over WS/ctl
        if self.soloist.ws.is_connected():
            self.soloist.ws.send_command("activate")
        elif self.soloist.is_running():
            self.soloist.ctl("activate", timeout=2.5)

        deadline = time.monotonic() + max(1.5, wait_sec)
        dev_id: str | None = None
        while time.monotonic() < deadline:
            ok_net, devices = self.webapi.list_devices_checked()
            if not ok_net:
                time.sleep(1.0)
                continue
            match = self._find_matching_device(devices, "soloist")
            if match and match.get("id"):
                dev_id = str(match["id"])
                if match.get("is_active"):
                    return True, dev_id
                # Device is visible in Connect cloud (inactive) -> silent transfer (play=False)
                try:
                    self.webapi.transfer_playback(dev_id, play=False)
                except Exception:
                    pass
                time.sleep(1.0)
                _, check_devs = self.webapi.list_devices_checked()
                check_match = self._find_matching_device(check_devs, "soloist")
                if check_match and check_match.get("is_active"):
                    return True, dev_id
            time.sleep(1.0)
        return False, dev_id

    def ensure_soloist_active(
        self,
        allow_spotify_fallback: bool = True,
        headless_wait_sec: float = 12.0,
        network_wait_sec: float = 10.0,
    ) -> dict[str, Any]:
        """Ensure the Soloist device ('Noctalia') is active in Spotify Connect.

        1. Waits until Spotify Web API is actually reachable (handles slow Wi-Fi / Clash VPN at boot).
        2. Restarts Soloist if it failed login before the network/VPN came up.
        3. Attempts silent headless activation via Soloist + Web API transfer (no Spotify UI).
        4. Only if headless activation still fails while network is up, launches official Spotify
           desktop, selects 'Noctalia', and closes Spotify cleanly.
        """
        if self.playback_engine not in ("soloist", "auto"):
            return {"ok": False, "reason": "engine_not_soloist"}
        if not self.webapi.is_authenticated():
            return {"ok": False, "reason": "not_authenticated"}
        if not self.soloist.is_installed() or not self.soloist.has_api_key():
            return {"ok": False, "reason": "soloist_not_configured"}

        # Phase 0: Wait for network / VPN (Clash Verge etc.) to reach Spotify API
        net_deadline = time.monotonic() + max(1.0, network_wait_sec)
        net_ok = False
        while time.monotonic() < net_deadline:
            net_ok, _ = self.webapi.list_devices_checked()
            if net_ok:
                break
            time.sleep(1.5)
        if not net_ok:
            return {"ok": False, "reason": "network_unavailable"}

        if not self.soloist.is_running():
            try:
                self.soloist.start()
            except Exception as exc:
                return {"ok": False, "error": str(exc)}

        # Phase 1 & 2: Auto-recover login + headless activation (never touches Spotify desktop)
        ok, dev_id = self._try_headless_activate_soloist(wait_sec=headless_wait_sec)
        if ok:
            with self._activate_lock:
                self._last_activate_ok_ts = time.monotonic()
            return {"ok": True, "deviceId": dev_id, "method": "headless"}

        if not allow_spotify_fallback:
            return {"ok": False, "deviceId": dev_id, "reason": "headless_failed"}

        # Phase 3: Fallback — launch Spotify desktop briefly to wake Connect, select Soloist, then close Spotify
        was_spotify_running = self.mpris.is_running()
        launched_by_us = False
        if not was_spotify_running:
            launched_by_us = self._launch_desktop_spotify()
            if not launched_by_us:
                return {"ok": False, "deviceId": dev_id, "reason": "spotify_launch_failed"}

        activated = False
        try:
            deadline = time.monotonic() + 20.0
            while time.monotonic() < deadline:
                if self.soloist.needs_login_restart():
                    self.soloist.restart()
                    self._wait_for_soloist_login(timeout_sec=5.0)
                if self.soloist.ws.is_connected():
                    self.soloist.ws.send_command("activate")
                _, devices = self.webapi.list_devices_checked()
                match = self._find_matching_device(devices, "soloist")
                if match and match.get("id"):
                    dev_id = str(match["id"])
                    if match.get("is_active"):
                        activated = True
                        break
                    try:
                        self.webapi.transfer_playback(dev_id, play=False)
                    except Exception:
                        pass
                    time.sleep(1.0)
                    _, check_devs = self.webapi.list_devices_checked()
                    check = self._find_matching_device(check_devs, "soloist")
                    if check and check.get("is_active"):
                        activated = True
                        break
                time.sleep(1.0)
        finally:
            if launched_by_us:
                # Close Spotify desktop cleanly now that Noctalia has been selected
                self.mpris.quit()

        if activated:
            with self._activate_lock:
                self._last_activate_ok_ts = time.monotonic()
        return {
            "ok": activated,
            "deviceId": dev_id,
            "method": "spotify_fallback",
            "closedSpotify": launched_by_us,
        }

    def ensure_soloist_active_async(
        self,
        initial_delay: float = 0.0,
        allow_spotify_fallback: bool = True,
        force: bool = False,
    ) -> None:
        if self.playback_engine not in ("soloist", "auto"):
            return
        with self._activate_lock:
            now = time.monotonic()
            if self._activating_soloist:
                return
            if not force and (now - self._last_activate_ok_ts) < 25.0:
                return
            self._activating_soloist = True

        def worker() -> None:
            try:
                if initial_delay > 0:
                    time.sleep(initial_delay)
                # Wait patiently for Wi-Fi / Clash VPN at boot (up to ~75s total) before ever using fallback
                res = self.ensure_soloist_active(
                    allow_spotify_fallback=allow_spotify_fallback,
                    headless_wait_sec=12.0,
                    network_wait_sec=75.0,
                )
                if res.get("ok"):
                    return
                if res.get("reason") in ("engine_not_soloist", "not_authenticated", "soloist_not_configured"):
                    return
                # One retry if network appeared right at the boundary
                time.sleep(4.0)
                self.ensure_soloist_active(
                    allow_spotify_fallback=allow_spotify_fallback,
                    headless_wait_sec=10.0,
                    network_wait_sec=15.0,
                )
            except Exception:
                pass
            finally:
                with self._activate_lock:
                    self._activating_soloist = False

        threading.Thread(target=worker, daemon=True, name="soloist-auto-activate").start()

    def resolve_playback_device(self, allow_launch: bool = True) -> str | None:
        if not self.webapi.is_authenticated():
            return None

        engine = self.playback_engine
        devices = self.webapi.list_devices()
        match = self._find_matching_device(devices, engine)
        if match and match.get("id"):
            dev_id = str(match["id"])
            if engine == "soloist" and not match.get("is_active"):
                try:
                    if self.soloist.ws.is_connected():
                        self.soloist.ws.send_command("activate")
                    self.webapi.transfer_playback(dev_id, play=False)
                except Exception:
                    pass
            return dev_id

        if not allow_launch:
            return None

        if engine == "soloist":
            if not self.soloist.is_installed():
                raise RuntimeError(
                    "Spotify Soloist binary was not found on PATH or at ~/.local/bin/soloist. "
                    "Install it following https://developer.spotify.com/documentation/soloist."
                )
            if not self.soloist.has_api_key():
                raise RuntimeError("Set your Spotify Soloist API Key in plugin settings.")
            if not self.soloist.is_running():
                self.soloist.start()
            res = self.ensure_soloist_active(allow_spotify_fallback=True, headless_wait_sec=8.0)
            if res.get("deviceId"):
                return str(res["deviceId"])
            raise RuntimeError(
                f"Soloist device '{self.soloist.device_name}' is not paired yet. "
                f"Open Spotify on your phone or desktop once and select '{self.soloist.device_name}' in Spotify Connect."
            )

        if engine == "spotify_desktop":
            if not self.auto_launch_spotify and not self.mpris.is_running():
                raise RuntimeError("Official Spotify desktop client is not running (auto-launch is disabled in settings).")
            self._launch_desktop_spotify()
            dev_id = self._wait_for_device("spotify_desktop", timeout_sec=15.0)
            if dev_id:
                return dev_id
            raise RuntimeError("Spotify launched, but the device did not register in Spotify Connect within 15 seconds.")

        # auto mode
        if self.soloist.is_installed() and self.soloist.has_api_key():
            if not self.soloist.is_running():
                self.soloist.start()
            dev_id = self._wait_for_device("soloist", timeout_sec=8.0)
            if dev_id:
                return dev_id
        if self.auto_launch_spotify:
            self._launch_desktop_spotify()
            dev_id = self._wait_for_device("spotify_desktop", timeout_sec=15.0)
            if dev_id:
                return dev_id
        return None

    # ── Unified Now-Playing (Soloist real-time WS -> Web API cache) ───────────

    def get_now_playing(self, force: bool = False) -> dict[str, Any]:
        # Zero-latency path: read directly from Soloist's live WebSocket state
        if self._prefer_soloist_ctl():
            ws_snap = self.soloist.ws.get_snapshot()
            if ws_snap is not None and ws_snap.get("active"):
                return ws_snap

        if not self.webapi.is_authenticated():
            return {"active": False}
        now = time.monotonic()
        with self._np_lock:
            snap = dict(self._np_snapshot)
            age = now - self._np_fetched_at
            ttl = 2.5 if snap.get("isPlaying") else 6.0
            need_fetch = force or self._np_fetched_at == 0.0 or age >= ttl

        if need_fetch:
            raw = self.webapi.get_player_state()
            fetched_at = time.monotonic()
            if not raw or not isinstance(raw.get("item"), dict):
                snap = {"active": False, "isPlaying": False, "status": "Stopped"}
            else:
                norm = self.webapi._norm_track(raw.get("item")) or {}
                device = raw.get("device") if isinstance(raw.get("device"), dict) else {}
                repeat_map = {"off": "None", "context": "Playlist", "track": "Track"}
                is_playing = bool(raw.get("is_playing"))
                cover_url = str(norm.get("coverUrl") or "")
                cover_path = self.covers.resolve(cover_url, wait=False)
                snap = {
                    "active": True,
                    "isPlaying": is_playing,
                    "status": "Playing" if is_playing else "Paused",
                    "trackId": str(norm.get("id") or ""),
                    "uri": str(norm.get("uri") or ""),
                    "title": str(norm.get("name") or ""),
                    "artists": str(norm.get("artists") or ""),
                    "album": str(norm.get("album") or ""),
                    "durationMs": int(norm.get("durationMs") or 0),
                    "basePositionMs": int(raw.get("progress_ms") or 0),
                    "positionMs": int(raw.get("progress_ms") or 0),
                    "coverUrl": cover_url,
                    "coverPath": cover_path,
                    "volume": float(device.get("volume_percent", 100)) / 100.0,
                    "shuffle": bool(raw.get("shuffle_state")),
                    "loop": repeat_map.get(str(raw.get("repeat_state", "off")), "None"),
                    "deviceName": str(device.get("name") or ""),
                    "deviceType": str(device.get("type") or ""),
                }
            with self._np_lock:
                self._np_snapshot = snap
                self._np_fetched_at = fetched_at
                age = 0.0
        else:
            if snap.get("coverUrl") and not snap.get("coverPath"):
                snap["coverPath"] = self.covers.resolve(snap["coverUrl"], wait=False)

        if snap.get("active") and snap.get("isPlaying"):
            dur = int(snap.get("durationMs") or 0)
            proj = int(snap.get("basePositionMs", 0) + age * 1000.0)
            snap["positionMs"] = min(proj, dur) if dur > 0 else proj
        return snap

    # ── Library, Search, Queue, Play & Controls ───────────────────────────────

    def get_playlists(self) -> dict[str, Any]:
        backend = self.active_backend()
        if backend == "spicetify":
            res = self.bridge.call("playlists")
            items = res.get("playlists") if isinstance(res, dict) else (res or [])
        elif backend == "webapi":
            items = self.webapi.get_playlists()
        else:
            raise RuntimeError("No Spotify backend connected. Connect Spicetify bridge or sign in via Web API.")
        self.enrich_covers(items, wait_first=0)
        return {"backend": backend, "playlists": items}

    def get_playlist_tracks(self, playlist_id: str, limit: int = 50, offset: int = 0) -> dict[str, Any]:
        backend = self.active_backend()
        if backend == "spicetify":
            res = self.bridge.call("playlist_tracks", {"id": playlist_id, "limit": limit, "offset": offset})
            tracks = res.get("tracks") or []
            total = int(res.get("total") or len(tracks))
            has_more = bool(res.get("hasMore"))
        elif backend == "webapi":
            res = self.webapi.get_playlist_tracks(playlist_id, limit=limit, offset=offset)
            tracks = res["tracks"]
            total = res["total"]
            has_more = res["hasMore"]
        else:
            raise RuntimeError("No Spotify backend connected.")
        self.enrich_covers(tracks)
        return {"backend": backend, "tracks": tracks, "total": total, "offset": offset, "hasMore": has_more}

    def get_liked(self, limit: int = 50, offset: int = 0) -> dict[str, Any]:
        backend = self.active_backend()
        context_uri = ""
        if backend == "spicetify":
            res = self.bridge.call("liked", {"limit": limit, "offset": offset})
            tracks = res.get("tracks") or []
            total = int(res.get("total") or len(tracks))
            has_more = bool(res.get("hasMore"))
        elif backend == "webapi":
            res = self.webapi.get_liked_tracks(limit=limit, offset=offset)
            tracks = res["tracks"]
            total = res["total"]
            has_more = res["hasMore"]
            context_uri = str(res.get("contextUri") or "")
        else:
            raise RuntimeError("No Spotify backend connected.")
        self.enrich_covers(tracks)
        return {
            "backend": backend,
            "tracks": tracks,
            "total": total,
            "offset": offset,
            "hasMore": has_more,
            "contextUri": context_uri,
        }

    def _should_auto_skip_removed(self, uri: str, status_raw: str) -> bool:
        now = time.monotonic()
        with self._removed_lock:
            cnt = self._removed_queue_uris.get(uri, 0)
            if cnt <= 0:
                return False
            # Deduplicate rapid buffering/playing frames for the exact same skip
            if uri == self._last_auto_skip_uri and (now - self._last_auto_skip_ts) < 1.5:
                return False
            self._last_auto_skip_uri = uri
            self._last_auto_skip_ts = now
            if cnt <= 1:
                self._removed_queue_uris.pop(uri, None)
            else:
                self._removed_queue_uris[uri] = cnt - 1
            return True

    def _on_track_started_smart_shuffle(self, uri: str, artists: str) -> None:
        if not self.soloist.ws.is_smart_shuffle():
            return
        with self._smart_lock:
            self._smart_seen_uris.add(uri)
            self._smart_tracks_counter += 1
            should_inject = self._smart_tracks_counter >= 3
            if should_inject:
                self._smart_tracks_counter = 0
        if should_inject:
            self._trigger_smart_shuffle_async(count=2)

    def _trigger_smart_shuffle_async(self, count: int = 3) -> None:
        if not self.webapi.is_authenticated():
            return
        with self._smart_lock:
            if self._smart_injecting:
                return
            self._smart_injecting = True
        threading.Thread(
            target=self._inject_smart_shuffle_worker,
            args=(count,),
            daemon=True,
            name="smart-shuffle",
        ).start()

    def _inject_smart_shuffle_worker(self, count: int) -> None:
        import random
        try:
            snap = self.soloist.ws.get_snapshot() or self.get_now_playing(force=False)
            cur_uri = str(snap.get("uri") or "")
            artists_raw = str(snap.get("artists") or "")
            primary_artist = artists_raw.split(",")[0].strip() if artists_raw else ""

            exclude: set[str] = set()
            if cur_uri:
                exclude.add(cur_uri)
            with self._smart_lock:
                exclude.update(self._smart_seen_uris)
            try:
                qdata = self.webapi.get_queue()
                for item in qdata.get("queue") or []:
                    u = str(item.get("uri") or "")
                    if u:
                        exclude.add(u)
            except Exception:
                pass

            candidates: list[str] = []
            # 1. Tracks by the current track's artist (matches active mood/vibe)
            if primary_artist:
                try:
                    res = self.webapi.search(f'artist:"{primary_artist}"', limit=10, rich=False)
                    for t in res.get("tracks") or []:
                        u = str(t.get("uri") or "")
                        if u and u not in exclude and u not in candidates:
                            candidates.append(u)
                except Exception:
                    pass
            # 2. Personalized top tracks from the user's listening taste
            try:
                top_data = self.webapi.request("GET", "/me/top/tracks", {"limit": 20, "time_range": "short_term"})
                for raw in (top_data.get("items") or []) if isinstance(top_data, dict) else []:
                    u = str(raw.get("uri") or "") if isinstance(raw, dict) else ""
                    if u and u not in exclude and u not in candidates:
                        candidates.append(u)
            except Exception:
                pass
            # 3. Fallback to medium_term top tracks if short_term pool is small
            if len(candidates) < count:
                try:
                    top_data = self.webapi.request("GET", "/me/top/tracks", {"limit": 20, "time_range": "medium_term"})
                    for raw in (top_data.get("items") or []) if isinstance(top_data, dict) else []:
                        u = str(raw.get("uri") or "") if isinstance(raw, dict) else ""
                        if u and u not in exclude and u not in candidates:
                            candidates.append(u)
                except Exception:
                    pass

            if not candidates:
                return
            random.shuffle(candidates)
            picked = candidates[: max(1, count)]
            for u in picked:
                if not self.soloist.ws.is_smart_shuffle():
                    break
                try:
                    self.add_to_queue(u)
                    with self._smart_lock:
                        self._smart_seen_uris.add(u)
                        self._smart_injected_uris.append(u)
                except Exception:
                    pass
        finally:
            with self._smart_lock:
                self._smart_injecting = False

    def _purge_injected_queue(self) -> None:
        """Auto-skip any tracks previously injected by Smart Shuffle or Track Radio."""
        with self._smart_lock:
            self._radio_gen += 1
            stale = list(self._smart_injected_uris)
            self._smart_injected_uris.clear()
        if stale:
            with self._removed_lock:
                for u in stale:
                    self._removed_queue_uris[u] = self._removed_queue_uris.get(u, 0) + 1

    def search(self, query: str, limit: int = 10, wait_covers: int = 0, rich: bool = False) -> dict[str, Any]:
        backend = self.active_backend()
        artists: list[dict[str, Any]] = []
        albums: list[dict[str, Any]] = []
        if backend == "spicetify":
            res = self.bridge.call("search", {"query": query, "limit": max(limit, 20)})
            tracks = res.get("tracks") or []
            artists = res.get("artists") or []
            albums = res.get("albums") or []
        elif backend == "webapi":
            res = self.webapi.search(query, limit=limit, rich=rich)
            tracks = res["tracks"]
            artists = res.get("artists") or []
            albums = res.get("albums") or []
        else:
            raise RuntimeError("No Spotify backend connected.")
        self.enrich_covers(tracks, wait_first=wait_covers)
        self.enrich_covers(artists, wait_first=2 if rich else 0)
        self.enrich_covers(albums, wait_first=2 if rich else 0)
        return {"backend": backend, "tracks": tracks, "artists": artists, "albums": albums}

    def get_artist(self, artist_id: str, artist_name: str = "") -> dict[str, Any]:
        if not self.webapi.is_authenticated():
            raise RuntimeError("Artist view requires Spotify Web API authentication.")
        res = self.webapi.get_artist_details(artist_id, artist_name)
        art = res.get("artist")
        if isinstance(art, dict):
            art["coverPath"] = self.covers.resolve(art.get("coverUrl"), wait=True)
        self.enrich_covers(res.get("tracks") or [])
        self.enrich_covers(res.get("albums") or [])
        return res

    def get_album(self, album_id: str) -> dict[str, Any]:
        if not self.webapi.is_authenticated():
            raise RuntimeError("Album view requires Spotify Web API authentication.")
        res = self.webapi.get_album_details(album_id)
        alb = res.get("album")
        if isinstance(alb, dict):
            alb["coverPath"] = self.covers.resolve(alb.get("coverUrl"), wait=True)
        self.enrich_covers(res.get("tracks") or [])
        return res

    def _enqueue_radio_tracks_async(self, uris: list[str]) -> None:
        with self._smart_lock:
            self._radio_gen += 1
            my_gen = self._radio_gen

        def worker() -> None:
            time.sleep(0.35)
            for u in uris:
                with self._smart_lock:
                    if self._radio_gen != my_gen:
                        return
                try:
                    self.add_to_queue(u)
                    with self._smart_lock:
                        if self._radio_gen != my_gen:
                            with self._removed_lock:
                                self._removed_queue_uris[u] = self._removed_queue_uris.get(u, 0) + 1
                            return
                        self._smart_injected_uris.append(u)
                    time.sleep(0.08)
                except Exception:
                    pass
        threading.Thread(target=worker, daemon=True, name="track-radio-queue").start()

    def start_track_radio(
        self,
        uri: str,
        seed_name: str = "",
        seed_artists: str = "",
    ) -> dict[str, Any]:
        import random
        seed_uri = SpotifyWebApiClient._normalize_track_uri(uri)
        if not seed_uri or not seed_uri.startswith("spotify:track:"):
            raise RuntimeError("Invalid Spotify track URI for Track Radio.")
        seed_id = SpotifyWebApiClient._extract_track_id(seed_uri)

        seed_track: dict[str, Any] = {
            "id": seed_id,
            "uri": seed_uri,
            "name": seed_name,
            "artists": seed_artists,
            "album": "",
            "albumUri": "",
            "durationMs": 0,
            "coverUrl": "",
            "coverPath": "",
        }
        artist_infos: list[tuple[str, str]] = []

        if self.webapi.is_authenticated():
            try:
                raw_seed = self.webapi.request("GET", f"/tracks/{urllib.parse.quote(seed_id)}")
                if isinstance(raw_seed, dict):
                    norm = self.webapi._norm_track(raw_seed)
                    if norm:
                        seed_track = norm
                    for a in raw_seed.get("artists") or []:
                        if isinstance(a, dict) and a.get("name"):
                            artist_infos.append((str(a.get("id") or ""), str(a.get("name") or "")))
            except Exception:
                pass

        if not artist_infos and seed_track.get("artists"):
            for part in str(seed_track["artists"]).split(","):
                p = part.strip()
                if p:
                    artist_infos.append(("", p))

        seen_uris: set[str] = {seed_uri}
        artist_pool: list[dict[str, Any]] = []
        vibe_pool: list[dict[str, Any]] = []

        if self.webapi.is_authenticated():
            from concurrent.futures import ThreadPoolExecutor

            def fetch_artist_search(aname: str) -> list[dict[str, Any]]:
                try:
                    return list(self.webapi.search(f'artist:"{aname}"', limit=10, rich=False).get("tracks") or [])
                except Exception:
                    return []

            def fetch_artist_albums_tracks(aid: str) -> list[dict[str, Any]]:
                out: list[dict[str, Any]] = []
                try:
                    albs_data = self.webapi.request(
                        "GET",
                        f"/artists/{urllib.parse.quote(aid)}/albums",
                        {"include_groups": "album,single", "limit": 4},
                    )
                    albs = albs_data.get("items") or [] if isinstance(albs_data, dict) else []
                    for alb in albs[:2]:
                        alid = alb.get("id") if isinstance(alb, dict) else ""
                        if not alid:
                            continue
                        try:
                            detail = self.webapi.get_album_details(str(alid))
                            atracks = list(detail.get("tracks") or [])
                            random.shuffle(atracks)
                            out.extend(atracks[:3])
                        except Exception:
                            pass
                except Exception:
                    pass
                return out

            def fetch_seed_search() -> list[dict[str, Any]]:
                if not seed_track.get("name"):
                    return []
                try:
                    q_seed = f"{seed_track['name']} {artist_infos[0][1]}" if artist_infos else str(seed_track["name"])
                    return list(self.webapi.search(q_seed, limit=10, rich=False).get("tracks") or [])
                except Exception:
                    return []

            def fetch_top_tracks() -> list[dict[str, Any]]:
                out: list[dict[str, Any]] = []
                try:
                    top_data = self.webapi.request("GET", "/me/top/tracks", {"limit": 20, "time_range": "short_term"})
                    for raw in (top_data.get("items") or []) if isinstance(top_data, dict) else []:
                        norm = self.webapi._norm_track(raw)
                        if norm:
                            out.append(norm)
                except Exception:
                    pass
                return out

            with ThreadPoolExecutor(max_workers=4) as pool:
                f_art_search = [pool.submit(fetch_artist_search, aname) for _, aname in artist_infos[:2] if aname]
                f_art_albs = [pool.submit(fetch_artist_albums_tracks, aid) for aid, _ in artist_infos[:1] if aid]
                f_seed_search = pool.submit(fetch_seed_search)
                f_top = pool.submit(fetch_top_tracks)

                for fut in f_art_search + f_art_albs:
                    for t in fut.result():
                        u = str(t.get("uri") or "")
                        if u and u not in seen_uris:
                            seen_uris.add(u)
                            artist_pool.append(t)
                for fut in (f_seed_search, f_top):
                    for t in fut.result():
                        u = str(t.get("uri") or "")
                        if u and u not in seen_uris:
                            seen_uris.add(u)
                            vibe_pool.append(t)

        random.shuffle(artist_pool)
        random.shuffle(vibe_pool)

        # Interleave artist tracks and vibe/top tracks for a balanced radio flow
        mixed: list[dict[str, Any]] = []
        ai, vi = 0, 0
        while len(mixed) < 19 and (ai < len(artist_pool) or vi < len(vibe_pool)):
            for _ in range(2):
                if ai < len(artist_pool) and len(mixed) < 19:
                    mixed.append(artist_pool[ai])
                    ai += 1
            if vi < len(vibe_pool) and len(mixed) < 19:
                mixed.append(vibe_pool[vi])
                vi += 1

        radio_tracks = [seed_track, *mixed]
        seed_track["coverPath"] = self.covers.resolve(seed_track.get("coverUrl"), wait=False)
        self.enrich_covers(radio_tracks, wait_first=0)

        # Start playing the seed track immediately and queue the radio mix in background
        self.play(uri=seed_uri, album_uri=str(seed_track.get("albumUri") or "") or None, _from_radio=True)
        queue_uris = [str(t["uri"]) for t in mixed[:12] if t.get("uri")]
        if queue_uris:
            self._enqueue_radio_tracks_async(queue_uris)

        return {"ok": True, "seed": seed_track, "tracks": radio_tracks}

    def get_queue(self) -> dict[str, Any]:
        backend = self.active_backend()
        if backend == "spicetify":
            res = self.bridge.call("queue")
            current = res.get("current")
            queue = res.get("queue") or []
        elif backend == "webapi":
            res = self.webapi.get_queue()
            current = res.get("current")
            queue = res.get("queue") or []
        else:
            raise RuntimeError("No Spotify backend connected.")
        # Filter out occurrences the user removed from queue (auto-skipped on playback)
        with self._removed_lock:
            rem_counts = dict(self._removed_queue_uris)
        if rem_counts:
            filtered: list[dict[str, Any]] = []
            for item in queue:
                u = str(item.get("uri") or "")
                if u and rem_counts.get(u, 0) > 0:
                    rem_counts[u] -= 1
                    continue
                filtered.append(item)
            queue = filtered
        if isinstance(current, dict):
            current["coverPath"] = self.covers.resolve(current.get("coverUrl"))
        self.enrich_covers(queue)
        return {"backend": backend, "current": current, "queue": queue}

    def remove_from_queue(self, uri: str) -> dict[str, Any]:
        if not uri:
            raise RuntimeError("Missing track URI")
        backend = self.active_backend()
        if backend == "spicetify" and (self.playback_engine != "soloist" or not self.webapi.is_authenticated()):
            self.bridge.call("queue_remove", {"uri": uri})
            return {"ok": True, "backend": "spicetify"}
        with self._removed_lock:
            self._removed_queue_uris[uri] = self._removed_queue_uris.get(uri, 0) + 1
        return {"ok": True, "backend": "auto-skip"}

    def check_liked(self, uris: list[str]) -> dict[str, bool]:
        clean = [str(u).strip() for u in uris if isinstance(u, str) and str(u).strip()]
        if not clean:
            return {}
        backend = self.active_backend()
        if backend == "spicetify":
            res = self.bridge.call("liked_contains", {"uris": clean})
            raw = res.get("liked") if isinstance(res, dict) else {}
            return {str(k): bool(v) for k, v in raw.items()} if isinstance(raw, dict) else {}
        if backend == "webapi":
            return self.webapi.check_saved_tracks(clean)
        return {}

    def set_liked(self, uri: str, saved: bool) -> dict[str, Any]:
        u = SpotifyWebApiClient._normalize_track_uri(uri)
        if not u:
            raise RuntimeError("Missing track URI")
        backend = self.active_backend()
        if backend == "spicetify":
            self.bridge.call("liked_add" if saved else "liked_remove", {"uri": u})
            return {"ok": True, "uri": u, "saved": bool(saved), "backend": "spicetify"}
        if backend == "webapi":
            self.webapi.set_track_saved(u, bool(saved))
            return {"ok": True, "uri": u, "saved": bool(saved), "backend": "webapi"}
        raise RuntimeError("No Spotify backend connected.")

    def _prefer_soloist_ctl(self) -> bool:
        return self.playback_engine in ("soloist", "auto") and self.soloist.is_running()

    def _prefer_local_mpris(self) -> bool:
        if self.playback_engine == "soloist":
            return False
        if self.playback_engine == "spotify_desktop":
            return self.mpris.is_running()
        return self.mpris.is_running() and not self.soloist.is_running()

    def add_to_queue(self, uri: str) -> dict[str, Any]:
        backend = self.active_backend()
        if backend == "spicetify" and (self.playback_engine != "soloist" or not self.webapi.is_authenticated()):
            self.bridge.call("queue_add", {"uri": uri})
            return {"ok": True, "backend": "spicetify"}
        if self._prefer_soloist_ctl():
            ok, _ = self.soloist.ctl("add-to-queue", uri)
            if ok:
                return {"ok": True, "backend": "soloist"}
        if self.webapi.is_authenticated():
            dev_id = self.resolve_playback_device(allow_launch=True)
            self.webapi.add_to_queue(uri, device_id=dev_id)
            return {"ok": True, "backend": "webapi", "deviceId": dev_id}
        raise RuntimeError("No Spotify backend connected.")

    def play(
        self,
        uri: str | None = None,
        context_uri: str | None = None,
        album_uri: str | None = None,
        uris: list[str] | None = None,
        _from_radio: bool = False,
    ) -> dict[str, Any]:
        # Starting normal playback clears any leftover Smart Shuffle / Track Radio injected tracks
        if not _from_radio:
            self._purge_injected_queue()
        # If the user explicitly plays a track, make sure it is not auto-skipped
        if uri:
            with self._removed_lock:
                self._removed_queue_uris.pop(uri, None)
        backend = self.active_backend()
        if backend == "spicetify" and (self.playback_engine != "soloist" or not self.webapi.is_authenticated()):
            self.bridge.call("play", {"uri": uri or "", "contextUri": context_uri or ""})
            self.invalidate_now_playing()
            return {"ok": True, "backend": "spicetify"}

        # Fast-path local Soloist WebSocket when playing a single URI (or collection/playlist URI directly)
        if self._prefer_soloist_ctl():
            ws_logged_in, _ = self.soloist.ws.auth_info()
            if not ws_logged_in and self.soloist.needs_login_restart():
                self.ensure_soloist_active(allow_spotify_fallback=True, headless_wait_sec=8.0, network_wait_sec=5.0)
                ws_logged_in, _ = self.soloist.ws.auth_info()
            if ws_logged_in and uri and not context_uri and not uris:
                if self.soloist.ws.send_command("play", uri=uri):
                    self.invalidate_now_playing()
                    return {"ok": True, "backend": "soloist-ws"}
                ok, _ = self.soloist.ctl("play", uri)
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "backend": "soloist"}

        if self.webapi.is_authenticated():
            dev_id = self.resolve_playback_device(allow_launch=True)
            self.webapi.play(
                uri=uri,
                context_uri=context_uri,
                device_id=dev_id,
                album_uri=album_uri,
                uris=uris,
            )
            self.invalidate_now_playing()
            return {"ok": True, "backend": "webapi", "deviceId": dev_id}
        target = uri or context_uri
        if target and self.mpris.is_running() and self.mpris.open_uri(target):
            return {"ok": True, "backend": "mpris"}
        raise RuntimeError("No Spotify backend connected.")

    def player_action(self, action: str, payload: dict[str, Any]) -> dict[str, Any]:
        use_mpris = self._prefer_local_mpris()
        use_soloist = self._prefer_soloist_ctl()

        if action == "launch_spotify":
            self._launch_desktop_spotify()
            return {"ok": True}

        if action == "toggle":
            if use_mpris and self.mpris.call("PlayPause"):
                return {"ok": True, "via": "mpris"}
            if use_soloist and self.soloist.ws.is_connected():
                ws_snap = self.soloist.ws.get_snapshot()
                if ws_snap and ws_snap.get("active"):
                    cmd = "pause" if ws_snap.get("isPlaying") else "play"
                    if self.soloist.ws.send_command(cmd):
                        return {"ok": True, "via": "soloist-ws"}
            np = self.get_now_playing(force=True)
            if use_soloist:
                ok, _ = self.soloist.ctl("pause" if np.get("isPlaying") else "play")
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist"}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=(not np.get("isPlaying")))
                query = {"device_id": dev_id} if dev_id else None
                if np.get("isPlaying"):
                    self.webapi.request("PUT", "/me/player/pause", query)
                else:
                    self.webapi.request("PUT", "/me/player/play", query)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi"}

        elif action == "next":
            if use_mpris and self.mpris.call("Next"):
                return {"ok": True, "via": "mpris"}
            if use_soloist:
                if self.soloist.ws.send_command("skip_next"):
                    return {"ok": True, "via": "soloist-ws"}
                ok, _ = self.soloist.ctl("next")
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist"}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                self.webapi.request("POST", "/me/player/next", {"device_id": dev_id} if dev_id else None)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi"}

        elif action == "previous":
            if use_mpris and self.mpris.call("Previous"):
                return {"ok": True, "via": "mpris"}
            if use_soloist:
                if self.soloist.ws.send_command("skip_prev"):
                    return {"ok": True, "via": "soloist-ws"}
                ok, _ = self.soloist.ctl("prev")
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist"}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                self.webapi.request("POST", "/me/player/previous", {"device_id": dev_id} if dev_id else None)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi"}

        elif action == "seek":
            pos_ms = max(0, int(payload.get("positionMs", 0)))
            tid = payload.get("trackId")
            if use_mpris and self.mpris.seek_ms(pos_ms, tid):
                return {"ok": True, "via": "mpris"}
            if use_soloist:
                if self.soloist.ws.send_command("seek", position_ms=pos_ms):
                    # Optimistically update in-memory anchor so any immediate poll sees the new position
                    with self.soloist.ws._lock:
                        if self.soloist.ws._snapshot:
                            self.soloist.ws._snapshot["basePositionMs"] = pos_ms
                            self.soloist.ws._snapshot["positionMs"] = pos_ms
                            self.soloist.ws._snapshot_mono = time.monotonic()
                            push_snap = self.soloist.ws._project_locked()
                        else:
                            push_snap = None
                    if push_snap is not None:
                        self.events.publish("now_playing", push_snap)
                    return {"ok": True, "via": "soloist-ws"}
                ok, _ = self.soloist.ctl("seek", str(pos_ms))
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist"}
            if self.bridge.is_connected() and self.playback_engine != "soloist":
                self.bridge.call("seek", {"positionMs": pos_ms})
                return {"ok": True, "via": "spicetify"}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                q: dict[str, Any] = {"position_ms": pos_ms}
                if dev_id:
                    q["device_id"] = dev_id
                self.webapi.request("PUT", "/me/player/seek", q)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi"}

        elif action == "volume":
            vol = max(0.0, min(1.0, float(payload.get("volume", 1.0))))
            pct = int(round(vol * 100))
            if use_soloist:
                if self.soloist.ws.send_command("set_volume", volume=pct):
                    with self.soloist.ws._lock:
                        if self.soloist.ws._snapshot:
                            self.soloist.ws._snapshot["volume"] = vol
                            push_snap = self.soloist.ws._project_locked()
                        else:
                            push_snap = None
                    if push_snap is not None:
                        self.events.publish("now_playing", push_snap)
                    return {"ok": True, "via": "soloist-ws"}
                ok, _ = self.soloist.ctl("volume", str(pct))
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist"}
            if self.bridge.is_connected() and self.playback_engine != "soloist":
                self.bridge.call("volume", {"volume": vol})
                return {"ok": True, "via": "spicetify"}
            if use_mpris and self.mpris.set_prop("Volume", "d", f"{vol:.4f}"):
                return {"ok": True, "via": "mpris"}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                q = {"volume_percent": pct}
                if dev_id:
                    q["device_id"] = dev_id
                self.webapi.request("PUT", "/me/player/volume", q)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi"}

        elif action == "shuffle":
            raw_mode = str(payload.get("mode") or "").lower()
            if raw_mode in ("off", "on", "smart"):
                shuf_mode = raw_mode
            else:
                shuf_mode = "on" if bool(payload.get("enabled", False)) else "off"
            st = shuf_mode in ("on", "smart")
            smart = shuf_mode == "smart"
            self.soloist.ws.set_smart_shuffle(smart)
            if not smart:
                with self._smart_lock:
                    self._smart_tracks_counter = 0
                # Ensure regular shuffle / off never plays tracks previously injected by Smart Shuffle
                self._purge_injected_queue()

            if use_soloist:
                if self.soloist.ws.send_command("set_shuffle", enabled=st):
                    with self.soloist.ws._lock:
                        if self.soloist.ws._snapshot:
                            self.soloist.ws._snapshot["shuffle"] = st
                            self.soloist.ws._snapshot["shuffleMode"] = shuf_mode
                            push_snap = self.soloist.ws._project_locked()
                        else:
                            push_snap = None
                    if push_snap is not None:
                        self.events.publish("now_playing", push_snap)
                    if smart:
                        self._trigger_smart_shuffle_async(count=3)
                    return {"ok": True, "via": "soloist-ws", "mode": shuf_mode}
                ok, _ = self.soloist.ctl("shuffle", "on" if st else "off")
                if ok:
                    self.invalidate_now_playing()
                    if smart:
                        self._trigger_smart_shuffle_async(count=3)
                    return {"ok": True, "via": "soloist", "mode": shuf_mode}
            if self.bridge.is_connected() and self.playback_engine != "soloist":
                self.bridge.call("shuffle", {"enabled": st, "mode": shuf_mode})
                return {"ok": True, "via": "spicetify", "mode": shuf_mode}
            if use_mpris and self.mpris.set_prop("Shuffle", "b", "true" if st else "false"):
                if smart:
                    self._trigger_smart_shuffle_async(count=3)
                return {"ok": True, "via": "mpris", "mode": shuf_mode}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                q = {"state": "true" if st else "false"}
                if dev_id:
                    q["device_id"] = dev_id
                self.webapi.request("PUT", "/me/player/shuffle", q)
                self.invalidate_now_playing()
                if smart:
                    self._trigger_smart_shuffle_async(count=3)
                return {"ok": True, "via": "webapi", "mode": shuf_mode}

        elif action == "loop":
            mode = str(payload.get("mode", "None"))
            api_map = {"None": "off", "Playlist": "context", "Track": "track"}
            if use_soloist:
                ws_ok = False
                if mode == "Track":
                    ws_ok = self.soloist.ws.send_command("set_repeat_track", enabled=True)
                elif mode == "Playlist":
                    ok1 = self.soloist.ws.send_command("set_repeat_track", enabled=False)
                    ok2 = self.soloist.ws.send_command("set_repeat_context", enabled=True)
                    ws_ok = ok1 and ok2
                else:
                    ok1 = self.soloist.ws.send_command("set_repeat_track", enabled=False)
                    ok2 = self.soloist.ws.send_command("set_repeat_context", enabled=False)
                    ws_ok = ok1 and ok2
                if ws_ok:
                    with self.soloist.ws._lock:
                        if self.soloist.ws._snapshot:
                            self.soloist.ws._snapshot["loop"] = mode
                            push_snap = self.soloist.ws._project_locked()
                        else:
                            push_snap = None
                    if push_snap is not None:
                        self.events.publish("now_playing", push_snap)
                    return {"ok": True, "via": "soloist-ws", "mode": mode}
                ok, _ = self.soloist.ctl("repeat", api_map.get(mode, "off"))
                if ok:
                    self.invalidate_now_playing()
                    return {"ok": True, "via": "soloist", "mode": mode}
            if self.bridge.is_connected() and self.playback_engine != "soloist":
                self.bridge.call("repeat", {"mode": mode})
                return {"ok": True, "via": "spicetify", "mode": mode}
            if use_mpris and self.mpris.set_prop("LoopStatus", "s", mode):
                return {"ok": True, "via": "mpris", "mode": mode}
            if self.webapi.is_authenticated():
                dev_id = self.resolve_playback_device(allow_launch=False)
                q = {"state": api_map.get(mode, "off")}
                if dev_id:
                    q["device_id"] = dev_id
                self.webapi.request("PUT", "/me/player/repeat", q)
                self.invalidate_now_playing()
                return {"ok": True, "via": "webapi", "mode": mode}

        return {"ok": False, "error": f"Could not perform action '{action}'"}


def make_handler(state: SpotifyDaemonState) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: Any) -> None:
            pass

        def _send_json(self, code: int, payload: Any) -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(raw)

        def _send_html(self, code: int, title: str, message: str, ok: bool) -> None:
            accent = "#22c55e" if ok else "#ef4444"
            body = f"""<!doctype html><html><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<style>body{{font-family:system-ui,sans-serif;background:#111;color:#eee;display:flex;align-items:center;
justify-content:center;height:100vh;margin:0}}main{{background:#1b1b1f;padding:28px 36px;border-radius:16px;
border:1px solid {accent};max-width:460px;text-align:center}}h1{{margin:0 0 10px;color:{accent};font-size:20px}}
p{{margin:0;line-height:1.5;color:#ccc}}</style></head><body><main><h1>{html.escape(title)}</h1>
<p>{html.escape(message)}</p></main></body></html>""".encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)

        def _read_json_body(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0:
                return {}
            raw = self.rfile.read(min(length, 256 * 1024))
            try:
                val = json.loads(raw.decode("utf-8"))
                return val if isinstance(val, dict) else {}
            except ValueError:
                return {}

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            qs = urllib.parse.parse_qs(parsed.query)

            def q(name: str, default: str = "") -> str:
                vals = qs.get(name)
                return vals[0] if vals else default

            if path == "/ws" and self.headers.get("Upgrade", "").lower() == "websocket":
                state.bridge.accept_websocket(self.connection, self.headers)
                return

            if path == "/auth/callback":
                err = q("error")
                if err:
                    self._send_html(400, "Spotify Login Cancelled", f"Spotify returned: {err}", False)
                    return
                code = q("code")
                st = q("state")
                ok, msg = state.webapi.finish_pkce_callback(code, st)
                self._send_html(200 if ok else 400, "Noctalia Spotify Player", msg, ok)
                return

            try:
                if path == "/api/events":
                    self.send_response(200)
                    self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
                    self.send_header("Cache-Control", "no-cache")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    # Immediately send current live snapshot so subscriber is synced on connect
                    snap = state.soloist.ws.get_snapshot()
                    if snap is not None:
                        init_line = json.dumps({"event": "now_playing", "data": snap}, ensure_ascii=False)
                        self.wfile.write((init_line + "\n").encode("utf-8"))
                        self.wfile.flush()
                    sub = state.events.subscribe()
                    cond, q_lines = sub
                    try:
                        while True:
                            with cond:
                                if not q_lines:
                                    cond.wait(timeout=20.0)
                                batch = list(q_lines)
                                q_lines.clear()
                            if not batch:
                                self.wfile.write(b'{"event":"ping"}\n')
                                self.wfile.flush()
                                continue
                            for ln in batch:
                                self.wfile.write((ln + "\n").encode("utf-8"))
                            self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        pass
                    finally:
                        state.events.unsubscribe(sub)
                    return
                if path == "/api/status":
                    self._send_json(200, state.status_payload())
                elif path == "/api/now-playing":
                    self._send_json(200, state.get_now_playing(force=(q("force") == "1")))
                elif path == "/api/devices":
                    self._send_json(200, {"devices": state.webapi.list_devices() if state.webapi.is_authenticated() else []})
                elif path == "/api/playlists":
                    self._send_json(200, state.get_playlists())
                elif path == "/api/playlist":
                    pid = q("id")
                    if not pid:
                        self._send_json(400, {"error": "Missing playlist id"})
                        return
                    limit = int(q("limit", "50") or 50)
                    offset = int(q("offset", "0") or 0)
                    self._send_json(200, state.get_playlist_tracks(pid, limit=limit, offset=offset))
                elif path == "/api/liked":
                    limit = int(q("limit", "50") or 50)
                    offset = int(q("offset", "0") or 0)
                    self._send_json(200, state.get_liked(limit=limit, offset=offset))
                elif path == "/api/search":
                    query = q("q").strip()
                    if not query:
                        self._send_json(200, {"backend": state.active_backend(), "tracks": [], "artists": [], "albums": []})
                        return
                    limit = int(q("limit", "10") or 10)
                    wait_covers = int(q("wait_covers", "0") or 0)
                    rich = q("rich") == "1"
                    self._send_json(200, state.search(query, limit=limit, wait_covers=wait_covers, rich=rich))
                elif path == "/api/artist":
                    aid = q("id").strip()
                    if not aid:
                        self._send_json(400, {"error": "Missing artist id"})
                        return
                    self._send_json(200, state.get_artist(aid, q("name").strip()))
                elif path == "/api/album":
                    alid = q("id").strip()
                    if not alid:
                        self._send_json(400, {"error": "Missing album id"})
                        return
                    self._send_json(200, state.get_album(alid))
                elif path == "/api/queue":
                    self._send_json(200, state.get_queue())
                elif path == "/api/lyrics":
                    title = q("title")
                    artist = q("artist")
                    album = q("album")
                    dur = int(q("duration_ms", "0") or 0)
                    tid = q("track_id")
                    res = state.lyrics.get_lyrics(
                        title=title,
                        artist=artist,
                        album=album,
                        duration_ms=dur,
                        track_id=tid,
                        bridge=state.bridge,
                    )
                    self._send_json(200, res)
                elif path == "/api/cover":
                    url = q("url")
                    local = state.covers.resolve(url, wait=True)
                    self._send_json(200, {"path": local})
                else:
                    self._send_json(404, {"error": "Not found"})
            except Exception as exc:
                self._send_json(500, {"error": str(exc)})

        def do_POST(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            body = self._read_json_body()
            try:
                if path == "/api/config":
                    if "mode" in body and body["mode"] in ("auto", "spicetify", "webapi"):
                        state.mode = body["mode"]
                    if "clientId" in body and isinstance(body["clientId"], str):
                        state.webapi.set_client_id(body["clientId"])
                    if "playbackEngine" in body and body["playbackEngine"] in ("soloist", "spotify_desktop", "auto"):
                        state.playback_engine = body["playbackEngine"]
                    if "autoLaunchSpotify" in body:
                        state.auto_launch_spotify = bool(body["autoLaunchSpotify"])
                    state.soloist.configure(
                        device_name=body.get("soloistName") if isinstance(body.get("soloistName"), str) else None,
                        api_key=body.get("soloistApiKey") if isinstance(body.get("soloistApiKey"), str) else None,
                    )
                    if state.playback_engine == "spotify_desktop" and state.soloist.is_running():
                        state.soloist.stop()
                    else:
                        state.maybe_autostart_soloist()
                        state.ensure_soloist_active_async(initial_delay=1.5, allow_spotify_fallback=True)
                    self._send_json(200, state.status_payload())
                elif path == "/api/soloist/start":
                    info = state.soloist.start()
                    state.ensure_soloist_active_async(initial_delay=1.0, allow_spotify_fallback=True)
                    self._send_json(200, info)
                elif path == "/api/soloist/activate":
                    res = state.ensure_soloist_active(
                        allow_spotify_fallback=bool(body.get("allowSpotifyFallback", True)),
                        headless_wait_sec=float(body.get("waitSec", 8.0)),
                    )
                    self._send_json(200, res)
                elif path == "/api/soloist/stop":
                    state.soloist.stop()
                    self._send_json(200, state.soloist.info())
                elif path == "/api/covers/resolve":
                    urls = body.get("urls") if isinstance(body.get("urls"), list) else []
                    paths: dict[str, str] = {}
                    for u in urls[:200]:
                        if isinstance(u, str) and u:
                            p = state.covers.resolve(u, wait=False)
                            if p:
                                paths[u] = p
                    self._send_json(200, {"paths": paths})
                elif path == "/api/open-url":
                    target_url = str(body.get("url") or "")
                    if target_url.startswith("https://") or target_url.startswith("http://"):
                        try:
                            subprocess.Popen(
                                ["xdg-open", target_url],
                                stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL,
                            )
                        except Exception:
                            webbrowser.open(target_url)
                        self._send_json(200, {"ok": True})
                    else:
                        self._send_json(400, {"error": "Invalid URL"})
                elif path == "/api/play":
                    uris_param = body.get("uris") if isinstance(body.get("uris"), list) else None
                    self._send_json(
                        200,
                        state.play(
                            body.get("uri"),
                            body.get("contextUri"),
                            body.get("albumUri"),
                            uris=uris_param,
                        ),
                    )
                elif path == "/api/queue/add":
                    uri = str(body.get("uri") or "")
                    if not uri:
                        self._send_json(400, {"error": "Missing uri"})
                        return
                    self._send_json(200, state.add_to_queue(uri))
                elif path == "/api/queue/remove":
                    uri = str(body.get("uri") or "")
                    if not uri:
                        self._send_json(400, {"error": "Missing uri"})
                        return
                    self._send_json(200, state.remove_from_queue(uri))
                elif path == "/api/liked/contains":
                    uris = body.get("uris") if isinstance(body.get("uris"), list) else []
                    self._send_json(200, {"ok": True, "liked": state.check_liked(uris)})
                elif path == "/api/liked/toggle":
                    uri = str(body.get("uri") or "")
                    if not uri:
                        self._send_json(400, {"error": "Missing uri"})
                        return
                    saved = bool(body.get("saved", True))
                    self._send_json(200, state.set_liked(uri, saved))
                elif path == "/api/radio/track":
                    uri = str(body.get("uri") or "")
                    if not uri:
                        self._send_json(400, {"error": "Missing uri"})
                        return
                    self._send_json(
                        200,
                        state.start_track_radio(
                            uri,
                            seed_name=str(body.get("name") or ""),
                            seed_artists=str(body.get("artists") or ""),
                        ),
                    )
                elif path == "/api/player":
                    action = str(body.get("action") or "")
                    self._send_json(200, state.player_action(action, body))
                elif path == "/api/auth/start":
                    res = state.webapi.start_pkce_auth(body.get("clientId"))
                    self._send_json(200, res)
                elif path == "/api/auth/logout":
                    state.webapi.logout()
                    self._send_json(200, {"ok": True})
                elif path == "/api/shutdown":
                    self._send_json(200, {"ok": True})
                    state.soloist.stop()
                    if state.server is not None:
                        threading.Thread(target=state.server.shutdown, daemon=True).start()
                else:
                    self._send_json(404, {"error": "Not found"})
            except Exception as exc:
                self._send_json(500, {"error": str(exc)})

    return Handler


class ReusableThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> int:
    parser = argparse.ArgumentParser(description="Noctalia Spotify Player local daemon")
    parser.add_argument("--port", type=int, default=19731)
    parser.add_argument("--mode", default="auto", choices=["auto", "spicetify", "webapi"])
    parser.add_argument("--client-id", default="")
    parser.add_argument("--playback-engine", default="soloist", choices=["soloist", "spotify_desktop", "auto"])
    parser.add_argument("--soloist-name", default="Noctalia")
    parser.add_argument("--soloist-api-key", default="")
    parser.add_argument("--auto-launch-spotify", default="true")
    parser.add_argument(
        "--data-dir",
        default=str(Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "noctalia-spotify-player"),
    )
    parser.add_argument(
        "--cache-dir",
        default=str(Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "noctalia-spotify-player"),
    )
    args = parser.parse_args()

    state = SpotifyDaemonState(
        data_dir=Path(args.data_dir),
        cache_dir=Path(args.cache_dir),
        port=args.port,
        mode=args.mode,
        client_id=args.client_id,
        playback_engine=args.playback_engine,
        soloist_name=args.soloist_name,
        soloist_api_key=args.soloist_api_key,
        auto_launch_spotify=(str(args.auto_launch_spotify).lower() != "false"),
    )

    try:
        server = ReusableThreadingHTTPServer(("127.0.0.1", args.port), make_handler(state))
    except OSError as exc:
        print(f"spotify_daemon: bind 127.0.0.1:{args.port} failed: {exc}", file=sys.stderr)
        return 1

    state.server = server

    def handle_sig(_signum: int, _frame: Any) -> None:
        state.soloist.stop()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    try:
        server.serve_forever(poll_interval=0.25)
    finally:
        state.soloist.stop()
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
