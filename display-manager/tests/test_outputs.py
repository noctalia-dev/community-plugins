import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from backend.display_manager import Session, output_view
from backend.hyprland_adapter import HyprlandBackend
from backend.niri import NiriBackend, apply_states
from backend.outputs import check_replacement, enabled, internal, status, usable
from backend.state import identity, snapshot
from backend.sway import SwayBackend
from backend.umbriel_write import UmbrielWritableBackend
from test_display_manager import detected


class OutputTest(unittest.TestCase):
    def setUp(self):
        self.live = {"eDP-1": detected("eDP-1"), "DP-1": detected("DP-1", 1920)}
        self.before = snapshot(self.live)
        self.target = {**self.before, "eDP-1": {"enabled": False}}

    def test_internal_labels_do_not_change_layout_or_inventory(self):
        for name in ("eDP-1", "LVDS-1", "DSI-2"):
            backend = SwayBackend("/test")
            outputs = {name: detected(name)}
            view = output_view(backend, outputs)
            self.assertTrue(view["detected"][name]["isInternal"])
            self.assertEqual(view["detected"][name]["outputStatus"], "active")
            self.assertNotIn("isInternal", outputs[name])
            self.assertNotIn("outputStatus", view["current"][name])
        for name in ("DP-1", "HDMI-A-1", "eDPfake", "Virtual-eDP-1"):
            self.assertFalse(internal(name))

    def test_sleep_mirror_and_incomplete_heads_cannot_replace_panel(self):
        output = self.live["DP-1"]
        self.assertTrue(usable({**output, "powered": None}))
        for changes, expected in [
            ({"powered": False}, "asleep"),
            ({"mirror": "eDP-1"}, "mirrored"),
            ({"kde_replication_source": "eDP-1"}, "mirrored"),
            ({"enabled": True, "current_mode": None}, "incomplete"),
            ({"current_mode": 2}, "incomplete"),
            ({"logical": {**output["logical"], "width": 0}}, "incomplete"),
        ]:
            with self.subTest(changes=changes):
                other = {**output, **changes}
                self.assertTrue(enabled(other))
                self.assertEqual(status(other), expected)
                self.assertFalse(usable(other))
                with self.assertRaisesRegex(ValueError, "replacement"):
                    check_replacement({**self.live, "DP-1": other}, self.before, self.target)

    def test_missing_current_mode_is_visible_but_not_editable_geometry(self):
        self.live["DP-1"]["current_mode"] = 5
        view = output_view(SwayBackend("/fixture"), self.live)
        self.assertEqual(view["detected"]["DP-1"]["outputStatus"], "incomplete")
        self.assertEqual(view["current"]["DP-1"], {"enabled": False})

    def test_planned_enable_does_not_count_as_readback(self):
        self.live["DP-1"].update(current_mode=None, logical=None, powered=False)
        self.assertEqual(status(self.live["DP-1"]), "disabled")
        before = snapshot(self.live)
        check_replacement(self.live, before, self.target, planned=True)
        with self.assertRaisesRegex(ValueError, "replacement"):
            check_replacement(self.live, before, self.target)

    def test_preview_rejects_asleep_replacement_before_timer(self):
        self.live["DP-1"]["powered"] = False
        with (tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, XDG_RUNTIME_DIR=folder),
              patch("backend.display_manager.capture_endpoints", return_value={}),
              patch("backend.display_manager.command") as command):
            backend = SwayBackend("/fixture")
            with patch.object(backend, "outputs", return_value=self.live):
                with self.assertRaisesRegex(ValueError, "replacement"):
                    Session(backend).preview({"eDP-1": {"enabled": False}})
            command.assert_not_called()

    def test_rollback_preserves_panel_if_original_screen_is_asleep(self):
        self.live["DP-1"]["powered"] = False
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, XDG_RUNTIME_DIR=folder):
            backend = SwayBackend("/fixture")
            session = Session(backend)
            pending = {"before": self.target, "desired": self.before,
                       "identities": {n: identity(o) for n, o in self.live.items()}}
            with patch.object(backend, "outputs", return_value=self.live), patch.object(backend, "apply") as apply:
                session.restore(pending)
            apply.assert_not_called()
            self.assertIn("Kept eDP-1 enabled", json.loads(session.status.read_text())["detail"])

    def test_preview_invalid_when_only_remaining_screen_sleeps(self):
        self.live["eDP-1"].update(current_mode=None, logical=None)
        pending = {"before": self.before, "desired": self.target, "files": {},
                   "identities": {n: identity(o) for n, o in self.live.items()}}
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, XDG_RUNTIME_DIR=folder):
            session = Session(NiriBackend("/fixture"))
            with patch.object(session, "detect", return_value=self.live):
                self.assertTrue(session.preview_valid(pending))
                self.live["DP-1"]["powered"] = False
                self.assertFalse(session.preview_valid(pending))

    def test_niri_rechecks_live_geometry_before_off(self):
        self.live["DP-1"]["logical"]["height"] = 0
        with patch("backend.niri.output_command") as send:
            with self.assertRaisesRegex(ValueError, "replacement"):
                apply_states(self.target, self.before, ["eDP-1"], read_outputs=lambda: self.live)
            send.assert_not_called()

    def test_hyprland_waits_for_new_screen_before_disabling_old(self):
        backend = HyprlandBackend(Path("/fixture"))
        self.live["DP-1"].update(current_mode=None, logical=None)
        with (patch.object(backend, "outputs", return_value=self.live),
              patch.object(backend.hypr, "apply") as send, patch("backend.verification.time.sleep")):
            with self.assertRaisesRegex(ValueError, "replacement"):
                backend.apply(self.target, snapshot(self.live), ["eDP-1", "DP-1"])
            send.assert_called_once_with(self.target, ["DP-1"])

    def test_umbriel_external_sleep_during_dry_run_blocks_off(self):
        backend = UmbrielWritableBackend("/fixture")
        for output in self.live.values():
            output.update(enabled=True, powered=True)
        asleep = {**self.live, "DP-1": {**self.live["DP-1"], "powered": False}}
        with (patch.object(backend, "outputs", side_effect=[self.live, asleep]),
              patch("backend.umbriel_write.command") as send):
            with self.assertRaisesRegex(ValueError, "replacement"):
                backend.apply(self.target, self.before, ["eDP-1"])
            send.assert_called_once()
            self.assertIn("--dryrun", send.call_args.args)
