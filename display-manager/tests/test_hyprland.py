from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.state import matches, snapshot, target_states, validate_layout
from backend.hyprland import Hyprland, normalize, render


def monitor(name, index, *, mirror="none", disabled=False):
    return {
        "name": name, "id": index, "make": "Example", "model": "Display", "serial": name,
        "width": 1920, "height": 1080, "refreshRate": 59.951, "scale": 1.25,
        "x": 0, "y": 0, "transform": 0, "disabled": disabled, "mirrorOf": mirror,
        "availableModes": ["1920x1080@59.95Hz", "1920x1080@60.00Hz"],
    }


class HyprlandTest(unittest.TestCase):
    def test_native_group_uses_ipc_ids_and_is_excluded_from_overlap(self):
        detected = normalize([monitor("DP-1", 6), monitor("DP-2", 4, mirror="6"),
                              monitor("DP-3", 0, mirror="6"), monitor("DP-4", 8, disabled=True)])
        state = snapshot(detected)
        self.assertEqual(state["DP-1"]["mode"], "1920x1080@59.951")
        self.assertEqual(state["DP-1"]["width"], 1536)
        self.assertEqual(state["DP-4"], {"enabled": False})
        self.assertEqual(Hyprland(Path("/test")).group(detected),
                         {"source": "DP-1", "targets": ["DP-2", "DP-3"]})
        validate_layout(state)
        self.assertTrue(matches({"DP-2": {**state["DP-2"], "x": 500}}, state))
        self.assertFalse(matches({"DP-2": {**state["DP-2"], "mirror": ""}}, state))

    def test_client_cannot_bypass_layout_validation_with_mirror_flag(self):
        detected = normalize([monitor("DP-1", 1)])
        with self.assertRaisesRegex(ValueError, "Unsupported display setting"):
            target_states(detected, {"DP-1": {"mirror": "DP-2"}})

    def test_managed_rule_must_be_generated_and_loaded(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", {"XDG_CONFIG_HOME": directory}):
            hypr = Hyprland(Path("/test"))
            hypr.path.parent.mkdir()
            state = snapshot(normalize([monitor("DP-1", 1)]))
            configuration, token = render(state)
            hypr.path.write_text(configuration)
            with patch.object(hypr, "loaded_config", return_value=f"{hypr.path}\n{token}"), patch.object(hypr, "errors", return_value=[]):
                self.assertEqual(hypr.config(), (state, configuration))
                hypr.path.write_text(configuration + "-- user changes\n")
                with self.assertRaisesRegex(ValueError, "changed or is not loaded"):
                    hypr.config()
