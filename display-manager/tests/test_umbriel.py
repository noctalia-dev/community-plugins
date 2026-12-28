from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from backend.backends import select_backend
from backend.state import snapshot
from backend.umbriel import UmbrielBackend, normalize, read_reply, session_socket


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = {
    "name": "DP-1", "make": "Example", "model": "Panel", "serial": "123",
    "enabled": True, "powered": False,
    "position": {"x": -1200, "y": 10}, "logical_size": {"width": 1200, "height": 1920},
    "transform": "90", "scale": 1.25, "adaptive_sync": False,
    "modes": [{"width": 1920, "height": 1200, "refresh_mhz": 59940,
               "preferred": True, "current": True}],
}


class UmbrielTest(unittest.TestCase):
    def test_disabled_asleep_and_unreported_modes_are_distinct(self):
        normalized = normalize([
            OUTPUT, {**OUTPUT, "name": "DP-2", "enabled": False, "adaptive_sync": None},
            {**OUTPUT, "name": "DP-3", "powered": True, "modes": []},
        ])
        self.assertTrue(normalized["DP-1"]["enabled"])
        self.assertFalse(normalized["DP-1"]["powered"])
        self.assertEqual(normalized["DP-1"]["current_mode"], 0)
        self.assertTrue(normalized["DP-1"]["vrr_supported"])
        self.assertFalse(normalized["DP-1"]["vrr_enabled"])
        self.assertFalse(normalized["DP-2"]["enabled"])
        self.assertFalse(normalized["DP-2"]["vrr_supported"])
        self.assertIsNone(normalized["DP-2"]["logical"])
        self.assertIsNone(normalized["DP-2"]["current_mode"])
        self.assertTrue(normalized["DP-3"]["enabled"])
        self.assertIsNone(normalized["DP-3"]["current_mode"])
        self.assertEqual(snapshot(normalized)["DP-1"]["mode"], "1920x1200@59.940")
        self.assertEqual(snapshot(normalized)["DP-1"]["transform"], "90")

    def test_bad_or_ambiguous_payload_fails_instead_of_returning_empty(self):
        for invalid in (None, [OUTPUT, OUTPUT], [{**OUTPUT, "scale": 0}], [{**OUTPUT, "modes": [{"width": True}]}]):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                normalize(invalid)
        with self.assertRaisesRegex(ValueError, "framing"):
            read_reply(io.BytesIO(b'{"ok":[]}'))
        with self.assertRaisesRegex(ValueError, "denied"):
            read_reply(io.BytesIO(b'{"err":"denied"}\n'))

    def test_detection_uses_only_explicit_socket_or_session_socket(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict(
            "os.environ", {"WAYLAND_DISPLAY": "wayland-3", "XDG_RUNTIME_DIR": runtime}, clear=True
        ):
            candidate = Path(runtime) / "umbriel-wayland-3.sock"
            candidate.touch()
            self.assertIsNone(session_socket())
            with patch("backend.umbriel.Path.stat", return_value=SimpleNamespace(st_mode=0o140000)):
                self.assertEqual(session_socket(), str(candidate))
                self.assertIsInstance(select_backend(), UmbrielBackend)
            with patch.dict("os.environ", {"UMBRIEL_SOCKET": "relative"}):
                with self.assertRaisesRegex(ValueError, "absolute"):
                    select_backend()

    def test_mocked_wire_contract_and_event_noise(self):
        def reply(data):
            return json.dumps(data).encode() + b"\n"

        stream = io.BytesIO(reply({"ok": [OUTPUT]}))
        connection = MagicMock()
        connection.__enter__.return_value = connection
        connection.makefile.return_value = stream
        adapter = UmbrielBackend("/fixture/socket")
        with patch("backend.umbriel.socket.socket", return_value=connection):
            self.assertEqual(adapter.outputs()["DP-1"]["current_mode"], 0)
        connection.connect.assert_called_once_with("/fixture/socket")
        self.assertEqual(json.loads(connection.sendall.call_args.args[0]), {"cmd": "outputs"})
        stream = io.BytesIO(b"".join(reply(event) for event in (
            {"event": "outputs", "data": [OUTPUT]},
            {"event": "outputs", "data": [{**OUTPUT, "focused": True}]},
            {"event": "outputs", "data": []},
        )))
        connection.makefile.return_value = stream
        output = io.StringIO()
        with patch("backend.umbriel.socket.socket", return_value=connection), redirect_stdout(output):
            adapter.events()
        self.assertEqual(output.getvalue().splitlines(), ["outputs", "outputs"])
        self.assertEqual(json.loads(connection.sendall.call_args.args[0]),
                         {"cmd": "subscribe", "events": ["outputs"]})

    def test_cli_rejects_write_actions_without_connecting_or_creating_state(self):
        with tempfile.TemporaryDirectory() as runtime:
            env = {**os.environ, "UMBRIEL_SOCKET": str(Path(runtime) / "unused.sock"),
                   "XDG_RUNTIME_DIR": runtime}
            for action in ("preview", "preview-profile", "keep", "restore", "timeout", "mirror-start", "mirror-stop"):
                result = subprocess.run([sys.executable, str(ROOT / "display_manager.py"), action],
                                        env=env, cwd=runtime, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 1)
                self.assertIn("read-only", result.stderr)
            self.assertEqual(list(Path(runtime).iterdir()), [])

    def test_cli_reads_inventory_and_filters_event_noise_over_unix_socket(self):
        try:
            server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        except PermissionError:
            self.skipTest("local Unix sockets are blocked in this environment")
        with tempfile.TemporaryDirectory() as runtime, server:
            filename = Path(runtime) / "fixture.sock"
            server.bind(str(filename))
            server.listen()
            server.settimeout(5)
            env = {**os.environ, "UMBRIEL_SOCKET": str(filename), "XDG_RUNTIME_DIR": runtime}

            def run(action, expected, replies):
                args = [sys.executable, str(ROOT / "display_manager.py"), action]
                with subprocess.Popen(args, env=env, cwd=runtime, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, text=True) as child:
                    try:
                        with server.accept()[0] as peer, peer.makefile("rb") as stream:
                            peer.settimeout(5)
                            self.assertEqual(json.loads(stream.readline()), expected)
                            peer.sendall(b"".join(json.dumps(reply).encode() + b"\n" for reply in replies))
                        stdout, stderr = child.communicate(timeout=5)
                        self.assertEqual(child.returncode, 0, stderr)
                        return stdout
                    finally:
                        if child.poll() is None:
                            child.kill()

            view = json.loads(run("view", {"cmd": "outputs"}, [{"ok": [OUTPUT]}]))
            self.assertEqual(view["capabilities"], {
                "edit": False, "mirrorMode": "none", "persist": False, "outputToggle": False,
                "panelRecovery": False, "vrrMode": "none", "vrrEdit": False, "vrrPolicies": [],
            })
            self.assertIsNone(view["pending"])
            self.assertIsNone(view["profileFile"])
            initial = {"event": "outputs", "data": [OUTPUT]}
            unrelated = {"event": "outputs", "data": [{**OUTPUT, "focused": True}]}
            disconnected = {"event": "outputs", "data": []}
            self.assertEqual(run("events", {"cmd": "subscribe", "events": ["outputs"]},
                                 [initial, unrelated, disconnected]).splitlines(), ["outputs", "outputs"])
