import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session, pinned_timeout, timer_environment
from backend.niri import NiriBackend
from backend.rollback_session import endpoint_identity, session_pinned


class PinnedTimeoutTest(unittest.TestCase):
    def fixture(self, root, backend="niri"):
        socket = root + "/niri.sock"
        env = {"NIRI_SOCKET": socket, "XDG_RUNTIME_DIR": root, "PATH": "/original/path"}
        with patch.dict(os.environ, env, clear=True):
            session = Session(NiriBackend(socket))
            session.record({"id": "original", "rollback": {
                "backend": backend, "endpoints": {socket: [1, 2, 3, 4]},
                "environment": timer_environment(session.backend.timer_env),
            }})
        return session.path, env

    def test_ignores_unrelated_manager_environment(self):
        with tempfile.TemporaryDirectory() as root:
            directory, expected_env = self.fixture(root)
            unrelated = {"UMBRIEL_SOCKET": f"{root}/old-umbriel.sock", "PATH": "/manager/path"}
            with (patch.dict(os.environ, unrelated, clear=True),
                  patch("backend.display_manager.verify_endpoints") as verify,
                  patch.object(Session, "restore", autospec=True) as restore):
                def assert_original(session, pending):
                    self.assertIsInstance(session.backend, NiriBackend)
                    self.assertEqual(session.path, directory)
                    self.assertEqual(dict(os.environ), expected_env)
                    self.assertEqual(pending["id"], "original")
                    self.assertTrue(session_pinned())
                restore.side_effect = assert_original
                self.assertIsNone(pinned_timeout(directory, "original"))
                restore.assert_called_once()
                self.assertFalse(session_pinned())
                verify.assert_called_once_with({expected_env["NIRI_SOCKET"]: [1, 2, 3, 4]})
                self.assertEqual(dict(os.environ), unrelated)

    def test_replaced_socket_never_reaches_compositor_or_restores_files(self):
        with tempfile.TemporaryDirectory() as root:
            directory, _ = self.fixture(root)
            live, backup = Path(root) / "active.kdl", Path(root) / "backup.kdl"
            live.write_text("keep")
            backup.write_text("older")
            marker = directory / "pending.json"
            pending = json.loads(marker.read_text())
            pending["writes"] = {str(live): {"backup": str(backup), "new": "keep", "permissions": 0o600}}
            marker.write_text(json.dumps(pending))
            with (patch("backend.rollback_session.socket_signature", return_value=[1, 8]),
                  patch("backend.rollback_session.socket.socket") as connect,
                  patch("backend.display_manager.select_backend") as select,
                  patch.object(Session, "restore") as restore):
                pinned_timeout(directory, "original")
                connect.assert_not_called()
                select.assert_not_called()
                restore.assert_not_called()
            self.assertEqual(live.read_text(), "keep")
            status = json.loads((directory / "status.json").read_text())
            self.assertEqual(status["status"], "restore_failed")
            self.assertIn("socket was replaced", status["detail"])
            self.assertFalse(marker.exists())

    def test_stale_timer_cannot_touch_a_new_transaction(self):
        with tempfile.TemporaryDirectory() as root:
            directory, _ = self.fixture(root)
            with patch("backend.display_manager.verify_endpoints") as verify:
                self.assertIsNone(pinned_timeout(directory, "older"))
                verify.assert_not_called()
            self.assertTrue((directory / "pending.json").exists())

    def test_pid_reuse_with_same_path_and_inode_is_rejected(self):
        proc = "3 (process (name)) " + " ".join(["S"] + ["0"] * 18 + ["5"])
        with (patch("backend.rollback_session.socket_signature", return_value=[1, 2]),
              patch("backend.rollback_session.socket.socket") as client,
              patch("backend.rollback_session.Path.read_text", return_value=proc)):
            client.return_value.__enter__.return_value.getsockopt.return_value = struct.pack("3i", 3, os.getuid(), 0)
            with self.assertRaisesRegex(ValueError, "process was replaced"):
                endpoint_identity("/original/niri.sock", [1, 2, 3, 4])
