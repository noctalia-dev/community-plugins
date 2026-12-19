import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session
from backend.niri import NiriBackend, output_action
from backend.state import snapshot, target_states
from test_display_manager import detected


class NiriEnableRotationTest(unittest.TestCase):
    def test_numeric_serde_rotations_round_trip_into_editable_layout(self):
        for rotation in ("90", "180", "270"):
            with self.subTest(rotation=rotation):
                output = detected("DP-1")
                output["logical"]["transform"] = rotation
                before, wanted = target_states({"DP-1": output}, {"DP-1": {"x": 42}})
                self.assertEqual(before["DP-1"]["transform"], rotation)
                self.assertEqual(wanted["DP-1"]["transform"], rotation)
                self.assertEqual(output_action("transform", rotation), {"Transform": {"transform": rotation}})

    def simulate_enable(self, external=False, lose_reply=False):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {"XDG_RUNTIME_DIR": folder}):
            backend = NiriBackend(str(Path(folder) / "niri.sock"))
            session = Session(backend)
            panel = detected("eDP-1")
            external_head = detected("DP-1", 4000)
            live = {"eDP-1": panel, "DP-1": {**external_head, "logical": None, "current_mode": None}}
            commands = []

            def ipc(name, *args):
                self.assertEqual(name, "DP-1")
                commands.append(args)
                if args == ("on",):
                    self.assertIn({"enabled": True}, session.pending()["steps"][name])
                    live[name] = external_head
                    if lose_reply:
                        # Exact final state without observed ownership belongs to no checkpoint.
                        live[name]["logical"]["x"] = 1920
                        raise ValueError("lost On reply")
                elif args == ("off",):
                    live[name] = {**external_head, "logical": None, "current_mode": None}
                elif args[0] == "position":
                    x, y = args[-2:]
                    steps = session.pending()["steps"][name]
                    self.assertTrue(any(step.get("x") == 4000 and step.get("enabled") for step in steps))
                    self.assertTrue(any(step.get("x") == x and step.get("mode") and step.get("enabled")
                                        for step in steps))
                    live[name]["logical"].update(x=x, y=y)
                    if external:
                        live[name]["logical"]["scale"] = 1.5
                    raise ValueError("lost position reply")
                else:
                    raise AssertionError(f"Unexpected IPC {args}")

            with (patch.object(backend, "outputs", return_value=live),
                  patch("backend.niri.outputs", return_value=live),
                  patch.object(backend, "stage_config", return_value=([], {})),
                  patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"), patch("backend.display_manager.command"),
                  patch.object(Session, "stop_timer"), patch("backend.niri.output_command", side_effect=ipc)):
                with self.assertRaisesRegex(ValueError, "lost"):
                    session.preview({"DP-1": {"enabled": True, "x": 1920}})
            return snapshot(live), commands, json.loads(session.status.read_text())

    def test_failed_enable_after_an_owned_intermediate_position_disables_new_head(self):
        post, commands, result = self.simulate_enable()
        self.assertTrue(post["eDP-1"]["enabled"])
        self.assertFalse(post["DP-1"]["enabled"])
        self.assertEqual(commands[-1], ("off",))
        self.assertEqual(result["status"], "restored")

    def test_external_edit_on_new_head_prevents_disabling_it(self):
        post, commands, result = self.simulate_enable(external=True)
        self.assertTrue(post["DP-1"]["enabled"])
        self.assertEqual(post["DP-1"]["scale"], 1.5)
        self.assertNotIn(("off",), commands)
        self.assertIn("Preserved newer settings", result["detail"])

    def test_exact_desired_layout_without_completed_on_checkpoint_is_left_alone(self):
        post, commands, result = self.simulate_enable(lose_reply=True)
        self.assertTrue(post["DP-1"]["enabled"])
        self.assertEqual(commands, [("on",)])
        self.assertIn("Preserved newer settings", result["detail"])
