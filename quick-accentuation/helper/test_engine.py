#!/usr/bin/env python3
"""Unit tests for the Quick Accentuation gesture engine.

Run with:  python3 -m unittest discover -s helper -p 'test_*.py' -v
"""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parent / "quick-accentuation-daemon.py"
spec = importlib.util.spec_from_file_location("quick_accentuation_daemon", MODULE_PATH)
assert spec and spec.loader
daemon = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = daemon
spec.loader.exec_module(daemon)

KEY_A = daemon.CHAR_TO_CODE["a"]
KEY_E = daemon.CHAR_TO_CODE["e"]
KEY_B = daemon.CHAR_TO_CODE["b"]
KEY_SPACE = daemon.KEY_SPACE
KEY_ESC = daemon.KEY_ESC
KEY_SHIFT = daemon.KEY_LEFTSHIFT
DOWN = daemon.KEY_DOWN
UP = daemon.KEY_UP
REPEAT = daemon.KEY_REPEAT


class FakeSink:
    def __init__(self):
        self.actions: list[tuple] = []
        self.logs: list[str] = []
        self.panel_state = ""

    def open_panel(self, trigger, variants, index):
        self.actions.append(("open", trigger, list(variants), index))
        self.panel_state = "opening"

    def cycle_panel(self, index):
        self.actions.append(("cycle", index))

    def close_panel(self):
        self.actions.append(("close",))
        self.panel_state = "closed"

    def inject(self, text, backspaces):
        self.actions.append(("inject", text, backspaces))

    def read_panel_state(self):
        return self.panel_state

    def write_panel_state(self, value):
        self.panel_state = value

    def log(self, msg):
        self.logs.append(msg)

    def kinds(self):
        return [action[0] for action in self.actions]


def make_engine(hold_ms=350, window_ms=650, variants=None, triggers=("a", "e")):
    settings = daemon.Settings(
        hold_ms=hold_ms,
        window_ms=window_ms,
        triggers=tuple(triggers),
        variants={"a": ["à", "á", "â"], "e": ["è", "é"]} if variants is None else variants,
        backspace=True,
        focus_delay_ms=0,
    )
    sink = FakeSink()
    return daemon.Engine(settings, sink), sink


def press(engine, code, now):
    engine.on_key(code, DOWN, now)


def release(engine, code, now):
    engine.on_key(code, UP, now)


class TextApp:
    """Models what the focused application receives, including the first
    Space leak (the daemon is non-grabbing, so that keydown reaches the app
    before the panel can open)."""

    def __init__(self):
        self.buffer = ""

    def type_text(self, text):
        self.buffer += text

    def backspace(self, count):
        if count > 0:
            self.buffer = self.buffer[:-count]

    def apply_injection(self, text, backspaces):
        self.backspace(backspaces)
        self.type_text(text)


class FakeSinkWithApp(FakeSink):
    def __init__(self, app):
        super().__init__()
        self.app = app

    def inject(self, text, backspaces):
        super().inject(text, backspaces)
        self.app.apply_injection(text, backspaces)


class TextReplacementTests(unittest.TestCase):
    def test_accent_replaces_original_letter_and_leaked_space(self):
        app = TextApp()
        settings = daemon.Settings(
            hold_ms=350,
            window_ms=650,
            triggers=("a",),
            variants={"a": ["à", "á", "â"]},
            backspace=True,
            focus_delay_ms=0,
        )
        sink = FakeSinkWithApp(app)
        engine = daemon.Engine(settings, sink)

        app.type_text("a")  # trigger keydown reaches the app
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        app.type_text(" ")  # first Space leaks before the panel opens
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        press(engine, KEY_SPACE, 0.50)  # captured by the panel, no app space
        release(engine, KEY_A, 0.60)

        self.assertEqual(app.buffer, "á")

    def test_uppercase_accent_replaces_uppercase_letter(self):
        app = TextApp()
        settings = daemon.Settings(
            hold_ms=350,
            window_ms=650,
            triggers=("a",),
            variants={"a": ["à", "á"]},
            backspace=True,
            focus_delay_ms=0,
        )
        sink = FakeSinkWithApp(app)
        engine = daemon.Engine(settings, sink)

        press(engine, KEY_SHIFT, 0.0)
        app.type_text("A")
        press(engine, KEY_A, 0.01)
        release(engine, KEY_SHIFT, 0.02)
        engine.tick(0.36)
        app.type_text(" ")
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.50)

        self.assertEqual(app.buffer, "À")

    def test_repeats_leave_extra_chars_but_never_delete_word(self):
        app = TextApp()
        settings = daemon.Settings(
            hold_ms=350,
            window_ms=650,
            triggers=("a",),
            variants={"a": ["à"]},
            backspace=True,
            focus_delay_ms=0,
        )
        sink = FakeSinkWithApp(app)
        engine = daemon.Engine(settings, sink)

        # "hol" already typed, then user holds 'a' and gets auto-repeats.
        app.type_text("hol")
        app.type_text("a")
        press(engine, KEY_A, 0.0)
        app.type_text("a")
        engine.on_key(KEY_A, REPEAT, 0.10)
        app.type_text("a")
        engine.on_key(KEY_A, REPEAT, 0.20)
        engine.tick(0.36)
        app.type_text(" ")
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.50)

        # Only leaked space + last trigger char replaced. Extra repeat chars
        # remain, but the word prefix "hol" must be untouched.
        self.assertEqual(app.buffer, "holaaà")


