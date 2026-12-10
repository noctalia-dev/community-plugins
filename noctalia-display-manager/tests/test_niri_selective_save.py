from contextlib import contextmanager
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.config_editor import Config
from backend.niri import NiriBackend, persistent_edits
from backend.state import save_values, snapshot, target_states
from test_display_manager import detected


class SelectiveNiriSaveTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.config = Path(directory.name) / "config.kdl"
        self.devices = {"DP-1": detected("DP-1")}

    def candidate(self, source, edit, devices=None):
        self.config.write_text(source)
        devices = self.devices if devices is None else devices
        before, after = target_states(devices, {"DP-1": edit})
        values = {"DP-1": save_values(after["DP-1"], before["DP-1"], devices["DP-1"])}
        updates, approvals = Config(self.config).plan(persistent_edits(values, before), devices)
        return updates[self.config], approvals

    def test_only_position_is_written_for_already_enabled_head(self):
        source = 'output "DP-1" {\n    position x=0 y=0\n}\n'
        updated, approvals = self.candidate(source, {"x": 72})
        self.assertEqual(updated, source.replace("x=0", "x=72"))
        self.assertEqual(approvals, [])

    def test_position_preserves_explicit_properties_and_existing_off_preference(self):
        # A head may be temporarily enabled in this session, even though disk says off.
        source = ('output "DP-1" {\n    off\n    mode "1280x720"\n'
                  '    scale 2\n    transform "90"\n    position x=0 y=0\n}\n')
        updated, _ = self.candidate(source, {"y": 42})
        self.assertEqual(updated, source.replace("y=0", "y=42"))

    def test_new_block_contains_only_the_position_and_requires_approval(self):
        updated, approvals = self.candidate("// No output blocks\n", {"x": 72})
        self.assertIn('output "DP-1" {\n    position x=72 y=0\n}', updated)
        self.assertEqual(approvals, [str(self.config)])

    def test_enable_and_disable_keep_structural_semantics(self):
        # target_states requires at least one active output, including on disable.
        second = {"DP-2": detected("DP-2", 3000)}
        off_device = {**self.devices["DP-1"], "current_mode": None, "logical": None}
        enabled, _ = self.candidate(
            'output "DP-1" {\n    off\n    mode "1280x720"\n}\n',
            {"enabled": True, "x": 0}, {"DP-1": off_device, **second},
        )
        self.assertNotIn("off", enabled)
        self.assertIn('mode "1920x1200@60.001"', enabled)
        disabled, _ = self.candidate(
            'output "DP-1" {\n    scale 2\n}\n',
            {"enabled": False}, {**self.devices, **second},
        )
        self.assertIn("    off", disabled)
        self.assertIn("    scale 2", disabled)

    def test_stage_and_keep_validate_the_same_selective_bytes(self):
        self.config.write_text('output "DP-1" {\n    position x=0 y=0\n}\n')
        before, after = target_states(self.devices, {"DP-1": {"x": 60}})
        values = {"DP-1": save_values(after["DP-1"], before["DP-1"], self.devices["DP-1"])}
        backend = NiriBackend("/tmp/fixture-niri.sock")
        previews = []
        output_after = {"DP-1": detected("DP-1", 60)}

        @contextmanager
        def events(_):
            yield 1, None

        with (patch("backend.niri.root_config", return_value=self.config),
              patch("backend.niri.can_verify", return_value=True),
              patch.object(Config, "validate", autospec=True, side_effect=lambda _, updates: previews.append(updates)),
              patch.object(backend, "outputs", return_value=output_after),
              patch("backend.niri.config_events", events),
              patch("backend.niri.journal_path", return_value=1),
              patch("backend.niri.reload_current"),
              patch("backend.niri.confirm_reload")):
            approvals, files = backend.stage_config(after, values, self.devices)
            backend.persist({"id": "fixture", "before": before, "desired": after, "changed": ["DP-1"],
                             "persisted": values, "approvals": approvals, "files": files}, lambda _: None)
        self.assertEqual(previews[0], previews[1])
        self.assertEqual(self.config.read_text(), 'output "DP-1" {\n    position x=60 y=0\n}\n')
