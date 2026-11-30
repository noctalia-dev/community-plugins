import importlib.util
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch
from urllib.error import HTTPError

SCRIPT = Path(__file__).parents[1] / "luciole-send.py"
spec = importlib.util.spec_from_file_location("luciole_send", SCRIPT)
luciole_send = importlib.util.module_from_spec(spec)
spec.loader.exec_module(luciole_send)


class LucioleSendTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=Path(__file__).parents[2])
        self.root = Path(self.tmp.name)
        self.old_token, self.old_port = luciole_send.TOKEN, luciole_send.CONTROL_PORT
        luciole_send.TOKEN = self.root / "control.token"
        luciole_send.TOKEN.write_text("test-token")
        luciole_send.CONTROL_PORT = 53318
        self.fingerprint = "a" * 64
        self.path = self.root / "file with spaces.txt"
        self.path.write_text("test")

    def tearDown(self):
        luciole_send.TOKEN, luciole_send.CONTROL_PORT = self.old_token, self.old_port
        self.tmp.cleanup()

    def state_response(self):
        return io.BytesIO(json.dumps({"peers": [{
            "alias": "Test peer", "fingerprint": self.fingerprint,
        }]}).encode())

    def picker(self):
        return CompletedProcess([], 0, stdout=self.fingerprint + "\n", stderr="")

    def test_posts_selected_paths_and_checks_success(self):
        response = io.BytesIO(b'{"session":"test-session"}')
        with patch.object(luciole_send.sys, "argv", [str(SCRIPT), str(self.path)]), \
             patch.object(luciole_send, "urlopen", side_effect=[self.state_response(), response]) as request, \
             patch.object(luciole_send.subprocess, "run", return_value=self.picker()):
            self.assertEqual(luciole_send.main(), 0)
        send_request = request.call_args_list[1].args[0]
        self.assertEqual(send_request.get_method(), "POST")
        self.assertEqual(json.loads(send_request.data)["paths"], [str(self.path)])
        self.assertEqual(send_request.get_header("X-localsend-token"), "test-token")

    def test_reports_daemon_rejection(self):
        rejection = HTTPError("http://127.0.0.1/send", 400, "Bad Request", {},
                              io.BytesIO(b'{"error":"nothing to send"}'))
        with patch.object(luciole_send.sys, "argv", [str(SCRIPT), str(self.path)]), \
             patch.object(luciole_send, "urlopen", side_effect=[self.state_response(), rejection]), \
             patch.object(luciole_send.subprocess, "run",
                          side_effect=[self.picker(), CompletedProcess([], 0)]) as run:
            self.assertEqual(luciole_send.main(), 1)
        self.assertIn("nothing to send", run.call_args_list[1].args[0][-1])


if __name__ == "__main__":
    unittest.main()
