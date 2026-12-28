import io
import json
import os
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from backend.backends import select_backend
from backend.kde import KdeReader, kde_session, normalize
from backend.state import snapshot


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = {
    "outputs": [
        {"id": 1, "name": "eDP-1", "connected": True, "enabled": True, "pos": {"x": 0, "y": 0},
         "scale": 1.25, "rotation": 2, "currentModeId": "4", "preferredModes": ["4"],
         "modes": [{"id": "4", "size": {"width": 1920, "height": 1080}, "refreshRate": 59.940002}],
         "vrrPolicy": 2},
        {"id": 2, "name": "DP-1", "connected": True, "priority": 2, "pos": {"x": -900, "y": 0},
         "scale": 1, "rotation": 1, "currentModeId": "5", "preferredModes": [],
         "modes": [{"id": "5", "size": {"width": 2560, "height": 1440}, "refreshRate": 144}],
         "replicationSource": 1},
        {"id": 3, "name": "DP-2", "connected": True, "enabled": False, "modes": []},
        {"id": 4, "name": "DP-3", "connected": False},
    ]
}


class KdeTest(unittest.TestCase):
    def test_recognizes_explicit_plasma_wayland_not_x11_or_nested_other_desktop(self):
        base = {"XDG_SESSION_TYPE": "wayland", "XDG_CURRENT_DESKTOP": "KDE", "XDG_RUNTIME_DIR": "/fixture",
                "WAYLAND_DISPLAY": "wayland-2"}
        with patch.dict("os.environ", {**base, "NIRI_SOCKET": "/external/socket"}, clear=True):
            self.assertEqual(kde_session(), Path("/fixture/wayland-2"))
            self.assertIsInstance(select_backend(), KdeReader)
        for changes in ({"XDG_SESSION_TYPE": "x11"}, {"XDG_CURRENT_DESKTOP": "GNOME"},
                        {"WAYLAND_DISPLAY": "/other/socket"}, {"WAYLAND_SOCKET": "9"}):
            with self.subTest(changes=changes), patch.dict("os.environ", {**base, **changes}, clear=True):
                self.assertIsNone(kde_session())

    def test_filters_disconnected_keeps_disabled_and_reports_exact_modes_and_policy(self):
        result = normalize(FIXTURE)
        current = snapshot(result)
        self.assertEqual(list(result), ["eDP-1", "DP-1", "DP-2"])
        self.assertEqual(current["eDP-1"]["mode"], "1920x1080@59.940")
        self.assertEqual(current["eDP-1"]["transform"], "90")
        self.assertEqual((current["eDP-1"]["width"], current["eDP-1"]["height"]), (864, 1536))
        self.assertEqual(result["eDP-1"]["kde_vrr_policy"], "automatic")
        self.assertIsNone(result["eDP-1"]["powered"])
        self.assertIsNone(result["eDP-1"]["vrr_enabled"])
        self.assertEqual(result["DP-1"]["kde_replication_source"], "eDP-1")
        self.assertTrue(current["DP-1"]["enabled"])
        self.assertFalse(current["DP-2"]["enabled"])

    def test_readonly_executable_does_not_pass_any_output_write(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "kscreen-doctor"
            binary.write_text(f"#!{sys.executable}\nimport os,sys\n"
                              'assert sys.argv[1:] == ["--json"] and "KSCREEN_BACKEND" not in os.environ\n'
                              'assert os.environ["QT_QPA_PLATFORM"] == "wayland"\n'
                              f"print({json.dumps(FIXTURE)!r})\n")
            binary.chmod(0o700)
            (Path(temporary) / "kcmshell6").symlink_to(binary)
            env = {"XDG_SESSION_DESKTOP": "plasmawayland", "XDG_SESSION_TYPE": "wayland",
                   "XDG_RUNTIME_DIR": temporary, "WAYLAND_DISPLAY": "wayland-2",
                   "PATH": temporary + ":/usr/bin:/bin", "KSCREEN_BACKEND": "Fake", "QT_QPA_PLATFORM": "xcb"}
            stem = [sys.executable, str(ROOT / "display_manager.py")]
            result = subprocess.run([*stem, "view"], env=env, cwd=temporary, capture_output=True,
                                    text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            view = json.loads(result.stdout)
            self.assertEqual(view["compositor"], "kde")
            self.assertFalse(view["capabilities"]["edit"])
            self.assertTrue(view["capabilities"]["nativeSettingsAvailable"])
            self.assertEqual(view["capabilities"]["nativeSettings"], "kde")
            for action in ("preview", "keep", "restore", "mirror-start"):
                denied = subprocess.run([*stem, action], env=env, cwd=temporary, capture_output=True,
                                        text=True, timeout=5)
                self.assertEqual(denied.returncode, 1)
                self.assertIn("read-only", denied.stderr)
            self.assertEqual(set(os.listdir(temporary)), {"kscreen-doctor", "kcmshell6"})

    def test_polls_only_changed_normalized_inventory(self):
        first = normalize(FIXTURE)
        second = normalize({"outputs": []})
        reader = KdeReader(Path("/fixture/wayland"))
        stream = io.StringIO()
        with (patch.object(reader, "outputs", side_effect=[first, first, second, ValueError("done")]),
              patch("backend.polling.time.sleep"), redirect_stdout(stream), self.assertRaisesRegex(ValueError, "done")):
            reader.events()
        self.assertEqual(stream.getvalue().splitlines(), ["outputs", "outputs"])
