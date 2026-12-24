from contextlib import contextmanager
from pathlib import Path
import json
import os
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from backend.display_manager import Session
from backend.interface import DisplayBackend
from backend.hyprland import ipc as hypr_ipc
from backend.process import PreviewDeadlineExpired, check_deadline, command, preview_deadline
from backend.umbriel import UmbrielBackend
from test_display_manager import detected


class PreviewDeadlineTest(unittest.TestCase):
    def setUp(self):
        self.now = 100.0
        clock = patch("backend.process.time.monotonic", side_effect=lambda: self.now)
        clock.start()
        self.addCleanup(clock.stop)

    def test_commands_share_budget_and_restore_gets_normal_timeout(self):
        def run(args, **kwargs):
            self.now += 4
            return subprocess.CompletedProcess(args, 0, stdout="done")
        with patch("backend.process.subprocess.run", side_effect=run) as run_mock:
            with self.assertRaises(PreviewDeadlineExpired), preview_deadline(109):
                command("first")
                command("second")
                command("small-budget")
            self.assertIsNone(check_deadline())
            command("restore")
        self.assertEqual([c.kwargs["timeout"] for c in run_mock.call_args_list], [5, 5, 1, 5])

    def test_expiry_does_not_start_another_command(self):
        with (patch("backend.process.subprocess.run") as run,
              self.assertRaises(PreviewDeadlineExpired), preview_deadline(100)):
            command("must-not-run")
        run.assert_not_called()

    @contextmanager
    def slow_ipc(self, target):
        """Provide one byte per reply; no individual reply read takes very long."""
        connection = Mock()
        def recv(_):
            self.now += .4
            return b"x"
        connection.recv.side_effect = recv
        with patch(target) as factory:
            factory.return_value.__enter__.return_value = connection
            yield connection

    def test_hyprland_stream_cannot_extend_preview_with_partial_reads(self):
        with self.slow_ipc("backend.hyprland.socket.socket") as connection:
            with self.assertRaises(PreviewDeadlineExpired), preview_deadline(101):
                hypr_ipc(Path("/fixture/hyprland.sock"), "/eval command")
        connection.sendall.assert_called_once_with(b"/eval command")
        self.assertEqual(connection.recv.call_count, 3)
        self.assertLess(connection.settimeout.call_args.args[0], .25)

    def test_umbriel_line_cannot_extend_preview_with_partial_reads(self):
        with self.slow_ipc("backend.umbriel.socket.socket") as connection:
            with self.assertRaises(PreviewDeadlineExpired), preview_deadline(101):
                UmbrielBackend("/fixture/umbriel.sock").ipc("set-config", timeout=5)
        self.assertEqual(connection.recv.call_count, 3)
        self.assertIsNone(check_deadline())

    def test_display_session_stops_apply_and_restores_outside_deadline(self):
        adapter = Mock(spec=DisplayBackend, id="example", session_key="/fixture/socket",
                       can_edit=True, mirror_mode="none", timer_env=())
        adapter.outputs.return_value = {"DP-1": detected("DP-1")}
        adapter.duplication.return_value = None
        adapter.changed.return_value = ["DP-1"]
        adapter.stage_config.return_value = [], {}

        def run(args, **kwargs):
            elapsed = min(4, kwargs["timeout"])
            self.now += elapsed
            if elapsed < 4:
                raise subprocess.TimeoutExpired(args, elapsed)
            return subprocess.CompletedProcess(args, 0, stdout="done")

        def apply(*_):
            for index in range(5):
                command("output-client", str(index))

        adapter.apply.side_effect = apply
        with (tempfile.TemporaryDirectory() as folder,
              patch.dict(os.environ, {"XDG_RUNTIME_DIR": folder}),
              patch("backend.display_manager.capture_endpoints", return_value={"/fixture/socket": [1, 2, 3, 4]}),
              patch("backend.display_manager.verify_endpoints"),
              patch("backend.display_manager.command") as timer,
              patch("backend.process.subprocess.run", side_effect=run) as run_mock,
              patch.object(Session, "stop_timer"),
              patch.object(Session, "stage_rollback", return_value=Path(folder) / "rollback.py")):
            session = Session(adapter)

            def restore(pending):
                self.assertIsNone(check_deadline())
                self.assertEqual(pending["deadline"], 115.0)
                session.finish(pending, "restored")
            with patch.object(session, "restore_owned", side_effect=restore) as restore_call:
                with self.assertRaises(PreviewDeadlineExpired):
                    session.preview({"DP-1": {"x": 30}})
            self.assertEqual(run_mock.call_count, 4)
            self.assertEqual(run_mock.call_args.kwargs["timeout"], 3)
            self.assertEqual(json.loads(session.status.read_text())["status"], "restored")
            timer.assert_called_once()
            restore_call.assert_called_once()
