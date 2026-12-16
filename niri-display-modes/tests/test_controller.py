import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

path = Path(__file__).parents[1] / "controller.py"
spec = importlib.util.spec_from_file_location("controller", path)
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)


def screen(name, x, y, active=True, serial=None):
    return {"name": name, "make": "Example", "model": name, "serial": serial,
            "logical": {"x": x, "y": y} if active else None}


class ControllerTests(unittest.TestCase):
    def setUp(self):
        self.screens = {"eDP-1": screen("eDP-1", 0, 1080), "HDMI-A-2": screen("HDMI-A-2", 0, 0)}
        self.saved = []
        self.actions = []
        self.patches = [patch.object(c, "outputs", side_effect=lambda: self.screens),
                        patch.object(c, "load_config", return_value={}),
                        patch.object(c, "save_config", side_effect=lambda config: self.saved.append(config)),
                        patch.object(c, "notify")]
        for p in self.patches:
            p.start()
            self.addCleanup(p.stop)
        self.controller = c.Controller()
        self.controller.output = self.output
        self.controller.start_mirror = lambda source, target: self.actions.append(("mirror", source, target))
        self.controller.stop_mirror = lambda: self.actions.append(("stop",))

    def output(self, name, action, *args):
        self.actions.append((name, action, *args))
        if action == "off":
            self.screens[name]["logical"] = None
        elif action == "on" and not self.screens[name]["logical"]:
            self.screens[name]["logical"] = {"x": 0, "y": 0}
        elif action == "position":
            self.screens[name]["logical"] = {"x": args[1], "y": args[2]}

    def test_external_mode_enables_target_before_disabling_internal(self):
        self.controller.select("external", "HDMI-A-2")
        self.assertLess(self.actions.index(("HDMI-A-2", "on")), self.actions.index(("eDP-1", "off")))
        self.assertEqual(self.saved[0]["mode"], "external")
        self.assertEqual(self.saved[0]["layout"]["eDP-1"], {"x": 0, "y": 1080})

    def test_enable_failure_never_disables_laptop_or_saves(self):
        self.controller.enable = lambda _: (_ for _ in ()).throw(c.DisplayError("display failed"))
        with self.assertRaises(c.DisplayError):
            self.controller.select("external", "HDMI-A-2")
        self.assertNotIn(("eDP-1", "off"), self.actions)
        self.assertFalse(self.saved)

    def test_duplicate_failure_is_not_saved(self):
        self.controller.start_mirror = lambda *_: (_ for _ in ()).throw(c.DisplayError("mirror failed"))
        with self.assertRaises(c.DisplayError):
            self.controller.select("duplicate", "HDMI-A-2")
        self.assertFalse(self.saved)
        self.assertIsNone(self.controller.mode)

    def test_unplug_recovers_internal_and_replug_restores_saved_mode(self):
        self.controller.select("external", "HDMI-A-2")
        target = self.screens.pop("HDMI-A-2")
        self.controller.reconcile()
        self.assertTrue(self.screens["eDP-1"]["logical"])
        self.assertEqual(self.controller.mode, "internal")
        self.screens["HDMI-A-2"] = target
        self.controller.reconcile()
        self.assertEqual(self.controller.mode, "external")
        self.assertIsNone(self.screens["eDP-1"]["logical"])
        self.assertEqual(len(self.saved), 1)

    def test_different_monitor_on_same_port_is_not_restored(self):
        self.controller.select("duplicate", "HDMI-A-2")
        self.screens["HDMI-A-2"]["model"] = "different"
        self.controller.reconcile()
        self.assertEqual(self.controller.mode, "internal")
        self.assertEqual(self.actions.count(("mirror", "eDP-1", "HDMI-A-2")), 1)

    def test_serial_can_move_to_another_connector(self):
        info = screen("display", 0, 0, serial="123")
        saved = c.identity("HDMI-A-2", info)
        self.assertEqual(c.match_external(saved, {"DP-1": info}), "DP-1")
        self.assertIsNone(c.match_external(saved, {"DP-1": info, "DP-2": info}))

    def test_invalid_output_never_changes_display(self):
        with self.assertRaises(c.DisplayError):
            self.controller.select("external", "eDP-1")
        self.assertEqual(self.actions, [])

    def test_recovery_does_not_erase_preference(self):
        self.controller.select("external", "HDMI-A-2")
        self.controller.dispatch({"action": "recover"})
        self.assertTrue(self.screens["eDP-1"]["logical"])
        self.assertEqual(self.controller.config["mode"], "external")

    def test_emergency_recovery_works_without_daemon(self):
        self.screens["eDP-1"]["logical"] = None
        def fake_run(*args, **kwargs):
            self.assertEqual(args[-2:], ("eDP-1", "on"))
            self.screens["eDP-1"]["logical"] = {"x": 0, "y": 0}
        with patch.object(c, "run", side_effect=fake_run):
            self.assertTrue(c.emergency_recover()["ok"])

    def test_external_change_invalidates_reported_mode(self):
        self.controller.select("external", "HDMI-A-2")
        self.screens["eDP-1"]["logical"] = {"x": 0, "y": 0}
        self.assertIsNone(self.controller.status()["mode"])
        self.assertEqual(self.controller.status()["saved_mode"], "external")

    def test_output_that_refuses_to_turn_off_is_not_saved(self):
        original = self.controller.output
        def refuse_off(name, action, *args):
            if action != "off":
                original(name, action, *args)
        self.controller.output = refuse_off
        with self.assertRaisesRegex(c.DisplayError, "did not turn off"):
            self.controller.select("internal", "HDMI-A-2")
        self.assertFalse(self.saved)


if __name__ == "__main__":
    unittest.main()
