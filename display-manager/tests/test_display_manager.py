import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from backend.config_editor import Config, read
from backend.display_manager import Session
from backend.niri import apply_states
from backend.state import mode_value, snapshot, target_states, validate_layout


def detected(name, x=0):
    return {"name": name, "make": "Example", "model": "Panel", "serial": name, "current_mode": 0,
            "logical": {"x": x, "y": 0, "width": 1920, "height": 1200, "scale": 1, "transform": "Normal"},
            "modes": [{"width": 1920, "height": 1200, "refresh_rate": 60001, "is_preferred": True}]}


class LayoutTest(unittest.TestCase):
    def test_fractional_dimensions_and_exact_refresh(self):
        device = detected("eDP-1")
        self.assertEqual(mode_value(device["modes"][0]), "1920x1200@60.001")
        _, after = target_states({"eDP-1": device}, {"eDP-1": {"scale": 1.25}})
        self.assertEqual(after["eDP-1"]["width"], 1536)
        self.assertEqual(after["eDP-1"]["height"], 960)

    def test_overlap_and_last_display(self):
        outputs = {"eDP-1": detected("eDP-1"), "DP-1": detected("DP-1", 1920)}
        with self.assertRaisesRegex(ValueError, "overlap"):
            target_states(outputs, {"DP-1": {"x": 1919}})
        with self.assertRaisesRegex(ValueError, "at least one"):
            validate_layout({"DP-1": {"enabled": False}})
        _, after = target_states(outputs, {"DP-1": {"x": 1536}, "eDP-1": {"scale": 1.25}})
        self.assertEqual(after["DP-1"]["x"], 1536)

    def test_scale_requires_a_positive_numeric_factor_in_range(self):
        for invalid in ("125%", "1.25", True, 0, -1, 125, float("inf"), float("nan")):
            with self.subTest(scale=invalid), self.assertRaisesRegex(ValueError, "Invalid scale"):
                target_states({"eDP-1": detected("eDP-1")}, {"eDP-1": {"scale": invalid}})

    def test_position_swap_uses_parking(self):
        before = snapshot({"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)})
        after = {"DP-1": {**before["DP-1"], "x": 1920}, "DP-2": {**before["DP-2"], "x": 0}}
        with patch("backend.niri.output_command") as command:
            apply_states(after, before, list(after))
        calls = [call.args for call in command.call_args_list]
        self.assertGreater(calls[0][4], 3840)
        self.assertGreater(calls[1][4], calls[0][4])
        self.assertEqual(calls[-1], ("DP-2", "position", "set", "--", 0, 0))

    def test_rollback_attempts_remaining_outputs_after_failure(self):
        before = snapshot({"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)})
        after = {name: {**state, "scale": 1.5} for name, state in before.items()}
        with patch("backend.niri.output_command", side_effect=[ValueError("failed"), None]) as command:
            errors = apply_states(after, before, list(after), best_effort=True)
        self.assertEqual(len(errors), 1)
        self.assertEqual(command.call_count, 2)


class ConfigTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.root = self.folder / "config.kdl"
        self.display = self.folder / "display.kdl"
        self.device = {"DP-1": detected("DP-1")}
        self.state = snapshot(self.device)
        self.root.write_text('// Root comment\ninclude "display.kdl"\n')
        self.display.write_text('// Display comment\noutput "DP-1" {\n    scale 1 // Scale comment\n'
                                '    focus-at-startup\n}\n/-output "DP-1" { off; }\n')
        self.root_before = read(self.root)
        self.display_before = read(self.display)

    def test_edit_exact_include_preserves_comments(self):
        config = Config(self.root)
        self.state["DP-1"]["scale"] = 1.25
        updates, approvals = config.plan(self.state, self.device)
        self.assertEqual(approvals, [f'{self.display} · DP-1 → "Example Panel DP-1"'])
        self.assertEqual(list(updates), [self.display])
        self.assertIn("scale 1.25 // Scale comment", updates[self.display])
        self.assertIn("focus-at-startup", updates[self.display])
        self.assertIn('/-output "DP-1" { off; }', updates[self.display])
        records = []
        config.commit(updates, "success", records.append)
        self.assertEqual(read(self.root), self.root_before)
        self.assertEqual(read(Path(records[0][str(self.display)]["backup"])), self.display_before)

    def test_ambiguous_connector_and_edid(self):
        self.root.write_text(self.root_before + 'output "Example Panel DP-1" {}\n')
        config = Config(self.root)
        with self.assertRaisesRegex(ValueError, "Ambiguous output block"):
            config.plan(self.state, self.device)

    def test_invalid_candidate_keeps_original(self):
        config = Config(self.root)
        with self.assertRaises(ValueError):
            config.commit({self.display: 'output "DP-1" { scale "bad"; }'}, "invalid", self.fail)
        self.assertEqual(read(self.display), self.display_before)
        self.assertFalse(list(self.folder.glob("*.bak")))

    def test_reject_concurrent_change(self):
        config = Config(self.root)
        updates, _ = config.plan(self.state, self.device)
        self.root.write_text(self.root_before + "// A concurrent edit\n")
        with self.assertRaisesRegex(ValueError, "Configuration changed"):
            config.commit(updates, "stale", self.fail)
        self.assertEqual(read(self.display), self.display_before)

    def test_off_coexists_and_can_be_removed_from_inline_block(self):
        self.display.write_text('output "DP-1" { off; scale 1; }\n')
        config = Config(self.root)
        config.validate({})
        updates, _ = config.plan(self.state, self.device)
        config.validate(updates)
        self.assertNotIn("off", updates[self.display])

    def test_new_output_requires_approval(self):
        self.display.write_text("// Empty\n")
        updates, approvals = Config(self.root).plan(self.state, self.device)
        self.assertIn(self.root, updates)
        self.assertEqual(approvals, [f'{self.root} · DP-1 → "Example Panel DP-1"'])


class TransactionTest(unittest.TestCase):
    def test_matching_settings_return_neutral_status_without_starting_preview(self):
        hardware = {"DP-1": detected("DP-1")}
        with (
            tempfile.TemporaryDirectory() as runtime,
            patch.dict("os.environ", {"XDG_RUNTIME_DIR": runtime, "NIRI_SOCKET": "/test/socket"}),
            patch("backend.niri.outputs", return_value=hardware),
            patch("backend.niri.Config") as config,
            patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
            patch("backend.display_manager.verify_endpoints"),
            patch("backend.display_manager.command") as command,
        ):
            from backend.display_manager import main
            result = main("preview", '{"DP-1":{"enabled":true,"x":0,"y":0}}')
            self.assertEqual(result["status"], "unchanged")
            self.assertEqual(result["detail"], "")
            self.assertIsNone(result["pending"])
            self.assertEqual(main("view")["status"], "ready")
            config.assert_not_called()
            command.assert_not_called()

    def test_preview_exposes_subsecond_time_for_confirmation_progress(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": runtime, "NIRI_SOCKET": "/test/socket"
        }), patch("backend.niri.outputs", return_value={}):
            session = Session()
            session.record({"id": "test", "deadline": 3.875, "approvals": [], "before": {}, "desired": {}})
            with patch("backend.display_manager.time.monotonic", return_value=3.25):
                pending = session.view()["pending"]
                self.assertEqual((pending["remainingMs"], pending["remaining"]), (625, 1))
            with patch("backend.display_manager.time.monotonic", return_value=4):
                pending = session.view()["pending"]
                self.assertEqual((pending["remainingMs"], pending["remaining"]), (0, 0))

    def test_preview_flags_output_set_changes_for_confirmation_layer(self):
        hardware = {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}
        before = snapshot(hardware)
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": runtime, "NIRI_SOCKET": "/test/socket"
        }), patch("backend.niri.outputs", return_value=hardware):
            session = Session()
            pending = {"id": "test", "deadline": 0, "approvals": [], "before": before}
            session.record({**pending, "desired": {**before, "DP-2": {"enabled": False}}})
            self.assertTrue(session.view()["pending"]["outputSetChanged"])
            session.record({**pending, "desired": {**before, "DP-2": {**before["DP-2"], "x": 2000}}})
            self.assertFalse(session.view()["pending"]["outputSetChanged"])

    def test_stale_timer_does_not_restore_new_transaction(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": runtime, "NIRI_SOCKET": "/test/socket"
        }):
            from backend.display_manager import main
            session = Session()
            session.record({"id": "new", "deadline": time.monotonic() + 15})
            with patch.object(Session, "restore") as restore:
                main("timeout", "old")
                restore.assert_not_called()
                main("timeout", "new")
                restore.assert_called_once()

    def test_reverting_a_partial_commit_restores_only_matching_versions(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": runtime, "NIRI_SOCKET": "/test/socket"
        }):
            session = Session()
            filename, backup = Path(runtime) / "live.kdl", Path(runtime) / "original.kdl"
            filename.write_text("new")
            backup.write_text("old")
            pending = {"before": {}, "identities": {}, "writes": {str(filename): {
                "backup": str(backup), "new": "new", "permissions": 0o600,
            }}}
            session.record(pending)
            with patch("backend.niri.outputs", return_value={}):
                session.restore(pending)
            self.assertEqual(filename.read_text(), "old")
            self.assertFalse(session.marker.exists())
            self.assertEqual(json.loads(session.status.read_text())["status"], "restored")


if __name__ == "__main__":
    unittest.main()
