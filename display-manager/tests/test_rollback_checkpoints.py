import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session
from backend.config_editor import Config
from backend.niri import NiriBackend, fingerprints, preview_edits
from backend.state import identity, snapshot
from test_display_manager import detected


class RollbackCheckpointTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        env = patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.directory)})
        env.start()
        self.addCleanup(env.stop)
        self.niri = NiriBackend(str(self.directory / "niri.sock"))
        self.session = Session(self.niri)
        self.live = {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}
        self.before = snapshot(self.live)
        output = patch.object(self.niri, "outputs", return_value=self.live)
        output.start()
        self.addCleanup(output.stop)

    def preview_panel(self, displaced_x):
        self.live = {"HDMI-A-1": detected("HDMI-A-1"),
                     "eDP-1": dict(detected("eDP-1"), current_mode=None, logical=None)}
        self.niri.outputs.return_value = self.live
        self.live["HDMI-A-1"]["logical"]["height"] = 1080
        self.live["HDMI-A-1"]["modes"][0].update(height=1080, refresh_rate=60000)
        root = self.directory / "config.kdl"
        root.write_text('output "eDP-1" { off; position x=1920 y=0; }\n')
        self.external_commands = []

        def change(name, command, *args):
            if name == "HDMI-A-1":
                self.external_commands.append((command, *args))
            if command == "on":
                self.live[name] = detected(name, 1920)
                self.live["HDMI-A-1"]["logical"]["x"] = displaced_x
            elif command == "off":
                self.live[name].update(current_mode=None, logical=None)
            elif command == "position":
                self.live[name]["logical"].update(x=args[-2], y=args[-1])

        for mock in (patch.object(self.niri, "stage_config", return_value=([], fingerprints(Config(root)))),
                     patch("backend.niri.root_config", return_value=root), patch.object(Config, "validate"),
                     patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}),
                     patch("backend.display_manager.verify_endpoints"),
                     patch("backend.display_manager.command"), patch.object(Session, "stop_timer"),
                     patch("backend.niri.output_command", side_effect=change)):
            mock.start()
            self.addCleanup(mock.stop)
        self.session.preview({"eDP-1": {"enabled": True}})
        return self.session.pending()

    def test_panel_enable_anchors_auto_placed_hdmi_and_stages_position_only(self):
        pending = self.preview_panel(3840)
        self.assertEqual(self.external_commands, [("position", "set", "--", 0, 0)])
        self.assertEqual(preview_edits(pending)["HDMI-A-1"], {"x": 0, "y": 0})
        self.assertTrue(any("HDMI-A-1" in approval for approval in pending["approvals"]))
        self.assertEqual(snapshot(self.live), pending["desired"])
        self.session.restore(pending)
        self.assertEqual(snapshot(self.live), pending["before"])

    def test_panel_enable_does_not_pin_stationary_hdmi(self):
        pending = self.preview_panel(0)
        self.assertEqual(self.external_commands, [])
        self.assertNotIn("HDMI-A-1", preview_edits(pending))

    def test_panel_enable_preserves_unrelated_position_on_rollback(self):
        with self.assertRaisesRegex(ValueError, "did not apply"):
            self.preview_panel(4200)
        self.assertEqual(self.external_commands, [])
        self.assertEqual(self.live["HDMI-A-1"]["logical"]["x"], 4200)
        self.assertIsNone(self.live["eDP-1"]["logical"])

    def test_failed_swap_recovers_both_parked_outputs(self):
        failed = False

        def change(name, command, subcommand, separator, x, y):
            nonlocal failed
            assert (command, subcommand, separator) == ("position", "set", "--")
            if x >= 3840 and not failed:
                # The write-ahead step exists before the compositor sees the command.
                self.assertIn({"x": x, "y": y}, self.session.pending()["steps"][name])
            if name == "DP-1" and x == 1920 and not failed:
                failed = True
                self.live["DP-2"]["logical"]["y"] = 80  # Independent, newer edit.
                raise ValueError("injected failure after parking")
            self.live[name]["logical"].update(x=x, y=y)

        with (patch.object(self.niri, "stage_config", return_value=([], {})),
              patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}),
              patch("backend.display_manager.verify_endpoints"),
              patch("backend.display_manager.command"),
              patch.object(Session, "stop_timer"),
              patch("backend.niri.output_command", side_effect=change)):
            with self.assertRaisesRegex(ValueError, "injected failure"):
                self.session.preview({"DP-1": {"x": 1920}, "DP-2": {"x": 0}})
        final = snapshot(self.live)
        self.assertEqual((final["DP-1"]["x"], final["DP-2"]["x"], final["DP-2"]["y"]), (0, 1920, 80))
        self.assertEqual(json.loads(self.session.status.read_text())["status"], "restored")
        self.assertIsNone(self.session.pending())

    def test_preserved_external_file_is_not_reported_as_a_full_restore(self):
        live = self.directory / "display.kdl"
        backup = self.directory / "backup.kdl"
        live.write_text("newer edits")
        backup.write_text("old baseline")
        pending = {"before": self.before, "desired": self.before,
                   "identities": {name: identity(out) for name, out in self.live.items()},
                   "writes": {str(live): {"backup": str(backup), "permissions": 0o600, "new": "plugin edit"}}}
        self.session.restore(pending)
        self.assertEqual(live.read_text(), "newer edits")
        result = json.loads(self.session.status.read_text())
        self.assertEqual(result["status"], "restore_failed")
        self.assertIn("Preserved newer configuration", result["detail"])
        self.assertIn(str(live), result["detail"])

    def test_staged_but_unwritten_file_needs_no_restore_warning(self):
        live = self.directory / "display.kdl"
        backup = self.directory / "backup.kdl"
        live.write_text("old baseline")
        backup.write_text("old baseline")
        pending = {"before": self.before, "desired": self.before,
                   "identities": {name: identity(out) for name, out in self.live.items()},
                   "writes": {str(live): {"backup": str(backup), "permissions": 0o600, "new": "plugin edit"}}}
        self.session.restore(pending)
        self.assertEqual(live.read_text(), "old baseline")
        self.assertEqual(json.loads(self.session.status.read_text())["status"], "restored")
