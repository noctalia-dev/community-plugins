#!/usr/bin/env python3
"""Unit and integration tests for spotify_daemon.py."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import socket
import struct
import tempfile
import threading
import time
import unittest
import urllib.request
from pathlib import Path

import spotify_daemon as sd


def ws_send_client_frame(sock: socket.socket, text: str) -> None:
    payload = text.encode("utf-8")
    mask = os.urandom(4)
    header = bytearray([0x81])
    length = len(payload)
    if length < 126:
        header.append(0x80 | length)
    elif length < 65536:
        header.append(0x80 | 126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(0x80 | 127)
        header.extend(struct.pack("!Q", length))
    masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
    sock.sendall(bytes(header) + mask + masked)


def ws_recv_server_frame(sock: socket.socket) -> str:
    def recv_exact(n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = sock.recv(n - len(buf))
            if not chunk:
                raise EOFError
            buf.extend(chunk)
        return bytes(buf)

    head = recv_exact(2)
    length = head[1] & 0x7F
    if length == 126:
        length = struct.unpack("!H", recv_exact(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", recv_exact(8))[0]
    return recv_exact(length).decode("utf-8")


class DaemonTests(unittest.TestCase):
    def test_parse_lrc(self) -> None:
        raw = """
[ti:Test Song]
[00:12.50]First line
[01:05.125]Second line
[00:05.00][00:30.00]Chorus line
"""
        lines = sd.parse_lrc(raw)
        self.assertEqual(len(lines), 4)
        self.assertEqual(lines[0], {"timeMs": 5000, "text": "Chorus line"})
        self.assertEqual(lines[1], {"timeMs": 12500, "text": "First line"})
        self.assertEqual(lines[2], {"timeMs": 30000, "text": "Chorus line"})
        self.assertEqual(lines[3], {"timeMs": 65125, "text": "Second line"})

    def test_spicetify_websocket_bridge_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            data_dir = Path(tmp) / "data"
            cache_dir = Path(tmp) / "cache"
            server = sd.ReusableThreadingHTTPServer(
                ("127.0.0.1", 0),
                sd.make_handler(sd.SpotifyDaemonState(data_dir, cache_dir, 0, "auto", "")),
            )
            port = server.server_address[1]
            t = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
            t.start()

            # Connect fake Spicetify WebSocket client
            ws = socket.create_connection(("127.0.0.1", port), timeout=5)
            key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
            req = (
                f"GET /ws HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{port}\r\n"
                f"Upgrade: websocket\r\n"
                f"Connection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\n"
                f"Sec-WebSocket-Version: 13\r\n\r\n"
            )
            ws.sendall(req.encode("ascii"))
            resp = ws.recv(4096).decode("ascii")
            self.assertIn("101 Switching Protocols", resp)
            expected_accept = base64.b64encode(
                hashlib.sha1((key + sd.WS_MAGIC).encode("ascii")).digest()
            ).decode("ascii")
            self.assertIn(expected_accept, resp)

            ws_send_client_frame(ws, json.dumps({"type": "hello", "version": "1.0.0", "user": "tester"}))

            def fake_spicetify_loop() -> None:
                try:
                    while True:
                        msg = json.loads(ws_recv_server_frame(ws))
                        if msg["method"] == "playlists":
                            reply = {
                                "id": msg["id"],
                                "ok": True,
                                "result": {
                                    "playlists": [
                                        {"id": "pl1", "uri": "spotify:playlist:pl1", "name": "Synthwave", "total": 12, "coverUrl": ""}
                                    ]
                                },
                            }
                        elif msg["method"] == "queue_add":
                            reply = {"id": msg["id"], "ok": True, "result": {"ok": True}}
                        else:
                            reply = {"id": msg["id"], "ok": False, "error": "unsupported"}
                        ws_send_client_frame(ws, json.dumps(reply))
                except Exception:
                    pass

            wt = threading.Thread(target=fake_spicetify_loop, daemon=True)
            wt.start()
            time.sleep(0.1)

            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/status", timeout=5) as r:
                    st = json.loads(r.read().decode("utf-8"))
                self.assertEqual(st["activeBackend"], "spicetify")
                self.assertTrue(st["spicetify"]["connected"])
                self.assertEqual(st["spicetify"]["client"]["user"], "tester")

                with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/playlists", timeout=5) as r:
                    pl = json.loads(r.read().decode("utf-8"))
                self.assertEqual(pl["backend"], "spicetify")
                self.assertEqual(pl["playlists"][0]["name"], "Synthwave")

                add_req = urllib.request.Request(
                    f"http://127.0.0.1:{port}/api/queue/add",
                    data=json.dumps({"uri": "spotify:track:123"}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(add_req, timeout=5) as r:
                    added = json.loads(r.read().decode("utf-8"))
                self.assertTrue(added["ok"])
            finally:
                ws.close()
                server.shutdown()
                server.server_close()

    def test_device_matching_and_smart_wait(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = sd.SpotifyDaemonState(
                Path(tmp) / "data",
                Path(tmp) / "cache",
                0,
                "webapi",
                "",
                playback_engine="soloist",
                soloist_name="Noctalia",
            )
            devices = [
                {"id": "dev-desk", "name": "arch-pc", "type": "Computer", "is_active": True},
                {"id": "dev-sol", "name": "Noctalia", "type": "Speaker", "is_active": False},
            ]
            self.assertEqual(st._find_matching_device(devices, "soloist")["id"], "dev-sol")
            self.assertEqual(st._find_matching_device(devices, "spotify_desktop")["id"], "dev-desk")
            self.assertEqual(st._find_matching_device(devices, "auto")["id"], "dev-desk")
            inactive = [dict(d, is_active=False) for d in devices]
            self.assertEqual(st._find_matching_device(inactive, "auto")["id"], "dev-sol")

            # Smart wait resolves once device appears on 2nd poll
            calls = {"n": 0}
            def fake_list_devices():
                calls["n"] += 1
                return [] if calls["n"] < 2 else [{"id": "dev-desk", "name": "arch-pc", "type": "Computer"}]
            st.webapi.list_devices = fake_list_devices  # type: ignore[method-assign]
            found = st._wait_for_device("spotify_desktop", timeout_sec=3.0)
            self.assertEqual(found, "dev-desk")
            self.assertGreaterEqual(calls["n"], 2)

    def test_soloist_seek_does_not_drop_to_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            covers = sd.CoverCache(Path(tmp))
            events = sd.EventBroadcaster()
            sub = events.subscribe()
            ws = sd.SoloistWsClient("127.0.0.1", 19732, covers, events)
            ws._connected = True
            now_ms = int(time.time() * 1000)
            # Initial playing state at 30s
            ws._handle_frame(json.dumps({
                "type": "playback_state",
                "status": "playing",
                "item": {
                    "uri": "spotify:track:abc",
                    "decorations": {
                        "identity": {"name": "Song"},
                        "playback": {"duration_ms": 200000},
                    },
                },
                "position": {"position_ms": 30000, "timestamp_ms": now_ms, "speed": 1},
                "volume": 70,
                "is_active": True,
                "options": {"shuffle": False, "repeat": "off"},
            }))
            # Exact Soloist seek sequence: playback_changed(buffering) -> playback_state(buffering)
            # -> position_sync(60000, speed=0) -> playback_changed(playing) -> position_sync(60002, speed=1)
            ws._handle_frame(json.dumps({"type": "playback_changed", "status": "buffering"}))
            ws._handle_frame(json.dumps({
                "type": "playback_state",
                "status": "buffering",
                "item": {"uri": "spotify:track:abc", "decorations": {"identity": {"name": "Song"}, "playback": {"duration_ms": 200000}}},
                "position": {"position_ms": 0, "timestamp_ms": now_ms, "speed": 0},
                "volume": 70,
                "is_active": True,
                "options": {"shuffle": False, "repeat": "off"},
            }))
            ws._handle_frame(json.dumps({"type": "position_sync", "position": {"position_ms": 60000, "timestamp_ms": now_ms, "speed": 0}}))
            ws._handle_frame(json.dumps({"type": "playback_changed", "status": "playing"}))
            ws._handle_frame(json.dumps({"type": "position_sync", "position": {"position_ms": 60002, "timestamp_ms": now_ms, "speed": 1}}))

            snap = ws.get_snapshot()
            self.assertIsNotNone(snap)
            assert snap is not None
            self.assertTrue(snap["active"])
            self.assertTrue(snap["isPlaying"])
            self.assertGreaterEqual(snap["positionMs"], 59900)
            # Ensure NO published event during seek ever emitted active=False or position=0
            for raw_ev in sub[1]:
                ev = json.loads(raw_ev)["data"]
                self.assertTrue(ev["active"])
                self.assertGreaterEqual(ev["positionMs"], 29900)

    def test_queue_remove_auto_skips_removed_track(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = sd.SpotifyDaemonState(
                Path(tmp) / "data",
                Path(tmp) / "cache",
                0,
                "webapi",
                "",
                playback_engine="soloist",
            )
            st.remove_from_queue("spotify:track:bad1")
            self.assertTrue(st._should_auto_skip_removed("spotify:track:bad1", "buffering"))
            # Second time should NOT skip because the single removal was consumed
            self.assertFalse(st._should_auto_skip_removed("spotify:track:bad1", "playing"))

    def test_liked_check_and_toggle_webapi(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            client = sd.SpotifyWebApiClient(Path(tmp) / "data", 19731)
            calls: list[tuple[str, str, dict | None]] = []

            def fake_request(method: str, path: str, query=None, json_body=None):
                calls.append((method, path, query))
                if method == "GET" and path == "/me/library/contains":
                    return [True, False]
                return {}

            client.request = fake_request  # type: ignore[method-assign]
            res = client.check_saved_tracks(["abc123", "spotify:track:def456"])
            self.assertEqual(res, {"spotify:track:abc123": True, "spotify:track:def456": False})
            client.set_track_saved("abc123", True)
            client.set_track_saved("spotify:track:abc123", False)
            self.assertEqual(calls[0], ("GET", "/me/library/contains", {"uris": "spotify:track:abc123,spotify:track:def456"}))
            self.assertEqual(calls[1], ("PUT", "/me/library", {"uris": "spotify:track:abc123"}))
            self.assertEqual(calls[2], ("DELETE", "/me/library", {"uris": "spotify:track:abc123"}))

    def test_soloist_options_changed_and_volume_sync(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            covers = sd.CoverCache(Path(tmp))
            events = sd.EventBroadcaster()
            ws = sd.SoloistWsClient("127.0.0.1", 19732, covers, events)
            ws._connected = True
            ws._handle_frame(json.dumps({
                "type": "playback_state",
                "status": "paused",
                "item": {
                    "uri": "spotify:track:abc",
                    "decorations": {
                        "identity": {"name": "Song"},
                        "playback": {"duration_ms": 180000},
                    },
                },
                "position": {"position_ms": 10000, "speed": 0},
                "volume": 50,
                "is_active": True,
                "options": {"shuffle": False, "repeat": "off", "modes": {"context_enhancement": "NONE"}},
            }))
            snap = ws.get_snapshot()
            assert snap is not None
            self.assertEqual(snap["volume"], 0.5)
            self.assertEqual(snap["shuffleMode"], "off")
            self.assertEqual(snap["loop"], "None")

            # Regular shuffle + repeat track via options_changed
            ws._handle_frame(json.dumps({
                "type": "options_changed",
                "options": {"shuffle": True, "repeat": "track", "modes": {"context_enhancement": "NONE"}},
            }))
            snap = ws.get_snapshot()
            assert snap is not None
            self.assertTrue(snap["shuffle"])
            self.assertEqual(snap["shuffleMode"], "on")
            self.assertEqual(snap["loop"], "Track")

            # Smart shuffle active stays "smart" across options_changed while shuffle=True
            ws.set_smart_shuffle(True)
            ws._handle_frame(json.dumps({
                "type": "options_changed",
                "options": {"shuffle": True, "repeat": "context", "modes": {"context_enhancement": "NONE"}},
            }))
            snap = ws.get_snapshot()
            assert snap is not None
            self.assertEqual(snap["shuffleMode"], "smart")
            self.assertEqual(snap["loop"], "Playlist")

            # External shuffle off clears smart shuffle
            ws._handle_frame(json.dumps({
                "type": "options_changed",
                "options": {"shuffle": False, "repeat": "off", "modes": {"context_enhancement": "NONE"}},
            }))
            snap = ws.get_snapshot()
            assert snap is not None
            self.assertFalse(snap["shuffle"])
            self.assertEqual(snap["shuffleMode"], "off")
            self.assertFalse(ws.is_smart_shuffle())

            # PipeWire volume_changed immediately updates snapshot volume
            ws._handle_frame(json.dumps({"type": "volume_changed", "volume": 72}))
            snap = ws.get_snapshot()
            assert snap is not None
            self.assertAlmostEqual(snap["volume"], 0.72, places=2)

    def test_track_radio_generation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = sd.SpotifyDaemonState(
                Path(tmp) / "data",
                Path(tmp) / "cache",
                0,
                "webapi",
                "",
                playback_engine="soloist",
            )
            st.webapi.is_authenticated = lambda: True  # type: ignore[method-assign]
            played: list[str] = []
            queued: list[str] = []
            st.play = lambda uri=None, context_uri=None, album_uri=None, **kw: (played.append(str(uri)), {"ok": True})[1]  # type: ignore[method-assign]
            st._enqueue_radio_tracks_async = lambda uris: queued.extend(uris)  # type: ignore[method-assign]

            def fake_req(method: str, path: str, query=None, json_body=None):
                if path == "/tracks/seed1":
                    return {
                        "id": "seed1",
                        "uri": "spotify:track:seed1",
                        "name": "Seed Song",
                        "artists": [{"id": "art1", "name": "Band A"}],
                        "album": {"id": "alb1", "uri": "spotify:album:alb1", "name": "Album 1", "images": []},
                        "duration_ms": 200000,
                    }
                if path == "/artists/art1/albums":
                    return {"items": []}
                if path == "/me/top/tracks":
                    return {
                        "items": [
                            {
                                "id": "top1",
                                "uri": "spotify:track:top1",
                                "name": "Top Song",
                                "artists": [{"name": "Band B"}],
                                "album": {"name": "Album B", "images": []},
                                "duration_ms": 180000,
                            }
                        ]
                    }
                return {}

            st.webapi.request = fake_req  # type: ignore[method-assign]
            st.webapi.search = lambda q, limit=10, rich=False: {  # type: ignore[method-assign]
                "tracks": [
                    {"id": "seed1", "uri": "spotify:track:seed1", "name": "Seed Song", "artists": "Band A", "album": "Album 1", "durationMs": 200000, "coverUrl": ""},
                    {"id": "rel1", "uri": "spotify:track:rel1", "name": "Related Song", "artists": "Band A", "album": "Album 2", "durationMs": 210000, "coverUrl": ""},
                ]
            }
            res = st.start_track_radio("spotify:track:seed1")
            self.assertTrue(res["ok"])
            self.assertEqual(played, ["spotify:track:seed1"])
            uris = [t["uri"] for t in res["tracks"]]
            self.assertEqual(uris[0], "spotify:track:seed1")
            self.assertIn("spotify:track:rel1", uris)
            self.assertIn("spotify:track:top1", uris)
            self.assertEqual(len(uris), len(set(uris)))
            self.assertEqual(set(queued), {"spotify:track:rel1", "spotify:track:top1"})

    def test_regular_shuffle_purges_smart_injected_and_liked_uses_uris(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = sd.SpotifyDaemonState(
                Path(tmp) / "data",
                Path(tmp) / "cache",
                0,
                "webapi",
                "",
                playback_engine="soloist",
            )
            # Simulate tracks injected by Smart Shuffle
            with st._smart_lock:
                st._smart_injected_uris.extend(["spotify:track:smart1", "spotify:track:smart2"])
            st._purge_injected_queue()
            self.assertTrue(st._should_auto_skip_removed("spotify:track:smart1", "buffering"))
            self.assertTrue(st._should_auto_skip_removed("spotify:track:smart2", "buffering"))

            # Verify Web API play() uses liked uris list instead of rejecting :collection context_uri
            sent_bodies: list[dict] = []
            st.webapi.request = lambda m, p, q=None, b=None: (sent_bodies.append(b or {}), {})[1]  # type: ignore[method-assign]
            st.webapi.play(
                uri="spotify:track:liked2",
                context_uri="spotify:user:u1:collection",
                uris=["spotify:track:liked1", "spotify:track:liked2", "spotify:track:liked3"],
            )
            self.assertEqual(
                sent_bodies[0],
                {
                    "uris": ["spotify:track:liked1", "spotify:track:liked2", "spotify:track:liked3"],
                    "offset": {"uri": "spotify:track:liked2"},
                },
            )

    def test_ensure_soloist_active_headless_and_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = sd.SpotifyDaemonState(
                Path(tmp) / "data",
                Path(tmp) / "cache",
                0,
                "webapi",
                "",
                playback_engine="soloist",
                soloist_name="Noctalia",
            )
            st.webapi.is_authenticated = lambda: True  # type: ignore[method-assign]
            st.soloist.is_installed = lambda: True  # type: ignore[method-assign]
            st.soloist.has_api_key = lambda: True  # type: ignore[method-assign]
            st.soloist.is_running = lambda: True  # type: ignore[method-assign]
            st.soloist.ctl = lambda *a, **kw: (True, "")  # type: ignore[method-assign]

            # Case 1: Boot before VPN/network -> Soloist had login_failed, restarts automatically once network is up,
            # then activates headlessly without launching Spotify desktop!
            launched = {"n": 0}
            closed = {"n": 0}
            restarts = {"n": 0}
            transfers: list[tuple[str, bool]] = []
            state_box = {"active": False, "logged_in": False}
            st.soloist._login_failed = True
            st.soloist.ws._logged_in = False

            def fake_restart():
                restarts["n"] += 1
                st.soloist._login_failed = False
                st.soloist.ws._logged_in = True
                state_box["logged_in"] = True
                return {}

            st.soloist.restart = fake_restart  # type: ignore[method-assign]
            st._launch_desktop_spotify = lambda: (launched.__setitem__("n", launched["n"] + 1), True)[1]  # type: ignore[method-assign]
            st.mpris.is_running = lambda: False  # type: ignore[method-assign]
            st.mpris.quit = lambda: (closed.__setitem__("n", closed["n"] + 1), True)[1]  # type: ignore[method-assign]
            st.webapi.list_devices_checked = lambda: (  # type: ignore[method-assign]
                True,
                [{"id": "dev-noc", "name": "Noctalia", "type": "Speaker", "is_active": state_box["active"]}]
                if state_box["logged_in"]
                else [],
            )

            def fake_transfer(dev_id: str, play: bool = False) -> None:
                transfers.append((dev_id, play))
                state_box["active"] = True

            st.webapi.transfer_playback = fake_transfer  # type: ignore[method-assign]
            res1 = st.ensure_soloist_active(allow_spotify_fallback=True, headless_wait_sec=2.0, network_wait_sec=2.0)
            self.assertTrue(res1["ok"])
            self.assertEqual(res1["method"], "headless")
            self.assertEqual(restarts["n"], 1)
            self.assertEqual(transfers, [("dev-noc", False)])
            self.assertEqual(launched["n"], 0)
            self.assertEqual(closed["n"], 0)

            # Case 2: Device missing headlessly even when logged in -> launches Spotify desktop, activates Noctalia, closes Spotify
            state_box["active"] = False
            device_visible = {"v": False}

            def fake_launch() -> bool:
                launched["n"] += 1
                device_visible["v"] = True
                return True

            st._launch_desktop_spotify = fake_launch  # type: ignore[method-assign]
            st.webapi.list_devices_checked = lambda: (  # type: ignore[method-assign]
                True,
                [{"id": "dev-noc", "name": "Noctalia", "type": "Speaker", "is_active": state_box["active"]}]
                if device_visible["v"]
                else [],
            )
            res2 = st.ensure_soloist_active(allow_spotify_fallback=True, headless_wait_sec=1.5, network_wait_sec=2.0)
            self.assertTrue(res2["ok"])
            self.assertEqual(res2["method"], "spotify_fallback")
            self.assertTrue(res2["closedSpotify"])
            self.assertEqual(launched["n"], 1)
            self.assertEqual(closed["n"], 1)

            # Case 3: Verify real MprisController.quit() has no AttributeError
            mc = sd.MprisController()
            mc.is_running = lambda: False  # type: ignore[method-assign]
            self.assertTrue(mc.quit())


if __name__ == "__main__":
    unittest.main()
