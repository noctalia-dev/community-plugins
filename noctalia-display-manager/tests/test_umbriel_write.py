import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.state import snapshot
from backend.umbriel import UmbrielBackend, normalize
from backend.umbriel_write import MARKER, UmbrielWritableBackend, arguments
from test_umbriel import OUTPUT


def hardware():
    return normalize([{**OUTPUT, "powered": True, "scale": 1,
                       "position": {"x": 0, "y": 0}, "transform": "normal",
                       "logical_size": {"width": 1920, "height": 1200}}])


class UmbrielWritableTest(unittest.TestCase):
    def test_write_requires_explicit_opt_in_and_matching_wayland_socket(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": runtime, "WAYLAND_DISPLAY": "wayland-3",
            "UMBRIEL_SOCKET": runtime + "/umbriel-wayland-3.sock",
        }, clear=True):
            self.assertIs(type(select_backend()), UmbrielBackend)
            with patch.dict("os.environ", {"NOCTALIA_UMBRIEL_EDIT": "1"}):
                self.assertIsInstance(select_backend(), UmbrielWritableBackend)
                with patch.dict("os.environ", {"WAYLAND_DISPLAY": "wayland-4"}):
                    self.assertIs(type(select_backend()), UmbrielBackend)

    def test_batch_keeps_signed_coordinates_and_exact_refresh(self):
        state = {"DP-1": {"enabled": True, "mode": "1920x1200@59.940", "x": -1200, "y": 10,
                          "scale": 1.25, "transform": "90"}, "DP-2": {"enabled": False}}
        self.assertEqual(arguments(state, ["DP-1", "DP-2"]), [
            "--output", "DP-1", "--on", "--mode", "1920x1200@59.940Hz",
            "--pos", "-1200,10", "--scale", "1.25", "--transform", "90", "--output", "DP-2", "--off",
        ])

    def test_preview_keep_and_timeout_use_the_existing_safe_transaction(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict(
            "os.environ", {"XDG_RUNTIME_DIR": runtime}, clear=True
        ):
            backend = UmbrielWritableBackend("/test/socket")
            detected = hardware()
            calls = []

            def randr(*args):
                calls.append(args)
                if "--dryrun" not in args:
                    detected["DP-1"]["logical"]["x"] = int(args[args.index("--pos")+1].split(",")[0])

            with (patch("backend.display_manager.select_backend", return_value=backend),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.rollback_session.verify_endpoints"),
                  patch("backend.display_manager.command") as timer,
                  patch("backend.umbriel_write.shutil.which", return_value="/test/wlr-randr"),
                  patch("backend.umbriel_write.command", side_effect=randr),
                  patch.object(backend, "outputs", return_value=detected),
                  patch.object(Session, "stop_timer")):
                initial = main("view")
                self.assertFalse(initial["capabilities"]["persist"])
                self.assertFalse(initial["capabilities"]["vrrEdit"])
                pending = main("preview", '{"DP-1":{"x":75}}')["pending"]
                self.assertEqual(len(calls), 2)
                self.assertEqual(calls[0][0:2], ("wlr-randr", "--dryrun"))
                self.assertEqual(timer.call_args.args[0], "systemd-run")
                self.assertEqual(timer.call_args.args[-2:], ("timeout", pending["id"]))
                kept = main("keep", json.dumps({"id": pending["id"]}))
                self.assertEqual(kept["current"]["DP-1"]["x"], 75)
                pending = main("preview", '{"DP-1":{"x":150}}')["pending"]
                main("timeout", pending["id"])
                view = main("view")
                self.assertEqual(view["current"]["DP-1"]["x"], 75)
                self.assertEqual(view["status"], "restored")
                self.assertIsNone(view["pending"])
                with self.assertRaisesRegex(ValueError, "Keep at least one"):
                    main("preview", '{"DP-1":{"enabled":false}}')
                with self.assertRaisesRegex(ValueError, "read-only"):
                    main("preview", '{"DP-1":{"vrr":true}}')

    def test_dryrun_failure_is_not_followed_by_mutation(self):
        backend = UmbrielWritableBackend("/test/socket")
        detected = hardware()
        before = snapshot(detected)
        wanted = {"DP-1": {**before["DP-1"], "x": 50}}
        with patch.object(backend, "outputs", return_value=detected), patch(
            "backend.umbriel_write.command", side_effect=ValueError("unsupported mode")
        ) as command:
            with self.assertRaisesRegex(ValueError, "unsupported mode"):
                backend.apply(wanted, before, ["DP-1"])
            command.assert_called_once()
            self.assertEqual(command.call_args.args[1], "--dryrun")

    def test_persistence_waits_for_keep_and_backs_up_only_managed_file(self):
        self.check_persistence(True)

    def test_persistence_failure_restores_managed_file_without_touching_main(self):
        self.check_persistence(False)

    def check_persistence(self, accept):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            include = root / "displays-managed.toml"
            original = MARKER + '\n\n[output."DP-2"]\nenabled = false\n'
            include.write_text(original)
            main_file = root / "config.toml"
            main_file.write_text('[include.optional]\nfiles = ["displays-managed.toml"]\n')
            with patch.dict("os.environ", {"NOCTALIA_UMBRIEL_MANAGED_FILE": str(include),
                                           "XDG_RUNTIME_DIR": temporary}, clear=True):
                backend = UmbrielWritableBackend("/test/socket")
                detected = hardware()
                before = snapshot(detected)
                desired = {"DP-1": {**before["DP-1"], "x": 50}}
                def randr(*args):
                    if args[:3] == ("umbriel", "config", "validate"):
                        return '{"valid":true,"diagnostics":[]}'
                    if "--dryrun" not in args:
                        detected["DP-1"]["logical"]["x"] = int(args[args.index("--pos")+1].split(",")[0])

                def effective(_name, key, *, timeout):
                    self.assertIn('position = [50, 0]', include.read_text())
                    if not accept:
                        return None
                    return {"enabled": True, "mode": desired["DP-1"]["mode"], "position": [50, 0],
                            "scale": 1, "transform": "normal"}[key]

                with (patch.object(backend, "outputs", return_value=detected),
                      patch.object(backend, "config_value", side_effect=effective),
                      patch("backend.display_manager.select_backend", return_value=backend),
                      patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                      patch("backend.display_manager.verify_endpoints"),
                      patch("backend.rollback_session.verify_endpoints"),
                      patch("backend.display_manager.command"),
                      patch("backend.umbriel_write.command", side_effect=randr),
                      patch("backend.umbriel_write.shutil.which", return_value="/test/wlr-randr"),
                      patch("backend.umbriel_write.time.sleep"), patch.object(Session, "stop_timer")):
                    pending = main("preview", '{"DP-1":{"x":50}}')["pending"]
                    self.assertEqual(include.read_text(), original)
                    if accept:
                        view = main("keep", json.dumps({"id": pending["id"]}))
                        self.assertEqual(view["status"], "saved")
                        self.assertIn('position = [50, 0]', include.read_text())
                        self.assertIn('[output."DP-2"]', include.read_text())
                    else:
                        with self.assertRaisesRegex(ValueError, "did not load"):
                            main("keep", json.dumps({"id": pending["id"]}))
                        self.assertEqual(include.read_text(), original)
                        self.assertEqual(main("view")["current"]["DP-1"]["x"], 0)
                    backups = list(root.glob(".*.bak"))
                    self.assertEqual(len(backups), 1)
                    self.assertEqual(backups[0].read_text(), original)
            self.assertEqual(main_file.read_text(), '[include.optional]\nfiles = ["displays-managed.toml"]\n')
