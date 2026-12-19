import importlib.util
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "compositor-smoke.py"
SPEC = importlib.util.spec_from_file_location("compositor_smoke", SCRIPT)
smoke = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(smoke)


class CompositorSmokeTest(unittest.TestCase):
    def test_inventory_retries_share_the_startup_deadline(self):
        elapsed = 0
        timeouts = []

        def wait(seconds):
            nonlocal elapsed
            elapsed += seconds

        def slow_inventory(command, env, *, timeout):
            timeouts.append(timeout)
            wait(timeout)
            raise subprocess.TimeoutExpired(command, timeout)

        runtime = Mock()
        wayland = Mock(name="wayland socket")
        wayland.name = "wayland-test"
        wayland.is_socket.return_value = True
        wayland.is_symlink.return_value = False
        runtime.glob.return_value = [wayland]
        process = Mock(returncode=None)
        process.poll.return_value = None
        with (patch.object(smoke, "run", side_effect=slow_inventory),
              patch.object(smoke.time, "monotonic", side_effect=lambda: elapsed),
              patch.object(smoke.time, "sleep", side_effect=wait)):
            with self.assertRaisesRegex(ValueError, "kde startup timed out"):
                smoke.ready("kde", runtime, {}, process)

        self.assertEqual(timeouts[:-1], [8, 8, 8])
        self.assertLess(timeouts[-1], 8)
        self.assertLessEqual(elapsed, 30.2)

    def test_restored_scale_cannot_hide_a_change_to_another_output(self):
        current = {
            "A": {"enabled": True, "x": 0, "width": 1920, "scale": 1.0},
            "B": {"enabled": True, "x": 1920, "width": 1920, "scale": 1.0},
        }
        view = {
            "pending": None, "capabilities": {"edit": True}, "current": current,
            "detected": {name: {"current_mode": 0, "modes": [{"refresh_rate": 60000}]}
                         for name in current},
        }
        native = {"A": {"scale": 1.0}, "B": {"scale": 1.0}}
        preview = {**native, "B": {"scale": 1.25}}
        restored = {**current, "A": {**current["A"], "x": 12}}
        status = {"current": restored, "pending": None, "status": "restored"}
        replies = map(json.dumps, ({"pending": {"id": "preview"}}, status, status, status))
        with (patch.object(smoke, "native_outputs", side_effect=[native, native, preview, native]),
              patch.object(smoke, "run", side_effect=replies),
              patch("builtins.print")):
            with self.assertRaisesRegex(ValueError, "restore did not restore the original layout on A"):
                smoke.verify("niri", {}, view, 2, True)
