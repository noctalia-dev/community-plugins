import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session, main
from backend.umbriel_vrr import policy_snapshot, selector_for, vrr_key
from backend.umbriel_write import MARKER, UmbrielWritableBackend
from test_umbriel_write import hardware


class UmbrielVrrTest(unittest.TestCase):
    def test_identity_config_wins_and_unknown_key_uses_documented_default(self):
        selected = selector_for({"dp-1": {}, "ACME Panel 123": {}}, "DP-1", "acme Panel 123")
        self.assertEqual(selected, "ACME Panel 123")
        value = policy_snapshot({}, lambda verb, args: {"err": "unknown config key: " + args[0]}, "DP-1", None)
        self.assertEqual(value, {"vrrPolicy": "disabled", "vrrOverride": False, "vrrSelector": "DP-1"})

    def test_policy_preview_timeout_preserves_actual_activity_and_restores_prior_override(self):
        self.run_transaction(managed=False)

    def test_managed_policy_is_saved_before_scoped_override_is_removed(self):
        self.run_transaction(managed=True)

    def run_transaction(self, managed):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            include = root / "managed.toml"
            original = MARKER + "\n"
            include.write_text(original)
            environment = {"XDG_RUNTIME_DIR": temporary}
            if managed:
                environment["NOCTALIA_UMBRIEL_MANAGED_FILE"] = str(include)
            with patch.dict("os.environ", environment, clear=True):
                backend = UmbrielWritableBackend("/test/socket")
            overrides = {} if managed else {vrr_key("DP-1"): "always"}
            key = vrr_key("DP-1")
            calls = []

            def query(action, args):
                calls.append((action, tuple(args)))
                self.assertEqual(args[0], key)
                if action == "config-set":
                    overrides[key] = json.loads(args[1])
                elif action == "config-unset":
                    if managed:
                        self.assertIn('vrr = "fullscreen_any"', include.read_text())
                        self.assertNotIn("mode =", include.read_text())
                    overrides.pop(key)
                return {"ok": None}

            def outputs():
                detected = hardware()
                fallback = "fullscreen_any" if 'vrr = "fullscreen_any"' in include.read_text() else "disabled"
                detected["DP-1"].update(vrrPolicy=overrides.get(key, fallback),
                                        vrrOverride=key in overrides, vrrSelector="DP-1",
                                        vrr_enabled=False, vrrPolicyBackend=True)
                return detected

            def config_value(_name, field, *, timeout):
                values = {"enabled": True, "mode": "1920x1200@59.940", "position": [0, 0],
                          "scale": 1, "transform": "normal", "vrr": "fullscreen_any"}
                return values[field]

            with (patch.dict("os.environ", environment, clear=True),
                  patch("backend.display_manager.select_backend", return_value=backend),
                  patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
                  patch("backend.display_manager.verify_endpoints"),
                  patch("backend.display_manager.command"),
                  patch("backend.umbriel_write.command", return_value='{"valid":true,"diagnostics":[]}') as command,
                  patch("backend.umbriel_write.shutil.which", return_value="/test/wlr-randr"),
                  patch.object(backend, "outputs", side_effect=outputs),
                  patch.object(backend, "policy_ipc", side_effect=query),
                  patch.object(backend, "config_value", side_effect=config_value),
                  patch.object(Session, "stop_timer")):
                pending = main("preview", '{"DP-1":{"vrrPolicy":"fullscreen_any"}}')
                self.assertEqual(pending["current"]["DP-1"]["vrrPolicy"], "fullscreen_any")
                self.assertFalse(pending["detected"]["DP-1"]["vrr_enabled"])
                self.assertEqual(include.read_text(), original)
                if managed:
                    result = main("keep", json.dumps({"id": pending["pending"]["id"]}))
                    self.assertEqual(result["status"], "saved")
                    self.assertEqual(result["current"]["DP-1"]["vrrPolicy"], "fullscreen_any")
                    self.assertNotIn(key, overrides)
                else:
                    main("timeout", pending["pending"]["id"])
                    result = main("view")
                    self.assertEqual(result["status"], "restored")
                    self.assertEqual(overrides[key], "always")
                self.assertEqual(len(calls), 2)
                self.assertFalse(any(x.args[0] == "wlr-randr" for x in command.call_args_list))
