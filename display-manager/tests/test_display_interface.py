import json
import tempfile
import unittest
from unittest.mock import Mock, patch

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.hyprland_adapter import HyprlandBackend
from backend.interface import DisplayBackend
from backend.niri import NiriBackend
from backend.state import validate_layout
from test_display_manager import detected


class AdapterContractTest(unittest.TestCase):
    def test_selection_preserves_profile_names_and_precedence(self):
        with patch.dict("os.environ", {"NIRI_SOCKET": "/test/niri"}, clear=True):
            with patch("backend.backends.instance_path", return_value=None):
                niri = select_backend()
            with patch("backend.backends.instance_path", return_value="/test/hypr"):
                hyprland = select_backend()
        self.assertIsInstance(niri, NiriBackend)
        self.assertIsInstance(hyprland, HyprlandBackend)
        self.assertEqual((niri.profile_file, niri.mirror_mode), ("profiles.json", "window"))
        self.assertEqual((hyprland.profile_file, hyprland.mirror_mode), ("profiles-hyprland.json", "native"))

    def test_unknown_session_never_falls_back_to_display_writes(self):
        with patch.dict("os.environ", {}, clear=True), patch("backend.backends.instance_path", return_value=None):
            with self.assertRaisesRegex(ValueError, "supported"):
                select_backend()

    def test_hyprland_validates_native_mirror_layout_and_managed_outputs(self):
        with patch("backend.hyprland_adapter.Hyprland") as constructor:
            adapter = HyprlandBackend("/test/hypr")
        hypr = constructor.return_value
        before = {"A": {"enabled": True, "x": 0, "y": 0, "width": 10, "height": 10},
                  "B": {"enabled": True, "x": 10, "y": 0, "width": 10, "height": 10}}
        desired = {name: state.copy() for name, state in before.items()}
        adapter.prepare_layout(desired, {"source": "A", "targets": ["B"]}, before, {})
        self.assertEqual(desired["B"]["mirror"], "A")
        hypr.config.return_value = ({"A": before["A"]}, "managed config")
        with self.assertRaisesRegex(ValueError, "outside the managed file: B"):
            adapter.stage_config({"B": desired["B"]}, {}, {})
        hypr.apply.assert_not_called()
        hypr.write.assert_not_called()

    def test_unknown_adapter_uses_shared_preview_keep_and_rollback(self):
        adapter = Mock(spec=DisplayBackend)
        adapter.id = "example"
        adapter.can_edit = True
        adapter.session_key = "/example/socket"
        adapter.profile_file = "profiles-example.json"
        adapter.mirror_mode = "none"
        adapter.timer_env = ("XDG_RUNTIME_DIR",)
        hardware = {"DP-1": detected("DP-1")}
        adapter.outputs.return_value = hardware
        adapter.duplication.return_value = None
        adapter.mirror_view.return_value = {"status": "idle", "available": False, "targets": []}
        adapter.prepare_layout.side_effect = lambda wanted, *_: validate_layout(wanted)
        adapter.changed.side_effect = lambda old, new: [k for k in new if new[k] != old[k]]
        adapter.stage_config.return_value = ([], {"synthetic-config": "original"})
        adapter.config_matches.return_value = True

        def apply(layout, _current, touched, **_options):
            for name in touched:
                hardware[name]["logical"]["x"] = layout[name]["x"]
            return []

        adapter.apply.side_effect = apply
        adapter.persist.side_effect = lambda pending, _record: pending["desired"]
        with (tempfile.TemporaryDirectory() as runtime,
              patch.dict("os.environ", {"XDG_RUNTIME_DIR": runtime}, clear=True),
              patch("backend.display_manager.select_backend", return_value=adapter),
              patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
              patch("backend.display_manager.verify_endpoints"),
              patch("backend.display_manager.command") as timer,
              patch.object(Session, "stop_timer")):
            view = main("view")
            self.assertEqual(view["compositor"], "example")
            self.assertEqual(view["profileFile"], "profiles-example.json")
            self.assertEqual(view["capabilities"]["mirrorMode"], "none")
            with self.assertRaisesRegex(ValueError, "duplication is unavailable"):
                main("mirror-start", "{}")
            for x, operation in ((30, "keep"), (60, "restore")):
                preview = main("preview", json.dumps({"DP-1": {"x": x}}))
                pending = preview["pending"]
                self.assertEqual(preview["current"]["DP-1"]["x"], x)
                self.assertEqual(timer.call_args.args[-2:], ("timeout", pending["id"]))
                result = main(operation, json.dumps({"id": pending["id"]}))
                self.assertIsNone(result["pending"])
                self.assertEqual(result["current"]["DP-1"]["x"], 30)
            preview = main("preview", '{"DP-1":{"x":90}}')
            self.assertIsNotNone(preview["pending"])
            adapter.config_matches.return_value = False
            result = main("view")
            self.assertIsNone(result["pending"])
            self.assertEqual(result["status"], "interrupted")
            self.assertEqual(result["current"]["DP-1"]["x"], 30)
        adapter.persist.assert_called_once()
        adapter.apply_window_mirror.assert_not_called()
