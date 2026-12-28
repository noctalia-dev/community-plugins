import unittest
from unittest.mock import Mock, patch

from backend.process import PreviewDeadlineExpired, preview_deadline
from backend.rollback_session import SessionReplaced
from backend.state import identity, snapshot
from backend.verification import verify_layout, wait_for
from test_display_manager import detected


class VerificationTest(unittest.TestCase):
    def test_delayed_readback_and_empty_inventory(self):
        old = {"A": detected("A")}
        new = {"A": detected("A", 10)}
        read = Mock(side_effect=[old, new])
        with patch("backend.verification.time.sleep") as sleep:
            self.assertIs(verify_layout(read, snapshot(old), snapshot(new), {"A": identity(old["A"])}), new)
            sleep.assert_called_once_with(.05)
        self.assertEqual(verify_layout(lambda: {}, {}, {}, {}, restoring=True), {})

    def test_preview_deadline_caps_sleep_and_blocks_late_success(self):
        probe = Mock(return_value=False)
        now = 1.0

        def advance(seconds):
            nonlocal now
            now += seconds

        with (patch("backend.verification.time.monotonic", side_effect=lambda: now),
              patch("backend.verification.time.sleep", side_effect=advance) as sleep, preview_deadline(1.02),
              self.assertRaises(PreviewDeadlineExpired)):
            wait_for(probe, attempts=3, interval=.1)
        probe.assert_called_once()
        self.assertAlmostEqual(sleep.call_args.args[0], .02)
        with (patch("backend.verification.time.monotonic", side_effect=lambda: now),
              preview_deadline(2), self.assertRaises(PreviewDeadlineExpired)):
            wait_for(lambda: advance(1) or True, attempts=3, interval=.1)

    def test_replacement_or_ipc_error_never_retried(self):
        for error in (SessionReplaced(), OSError("failure")):
            probe = Mock(side_effect=error)
            with self.assertRaises(type(error)):
                wait_for(probe, attempts=4, interval=.01)
            probe.assert_called_once()
        read = Mock(return_value={"A": detected("A")})
        with self.assertRaisesRegex(ValueError, "Display changed"):
            verify_layout(read, {}, snapshot(read.return_value), {"A": ["different"]})
        read.assert_called_once()

    def test_local_deadline_and_attempt_limit(self):
        probe = Mock(return_value=False)
        with patch("backend.verification.time.monotonic", return_value=1), patch("backend.verification.time.sleep") as sleep:
            self.assertIsNone(wait_for(probe, attempts=4, interval=.1, deadline=1.05, delay_first=True))
            probe.assert_not_called()
            self.assertIsNone(wait_for(probe, attempts=3, interval=.01))
            self.assertEqual(probe.call_count, 3)
            self.assertEqual(sleep.call_count, 2)

    def test_failed_layout_does_not_skip_independent_mirror_cleanup(self):
        import json
        import os
        import tempfile

        from backend.display_manager import Session
        from backend.niri import NiriBackend

        backend = NiriBackend("/fixture")
        live = {"A": detected("A", 10), "B": detected("B", 1930)}
        shown = snapshot(live)
        pending = {"before": {**shown, "A": {**shown["A"], "x": 0}}, "desired": shown,
                   "identities": {n: identity(o) for n, o in live.items()}, "mirrorWriteStarted": True,
                   "mirrorBefore": None, "mirrorAfter": {"source": "A", "targets": ["B"]}}
        with (tempfile.TemporaryDirectory() as root, patch.dict(os.environ, XDG_RUNTIME_DIR=root),
              patch.object(backend, "outputs", return_value=live),
              patch.object(backend, "apply", return_value=[]) as apply,
              patch.object(backend, "duplication", return_value=pending["mirrorAfter"]),
              patch.object(backend, "apply_window_mirror") as cleanup, patch("backend.verification.time.sleep")):
            session = Session(backend)
            session.restore(pending)
            apply.assert_called_once()
            cleanup.assert_called_once_with(None, live)
            self.assertEqual(json.loads(session.status.read_text())["status"], "restore_failed")