class GestureTests(unittest.TestCase):
    def test_hold_space_release_injects_first_variant(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)  # HOLD OK -> ARMED
        press(engine, KEY_SPACE, 0.40)
        self.assertEqual(sink.kinds(), ["open"])
        self.assertEqual(sink.actions[0], ("open", "a", ["à", "á", "â"], 1))
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.60)

        self.assertEqual(sink.kinds(), ["open", "close", "inject"])
        self.assertEqual(sink.actions[-1], ("inject", "à", 2))
        self.assertEqual(engine.state, engine.IDLE)

    def test_cycle_uses_authoritative_index(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        press(engine, KEY_SPACE, 0.50)
        press(engine, KEY_SPACE, 0.60)
        self.assertEqual([a for a in sink.actions if a[0] == "cycle"], [("cycle", 2), ("cycle", 3)])

        sink.panel_state = "open"
        engine.tick(0.61)
        release(engine, KEY_A, 0.70)
        self.assertEqual(sink.actions[-1], ("inject", "â", 2))

    def test_cycle_wraps_to_first(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)  # open, index 0
        for i in range(3):
            press(engine, KEY_SPACE, 0.50 + i * 0.01)  # 1, 2, 0
        cycles = [a for a in sink.actions if a[0] == "cycle"]
        self.assertEqual(cycles, [("cycle", 2), ("cycle", 3), ("cycle", 1)])

    def test_space_before_hold_cancels_and_cannot_reactivate(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        press(engine, KEY_SPACE, 0.10)  # too early
        self.assertEqual(engine.state, engine.LATCH)
        engine.tick(0.50)
        press(engine, KEY_SPACE, 0.60)  # repeated space must not arm
        press(engine, KEY_SPACE, 0.70)
        self.assertNotIn("open", sink.kinds())
        release(engine, KEY_A, 0.80)
        self.assertEqual(engine.state, engine.IDLE)

    def test_space_after_window_cancels_and_cannot_reactivate(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)  # ARMED at 0.36
        engine.tick(1.02)  # window (0.65s) expired -> LATCH
        press(engine, KEY_SPACE, 1.03)
        press(engine, KEY_SPACE, 1.20)
        self.assertNotIn("open", sink.kinds())
        release(engine, KEY_A, 1.30)
        self.assertEqual(engine.state, engine.IDLE)

        # A brand-new gesture still works.
        press(engine, KEY_A, 2.00)
        engine.tick(2.36)
        press(engine, KEY_SPACE, 2.40)
        self.assertIn("open", sink.kinds())

    def test_first_space_exactly_at_window_boundary_is_allowed(self):
        engine, sink = make_engine(hold_ms=350, window_ms=650)
        press(engine, KEY_A, 0.0)
        engine.tick(0.35)  # ARMED at 0.35
        press(engine, KEY_SPACE, 1.00)  # exactly 650ms later
        self.assertIn("open", sink.kinds())

    def test_trigger_released_without_space_does_nothing(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        release(engine, KEY_A, 0.50)
        self.assertEqual(sink.actions, [])
        self.assertEqual(engine.state, engine.IDLE)

    def test_quick_tap_does_nothing(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        release(engine, KEY_A, 0.08)
        self.assertEqual(sink.actions, [])
        self.assertEqual(engine.state, engine.IDLE)

    def test_escape_cancels_without_injection(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        press(engine, KEY_ESC, 0.50)
        self.assertEqual(engine.state, engine.LATCH)
        release(engine, KEY_A, 0.60)
        self.assertEqual(sink.kinds(), ["open", "close"])
        self.assertNotIn("inject", sink.kinds())

    def test_external_panel_close_cancels_injection(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        sink.panel_state = "closed"  # outside click / host dismissal
        engine.tick(0.42)
        self.assertEqual(engine.state, engine.IDLE)
        release(engine, KEY_A, 0.50)
        self.assertNotIn("inject", sink.kinds())

    def test_fast_release_before_panel_marks_open_still_injects(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        # panel still says "opening": the user released immediately
        release(engine, KEY_A, 0.41)
        self.assertEqual(sink.actions[-1], ("inject", "à", 2))

    def test_trigger_repeats_do_not_expand_backspace(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.on_key(KEY_A, REPEAT, 0.10)
        engine.on_key(KEY_A, REPEAT, 0.20)
        engine.tick(0.36)
        engine.on_key(KEY_A, REPEAT, 0.37)
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.50)
        # Only the leaked space + the original trigger char are replaced.
        # Auto-repeat chars may remain in the app; deleting by an unreliable
        # evdev repeat count can eat into the previous word.
        self.assertEqual(sink.actions[-1], ("inject", "à", 2))

    def test_space_repeat_does_not_cycle(self):
        engine, sink = make_engine()
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        engine.on_key(KEY_SPACE, REPEAT, 0.41)
        engine.on_key(KEY_SPACE, REPEAT, 0.42)
        self.assertNotIn("cycle", sink.kinds())

    def test_uppercase_trigger_uses_uppercase_variants(self):
        engine, sink = make_engine()
        press(engine, KEY_SHIFT, 0.0)
        press(engine, KEY_A, 0.01)
        release(engine, KEY_SHIFT, 0.02)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        self.assertEqual(sink.actions[0], ("open", "A", ["À", "Á", "Â"], 1))
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.50)
        self.assertEqual(sink.actions[-1], ("inject", "À", 2))

    def test_shift_is_tracked_across_gestures(self):
        engine, sink = make_engine()
        press(engine, KEY_SHIFT, 0.0)
        release(engine, KEY_SHIFT, 0.01)
        press(engine, KEY_A, 0.02)
        engine.tick(0.40)
        press(engine, KEY_SPACE, 0.45)
        self.assertEqual(sink.actions[0][1], "a")

    def test_non_trigger_key_is_ignored(self):
        engine, sink = make_engine()
        press(engine, KEY_B, 0.0)
        engine.tick(0.50)
        press(engine, KEY_SPACE, 0.60)
        release(engine, KEY_B, 0.70)
        self.assertEqual(sink.actions, [])
        self.assertEqual(engine.state, engine.IDLE)

    def test_trigger_not_in_settings_is_ignored(self):
        engine, sink = make_engine(triggers=("e",))
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        self.assertEqual(sink.actions, [])

    def test_missing_variants_fall_back_to_base_letter(self):
        engine, sink = make_engine(variants={})
        press(engine, KEY_A, 0.0)
        engine.tick(0.36)
        press(engine, KEY_SPACE, 0.40)
        sink.panel_state = "open"
        engine.tick(0.41)
        release(engine, KEY_A, 0.50)
        self.assertEqual(sink.actions[-1], ("inject", "a", 2))


class SettingsTests(unittest.TestCase):
    def test_loads_plugin_settings_from_noctalia_toml(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings_path = Path(tmp) / "settings.toml"
            settings_path.write_text(
                "\n".join([
                    '[plugin_settings."fagdev07/quick-accentuation"]',
                    "hold_ms = 500",
                    "activation_window_ms = 900",
                    'triggers = "e,i"',
                ]),
                encoding="utf-8",
            )
            missing_config = Path(tmp) / "does-not-exist.json"
            missing_triggers = Path(tmp) / "does-not-exist.conf"
            settings = daemon.load_settings(
                settings_path=settings_path,
                config_path=missing_config,
                triggers_path=missing_triggers,
            )
            self.assertEqual(settings.hold_ms, 500)
            self.assertEqual(settings.window_ms, 900)
            self.assertEqual(settings.triggers, ("e", "i"))

    def test_helper_json_overrides_plugin_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings_path = Path(tmp) / "settings.toml"
            settings_path.write_text(
                '[plugin_settings."fagdev07/quick-accentuation"]\nhold_ms = 500\n',
                encoding="utf-8",
            )
            config_path = Path(tmp) / "config.json"
            config_path.write_text(
                json.dumps({
                    "hold_ms": 200,
                    "activation_window_ms": 400,
                    "triggers": "a,o",
                    "focus_delay_ms": 90,
                    "backspace_before_inject": False,
                }),
                encoding="utf-8",
            )
            settings = daemon.load_settings(
                settings_path=settings_path,
                config_path=config_path,
                triggers_path=Path(tmp) / "does-not-exist.conf",
            )
            self.assertEqual(settings.hold_ms, 200)
            self.assertEqual(settings.window_ms, 400)
            self.assertEqual(settings.triggers, ("a", "o"))
            self.assertEqual(settings.focus_delay_ms, 90)
            self.assertFalse(settings.backspace)

    def test_invalid_values_are_clamped(self):
        with tempfile.TemporaryDirectory() as tmp:
            config_path = Path(tmp) / "config.json"
            config_path.write_text(
                json.dumps({"hold_ms": 1, "activation_window_ms": 999999}),
                encoding="utf-8",
            )
            settings = daemon.load_settings(
                settings_path=Path(tmp) / "missing.toml",
                config_path=config_path,
            )
            self.assertEqual(settings.hold_ms, 50)
            self.assertEqual(settings.window_ms, 10000)

    def test_triggers_conf_takes_precedence(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings_path = Path(tmp) / "settings.toml"
            settings_path.write_text(
                '[plugin_settings."fagdev07/quick-accentuation"]\nhold_ms = 500\n',
                encoding="utf-8",
            )
            triggers_path = Path(tmp) / "triggers.conf"
            triggers_path.write_text(
                "l=!,+,|\na=\\u00e1,\\u00e0\n",
                encoding="utf-8",
            )
            settings = daemon.load_settings(
                settings_path=settings_path,
                config_path=Path(tmp) / "does-not-exist.json",
                triggers_path=triggers_path,
            )
            self.assertEqual(settings.triggers, ("l", "a"))
            self.assertEqual(settings.variants["l"], ["!", "+", "|"])
            # \\uXXXX escapes decode back to the real characters.
            self.assertEqual(settings.variants["a"], ["á", "à"])

    def test_single_instance_lock_rejects_second_holder(self):
        with tempfile.TemporaryDirectory() as tmp:
            lock_path = Path(tmp) / "helper.lock"
            try:
                self.assertTrue(daemon.acquire_single_instance_lock(lock_path))
                self.assertFalse(daemon.acquire_single_instance_lock(lock_path))
            finally:
                daemon.release_single_instance_lock()
            # Releasing lets a fresh holder in again.
            self.assertTrue(daemon.acquire_single_instance_lock(lock_path))
            daemon.release_single_instance_lock()

    def test_parse_triggers_accepts_string_and_list(self):
        self.assertEqual(daemon.parse_triggers("a, e ,i"), ("a", "e", "i"))
        self.assertEqual(daemon.parse_triggers(["A", "o"]), ("a", "o"))
        self.assertIsNone(daemon.parse_triggers(""))
        self.assertIsNone(daemon.parse_triggers(123))

    def test_variants_file_is_shared_and_complete(self):
        variants = daemon.load_variants()
        self.assertIn("a", variants)
        self.assertIn("n", variants)
        self.assertGreaterEqual(len(variants["a"]), 8)

    def test_capability_bit_reads_sysfs_words(self):
        # Low word is the last one; bit 30 lives there.
        caps = "402000007 ff803078f800d001 feffffdfffcfffff fffffffffffffffe"
        self.assertTrue(daemon._capability_bit(caps, 30))
        self.assertTrue(daemon._capability_bit(caps, 57))
        self.assertFalse(daemon._capability_bit(caps, 0))
        self.assertFalse(daemon._capability_bit("0", 30))


class PathTests(unittest.TestCase):
    def test_noctalia_state_home_respects_env(self):
        old = os.environ.get("NOCTALIA_STATE_HOME")
        try:
            os.environ["NOCTALIA_STATE_HOME"] = "/tmp/custom-noctalia"
            self.assertEqual(daemon.noctalia_state_home(), Path("/tmp/custom-noctalia"))
        finally:
            if old is None:
                os.environ.pop("NOCTALIA_STATE_HOME", None)
            else:
                os.environ["NOCTALIA_STATE_HOME"] = old


if __name__ == "__main__":
    unittest.main(verbosity=2)
