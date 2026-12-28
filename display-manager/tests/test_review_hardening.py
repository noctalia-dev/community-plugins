from contextlib import ExitStack
import copy
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from backend.display_manager import Session, layout_token, main, timer_environment
from backend.interface import OutputManagerActive
from backend.labwc import LabwcBackend
from backend.niri import NiriBackend, apply_states
from backend.state import identity, snapshot
from backend.wlr_randr import normalize
from test_display_manager import detected
from test_labwc import output


class ReviewHardeningTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.enter = stack.enter_context
        runtime = self.enter(tempfile.TemporaryDirectory())
        self.enter(patch.dict("os.environ", {"XDG_RUNTIME_DIR": runtime}, clear=True))
        self.backend = NiriBackend("test-niri")
        self.enter(patch("backend.display_manager.select_backend", return_value=self.backend))
        self.timer = self.enter(patch("backend.display_manager.command"))
        self.enter(patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}))
        self.enter(patch("backend.display_manager.verify_endpoints"))
        self.enter(patch.object(Session, "stop_timer"))
        self.session = Session(self.backend)

    def interruption(self, before, desired, now):
        baseline = snapshot(before)
        self.session.record({
            "id": "test", "deadline": time.monotonic() + 15,
            "before": baseline, "desired": snapshot(desired), "files": {},
            "identities": {name: identity(output) for name, output in before.items()},
        })
        self.enter(patch.object(self.backend, "outputs", return_value=now))

    def test_interrupted_rollback_preserves_the_only_remaining_output(self):
        disabled = {**detected("DP-2", 1920), "logical": None, "current_mode": None}
        before = {"DP-1": detected("DP-1"), "DP-2": disabled}
        desired = {"DP-1": {**detected("DP-1"), "logical": None, "current_mode": None}, "DP-2": detected("DP-2")}
        self.interruption(before, desired, {"DP-2": desired["DP-2"]})
        with patch("backend.niri.output_command") as ipc:
            result = main("view")
        ipc.assert_not_called()
        self.assertIsNone(result["pending"])
        self.assertTrue(result["current"]["DP-2"]["enabled"])
        self.assertEqual(result["status"], "restore_failed")
        self.assertIn("Kept DP-2 enabled", result["detail"])
        self.assertIn("Disconnected or changed: DP-1", result["detail"])
        self.assertEqual(main("view")["status"], "restore_failed")

    def test_niri_does_not_turn_off_live_output_if_enable_failed(self):
        inventory = {"DP-1": detected("DP-1"),
                     "DP-2": {**detected("DP-2", 1920), "current_mode": None, "logical": None}}
        now = snapshot(inventory)
        wanted = {"DP-1": {"enabled": False},
                  "DP-2": snapshot({"DP-2": detected("DP-2", 1920)})["DP-2"]}
        with (patch("backend.niri.outputs", return_value=inventory),
              patch("backend.niri.output_command", side_effect=ValueError("cannot enable")) as ipc):
            failures = apply_states(wanted, now, list(wanted), best_effort=True)
        calls = [call.args for call in ipc.call_args_list]
        self.assertIn(("DP-2", "on"), calls)
        self.assertNotIn(("DP-1", "off"), calls)
        self.assertTrue(any("replacement display" in failure for failure in failures))

    def test_niri_turns_off_old_output_after_replacement_is_observed(self):
        first, second = detected("DP-1"), detected("DP-2", 1920)
        disabled = {**second, "current_mode": None, "logical": None}
        now = snapshot({"DP-1": first, "DP-2": disabled})
        wanted = snapshot({"DP-1": {**first, "current_mode": None, "logical": None}, "DP-2": second})
        with (patch("backend.niri.outputs", return_value={"DP-1": first, "DP-2": second}),
              patch("backend.niri.output_command") as ipc):
            apply_states(wanted, now, list(wanted))
        self.assertEqual([call.args for call in ipc.call_args_list[:2]], [("DP-2", "on"), ("DP-1", "off")])

    def test_kanshi_takeover_is_not_reported_as_restored_or_interrupted(self):
        original = {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}
        preview = {**original, "DP-1": detected("DP-1", -440)}
        self.interruption(original, preview, {"DP-1": preview["DP-1"]})
        with patch.object(self.backend, "apply", side_effect=OutputManagerActive("Kanshi is managing the displays")):
            result = main("view")
        self.assertEqual(result["status"], "restore_blocked")
        self.assertIn("Kanshi", result["detail"])
        self.assertIsNone(result["pending"])

    def test_labwc_does_not_issue_write_when_kanshi_starts_during_dryrun(self):
        with patch.object(LabwcBackend, "socket_identity", return_value=(1, 2)):
            backend = LabwcBackend(Path("/test/wayland"), "42")
            inventory = normalize([output("DP-1")])
            current = snapshot(inventory)
            wanted = {"DP-1": {**current["DP-1"], "x": 50}}
            with (patch.object(backend, "outputs", return_value=inventory),
                  patch("backend.wlr_session.kanshi_running", side_effect=[False, True]),
                  patch("backend.wlr_session.command") as command,
                  self.assertRaises(OutputManagerActive)):
                backend.apply(wanted, current, ["DP-1"], best_effort=True)
            command.assert_called_once()
            self.assertEqual(command.call_args.args[:2], ("wlr-randr", "--dryrun"))

    def test_timer_gets_the_session_search_path(self):
        with patch.dict(os.environ, {"PATH": "/only-in-session/bin:relative::/usr/bin"}):
            env = timer_environment(("XDG_RUNTIME_DIR", "PATH"))
            self.assertEqual(env["PATH"], f"/only-in-session/bin:{Path.cwd() / 'relative'}:{Path.cwd()}:/usr/bin")
            self.assertEqual(env["XDG_RUNTIME_DIR"], os.environ["XDG_RUNTIME_DIR"])

    def test_draft_rejects_same_connector_replacement_or_unexpected_layout(self):
        outputs = {"DP-1": detected("DP-1")}
        token = layout_token(self.backend, outputs, snapshot(outputs))
        changes = {"DP-1": {"x": 240}}
        request = json.dumps({"edits": changes, "topologyToken": token})
        for replacement in ({**outputs["DP-1"], "serial": "other-screen"}, detected("DP-1", 300)):
            with self.subTest(replacement=replacement), patch.object(self.backend, "outputs", return_value={"DP-1": replacement}):
                result = main("preview-draft", request)
            self.assertEqual(result["status"], "draft_stale")
            self.assertNotEqual(result["topologyToken"], token)
            self.assertIsNone(result["pending"])
        self.timer.assert_not_called()

    def test_pending_config_scope_and_keep_result_do_not_follow_later_capability_changes(self):
        original = {"DP-1": detected("DP-1")}
        desired = {"DP-1": detected("DP-1", 30)}
        self.interruption(original, desired, desired)
        pending = self.session.pending()
        pending.update(changed=["DP-1"], approvals=[], unit="fixture")
        self.session.record(pending)
        with patch.object(NiriBackend, "persistent", True):
            self.assertFalse(self.session.view()["capabilities"]["persist"])
            self.session.keep(pending, False)
            saved = self.session.view()
        self.assertEqual(saved["status"], "saved")
        self.assertTrue(saved["keptForSession"])
        self.assertTrue(saved["capabilities"]["persist"])

    def test_draft_token_stable_on_refresh_and_inventory_reorder(self):
        outputs = {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}
        newer = dict(reversed(list(copy.deepcopy(outputs).items())))
        self.assertEqual(layout_token(self.backend, outputs, snapshot(outputs)),
                         layout_token(self.backend, newer, snapshot(newer)))
