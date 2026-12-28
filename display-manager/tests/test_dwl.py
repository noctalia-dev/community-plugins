import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.dwl import DwlBackend, DwlReader, dwl_session
from backend.state import snapshot
from backend.wlr_randr import normalize
from test_labwc import output


ROOT = Path(__file__).resolve().parents[1]


class DwlTest(unittest.TestCase):
    def test_requires_explicit_desktop_marker_and_standard_wayland_session(self):
        base = {"WAYLAND_DISPLAY": "wayland-2", "XDG_RUNTIME_DIR": "/fixture"}
        for fields in ({"XDG_CURRENT_DESKTOP": "dwl:wlroots"}, {"XDG_SESSION_DESKTOP": "dwl"},
                       {"XDG_CURRENT_DESKTOP": "DWL;wlroots", "UMBRIEL_SOCKET": "/external/socket"}):
            with self.subTest(fields=fields), patch.dict("os.environ", {**base, **fields}, clear=True):
                self.assertEqual(dwl_session(), Path("/fixture/wayland-2"))
                self.assertIs(type(select_backend()), DwlReader)
        for fields in ({}, {"XDG_CURRENT_DESKTOP": "wlroots"},
                       {"XDG_CURRENT_DESKTOP": "mango", "XDG_SESSION_DESKTOP": "dwl"},
                       {"XDG_CURRENT_DESKTOP": "dwl", "WAYLAND_SOCKET": "9"},
                       {"XDG_CURRENT_DESKTOP": "dwl", "WAYLAND_DISPLAY": "/outside/socket"}):
            with self.subTest(fields=fields), patch.dict("os.environ", {**base, **fields}, clear=True):
                self.assertIsNone(dwl_session())

    def test_stock_readonly_route_only_uses_standard_output_protocol(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "wlr-randr"
            binary.write_text(f"#!{sys.executable}\nimport sys\n"
                              f'assert sys.argv[1:] == ["--json"]\nprint({json.dumps([output("eDP-1")])!r})\n')
            binary.chmod(0o700)
            env = {"XDG_SESSION_DESKTOP": "dwl", "XDG_RUNTIME_DIR": temporary,
                   "WAYLAND_DISPLAY": "wayland-2", "PATH": temporary}
            stem = [sys.executable, str(ROOT / "display_manager.py")]
            result = subprocess.run([*stem, "view"], env=env, cwd=temporary, capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            view = json.loads(result.stdout)
            self.assertEqual(view["compositor"], "dwl")
            self.assertFalse(view["capabilities"]["edit"])
            self.assertEqual(view["current"]["eDP-1"]["mode"], "1920x1080@59.940")
            rejected = subprocess.run([*stem, "preview", '{"eDP-1":{"x":25}}'], env=env, cwd=temporary,
                                      capture_output=True, text=True, timeout=5)
            self.assertEqual(rejected.returncode, 1)
            self.assertIn("read-only", rejected.stderr)

    def test_opt_in_blocks_sleep_and_disabling_before_protocol_test(self):
        with patch.object(DwlBackend, "socket_identity", return_value=(1, 2)):
            adapter = DwlBackend(Path("/fixture/wayland-2"), "local")
            detected = normalize([output("DP-1"), output("DP-2", enabled=False)])
            state = snapshot(detected)
            target = {"DP-1": {**state["DP-1"], "x": 40}}
            with (patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch.object(adapter, "outputs", return_value=detected),
                  patch("backend.wlr_session.command") as command):
                with self.assertRaisesRegex(ValueError, "Wake or enable"):
                    adapter.apply(target, state, ["DP-1"])
                with self.assertRaisesRegex(ValueError, "enable/disable"):
                    adapter.prepare_layout({"DP-1": {"enabled": False}}, None, state, {"DP-1": {"enabled": False}})
                command.assert_not_called()

    def test_timer_uses_dwl_session_env_and_leaves_config_h_untouched(self):
        with tempfile.TemporaryDirectory() as temporary, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": temporary, "WAYLAND_DISPLAY": "wayland-2", "XDG_SESSION_DESKTOP": "dwl",
            "NOCTALIA_DWL_EDIT": "1",
        }, clear=True):
            physical = output("DP-1")
            source = Path(temporary) / "config.h"
            source.write_text("/* preserve user monitor rules */\n")

            def wlr_randr(*args):
                if args == ("wlr-randr", "--json"):
                    return json.dumps([physical])
                if "--dryrun" not in args:
                    physical["position"]["x"] = int(args[args.index("--pos")+1].split(",")[0])
                return ""

            with (patch.object(DwlBackend, "socket_identity", return_value=(1, 2)),
                  patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch("backend.wlr_session.command", side_effect=wlr_randr),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.rollback_session.verify_endpoints"),
                  patch("backend.display_manager.command") as timer, patch.object(Session, "stop_timer")):
                initial = main("view")
                self.assertEqual(initial["profileFile"], "profiles-dwl.json")
                self.assertFalse(initial["capabilities"]["outputToggle"])
                preview = main("preview", '{"DP-1":{"x":45}}')
                self.assertEqual(preview["current"]["DP-1"]["x"], 45)
                pinned = Session().pending()["rollback"]
                self.assertEqual(pinned["environment"]["XDG_SESSION_DESKTOP"], "dwl")
                self.assertEqual(pinned["environment"]["NOCTALIA_DWL_EDIT"], "1")
                self.assertEqual(timer.call_args.args[-2:], ("timeout", preview["pending"]["id"]))
                main("timeout", preview["pending"]["id"])
                restored = main("view")
                self.assertEqual(restored["status"], "restored")
                self.assertEqual(restored["current"]["DP-1"]["x"], 0)
            self.assertEqual(source.read_text(), "/* preserve user monitor rules */\n")
