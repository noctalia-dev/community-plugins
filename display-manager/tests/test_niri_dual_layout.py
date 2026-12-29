"""Niri auto-placement replay for display-manager issue #1."""
from contextlib import ExitStack, nullcontext
import json
import os
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

from backend.config_editor import Config, named, string
from backend.display_manager import Session
from backend.niri import NiriBackend
from backend.state import mode_value, snapshot
from test_display_manager import detected


class DualLayoutTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        enter = stack.enter_context
        root = enter(tempfile.TemporaryDirectory())
        enter(patch.dict(os.environ, {"XDG_RUNTIME_DIR": root}))
        self.config = Path(root) / "config.kdl"
        self.source = '// user config\noutput "eDP-1" { scale 1; }\n'
        self.config.write_text(self.source)
        self.backend = NiriBackend(root + "/niri.sock")
        self.session = Session(self.backend)
        self.live = {"eDP-1": detected("eDP-1"), "HDMI-A-1": detected("HDMI-A-1", 1920)}
        for head in self.live.values():
            head["logical"]["height"] = 1080
            head["modes"][0].update(height=1080, refresh_rate=60000)
        hdmi = self.live["HDMI-A-1"]
        hdmi["modes"].append(dict(hdmi["modes"][0], width=3840, height=2160))
        self.change("HDMI-A-1", "mode", "3840x2160@60.000")
        self.before = snapshot(self.live)
        self.auto = True
        enter(patch.object(self.backend, "outputs", return_value=self.live))
        enter(patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}))
        enter(patch("backend.display_manager.verify_endpoints"))
        enter(patch("backend.display_manager.command"))
        enter(patch.object(Session, "stop_timer"))
        enter(patch("backend.niri.root_config", return_value=self.config))
        enter(patch("backend.niri.can_verify", return_value=True))
        enter(patch("backend.niri.journal_path", return_value=1))
        enter(patch("backend.niri.config_events", return_value=nullcontext((1, None))))
        enter(patch("backend.niri.confirm_reload"))
        self.reload = enter(patch("backend.niri.reload_current"))
        self.ipc = enter(patch("backend.niri.output_command", side_effect=self.change))
        validate = Config.validate if shutil.which("niri") else None
        self.validate = enter(patch.object(Config, "validate", autospec=True, side_effect=validate))

    def change(self, name, verb, *args):
        head = self.live[name]
        if verb == "mode":
            index = next(i for i, m in enumerate(head["modes"]) if mode_value(m) == args[0])
            head["current_mode"] = index
            mode = head["modes"][index]
            head["logical"].update(width=mode["width"], height=mode["height"])
        elif verb == "position":
            head["logical"].update(x=args[-2], y=args[-1])
            if name == "eDP-1":
                self.auto = False
            elif self.auto:
                self.live["eDP-1"]["logical"]["x"] = args[-2] + head["logical"]["width"]
        else:
            self.fail(verb)

    def preview(self):
        self.session.preview({"HDMI-A-1": {"mode": "1920x1080@60.000"}})
        pending = self.session.pending()
        self.assertEqual(snapshot(self.live), pending["desired"])
        return pending

    def reload_saved_pair(self, *_):
        # Reconstruct the layout from disk instead of retaining preview IPC state.
        config = Config(self.config)
        self.change("HDMI-A-1", "mode", "3840x2160@60.000")
        for name, head in self.live.items():
            head["logical"].update(x=-1, y=-1)
            blocks, _ = config.binding(name, self.live)
            self.assertEqual(len(blocks), 1)
            for node in blocks[0][2].children:
                if named(node, "position"):
                    for key, value in zip(node.head[1::3], node.head[3::3], strict=True):
                        head["logical"][key[0]] = int(value[0])
                elif named(node, "mode"):
                    self.change(name, "mode", string(node.head[1][0]))

    def test_resolution_keep_with_auto_panel(self):
        pending = self.preview()
        self.assertEqual(self.live["eDP-1"]["logical"]["x"], 0)
        self.assertEqual(self.live["HDMI-A-1"]["logical"]["x"], 1920)
        self.assertTrue(any("HDMI-A-1" in item for item in pending["approvals"]))
        self.reload.side_effect = self.reload_saved_pair
        self.session.keep(pending, True)
        self.assertEqual(snapshot(self.live), pending["desired"])
        saved = self.config.read_text()
        self.assertIn('mode "1920x1080@60.000"', saved)
        self.assertIn("position x=0 y=0", saved.split('output "Example')[0])
        self.assertIn("position x=1920 y=0", saved.split('output "Example')[1])
        self.assertIn("scale 1;", saved)
        self.assertEqual(self.validate.call_args.args[1][self.config], saved)

    def test_failed_reload_restores_4k_and_original_positions(self):
        pending = self.preview()
        self.reload.side_effect = ValueError("reload failed")
        with self.assertRaisesRegex(ValueError, "reload failed"):
            self.session.keep(pending, True)
        self.assertEqual(self.config.read_text(), self.source)
        self.assertEqual(snapshot(self.live), self.before)
        self.assertEqual(json.loads(self.session.status.read_text())["status"], "restored")

    def test_reposition_panel_from_3840_and_save(self):
        self.change("HDMI-A-1", "mode", "1920x1080@60.000")
        self.live["eDP-1"]["logical"]["x"] = 3840
        self.config.write_text('output "Example Panel HDMI-A-1" { mode "1920x1080@60.000"; }\n')
        self.session.preview({"eDP-1": {"x": 0}})
        pending = self.session.pending()
        self.reload.side_effect = self.reload_saved_pair
        self.session.keep(pending, True)
        self.assertEqual(snapshot(self.live), pending["desired"])
        saved = self.config.read_text()
        self.assertIn("position x=1920 y=0", saved)
        self.assertIn("position x=0 y=0", saved)
        self.assertIn('mode "1920x1080@60.000"', saved)

    def test_reload_auto_placement_is_undone_before_expanding_to_4k(self):
        pending = self.preview()

        def reflow(*_):
            # The 1080p HDMI ends at 3840. Expanding it to 4K at x=1920
            # would overlap the panel if rollback left the latter at 3840.
            self.live["eDP-1"]["logical"]["x"] = 3840

        self.reload.side_effect = reflow
        with self.assertRaisesRegex(ValueError, "differs from the preview"):
            self.session.keep(pending, True)
        self.assertEqual(self.config.read_text(), self.source)
        self.assertEqual(json.loads(self.session.status.read_text())["status"], "restored")
        self.assertEqual(snapshot(self.live), self.before)

    def test_delayed_reload_does_not_repeat_the_write(self):
        pending = self.preview()
        reads = []

        def reload(*_):
            def read():
                reads.append(True)
                self.live["eDP-1"]["logical"]["x"] = 3840 if len(reads) == 1 else 0
                return self.live
            self.backend.outputs.side_effect = read

        self.reload.side_effect = reload
        self.session.keep(pending, True)
        self.reload.assert_called_once()
        self.assertEqual(len(reads), 2)
        self.assertEqual(snapshot(self.live), pending["desired"])

    def test_newer_panel_edit_is_not_owned_by_reload(self):
        pending = self.preview()
        self.reload.side_effect = lambda *_: self.live["eDP-1"]["logical"].update(y=90)
        with self.assertRaisesRegex(ValueError, "differs from the preview"):
            self.session.keep(pending, True)
        self.assertEqual(self.live["eDP-1"]["logical"]["y"], 90)
        self.assertEqual(snapshot(self.live)["HDMI-A-1"], self.before["HDMI-A-1"])

    def test_explicit_panel_position_is_not_rewritten(self):
        self.config.write_text('output "eDP-1" { position x=0 y=0; scale 1; }\n')
        pending = self.preview()
        self.assertNotIn("eDP-1", pending["anchors"])
        self.session.restore(pending)
        self.assertEqual(snapshot(self.live), self.before)
