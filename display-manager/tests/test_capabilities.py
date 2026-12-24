import os
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from backend.capabilities import can_persist, capability_view
from backend.dwl import DwlBackend, DwlReader
from backend.hyprland_adapter import HyprlandBackend
from backend.kde import KdeReader
from backend.labwc import LabwcBackend, LabwcReader
from backend.mango import MangoBackend, MangoReader
from backend.niri import NiriBackend
from backend.scroll import ScrollBackend
from backend.sway import SwayBackend
from backend.umbriel import UmbrielBackend
from backend.umbriel_vrr import POLICIES
from backend.umbriel_write import UmbrielWritableBackend
from backend.wlr_session import WlrSessionBackend


class CapabilityTest(unittest.TestCase):
    def test_writable_backend_matrix(self):
        with (patch.dict(os.environ, {}, clear=True), patch.object(NiriBackend, "persistent", True),
              patch.object(WlrSessionBackend, "socket_identity", return_value=(1, 2)),
              patch.object(MangoBackend, "socket_identity", return_value=(3, 4))):
            for backend, mirror, vrr, toggle, persistent in (
                (NiriBackend("/niri"), "window", "activity", True, True),
                (HyprlandBackend(Path("/hypr")), "native", "none", True, True),
                (SwayBackend("/sway"), "none", "toggle", True, False),
                (ScrollBackend("/scroll"), "none", "toggle", True, False),
                (LabwcBackend(Path("/labwc"), "pid"), "none", "none", True, False),
                (UmbrielWritableBackend("/umbriel"), "window", "policy", True, False),
                (MangoBackend(Path("/mango"), Path("/ipc")), "none", "none", False, False),
                (DwlBackend(Path("/dwl"), "local"), "none", "none", False, False),
            ):
                with self.subTest(backend=backend.id):
                    flags = capability_view(backend)
                    self.assertTrue(flags["edit"])
                    self.assertEqual(flags["mirrorMode"], mirror)
                    self.assertEqual(flags["vrrMode"], vrr)
                    self.assertEqual(flags["vrrEdit"], vrr == "toggle")
                    self.assertEqual(flags["vrrPolicies"], POLICIES if vrr == "policy" else ())
                    self.assertEqual(flags["outputToggle"], toggle)
                    self.assertEqual(flags["panelRecovery"], toggle)
                    self.assertEqual(flags["persist"], persistent)

    def test_read_only_and_native_handoff(self):
        with patch("backend.kde.shutil.which", return_value="/bin/kcmshell6"):
            kde = KdeReader("/fixture")
        self.assertEqual(capability_view(kde)["nativeSettings"], "kde")
        self.assertTrue(capability_view(kde)["nativeSettingsAvailable"])
        for reader in (kde, UmbrielBackend("/umbriel"), MangoReader(Path("/mango"), None),
                       DwlReader(Path("/dwl"), "local"), LabwcReader(Path("/labwc"), "pid")):
            with self.subTest(backend=reader.id):
                flags = capability_view(reader, persist=True)
                self.assertEqual(flags["mirrorMode"], "none")
                self.assertEqual(flags["vrrMode"], "none")
                for key in ("edit", "persist", "vrrEdit", "outputToggle", "panelRecovery"):
                    self.assertFalse(flags[key])

    def test_new_adapter_cannot_inherit_unadvertised_writes(self):
        adapter = SimpleNamespace(can_edit=True, mirror_mode="none", switch_panel=lambda: None)
        flags = capability_view(adapter)
        self.assertFalse(flags["persist"])
        self.assertFalse(flags["vrrEdit"])
        self.assertFalse(flags["outputToggle"])
        self.assertFalse(flags["panelRecovery"])

    def test_persistence_uses_transaction_scope_and_window_only_is_temporary(self):
        with patch.dict(os.environ, NOCTALIA_UMBRIEL_MANAGED_FILE="/tmp/displays.toml"):
            backend = UmbrielWritableBackend("/umbriel")
            self.assertTrue(capability_view(backend)["persist"])
            self.assertFalse(can_persist(backend, {"changed": []}))
        niri = NiriBackend("/niri")
        self.assertTrue(can_persist(niri, {"changed": ["DP-1"], "files": {"a": "hash"}}))
        self.assertFalse(can_persist(niri, {"changed": ["DP-1"], "files": {}}))
