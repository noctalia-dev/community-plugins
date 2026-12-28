from contextlib import ExitStack
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session, main
from backend.hyprland_adapter import HyprlandBackend
from backend.matching import ProfileIssue, match_connectors, preset, resolve_profile, saved_layout
from backend.niri import NiriBackend
from backend.profiles import profile_request
from test_display_manager import detected


def entry(connector, serial, **state):
    return {"connector": connector, "make": "Example", "model": "Panel", "serial": serial, "state": state}


def screen(connector, serial, x=0):
    return {**detected(connector, x), "serial": serial}


class MatchingTest(unittest.TestCase):
    def test_swapped_ports_remap_mirror_and_strip_inapplicable_vrr_without_mutation(self):
        profile = {"displays": {"a": entry("HDMI-1", "a", x=0, vrr=True),
                                "b": entry("DP-1", "b", x=1920, vrrPolicy="always")},
                   "duplication": {"source": "HDMI-1", "targets": ["DP-1"]}}
        live = {"DP-1": screen("DP-1", "a"), "HDMI-1": screen("HDMI-1", "b")}
        edits, group, coverage = saved_layout(profile, live, vrr_edit=False)
        self.assertEqual(edits, {"DP-1": {"x": 0}, "HDMI-1": {"x": 1920}})
        self.assertEqual(group, {"source": "DP-1", "targets": ["HDMI-1"]})
        self.assertFalse(coverage)
        self.assertTrue(profile["displays"]["a"]["state"]["vrr"])

    def test_no_cross_port_guess_for_missing_or_placeholder_serial(self):
        for serial in (None, "", "Unknown", "0x00000000", "0", "n/a"):
            with self.subTest(serial=serial):
                entries = {"old": entry("old", serial)}
                self.assertEqual(match_connectors(entries, {"new": screen("new", serial)}), {})
                self.assertEqual(match_connectors(entries, {"old": screen("old", serial)}), {"old": "old"})

    def test_connector_alone_or_changed_model_cannot_match(self):
        for model in (None, "Unknown", "n/a", "Different"):
            saved = entry("DP-1", None)
            if model != "Different":
                saved["model"] = model
            live = dict(screen("DP-1", None), model=model)
            self.assertEqual(match_connectors({"a": saved}, {"DP-1": live}), {})

    def test_serial_without_manufacturer_cannot_move(self):
        saved = dict(entry("old", "abc"), make=None)
        live = dict(screen("new", "abc"), make=None)
        self.assertEqual(match_connectors({"a": saved}, {"new": live}), {})

    def test_duplicate_serial_cannot_steal_exact_connector_in_either_order(self):
        entries = {"a": entry("DP-1", "same"), "b": entry("DP-2", "same")}
        live = {"DP-2": screen("DP-2", "same")}
        for order in (entries, dict(reversed(entries.items()))):
            self.assertEqual(match_connectors(order, live), {"DP-2": "DP-2"})
        live["HDMI-1"] = screen("HDMI-1", "same")
        self.assertEqual(match_connectors({"a": entries["a"]}, live), {})

    def test_legacy_entries_preserve_both_coverage_groups(self):
        profile = {"old": entry("old", "a", x=0), "absent": entry("absent", "b")}
        live = {"new": screen("new", "a"), "other": screen("other", "c")}
        edits, mirror, coverage = saved_layout(profile, live, vrr_edit=True)
        self.assertEqual(edits, {"new": {"x": 0}})
        self.assertIsNone(mirror)
        self.assertEqual(coverage, {"missing": ["absent"], "unmatched": ["other"]})

    def test_missing_mirror_member_or_no_matches_stops_before_preview(self):
        entry_map = {"a": entry("a", "one"), "b": entry("b", "two")}
        profile = {"displays": entry_map, "duplication": {"source": "a", "targets": ["b"]}}
        with self.assertRaises(ProfileIssue) as missing:
            saved_layout(profile, {"a": screen("a", "one")}, vrr_edit=True)
        self.assertEqual((missing.exception.status, str(missing.exception)), ("profile_mirror_missing", "b"))
        with self.assertRaises(ProfileIssue) as none:
            saved_layout(entry_map, {"a": screen("a", "new")}, vrr_edit=True)
        self.assertEqual(none.exception.status, "profile_no_match")

    def test_preset_requires_unambiguous_internal_and_uses_logical_width(self):
        live = {"DSI-1": detected("DSI-1"), "LVDS-1": detected("LVDS-1")}
        live["DSI-1"]["logical"]["width"] = 960
        with self.assertRaises(ProfileIssue) as issue:
            preset("internal", live)
        self.assertEqual(issue.exception.status, "choose_internal")
        self.assertTrue(preset("internal", live, "DSI-1")[0]["DSI-1"]["enabled"])
        self.assertFalse(preset("external", live, "DSI-1")[0]["DSI-1"]["enabled"])
        self.assertEqual(preset("extend", live)[0]["LVDS-1"]["x"], 960)
        del live["LVDS-1"]
        self.assertTrue(preset("internal", live)[0]["DSI-1"]["enabled"])

    def test_presets_do_not_bypass_output_toggle_capability(self):
        backend = NiriBackend("/fixture")
        backend.can_toggle_outputs = False
        with self.assertRaisesRegex(ValueError, "unavailable"):
            resolve_profile(backend, {"profileName": "extend"}, {})


class NamedPreviewTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        root = stack.enter_context(tempfile.TemporaryDirectory())
        stack.enter_context(patch.dict(os.environ, XDG_RUNTIME_DIR=root))
        self.backend = NiriBackend(root + "/socket")
        self.live = {"DP-1": screen("DP-1", "a"), "DP-2": screen("DP-2", "b", 1920)}
        stack.enter_context(patch("backend.display_manager.select_backend", return_value=self.backend))
        stack.enter_context(patch.object(self.backend, "outputs", return_value=self.live))
        stack.enter_context(patch.object(self.backend, "stage_config", return_value=([], {})))
        stack.enter_context(patch("backend.display_manager.capture_endpoints", return_value={"/fixture": []}))
        stack.enter_context(patch("backend.display_manager.verify_endpoints"))
        stack.enter_context(patch.object(Session, "stop_timer"))
        self.timer = stack.enter_context(patch("backend.display_manager.command"))
        self.store = {"dataDir": root, "profileFile": self.backend.profile_file}
        saved = profile_request(self.backend, {**self.store, "action": "saveProfile", "name": "desk",
                                "profile": {"a": entry("HDMI-1", "a", x=-50), "z": entry("lost", "z")}})
        self.request = {**self.store, "profileName": "desk", "expected": saved["revisions"]["desk"],
                        "topologyToken": main("view")["topologyToken"]}

    def test_preview_resolves_at_apply_and_retains_coverage_across_restore(self):
        def move(name, verb, method, separator, x, y):
            self.assertEqual(name, "DP-1")
            self.live[name]["logical"].update(x=x, y=y)

        with patch("backend.niri.output_command", side_effect=move):
            result = main("preview-profile", json.dumps(self.request))
            self.assertEqual(result["current"]["DP-1"]["x"], -50)
            self.assertEqual(main("view")["pending"]["profileCoverage"],
                             {"missing": ["lost"], "unmatched": ["DP-2"]})
            restored = main("restore", json.dumps({"id": result["pending"]["id"]}))
            self.assertEqual(restored["current"]["DP-1"]["x"], 0)
            self.assertEqual(restored["current"]["DP-2"]["x"], 1920)

    def test_unmatched_native_mirror_is_not_detached_or_repositioned(self):
        backend = HyprlandBackend(Path("/fixture"))
        live = {name: dict(output, mirror="") for name, output in self.live.items()}
        live["DP-3"] = dict(screen("DP-3", "c", 1920), mirror="DP-2")
        with (patch.object(backend, "outputs", return_value=live),
              patch.object(backend, "stage_config") as stage):
            session = Session(backend)
            self.assertFalse(session.preview({"DP-1": {"x": 0}}, profile=True))
            stage.assert_not_called()
            self.timer.assert_not_called()

    def test_partial_profile_keeps_unmatched_window_mirror_on_confirm(self):
        self.live["DP-3"] = screen("DP-3", "c", 3840)
        group = {"source": "DP-2", "targets": ["DP-3"]}
        def move(name, verb, method, separator, x, y):
            self.live[name]["logical"].update(x=x, y=y)

        with (patch.object(self.backend, "duplication", return_value=group),
              patch.object(self.backend, "apply_window_mirror") as apply,
              patch("backend.niri.output_command", side_effect=move)):
            self.request["topologyToken"] = main("view")["topologyToken"]
            pending = main("preview-profile", json.dumps(self.request))["pending"]
            self.assertFalse(pending["duplicationChanged"])
            self.assertEqual(pending["duplication"], group)
            main("keep", json.dumps({"id": pending["id"]}))
            self.assertEqual(self.live["DP-1"]["logical"]["x"], -50)
            apply.assert_not_called()

    def test_partial_profile_cannot_break_or_replace_active_duplication(self):
        group = {"source": "DP-1", "targets": ["DP-2"]}
        self.live["DP-3"] = screen("DP-3", "c", 3840)
        replacement = {"source": "DP-1", "targets": ["DP-3"]}
        with patch.object(self.backend, "duplication", return_value=group):
            session = Session(self.backend)
            for edits, plan in (({"DP-1": {"enabled": False}}, None),
                                ({"DP-2": {"x": 2000}}, None),
                                ({"DP-1": {}, "DP-3": {}}, replacement)):
                with self.subTest(edits=edits), self.assertRaisesRegex(ValueError, "Stop duplication"):
                    session.preview(edits, profile=True, duplication=plan)
            self.assertIsNone(session.pending())
            self.timer.assert_not_called()

    def test_stale_revision_or_topology_never_arms_timer(self):
        stale = {**self.request, "expected": "obsolete"}
        self.assertEqual(main("preview-profile", json.dumps(stale))["status"], "profile_stale")
        self.live["DP-1"]["serial"] = "changed"
        self.assertEqual(main("preview-profile", json.dumps(self.request))["status"], "draft_stale")
        self.timer.assert_not_called()
