import io
import json
import os
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.labwc import LabwcBackend, LabwcReader, labwc_session
from backend.state import snapshot
from backend.wlr_randr import normalize


ROOT = Path(__file__).resolve().parents[1]
MODE = {"width": 1920, "height": 1080, "refresh": 59.940002, "preferred": True, "current": True}


def output(name, enabled=True, x=0):
    return {"name": name, "make": "Example", "model": "Panel", "serial": name, "enabled": enabled,
            "position": {"x": x, "y": 0}, "scale": 1.25, "transform": "normal",
            "modes": [{**MODE, "current": enabled}], "adaptive_sync": False}


class LabwcTest(unittest.TestCase):
    def test_uses_labwc_env_not_generic_wlroots_guess(self):
        env = {"LABWC_PID": "42", "WAYLAND_DISPLAY": "wayland-3", "XDG_RUNTIME_DIR": "/fixture",
               "XDG_CURRENT_DESKTOP": "labwc:wlroots"}
        with patch.dict("os.environ", env, clear=True):
            self.assertIs(type(select_backend()), LabwcReader)
            with patch.dict("os.environ", {"NOCTALIA_LABWC_EDIT": "1"}), patch.object(
                LabwcBackend, "socket_identity", return_value=(1, 2)
            ):
                editable = select_backend()
                self.assertIsInstance(editable, LabwcBackend)
                self.assertEqual(editable.profile_file, "profiles-labwc.json")
        for fields in ({"LABWC_PID": ""}, {"XDG_CURRENT_DESKTOP": "GNOME"}, {"WAYLAND_SOCKET": "9"},
                       {"WAYLAND_DISPLAY": "../other"}, {"LABWC_PID": "0"}):
            with self.subTest(fields=fields), patch.dict("os.environ", {**env, **fields}, clear=True):
                self.assertIsNone(labwc_session())

    def test_normalizes_hz_geometry_and_does_not_infer_dpms_or_vrr_capability(self):
        active = {**output("DP-1", x=-800), "transform": "90"}
        outputs = normalize([active, output("DP-2", enabled=False)])
        current = snapshot(outputs)
        self.assertEqual(current["DP-1"]["mode"], "1920x1080@59.940")
        self.assertEqual((current["DP-1"]["x"], current["DP-1"]["width"], current["DP-1"]["height"]),
                         (-800, 864, 1536))
        self.assertIsNone(outputs["DP-1"]["powered"])
        self.assertNotIn("vrr", current["DP-1"])
        self.assertFalse(current["DP-2"]["enabled"])
        self.assertIsNone(outputs["DP-2"]["logical"])

    def test_cli_reads_wlr_randr_json_without_enabling_edits(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "wlr-randr"
            binary.write_text(f"#!{sys.executable}\nimport sys\n"
                              f'assert sys.argv[1:] == ["--json"]\nprint({json.dumps([output("eDP-1")])!r})\n')
            binary.chmod(0o700)
            env = {"LABWC_PID": "42", "XDG_RUNTIME_DIR": temporary, "WAYLAND_DISPLAY": "wayland-3",
                   "PATH": temporary}
            args = [sys.executable, str(ROOT / "display_manager.py")]
            result = subprocess.run([*args, "view"], env=env, cwd=temporary, capture_output=True,
                                    text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            view = json.loads(result.stdout)
            self.assertEqual(view["compositor"], "labwc")
            self.assertFalse(view["capabilities"]["edit"])
            rejected = subprocess.run([*args, "preview", '{"eDP-1":{"x":50}}'], env=env, cwd=temporary,
                                      capture_output=True, text=True, timeout=5)
            self.assertIn("read-only", rejected.stderr)

    def test_poll_only_emits_when_inventory_changes(self):
        first = normalize([output("DP-1")])
        second = normalize([output("DP-2")])
        reader = LabwcReader(Path("/test/wayland"), "42")
        stream = io.StringIO()
        with (patch.object(reader, "outputs", side_effect=[first, first, second, ValueError("done")]),
              patch("backend.polling.time.sleep"), redirect_stdout(stream), self.assertRaisesRegex(ValueError, "done")):
            reader.events()
        self.assertEqual(stream.getvalue().splitlines(), ["outputs", "outputs"])

    def test_kanshi_and_failed_dryrun_do_not_apply(self):
        with patch.object(LabwcBackend, "socket_identity", return_value=(1, 2)):
            backend = LabwcBackend(Path("/test/wayland"), "42")
            detected = normalize([output("DP-1")])
            current = snapshot(detected)
            wanted = {"DP-1": {**current["DP-1"], "x": 50}}
            with (patch("backend.wlr_session.kanshi_running", return_value=True), patch("backend.wlr_session.command") as run,
                  self.assertRaisesRegex(ValueError, "Kanshi")):
                backend.stage_config(wanted, {}, detected)
                run.assert_not_called()
            with (patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch.object(backend, "outputs", return_value=detected),
                  patch("backend.wlr_session.command", side_effect=ValueError("dryrun rejected")) as run):
                with self.assertRaisesRegex(ValueError, "dryrun rejected"):
                    backend.apply(wanted, current, list(wanted))
                self.assertEqual(run.call_args.args[:2], ("wlr-randr", "--dryrun"))
                run.assert_called_once()

    def test_new_endpoint_cannot_restore_old_session_and_profile_never_changes_config(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict("os.environ", {
            "LABWC_PID": "42", "WAYLAND_DISPLAY": "wayland-3", "XDG_RUNTIME_DIR": directory,
            "NOCTALIA_LABWC_EDIT": "1",
        }, clear=True):
            physical = output("DP-1")
            config = Path(directory) / "rc.xml"
            config.write_text("<labwc_config/>\n")

            def wlr_randr(*args):
                if args == ("wlr-randr", "--json"):
                    return json.dumps([physical])
                if "--dryrun" not in args:
                    physical["position"]["x"] = int(args[args.index("--pos")+1].split(",")[0])
                return ""

            with (patch.object(LabwcBackend, "socket_identity", return_value=(1, 2)) as socket,
                  patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch("backend.wlr_session.command", side_effect=wlr_randr),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.rollback_session.verify_endpoints"),
                  patch("backend.display_manager.command") as timer, patch.object(Session, "stop_timer")):
                pending = main("preview", '{"DP-1":{"x":20}}')["pending"]
                self.assertEqual(timer.call_args.args[-2:], ("timeout", pending["id"]))
                preserved = Session().path
                socket.return_value = (1, 3)
                self.assertNotEqual(Session().path, preserved)
                main("timeout", pending["id"])
                self.assertEqual(physical["position"]["x"], 20)
                socket.return_value = (1, 2)
                main("timeout", pending["id"])
                self.assertEqual(physical["position"]["x"], 0)
                pending = main("preview", '{"DP-1":{"x":30}}')["pending"]
                kept = main("keep", json.dumps({"id": pending["id"]}))
                self.assertEqual(kept["current"]["DP-1"]["x"], 30)
                self.assertFalse(kept["capabilities"]["persist"])
                self.assertEqual(config.read_text(), "<labwc_config/>\n")
