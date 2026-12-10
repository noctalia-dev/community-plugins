import io
import json
import os
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

from backend.backends import select_backend
from backend.display_manager import Session, main, pinned_timeout
from backend.rollback_session import endpoint_paths, session_pinned
from backend.scroll import ScrollBackend, scroll_socket
from backend.sway import SwayBackend, sway_socket
from test_sway import output


ROOT = Path(__file__).resolve().parents[1]
SCROLL_SOCKET = "/run/user/1000/scroll-ipc.1000.1234.sock"
SWAY_SOCKET = "/run/user/1000/sway-ipc.1000.2345.sock"


class ScrollAdapterTest(unittest.TestCase):
    def test_selects_scroll_with_real_environment_aliases_but_never_i3(self):
        for env in (
            {"SCROLLSOCK": SCROLL_SOCKET, "SWAYSOCK": SCROLL_SOCKET, "XDG_CURRENT_DESKTOP": "scroll:wlroots"},
            {"SCROLLSOCK": "/tmp/custom.sock", "SWAYSOCK": SWAY_SOCKET},
            {"SWAYSOCK": SCROLL_SOCKET},
        ):
            with self.subTest(env=env), patch.dict("os.environ", env, clear=True):
                adapter = select_backend()
                self.assertIsInstance(adapter, ScrollBackend)
                self.assertEqual(adapter.socket_path, env.get("SCROLLSOCK", SCROLL_SOCKET))
                self.assertEqual(adapter.profile_file, "profiles-scroll.json")
                self.assertIsNone(sway_socket())
        for env in (
            {"I3SOCK": SCROLL_SOCKET}, {"SWAYSOCK": SWAY_SOCKET, "XDG_CURRENT_DESKTOP": "scroll"},
            {"SCROLLSOCK": "relative", "SWAYSOCK": SCROLL_SOCKET},
            {"SCROLLSOCK": SCROLL_SOCKET, "XDG_CURRENT_DESKTOP": "GNOME"},
        ):
            with self.subTest(env=env), patch.dict("os.environ", env, clear=True):
                self.assertIsNone(scroll_socket())
        with patch.dict("os.environ", {"SWAYSOCK": SWAY_SOCKET, "XDG_CURRENT_DESKTOP": "sway"}, clear=True):
            self.assertIs(type(select_backend()), SwayBackend)

    def test_cli_uses_scrollmsg_executable_and_explicit_socket(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            client = root / "scrollmsg"
            client.write_text(
                f"#!{sys.executable}\nimport json,sys\n"
                f'assert sys.argv[1:] == ["-s", "{SCROLL_SOCKET}", "-r", "-t", "get_outputs", "--"]\n'
                f"print({json.dumps([output('eDP-1', power=False), output('DP-1', active=False)])!r})\n"
            )
            client.chmod(0o700)
            env = {"PATH": directory, "SCROLLSOCK": SCROLL_SOCKET, "SWAYSOCK": SCROLL_SOCKET,
                   "XDG_RUNTIME_DIR": directory, "XDG_CURRENT_DESKTOP": "scroll"}
            result = subprocess.run([sys.executable, str(ROOT / "display_manager.py"), "view"],
                                    env=env, cwd=directory, capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            view = json.loads(result.stdout)
            self.assertEqual(view["compositor"], "scroll")
            self.assertEqual(view["profileFile"], "profiles-scroll.json")
            self.assertTrue(view["current"]["eDP-1"]["enabled"])
            self.assertFalse(view["detected"]["eDP-1"]["powered"])
            self.assertFalse(view["current"]["DP-1"]["enabled"])

    def test_subscription_uses_scrollmsg_and_reports_raw_output_events(self):
        process = MagicMock()
        process.__enter__.return_value = process
        process.stdout = iter(['{"change":"unspecified"}\n'])
        process.wait.return_value = 0
        process.poll.return_value = 0
        output_stream = io.StringIO()
        with patch("backend.sway.subprocess.Popen", return_value=process) as start, redirect_stdout(output_stream):
            ScrollBackend(SCROLL_SOCKET).events()
        self.assertEqual(start.call_args.args[0], [
            "scrollmsg", "-s", SCROLL_SOCKET, "-r", "-m", "-t", "subscribe", "--", '["output"]',
        ])
        self.assertEqual(output_stream.getvalue(), "outputs\n")

    def test_scroll_timeout_reselects_scroll_and_restores_previous_layout_and_vrr(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", {
            "SCROLLSOCK": SCROLL_SOCKET, "SWAYSOCK": SCROLL_SOCKET,
            "XDG_CURRENT_DESKTOP": "scroll", "XDG_RUNTIME_DIR": directory,
        }, clear=True):
            state = output("eDP-1")
            config = Path(directory) / "config.lua"
            config.write_text("-- do not modify\n")

            def scrollmsg(*argv):
                self.assertEqual(argv[:5], ("scrollmsg", "-s", SCROLL_SOCKET, "-r", "-t"))
                if argv[5] == "command":
                    args = argv[-1].split()
                    state["rect"]["x"] = int(args[args.index("position")+1])
                    state["adaptive_sync_status"] = "enabled" if args[-1] == "on" else "disabled"
                    return '[{"success":true}]'
                self.assertEqual(argv[5], "get_outputs")
                return json.dumps([state])

            with (patch("backend.sway.command", side_effect=scrollmsg),
                  patch("backend.display_manager.capture_endpoints",
                        side_effect=lambda adapter: {name: [1, 2, 3, 4] for name in endpoint_paths(adapter)}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.rollback_session.verify_endpoints") as adapter_check,
                  patch("backend.display_manager.command") as timer,
                  patch.object(Session, "stop_timer")):
                self.assertNotEqual(Session().path, Session(SwayBackend(SCROLL_SOCKET)).path)
                rendered = main("preview", '{"eDP-1":{"x":30,"vrr":true}}')
                self.assertTrue(rendered["current"]["eDP-1"]["vrr"])
                self.assertEqual(rendered["current"]["eDP-1"]["x"], 30)
                timer_args = timer.call_args.args
                session = Session()
                pinned = session.pending()["rollback"]
                self.assertEqual(pinned["environment"]["SCROLLSOCK"], SCROLL_SOCKET)
                self.assertEqual(timer_args[-2:], ("timeout", rendered["pending"]["id"]))
                with patch.dict("os.environ", {"SCROLLSOCK": ""}):
                    adapter_check.reset_mock()
                    pinned_timeout(session.path, rendered["pending"]["id"])
                    self.assertGreater(adapter_check.call_count, 0)
                    adapter_check.assert_called_with(pinned["endpoints"])
                    restored = main("view")
                self.assertEqual(restored["status"], "restored")
                self.assertEqual(restored["current"]["eDP-1"]["x"], 0)
                self.assertFalse(restored["current"]["eDP-1"]["vrr"])
                self.assertEqual(config.read_text(), "-- do not modify\n")


    def test_staged_scroll_probe_timeout_preserves_recovery_without_writing(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", {
            "SCROLLSOCK": SCROLL_SOCKET, "XDG_CURRENT_DESKTOP": "scroll",
            "XDG_RUNTIME_DIR": directory,
        }, clear=True):
            state = output("eDP-1")
            calls = []

            def scrollmsg(*argv):
                if argv[5] == "command":
                    self.assertTrue(session_pinned())
                    calls.append(argv[-1])
                    args = argv[-1].split()
                    state["rect"]["x"] = int(args[args.index("position") + 1])
                    return '[{"success":true}]'
                self.assertEqual(argv[5], "get_outputs")
                return json.dumps([state])

            with (patch("backend.sway.command", side_effect=scrollmsg),
                  patch("backend.display_manager.capture_endpoints",
                        return_value={SCROLL_SOCKET: [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints") as verify,
                  patch("backend.rollback_session.verify_endpoints"),
                  patch("backend.display_manager.command"),
                  patch.object(Session, "stop_timer")):
                pending = main("preview", '{"eDP-1":{"x":30}}')["pending"]
                session = Session()
                self.assertEqual(state["rect"]["x"], 30)
                verify.side_effect = TimeoutError("temporary peer probe timeout")
                pinned_timeout(session.path, pending["id"])
                self.assertEqual(len(calls), 1)
                self.assertIsNone(session.pending())
                self.assertEqual(session.recovery_record()["id"], pending["id"])
                verify.side_effect = None
                recovered = main("retry-restore", json.dumps({"id": pending["id"]}))
                self.assertEqual(recovered["status"], "restored")
                self.assertEqual(state["rect"]["x"], 0)
                self.assertEqual(len(calls), 2)
