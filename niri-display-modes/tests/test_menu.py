import importlib.util
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

PLUGIN = Path(__file__).parents[1]
sys.path.insert(0, str(PLUGIN))
spec = importlib.util.spec_from_file_location("menu", PLUGIN / "menu.py")
menu = importlib.util.module_from_spec(spec)
spec.loader.exec_module(menu)


class MenuTests(unittest.TestCase):
    def test_multi_monitor_asks_for_target_and_applies_choice(self):
        state = {"ok": True, "outputs": [{"name": "HDMI-A-2"}, {"name": "DP-1"}], "mode": None}
        with patch.object(menu, "request", side_effect=[state, {"ok": True}]) as request, \
             patch.object(menu, "choose", side_effect=["DP-1", "Duplicate"]) as choose:
            self.assertEqual(menu.main(), 0)
        self.assertEqual(choose.call_count, 2)
        request.assert_called_with({"action": "select", "mode": "duplicate", "target": "DP-1"})

    def test_cancel_does_not_change_displays(self):
        state = {"ok": True, "outputs": [{"name": "HDMI-A-2"}], "mode": None}
        with patch.object(menu, "request", return_value=state) as request, \
             patch.object(menu, "choose", return_value=None):
            self.assertEqual(menu.main(), 0)
        self.assertEqual(request.call_count, 1)

    def test_unavailable_controller_notifies(self):
        with patch.object(menu, "request", return_value={"ok": False, "error": "offline"}), \
             patch.object(menu, "notify") as notify:
            self.assertEqual(menu.main(), 1)
        notify.assert_called_once_with("offline", True)


if __name__ == "__main__":
    unittest.main()
