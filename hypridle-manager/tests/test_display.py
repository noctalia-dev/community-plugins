"""All monitor, session and timer operations are simulated."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import call, patch

import display


class DisplayTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.saved = root / "brightness"
        self.pending = root / "token"
        config = root / "hypridle.conf"
        config.write_text("# idle-display 90 15\n")
        self.enterContext(patch.multiple(display, SAVED=self.saved, PENDING=self.pending, CONFIG=config))
        self.enterContext(patch.dict(os.environ, XDG_SESSION_ID="test"))
        self.timer = self.enterContext(patch.object(display.subprocess, "Popen"))
        self.run = self.enterContext(patch.object(display, "command", side_effect=self.command))
        self.state = "yes"

    def command(self, program, *args):
        if program == "loginctl":
            return self.state
        if program == "ddcutil" and args[0] == "getvcp":
            return "VCP 10 C 160 200"
        return ""

    def test_dim_and_restore_once(self):
        display.dispatch("lock")
        display.dispatch("dim")
        self.assertEqual(self.timer.call_args.args[0][-1], "90")
        self.assertEqual(self.saved.read_text(), "160")
        display.dispatch("wake")
        self.assertTrue(self.saved.exists())
        display.dispatch("unlock")
        display.dispatch("unlock")
        self.assertFalse(self.saved.exists())
        writes = [c for c in self.run.call_args_list if c.args[:2] == ("ddcutil", "setvcp")]
        self.assertEqual(writes, [call("ddcutil", "setvcp", "10", "30"),
                                  call("ddcutil", "setvcp", "10", "160")])

    def test_timer_and_wake(self):
        display.dispatch("lock")
        token = self.pending.read_text()
        display.dispatch("timer", "obsolete")
        self.assertTrue(self.pending.exists())
        display.dispatch("timer", token)
        self.run.assert_called_with("wlopm", "--off", "*")
        display.dispatch("wake")
        self.run.assert_any_call("wlopm", "--on", "*")
        display.dispatch("timer", token)
        self.assertEqual(self.run.call_args_list.count(call("wlopm", "--off", "*")), 1)

    def test_stale_timer_and_unlocked_idle(self):
        display.dispatch("lock")
        token = self.pending.read_text()
        display.dispatch("wake")
        display.dispatch("timer", token)
        self.state = "no"
        display.dispatch("idle")
        self.assertNotIn(call("wlopm", "--off", "*"), self.run.call_args_list)

    def test_no_brightening_or_disabled_dimming(self):
        display.dim(None)
        self.run.assert_not_called()
        display.dim(90)
        self.assertFalse(self.saved.exists())

    def test_failed_restore_is_retryable(self):
        self.saved.write_text("80")
        self.run.side_effect = [None, ""]
        display.restore()
        self.assertTrue(self.saved.exists())
        display.restore()
        self.assertFalse(self.saved.exists())
