import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class BackendLayoutTest(unittest.TestCase):
    def test_cli_and_rollback_after_plugin_checkout_is_removed(self):
        with tempfile.TemporaryDirectory(prefix="display layout ") as temporary:
            base = Path(temporary)
            checkout = base / "plugin checkout"
            checkout.mkdir()
            shutil.copy2(ROOT / "display_manager.py", checkout)
            shutil.copytree(ROOT / "backend", checkout / "backend")
            fake_niri = base / "niri"
            fake_niri.write_text(
                '#!/bin/sh\n[ "$*" = "msg -j outputs" ] || exit 1\nprintf "{}\\n"\n'
            )
            fake_niri.chmod(0o700)
            env = {**os.environ, "XDG_RUNTIME_DIR": temporary,
                   "NIRI_SOCKET": str(base / "test socket"), "PATH": f"{base}:/usr/bin:/bin"}
            for name in ("HYPRLAND_INSTANCE_SIGNATURE", "WAYLAND_DISPLAY", "PYTHONPATH"):
                env.pop(name, None)

            view = subprocess.check_output(
                [sys.executable, str(checkout / "display_manager.py"), "view"],
                env=env, cwd=base, text=True, timeout=10,
            )
            self.assertEqual(json.loads(view)["status"], "ready")

            stage = """
from backend.display_manager import Session, timer_environment
session = Session()
session.record({"id": "test", "before": {}, "identities": {},
                "rollback": {"backend": "niri", "environment": timer_environment(session.backend.timer_env),
                             "endpoints": {session.backend.session_key: [1, 2, 3, 4]}}})
print(session.stage_rollback())
"""
            entry = Path(subprocess.check_output(
                [sys.executable, "-c", stage], env=env, cwd=checkout, text=True, timeout=10,
            ).strip())
            shutil.rmtree(checkout)
            # Socket validation has its own fixture tests. The staged CLI still
            # must find the pinned session without the checkout or manager env.
            verifier = entry.parent / "backend/rollback_session.py"
            with verifier.open("a", encoding="utf-8") as fixture:
                fixture.write("\ndef verify_endpoints(endpoints):\n    assert list(endpoints.values()) == [[1, 2, 3, 4]]\n")
            # Emulate Niri's now-pinned native IPC in the staged package. If
            # the timer drops its scope, the legacy fake CLI must not hide it.
            with (entry.parent / "backend/niri.py").open("a", encoding="utf-8") as fixture:
                fixture.write("\ndef ipc(request):\n    assert session_pinned() and request == 'Outputs'\n"
                              "    return {'Outputs': {}}\n"
                              "def command(*args):\n    raise AssertionError('unverified Niri CLI in timer')\n")
            env["UMBRIEL_SOCKET"] = str(base / "stale-umbriel.sock")
            env["PATH"] = "/usr/bin:/bin"
            rolled_back = subprocess.check_output(
                [sys.executable, str(entry), "timeout", "test"],
                env=env, cwd=base, text=True, timeout=10,
            )
            self.assertIsNone(json.loads(rolled_back))
            self.assertFalse((entry.parent.parent / "pending.json").exists())
            self.assertEqual(
                json.loads((entry.parent.parent / "status.json").read_text())["status"],
                "restored",
            )
