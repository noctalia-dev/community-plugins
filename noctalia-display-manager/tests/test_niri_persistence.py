from contextlib import contextmanager
import json
import os
from pathlib import Path
from subprocess import CompletedProcess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

from backend.config_editor import Config
from backend.niri import NiriBackend, fingerprints
from backend.niri_config_evidence import ConfigStream, config_events, confirm_reload, journal_path
from backend.state import save_values, snapshot
from test_display_manager import detected


class PersistenceTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "config.kdl"
        self.source = 'output "DP-1" { position x=0 y=0; }\n'
        self.root.write_text(self.source)
        self.niri = NiriBackend("/test/niri.sock")
        self.before = {"DP-1": detected("DP-1", 0)}
        self.after = {"DP-1": detected("DP-1", 60)}
        before, desired = snapshot(self.before), snapshot(self.after)
        persisted = {"DP-1": save_values(desired["DP-1"], before["DP-1"], self.before["DP-1"])}
        self.pending = {"id": "test", "changed": ["DP-1"], "desired": desired, "before": before, "persisted": persisted,
                        "approvals": [], "files": fingerprints(Config(self.root))}
        self.record = Mock()

    def test_unverifiable_root_keeps_session_without_touching_any_file(self):
        with (patch("backend.niri.root_config", return_value=self.root),
              patch("backend.niri.can_verify", return_value=False),
              patch.object(Config, "commit") as commit):
            approvals, files = self.niri.stage_config(self.pending["desired"], self.pending["persisted"], self.before)
            self.pending.update(files=files, approvals=approvals)
            self.assertFalse(self.niri.persistent)
            self.assertFalse(self.niri.pending_persistent(self.pending))
            self.assertEqual(self.niri.persist(self.pending, self.record), self.pending["desired"])
        commit.assert_not_called()
        self.record.assert_not_called()
        self.assertEqual(self.root.read_text(), self.source)

    @contextmanager
    def events(self, path):
        self.assertEqual(path, self.niri.session_key)
        yield 12345, "fixture events"

    def test_active_path_is_rechecked_before_commit(self):
        with (patch("backend.niri.root_config", return_value=self.root),
              patch("backend.niri.config_events", self.events),
              patch("backend.niri.journal_path", return_value=None),
              patch.object(self.niri, "outputs", return_value=self.after),
              patch.object(Config, "commit") as commit):
            with self.assertRaisesRegex(ValueError, "has not confirmed"):
                self.niri.persist(self.pending, self.record)
        commit.assert_not_called()
        self.assertEqual(self.root.read_text(), self.source)

    def test_fresh_reload_and_candidate_bytes_are_required_even_if_runtime_already_matches(self):
        with (patch("backend.niri.root_config", return_value=self.root),
              patch("backend.niri.config_events", self.events),
              patch("backend.niri.journal_path", return_value=1),
              patch("backend.niri.reload_current") as reload,
              patch("backend.niri.confirm_reload", side_effect=ValueError("waiting for fresh reload")) as confirmation,
              patch.object(self.niri, "outputs", return_value=self.after),
              patch.object(Config, "validate")):
            with self.assertRaisesRegex(ValueError, "waiting for fresh reload"):
                self.niri.persist(self.pending, self.record)
            self.record.assert_called_once()  # Transaction can restore the backup.
            reload.assert_called_once_with(self.niri.session_key, 12345)
            confirmation.assert_called_once()
            confirmation.side_effect = None
            self.root.write_text(self.source)
            self.assertEqual(self.niri.persist(self.pending, self.record), self.pending["desired"])


class ProofTest(unittest.TestCase):
    def test_replayed_config_loaded_event_is_consumed_before_save(self):
        sock = Mock()
        sock.recv.return_value = (b'{"Ok":"Handled"}\n{"OutputsChanged":{}}\n'
                                  b'{"ConfigLoaded":{"failed":false}}\n'
                                  b'{"ConfigLoaded":{"failed":true}}\n')
        @contextmanager
        def connection(_):
            yield sock
        with (patch("backend.niri_config_evidence.connected", connection),
              patch("backend.niri_config_evidence.peer_pid", return_value=12),
              config_events("/test/niri") as (pid, stream)):
            self.assertEqual(pid, 12)
            self.assertFalse(stream.config_loaded(time.monotonic() + 1))

    def test_reload_requires_new_journal_record_for_same_root(self):
        stream = Mock(spec=ConfigStream)
        stream.config_loaded.return_value = True
        with patch("backend.niri_config_evidence.journal_path", side_effect=[30, None, 90]), patch(
            "backend.niri_config_evidence.time.sleep"
        ):
            confirm_reload(stream, 12, Path("/test/config.kdl"), after=80)
        stream.config_loaded.return_value = False
        with self.assertRaisesRegex(ValueError, "rejected"):
            confirm_reload(stream, 12, Path("/test/config.kdl"), after=80)

    def test_journal_record_must_match_path_and_current_process_lifetime(self):
        with tempfile.TemporaryDirectory() as d:
            current = Path(d) / "config.kdl"
            other = Path(d) / "other.kdl"
            current.touch()
            other.touch()
            mono = time.monotonic_ns() // 1000
            real = time.time_ns() // 1000

            def record(path, stamp=mono, real_stamp=real):
                return CompletedProcess([], 0, json.dumps({
                    "MESSAGE": "\x1b[34mDEBUG\x1b[0m niri_config: loaded config from " + json.dumps(str(path)),
                    "__MONOTONIC_TIMESTAMP": str(stamp), "__REALTIME_TIMESTAMP": str(real_stamp),
                }), "")

            with patch("backend.niri_config_evidence.subprocess.run", return_value=record(current)) as query:
                self.assertEqual(journal_path(os.getpid(), current), mono)
                argv = query.call_args.args[0]
                self.assertIn("--boot", argv)
                self.assertIn(f"_PID={os.getpid()}", argv)
                self.assertIn(f"_UID={os.getuid()}", argv)
                query.return_value = record(other)
                self.assertIsNone(journal_path(os.getpid(), current))
                query.return_value = record(current, stamp=0, real_stamp=0)
                self.assertIsNone(journal_path(os.getpid(), current))
