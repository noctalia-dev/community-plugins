import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import MagicMock, patch
from contextlib import redirect_stdout

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.state import snapshot
from backend.sway import SwayBackend, normalize, output_command, sway_socket


MODE = {"width": 1920, "height": 1080, "refresh": 59940}
SOCKET = "/run/user/1000/sway-ipc.1000.1234.sock"


def output(name, active=True, power=None, x=0):
    power = active if power is None else power
    return {"name": name, "make": "Example", "model": "Panel", "serial": name,
            "active": active, "power": power, "rect": {"width": 1920, "height": 1080, "x": x, "y": 0},
            "scale": 1, "transform": "normal", "current_mode": MODE if active else None, "modes": [MODE],
            "features": {"adaptive_sync": True}, "adaptive_sync_status": "disabled"}


class SwayAdapterTest(unittest.TestCase):
    def test_detection_does_not_claim_scroll_or_unrelated_i3_socket(self):
        with patch.dict("os.environ", {"SWAYSOCK": SOCKET}, clear=True):
            self.assertIsInstance(select_backend(), SwayBackend)
        for values in ({"SWAYSOCK": SOCKET, "XDG_CURRENT_DESKTOP": "scroll"},
                       {"SWAYSOCK": SOCKET, "SCROLLSOCK": "/run/scroll.sock"},
                       {"SWAYSOCK": SOCKET, "XDG_CURRENT_DESKTOP": "GNOME"},
                       {"I3SOCK": SOCKET}, {"SWAYSOCK": "/tmp/unknown.sock"}):
            with self.subTest(values=values), patch.dict("os.environ", values, clear=True):
                self.assertIsNone(sway_socket())

    def test_disabled_dpms_custom_and_non_desktop_are_distinguished(self):
        fixtures = [
            output("eDP-1", power=False),
            output("DP-1", active=False),
            {**output("DP-2"), "current_mode": {**MODE, "refresh": 60000}},
            {**output("DP-3"), "non_desktop": True},
        ]
        normalized = normalize(fixtures)
        current = snapshot(normalized)
        self.assertFalse(normalized["eDP-1"]["powered"])
        self.assertTrue(current["eDP-1"]["enabled"])
        self.assertEqual(current["eDP-1"]["mode"], "1920x1080@59.940")
        self.assertTrue(normalized["eDP-1"]["vrr_supported"])
        self.assertFalse(current["DP-1"]["enabled"])
        self.assertTrue(normalized["DP-2"]["is_custom_mode"])
        self.assertNotIn("DP-3", normalized)

    def test_literal_outputs_and_exact_settings(self):
        state = {"enabled": True, "mode": "1920x1080@59.940", "scale": 1.25,
                 "transform": "90", "x": -1200, "y": 10, "vrr": True}
        self.assertEqual(output_command("DP-1", state),
                         "output DP-1 enable mode 1920x1080@59.940Hz scale 1.25 transform 90 position -1200 10 adaptive_sync on")
        for key in ("*", "DP-1; output eDP-1", "DP-1,focus", "DP-1\n"):
            with self.assertRaises(ValueError):
                output_command(key, {"enabled": False})

    def test_subscription_uses_selected_socket_and_emits_output_signal(self):
        adapter = SwayBackend(SOCKET)
        process = MagicMock()
        process.__enter__.return_value = process
        process.stdout = iter(['{"change":"unspecified"}\n', '{"change":"unspecified"}\n'])
        process.wait.return_value = 0
        process.poll.return_value = 0
        output_stream = io.StringIO()
        with patch("backend.sway.subprocess.Popen", return_value=process) as spawn, redirect_stdout(output_stream):
            adapter.events()
        self.assertIn(SOCKET, spawn.call_args.args[0])
        self.assertEqual(output_stream.getvalue().splitlines(), ["outputs", "outputs"])

    def test_failed_replacement_never_disables_existing_screen(self):
        backend = SwayBackend(SOCKET)
        hardware = normalize([output("eDP-1"), output("DP-1", active=False)])
        current = snapshot(hardware)
        wanted = {"eDP-1": {"enabled": False}, "DP-1": {**current["eDP-1"], "vrr": False}}
        with patch.object(backend, "outputs", return_value=hardware), patch.object(
            backend, "ipc", return_value=[{"success": True}]
        ) as ipc:
            with self.assertRaisesRegex(ValueError, "verify an active display"):
                backend.apply(wanted, current, list(wanted))
            ipc.assert_called_once()
            self.assertNotIn("disable", ipc.call_args.args[1])

    def test_same_connector_replacement_is_not_reconfigured(self):
        backend = SwayBackend(SOCKET)
        before = normalize([output("eDP-1")])
        after = normalize([{**output("eDP-1"), "serial": "replacement"}])
        current = snapshot(before)
        wanted = {"eDP-1": {**current["eDP-1"], "x": 40}}
        backend.stage_config(wanted, {}, before)
        with patch.object(backend, "outputs", return_value=after), patch.object(backend, "ipc") as ipc:
            with self.assertRaisesRegex(ValueError, "hardware changed"):
                backend.apply(wanted, current, ["eDP-1"])
            ipc.assert_not_called()

    def test_swap_timeout_and_session_keep_do_not_write_config(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {"XDG_RUNTIME_DIR": runtime}, clear=True):
            user_file = Path(runtime) / "sway.conf"
            user_file.write_text("# existing user config\n")
            backend = SwayBackend(SOCKET)
            live = {"eDP-1": output("eDP-1"), "DP-1": output("DP-1", active=False)}
            operations = []

            def ipc(operation, *args):
                if operation == "get_outputs":
                    return list(live.values())
                self.assertEqual(operation, "command")
                for item in args[0].split("; "):
                    _, name, operation, *tokens = item.split()
                    operations.append((name, operation))
                    x = int(tokens[tokens.index("position")+1]) if "position" in tokens else 0
                    live[name] = output(name, active=operation == "enable", x=x)
                return [{"success": True} for _ in args[0].split("; ")]

            with (patch("backend.display_manager.select_backend", return_value=backend),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.display_manager.command") as timer, patch.object(backend, "ipc", side_effect=ipc),
                  patch.object(Session, "stop_timer")):
                self.assertFalse(main("view")["capabilities"]["persist"])
                request = json.dumps({"eDP-1": {"enabled": False}, "DP-1": {"enabled": True, "x": 0, "y": 0}})
                preview = main("preview", request)
                self.assertEqual(operations, [("DP-1", "enable"), ("eDP-1", "disable")])
                self.assertEqual(timer.call_args.args[-2:], ("timeout", preview["pending"]["id"]))
                self.assertEqual(user_file.read_text(), "# existing user config\n")
                main("timeout", preview["pending"]["id"])
                self.assertEqual(operations[-2:], [("eDP-1", "enable"), ("DP-1", "disable")])
                self.assertEqual(main("view")["status"], "restored")
                preview = main("preview", request)
                keep = main("keep", json.dumps({"id": preview["pending"]["id"]}))
                self.assertTrue(keep["current"]["DP-1"]["enabled"])
                self.assertEqual(keep["status"], "saved")
                self.assertEqual(user_file.read_text(), "# existing user config\n")
                with self.assertRaisesRegex(ValueError, "Keep at least one"):
                    main("preview", '{"DP-1":{"enabled":false}}')
