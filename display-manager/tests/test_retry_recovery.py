from contextlib import ExitStack
import json
import os
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session, main
from backend.niri import NiriBackend
from backend.state import snapshot
from test_display_manager import detected


class RetryRecoveryTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.enter = stack.enter_context
        root = self.enter(tempfile.TemporaryDirectory())
        self.enter(patch.dict(os.environ, {"XDG_RUNTIME_DIR": root}))
        self.backend = NiriBackend(root + "/niri.sock")
        self.session = Session(self.backend)
        self.live = {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}
        self.enter(patch.object(self.backend, "outputs", return_value=self.live))
        self.enter(patch.object(self.backend, "stage_config", return_value=([], {})))
        self.enter(patch("backend.display_manager.select_backend", return_value=self.backend))
        self.enter(patch("backend.display_manager.capture_endpoints", return_value={"/fixture.sock": [1, 2, 3, 4]}))
        self.verify = self.enter(patch("backend.display_manager.verify_endpoints"))
        self.enter(patch("backend.display_manager.command"))
        self.enter(patch.object(Session, "stop_timer"))
        self.fail_once = False

        def ipc(name, verb, method, separator, x, y):
            self.assertEqual((verb, method, separator), ("position", "set", "--"))
            if self.fail_once and name == "DP-1" and x == 0:
                self.fail_once = False
                raise ValueError("the compositor refused the final step of recovery")
            self.live[name]["logical"].update(x=x, y=y)

        self.ipc = self.enter(patch("backend.niri.output_command", side_effect=ipc))

    def first_failure(self):
        p = main("preview", '{"DP-1":{"x":1920},"DP-2":{"x":0}}')["pending"]
        request = json.dumps({"id": p["id"]})
        self.fail_once = True
        view = main("restore", request)
        self.assertEqual(view["status"], "restore_failed")
        self.assertEqual(view["retryRestore"]["id"], p["id"])
        self.assertGreater(view["retryRestore"]["remainingMs"], 0)
        self.assertLessEqual(view["retryRestore"]["remainingMs"], 120_000)
        self.assertIsNone(self.session.pending())
        return request

    def test_partial_profile_coverage_survives_a_new_view_request(self):
        request = {"edits": {"DP-2": {"x": 2000}},
                   "profileCoverage": {"missing": ["HDMI-A-1"], "unmatched": ["DP-1"]}}
        opened = main("preview-profile", json.dumps(request))
        current = main("view")
        self.assertEqual(current["pending"]["id"], opened["pending"]["id"])
        self.assertEqual(current["pending"]["profileCoverage"], request["profileCoverage"])

    def test_failed_recovery_records_positions_and_can_retry_after_restart(self):
        request = self.first_failure()
        parked = self.live["DP-1"]["logical"]["x"]
        self.assertGreater(parked, 3840)
        recorded = self.session.recovery_record()
        self.assertIn({"x": parked, "y": 0}, recorded["steps"]["DP-1"])
        self.live["DP-2"]["logical"]["y"] = 100  # A newer, independent change.
        restarted_helper = NiriBackend(self.backend.session_key)
        with (patch("backend.display_manager.select_backend", return_value=restarted_helper),
              patch.object(restarted_helper, "outputs", return_value=self.live)):
            result = main("retry-restore", request)
        self.assertEqual(result["status"], "restored")
        self.assertIsNone(result["retryRestore"])
        current = snapshot(self.live)
        self.assertEqual((current["DP-1"]["x"], current["DP-2"]["x"], current["DP-2"]["y"]), (0, 1920, 100))

    def test_replaced_compositor_cannot_receive_retry(self):
        request = self.first_failure()
        self.ipc.reset_mock()
        self.verify.side_effect = ValueError("compositor process was replaced")
        view = main("retry-restore", request)
        self.ipc.assert_not_called()
        self.assertEqual(view["status"], "restore_failed")
        self.assertIn("compositor process was replaced", view["detail"])
        self.assertIsNone(view["retryRestore"])

    def test_expired_or_wrong_transaction_cannot_retry(self):
        request = self.first_failure()
        self.ipc.reset_mock()
        with self.assertRaisesRegex(ValueError, "no longer available"):
            main("retry-restore", '{"id":"other"}')
        record = self.session.recovery_record()
        record["retryUntil"] = 0
        self.session.recovery.write_text(json.dumps(record))
        with self.assertRaisesRegex(ValueError, "no longer available"):
            main("retry-restore", request)
        self.ipc.assert_not_called()
        self.assertIsNone(main("view")["retryRestore"])

    def test_temporary_peer_probe_does_not_consume_retry_or_renew_the_deadline(self):
        request = self.first_failure()
        budget = self.session.recovery_record()["retryUntil"]
        self.ipc.reset_mock()
        self.verify.side_effect = TimeoutError("compositor is temporarily busy")
        view = main("retry-restore", request)
        self.ipc.assert_not_called()
        self.assertEqual(view["status"], "restore_failed")
        self.assertIsNotNone(view["retryRestore"])
        self.assertEqual(self.session.recovery_record()["retryUntil"], budget)
        self.verify.side_effect = None
        self.assertEqual(main("retry-restore", request)["status"], "restored")
        self.assertIsNone(self.session.recovery_record())

    def test_failed_foreground_probe_leaves_the_armed_preview_alone(self):
        opened = main("preview", '{"DP-2":{"x":2000}}')["pending"]
        self.verify.side_effect = TimeoutError("the compositor is temporarily busy")
        with self.assertRaises(TimeoutError):
            main("view")
        self.assertEqual(self.session.pending()["id"], opened["id"])
        Session.stop_timer.assert_not_called()
        self.verify.side_effect = None
        self.assertEqual(main("restore", json.dumps({"id": opened["id"]}))["status"], "restored")

    def test_temporary_read_fault_does_not_consume_retry(self):
        request = self.first_failure()
        budget = self.session.recovery_record()["retryUntil"]
        with patch.object(self.backend, "outputs", side_effect=[OSError("temporarily unavailable"), self.live]):
            failure = main("retry-restore", request)
        self.assertEqual(failure["status"], "restore_failed")
        self.assertEqual(self.session.recovery_record()["retryUntil"], budget)
        self.assertEqual(main("retry-restore", request)["status"], "restored")
