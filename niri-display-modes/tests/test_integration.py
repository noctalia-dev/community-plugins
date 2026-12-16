import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

CONTROLLER = Path(__file__).parents[1] / "controller.py"

FAKE_NIRI = '''#!/usr/bin/python3
import json, os, pathlib, sys
path = pathlib.Path(os.environ["FAKE_OUTPUTS"])
args = sys.argv[1:]
outputs = json.loads(path.read_text())
if args == ["msg", "--json", "outputs"]:
    print(json.dumps(outputs))
elif args == ["msg", "--json", "windows"]:
    pidfile = pathlib.Path(os.environ["FAKE_MIRROR_PID"])
    print(json.dumps([{"pid": int(pidfile.read_text()), "workspace_id": 2}] if pidfile.exists() else []))
elif args == ["msg", "--json", "workspaces"]:
    print(json.dumps([{"id": 2, "output": "HDMI-A-2"}]))
elif args[:2] == ["msg", "output"]:
    name, action = args[2:4]
    if action == "on" and outputs[name]["logical"] is None:
        outputs[name]["logical"] = {"x": 0, "y": 0}
    elif action == "off":
        outputs[name]["logical"] = None
    elif action == "position":
        outputs[name]["logical"] = {"x": int(args[5]), "y": int(args[6])}
    path.write_text(json.dumps(outputs))
else:
    sys.exit(2)
'''

FAKE_MIRROR = '''#!/usr/bin/python3
import os, pathlib, signal, time
p = pathlib.Path(os.environ["FAKE_MIRROR_PID"])
p.write_text(str(os.getpid()))
def stop(*_):
    p.unlink(missing_ok=True)
    raise SystemExit(0)
signal.signal(signal.SIGTERM, stop)
while True: time.sleep(0.1)
'''


def screen(name, x, y):
    return {"name": name, "make": "Example", "model": name, "serial": None, "logical": {"x": x, "y": y}}


class IntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        bindir = root / "bin"
        bindir.mkdir()
        for name, code in (("niri", FAKE_NIRI), ("wl-mirror", FAKE_MIRROR), ("notify-send", "#!/bin/sh\nexit 0\n")):
            target = bindir / name
            target.write_text(code)
            target.chmod(0o755)
        self.state = root / "outputs.json"
        self.state.write_text(json.dumps({"eDP-1": screen("eDP-1", 0, 1080), "HDMI-A-2": screen("HDMI-A-2", 0, 0)}))
        self.env = {**os.environ, "PATH": str(bindir) + os.pathsep + os.environ["PATH"],
                    "XDG_RUNTIME_DIR": str(root / "runtime"), "XDG_CONFIG_HOME": str(root / "config"),
                    "FAKE_OUTPUTS": str(self.state), "FAKE_MIRROR_PID": str(root / "mirror.pid")}
        self.proc = subprocess.Popen([sys.executable, str(CONTROLLER), "serve"], env=self.env,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.stop)
        self.wait(lambda: (root / "runtime/niri-display-modes/control.sock").exists())

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
        self.proc.communicate(timeout=10)

    def wait(self, predicate):
        for _ in range(120):
            if predicate(): return
            if self.proc.poll() is not None:
                self.fail("controller exited: " + self.proc.stderr.read())
            time.sleep(0.1)
        self.fail("timed out waiting for controller")

    def command(self, *args):
        result = subprocess.run([sys.executable, str(CONTROLLER), *args], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_shutdown_recovers_laptop_display(self):
        self.command("select", "external", "HDMI-A-2")
        self.stop()
        self.assertIsNotNone(json.loads(self.state.read_text())["eDP-1"]["logical"])

    def test_saved_duplicate_restores_after_controller_restart(self):
        self.command("select", "duplicate", "HDMI-A-2")
        self.stop()
        self.assertFalse(Path(self.env["FAKE_MIRROR_PID"]).exists())
        self.proc = subprocess.Popen([sys.executable, str(CONTROLLER), "serve"], env=self.env,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        self.wait(lambda: Path(self.env["FAKE_MIRROR_PID"]).exists())
        self.assertEqual(self.command("status")["mode"], "duplicate")

    def test_duplicate_then_disconnect_and_restore_external_only(self):
        reply = self.command("select", "duplicate", "HDMI-A-2")
        self.assertEqual(reply["mode"], "duplicate")
        self.assertTrue(Path(self.env["FAKE_MIRROR_PID"]).exists())
        reply = self.command("select", "external", "HDMI-A-2")
        self.assertEqual(reply["mode"], "external")
        self.assertFalse(Path(self.env["FAKE_MIRROR_PID"]).exists())
        current = json.loads(self.state.read_text())
        external = current.pop("HDMI-A-2")
        self.state.write_text(json.dumps(current))
        self.wait(lambda: json.loads(self.state.read_text())["eDP-1"]["logical"] is not None)
        current = json.loads(self.state.read_text())
        current["HDMI-A-2"] = external
        self.state.write_text(json.dumps(current))
        self.wait(lambda: json.loads(self.state.read_text())["eDP-1"]["logical"] is None)
        self.assertEqual(self.command("status")["mode"], "external")
        saved = json.loads((Path(self.env["XDG_CONFIG_HOME"]) / "niri-display-modes/config.json").read_text())
        self.assertEqual(saved["mode"], "external")


if __name__ == "__main__":
    unittest.main()
