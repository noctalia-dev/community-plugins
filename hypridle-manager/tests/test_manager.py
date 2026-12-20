"""Exercise configuration transactions without touching a running desktop."""
from pathlib import Path
import json
import tempfile
import unittest
from unittest.mock import patch

import manager


class ManagerTests(unittest.TestCase):
    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.config = directory / "hypridle.conf"
        self.helper = directory / "lock-dpms"
        self.enterContext(patch.multiple(manager, CONFIG=self.config, DIRECTORY=directory,
                                         DISPLAY=self.helper))
        self.enterContext(patch.object(manager, "active_unit", return_value="hypridle.service"))
        self.enterContext(patch.object(manager, "check_environment"))
        self.restart = self.enterContext(patch.object(manager, "restart"))
        manager.initialize()
        self.original = self.config.read_bytes()
        self.policy = dict(manager.DEFAULTS, action="hibernate", dim=True, brightness=0)

    def test_setup_refuses_existing_files(self):
        self.assertTrue(self.helper.stat().st_mode & 0o100)
        with self.assertRaises(ValueError):
            manager.initialize()
        self.assertEqual(self.original, self.config.read_bytes())

    def test_policy_preserves_custom_sleep_hooks(self):
        prefix = manager.GENERAL.replace("loginctl lock-session", "custom-prepare")
        self.config.write_text(prefix + manager.render(manager.DEFAULTS))
        manager.apply(self.policy, manager.DEFAULTS)
        self.assertEqual(manager.read_config(), (prefix, self.policy))
        text = self.config.read_text()
        self.assertIn("timeout = 36000", text)
        self.assertIn("# idle-display 60 0", text)
        self.assertEqual(text.count("ignore_inhibit = true"), 1)
        self.restart.assert_called_once()

    def test_disabled_suspend_and_inhibitor_switch(self):
        self.assertNotIn("systemctl", manager.render(manager.DEFAULTS))
        rules = manager.render(dict(self.policy, action="suspend", respect=False))
        self.assertIn("systemctl suspend", rules)
        self.assertEqual(rules.count("ignore_inhibit = true"), 3)

    def test_reject_invalid_values(self):
        for change in (dict(action="shutdown"), dict(screen=0), dict(lock=True),
                       dict(minutes=5), dict(brightness=101), dict(respect="false"),
                       dict(lock=1.5), dict(minutes=1441), dict(extra=1)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                manager.apply(self.policy | change, manager.DEFAULTS)
        self.restart.assert_not_called()
        self.assertEqual(self.original, self.config.read_bytes())

    def test_numeric_input_from_luau(self):
        decoded = manager.decode_request(json.dumps(dict(self.policy, lock=5.0)))
        self.assertIs(type(decoded["lock"]), int)
        with self.assertRaises(ValueError):
            manager.decode_request(json.dumps(dict(self.policy, lock=5.1)))

    def test_stale_panel_and_hand_edits(self):
        with self.assertRaisesRegex(ValueError, "changed elsewhere"):
            manager.apply(self.policy, self.policy)
        self.config.write_bytes(self.original + b"# manual change\n")
        with self.assertRaisesRegex(ValueError, "edited externally"):
            manager.apply(self.policy, manager.DEFAULTS)
        self.restart.assert_not_called()

    def test_failed_restart_reverts_and_restarts(self):
        self.restart.side_effect = [RuntimeError(), None]
        with self.assertRaisesRegex(RuntimeError, "Previous rules restored"):
            manager.apply(self.policy, manager.DEFAULTS)
        self.assertEqual(self.restart.call_count, 2)
        self.assertEqual(self.original, self.config.read_bytes())
        self.assertEqual(self.original, self.config.with_suffix(".conf.previous").read_bytes())

    def test_noop_save(self):
        manager.apply(manager.DEFAULTS, manager.DEFAULTS)
        self.restart.assert_not_called()

    def test_refuse_symlink(self):
        self.config.unlink()
        self.config.symlink_to(self.helper)
        with self.assertRaisesRegex(ValueError, "regular"):
            manager.read_config()
