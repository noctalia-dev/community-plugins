from copy import deepcopy
import os
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session, layout_token
from backend.hyprland_adapter import HyprlandBackend
from backend.niri import NiriBackend
from backend.state import identity, rollback_layout, snapshot
from backend.umbriel import UmbrielBackend
from test_display_manager import detected


def inventory():
    return {"DP-1": detected("DP-1"), "DP-2": detected("DP-2", 1920)}


class RollbackMergeTest(unittest.TestCase):
    def test_preserves_an_untouched_output_and_an_unrelated_field(self):
        original = snapshot(inventory())
        preview = deepcopy(original)
        preview["DP-1"].update(x=-30, y=15)
        now = deepcopy(preview)
        now["DP-1"]["y"] = 160
        now["DP-2"]["y"] = 280
        wanted, conflicts = rollback_layout(original, preview, now, inventory(), set(now))
        self.assertEqual(set(wanted), {"DP-1"})
        self.assertEqual((wanted["DP-1"]["x"], wanted["DP-1"]["y"]), (0, 160))
        self.assertEqual(conflicts, ["Preserved newer settings on DP-1: y"])

    def test_session_rollback_never_commands_the_unedited_head(self):
        with tempfile.TemporaryDirectory() as root, patch.dict(os.environ, {"XDG_RUNTIME_DIR": root}):
            backend = NiriBackend(f"{root}/niri.sock")
            session = Session(backend)
            devices = inventory()
            original = snapshot(devices)
            preview = deepcopy(original)
            preview["DP-1"]["y"] = 10
            devices["DP-1"]["logical"]["y"] = 10
            devices["DP-2"]["logical"]["y"] = 163
            pending = {"before": original, "desired": preview,
                       "identities": {name: identity(output) for name, output in devices.items()}}

            def restore(target, old, touched, **options):
                self.assertEqual(touched, ["DP-1"])
                self.assertEqual(target["DP-2"], old["DP-2"])
                devices["DP-1"]["logical"]["y"] = target["DP-1"]["y"]
                return []

            with (patch.object(session, "detect", return_value=devices),
                  patch.object(backend, "apply", side_effect=restore) as apply):
                session.restore(pending)
            apply.assert_called_once()
            self.assertEqual(devices["DP-1"]["logical"]["y"], 0)
            self.assertEqual(devices["DP-2"]["logical"]["y"], 163)

    def test_restores_preview_scale_without_overwriting_foreign_rotation(self):
        devices = inventory()
        original = snapshot(devices)
        preview = deepcopy(original)
        preview["DP-1"]["scale"] = 1.25
        now = deepcopy(preview)
        now["DP-1"]["transform"] = "90"
        wanted, conflicts = rollback_layout(original, preview, now, devices, set(now))
        self.assertFalse(conflicts)
        value = wanted["DP-1"]
        self.assertEqual((value["scale"], value["transform"]), (1, "90"))
        self.assertEqual((value["width"], value["height"]), (1200, 1920))

    def test_enabled_output_with_newer_edits_is_not_disabled(self):
        devices = inventory()
        preview = snapshot(devices)
        original = {**preview, "DP-2": {"enabled": False}}
        now = deepcopy(preview)
        now["DP-2"]["y"] = 10
        wanted, conflicts = rollback_layout(original, preview, now, devices, set(now))
        self.assertFalse(wanted)
        self.assertEqual(conflicts, ["Preserved newer settings on DP-2"])

    def test_umbriel_draft_detects_policy_but_not_instantaneous_activity(self):
        backend = UmbrielBackend("/run/test-umbriel.sock")
        devices = inventory()
        first = devices["DP-1"]
        first.update(vrrPolicy="never", vrrSelector="DP-1", vrrOverride=False, vrr_enabled=False)
        initial = layout_token(backend, devices, snapshot(devices))
        first["vrr_enabled"] = True
        self.assertEqual(layout_token(backend, devices, snapshot(devices)), initial)
        first.update(vrrPolicy="always", vrrOverride=True)
        self.assertNotEqual(layout_token(backend, devices, snapshot(devices)), initial)

    def test_hyprland_adapter_does_not_advertise_vrr_editing(self):
        self.assertFalse(HyprlandBackend.can_edit_vrr)
