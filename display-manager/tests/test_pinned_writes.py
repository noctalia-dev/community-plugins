import json
import os
import struct
import unittest
from unittest.mock import MagicMock, patch

from backend.niri import apply_states, output_action
from backend.niri_config_evidence import reload_current
from backend.rollback_session import SessionReplaced, external_ipc, pinned_endpoints


class PinnedWritesTest(unittest.TestCase):
    path = "/runtime/niri.sock"
    pending = {"rollback": {"endpoints": {path: [1, 2, 3, 40]}}}

    def test_second_preview_write_and_recovery_never_send_to_the_new_peer(self):
        before = {"DP-1": {"enabled": True, "x": 0, "y": 0, "width": 1920, "height": 1080}}
        desired = {"DP-1": {**before["DP-1"], "x": -1920, "scale": 1.25}}
        first, replaced = MagicMock(), MagicMock()
        first.getsockopt.return_value = struct.pack("3i", 3, os.getuid(), 0)
        replaced.getsockopt.return_value = struct.pack("3i", 8, os.getuid(), 0)
        first.recv.return_value = b'{"Ok":{"OutputConfigChanged":"Applied"}}\n'
        contexts = [MagicMock(), MagicMock(), MagicMock()]
        for context, sock in zip(contexts, (first, replaced, replaced)):
            context.__enter__.return_value = sock
        proc = "3 (niri) " + " ".join(["S"] + ["0"] * 18 + ["40"])
        journal = MagicMock()
        with (pinned_endpoints(self.pending),
              patch.dict(os.environ, {"NIRI_SOCKET": self.path}),
              patch("backend.niri.socket.socket", side_effect=contexts),
              patch("backend.rollback_session.socket_signature", return_value=[1, 2]),
              patch("backend.rollback_session.Path.read_text", return_value=proc)):
            with self.assertRaisesRegex(SessionReplaced, "process was replaced"):
                apply_states(desired, before, ["DP-1"], record_step=journal)
            with self.assertRaisesRegex(SessionReplaced, "process was replaced"):
                apply_states(before, desired, ["DP-1"], best_effort=True, record_step=journal)
        first.connect.assert_called_once_with(self.path)
        self.assertEqual(json.loads(first.sendall.call_args.args[0]),
                         {"Output": {"output": "DP-1", "action": {"Scale": {"scale": {"Specific": 1.25}}}}})
        # The pathname and inode did not change in this simulation; the connected peer did.
        self.assertEqual(replaced.connect.call_count, 2)
        replaced.sendall.assert_not_called()

    def test_reload_never_sends_to_new_peer_even_if_passed_its_pid(self):
        with (pinned_endpoints(self.pending),
              patch("backend.niri_config_evidence.socket.socket") as create,
              patch("backend.rollback_session.socket_signature", return_value=[1, 2]),
              patch("backend.rollback_session.Path.read_text",
                    return_value="8 (niri) " + " ".join(["S"] + ["0"] * 18 + ["40"]))):
            connection = create.return_value.__enter__.return_value
            connection.getsockopt.return_value = struct.pack("3i", 8, os.getuid(), 0)
            with self.assertRaises(SessionReplaced):
                reload_current(self.path, 8)
            connection.sendall.assert_not_called()

    def test_niri_serialization_uses_ipc_enum_names_not_cli_arguments(self):
        self.assertEqual(output_action("transform", "90"), {"Transform": {"transform": "90"}})
        self.assertEqual(output_action("transform", "flipped-270"), {"Transform": {"transform": "Flipped270"}})
        self.assertEqual(output_action("position", "set", "--", -1200, 20),
                         {"Position": {"position": {"Specific": {"x": -1200, "y": 20}}}})
        self.assertEqual(output_action("mode", "1920x1080@59.940"),
                         {"Mode": {"mode": {"Specific": {"width": 1920, "height": 1080, "refresh": 59.94}}}})
        self.assertEqual(output_action("off"), "Off")

    def test_opaque_client_rechecks_before_each_command(self):
        run = MagicMock()
        with (pinned_endpoints(self.pending),
              patch("backend.rollback_session.verify_endpoints",
                    side_effect=[None, None, SessionReplaced("changed")])):
            external_ipc(run, "wlr-randr", "--dryrun")
            with self.assertRaisesRegex(SessionReplaced, "changed"):
                external_ipc(run, "wlr-randr", "--output", "DP-1")
        run.assert_called_once_with("wlr-randr", "--dryrun")
