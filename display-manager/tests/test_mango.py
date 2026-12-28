import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.backends import select_backend
from backend.display_manager import Session, main
from backend.mango import MangoBackend, MangoReader, mango_session
from backend.state import snapshot
from backend.wlr_randr import normalize
from test_labwc import output


class MangoTest(unittest.TestCase):
    def test_requires_session_marker_and_owner_signature_for_writes(self):
        base = {"XDG_RUNTIME_DIR": "/runtime", "WAYLAND_DISPLAY": "wayland-2",
                "XDG_CURRENT_DESKTOP": "mango:wlroots"}
        for fields in ({}, {"NOCTALIA_MANGO_EDIT": "1"}, {"MANGO_INSTANCE_SIGNATURE": "/runtime/mango-42.sock"}):
            with self.subTest(fields=fields), patch.dict("os.environ", {**base, **fields}, clear=True):
                self.assertIs(type(select_backend()), MangoReader)
        with patch.dict("os.environ", {**base, "NOCTALIA_MANGO_EDIT": "1",
                                       "MANGO_INSTANCE_SIGNATURE": "/runtime/mango-42.sock"}, clear=True):
            with patch("backend.wlr_session.owned_socket_identity", return_value=(1, 2)) as wayland, patch(
                "backend.mango.owned_socket_identity", return_value=(1, 3)
            ) as mango:
                adapter = select_backend()
                self.assertIsInstance(adapter, MangoBackend)
                self.assertTrue(adapter.session_key.endswith(":1:2:1:3"))
                self.assertEqual(adapter.profile_file, "profiles-mango.json")
                wayland.assert_called_once_with(Path("/runtime/wayland-2"), "Mango")
                mango.assert_called_once_with(Path("/runtime/mango-42.sock"), "Mango")
        for changes in ({"XDG_CURRENT_DESKTOP": "labwc"}, {"WAYLAND_SOCKET": "8"},
                        {"MANGO_INSTANCE_SIGNATURE": "/other/mango-42.sock"},
                        {"MANGO_INSTANCE_SIGNATURE": "/runtime/sway-ipc.1000.1.sock"}):
            with self.subTest(changes=changes), patch.dict("os.environ", {**base, **changes}, clear=True):
                self.assertIsNone(mango_session())

    def test_disabling_or_changing_layout_with_an_asleep_head_is_refused_before_dryrun(self):
        with patch.object(MangoBackend, "socket_identity", return_value=(1, 2, 1, 3)):
            adapter = MangoBackend(Path("/fixture/wayland-2"), Path("/fixture/mango-42.sock"))
        detected = normalize([output("DP-1"), output("DP-2", enabled=False)])
        state = snapshot(detected)
        desired = {"DP-1": {**state["DP-1"], "x": 25}}
        with (patch("backend.wlr_session.kanshi_running", return_value=False),
              patch.object(adapter, "socket_identity", return_value=(1, 2, 1, 3)),
              patch.object(adapter, "outputs", return_value=detected),
              patch("backend.wlr_session.command") as command):
            with self.assertRaisesRegex(ValueError, "enable/disable"):
                adapter.prepare_layout({"DP-1": {"enabled": False}}, None, state, {"DP-1": {"enabled": False}})
            with self.assertRaisesRegex(ValueError, "Wake or enable"):
                adapter.apply(desired, state, ["DP-1"])
            command.assert_not_called()

    def test_preview_timeout_and_session_keep_leave_mango_config_untouched(self):
        with tempfile.TemporaryDirectory() as temporary, patch.dict("os.environ", {
            "XDG_RUNTIME_DIR": temporary, "WAYLAND_DISPLAY": "wayland-2", "XDG_CURRENT_DESKTOP": "mango",
            "MANGO_INSTANCE_SIGNATURE": temporary + "/mango-42.sock", "NOCTALIA_MANGO_EDIT": "1",
        }, clear=True):
            config = Path(temporary) / "config.conf"
            config.write_text("monitor_rule=name:DP-1,x:0\n")
            physical = output("DP-1")
            writes = []

            def wlr_randr(*args):
                if args == ("wlr-randr", "--json"):
                    return json.dumps([physical])
                writes.append(args)
                if "--dryrun" not in args:
                    physical["position"]["x"] = int(args[args.index("--pos")+1].split(",")[0])
                return ""

            with (patch.object(MangoBackend, "socket_identity", return_value=(1, 2, 1, 3)),
                  patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch("backend.wlr_session.command", side_effect=wlr_randr),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.rollback_session.verify_endpoints"),
                  patch("backend.display_manager.command") as timer, patch.object(Session, "stop_timer")):
                view = main("view")
                self.assertFalse(view["capabilities"]["outputToggle"])
                self.assertFalse(view["capabilities"]["persist"])
                request = '{"DP-1":{"x":30}}'
                preview = main("preview", request)
                self.assertEqual(preview["current"]["DP-1"]["x"], 30)
                pinned = Session().pending()["rollback"]
                self.assertEqual(pinned["environment"]["MANGO_INSTANCE_SIGNATURE"], temporary + "/mango-42.sock")
                self.assertEqual(timer.call_args.args[-2:], ("timeout", preview["pending"]["id"]))
                main("timeout", preview["pending"]["id"])
                self.assertEqual(main("view")["current"]["DP-1"]["x"], 0)
                preview = main("preview", request)
                kept = main("keep", json.dumps({"id": preview["pending"]["id"]}))
                self.assertEqual(kept["current"]["DP-1"]["x"], 30)
                self.assertEqual(config.read_text(), "monitor_rule=name:DP-1,x:0\n")
                self.assertEqual([("--dryrun" in call) for call in writes], [True, False] * 3)
