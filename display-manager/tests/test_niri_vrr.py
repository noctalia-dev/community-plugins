from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.config_editor import Config
from backend.display_manager import layout_token
from backend.niri import NiriBackend
from backend.state import save_values, snapshot, target_states


def active_head(vrr_active):
    return {
        "name": "DP-1", "make": "Vendor", "model": "Display", "serial": "1",
        "modes": [{"width": 1920, "height": 1080, "refresh_rate": 60000, "is_preferred": True}],
        "current_mode": 0, "vrr_supported": True, "vrr_enabled": vrr_active,
        "logical": {"x": 0, "y": 0, "width": 1920, "height": 1080, "scale": 1.0, "transform": "Normal"},
    }


class NiriVrrSafetyTest(unittest.TestCase):
    def test_current_activity_is_visible_but_excluded_from_saved_and_rollback_state(self):
        backend = NiriBackend("/fixture/niri.sock")
        self.assertFalse(backend.can_edit_vrr)
        inventory = {"DP-1": active_head(False)}
        with patch("backend.niri.outputs", return_value=inventory):
            inactive = backend.outputs()
            inventory["DP-1"]["vrr_enabled"] = True
            active = backend.outputs()
        self.assertFalse(inactive["DP-1"]["vrr_enabled"])
        self.assertTrue(active["DP-1"]["vrr_enabled"])
        self.assertNotIn("vrr", snapshot(active)["DP-1"])
        self.assertEqual(snapshot(inactive), snapshot(active))
        self.assertEqual(layout_token(backend, inactive, snapshot(inactive)),
                         layout_token(backend, active, snapshot(active)))

    def test_runtime_edits_to_unknown_vrr_policy_are_rejected(self):
        backend = NiriBackend("/fixture/niri.sock")
        with patch("backend.niri.outputs", return_value={"DP-1": active_head(False)}):
            detected = backend.outputs()
        for vrr in (False, True):
            edits = {"DP-1": {"vrr": vrr}}
            before, desired = target_states(detected, edits, check_layout=False)
            with self.assertRaisesRegex(ValueError, "original policy"):
                backend.prepare_layout(desired, None, before, edits)

    def test_saving_an_unrelated_layout_preserves_the_kdl_on_demand_policy(self):
        backend = NiriBackend("/fixture/niri.sock")
        with patch("backend.niri.outputs", return_value={"DP-1": active_head(False)}):
            detected = backend.outputs()
        edits = {"DP-1": {"scale": 1.25}}
        before, desired = target_states(detected, edits, check_layout=False)
        backend.prepare_layout(desired, None, before, edits)
        stored = save_values(desired["DP-1"], before["DP-1"], detected["DP-1"])
        self.assertNotIn("vrr", stored)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "config.kdl"
            path.write_text('output "DP-1" {\n    variable-refresh-rate on-demand=true\n}\n')
            updates, approvals = Config(path).plan({"DP-1": stored}, detected)
            self.assertEqual(approvals, [f'{path} · DP-1 → "Vendor Display 1"'])
            self.assertIn("variable-refresh-rate on-demand=true", updates[path])
            self.assertIn("scale 1.25", updates[path])
