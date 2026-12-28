from contextlib import contextmanager
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.config_editor import Config
from backend.niri import NiriBackend, persistent_edits
from backend.state import identity, save_values, snapshot, target_states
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
        source = 'output "Example Panel DP-1" {\n    position x=0 y=0\n}\n'
        updated, approvals = self.candidate(source, {"x": 72})
        self.assertEqual(updated, source.replace("x=0", "x=72"))
        self.assertEqual(approvals, [])

    def test_position_preserves_explicit_properties_and_existing_off_preference(self):
        # A head may be temporarily enabled in this session, even though disk says off.
        source = ('output "Example Panel DP-1" {\n    off\n    mode "1280x720"\n'
                  '    scale 2\n    transform "90"\n    position x=0 y=0\n}\n')
        updated, _ = self.candidate(source, {"y": 42})
        self.assertEqual(updated, source.replace("y=0", "y=42"))

    def test_new_block_contains_only_the_position_and_requires_approval(self):
        updated, approvals = self.candidate("// No output blocks\n", {"x": 72})
        self.assertIn('output "Example Panel DP-1" {\n    position x=72 y=0\n}', updated)
        self.assertEqual(approvals, [f'{self.config} · DP-1 → "Example Panel DP-1"'])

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

    def test_model_binding_survives_replacement_and_reconnection(self):
        old = dict(detected("DP-1"), serial=None, model="Old")
        new = dict(old, model="New")
        source = 'output "DP-1" { scale 1; position x=0 y=0; }'
        first, approval = self.candidate(source, {"x": 10}, {"DP-1": old})
        self.assertEqual(approval, [f'{self.config} · DP-1 → "Example Old Unknown"'])
        self.assertEqual(self.config.read_text(), source)
        second, approval = self.candidate(first, {"x": 20}, {"DP-1": new})
        self.assertIn(first, second)
        self.assertIn('output "Example New Unknown"', second)
        self.assertNotIn('output "DP-1"', second)
        self.assertTrue(approval)
        third, approval = self.candidate(second, {"x": 30}, {"DP-1": old})
        self.assertEqual(third, second.replace("x=10", "x=30"))
        self.assertFalse(approval)
        Config(self.config).validate({self.config: third})

    def test_duplicate_selector_keeps_ports_and_refuses_shared_block(self):
        devices = {name: dict(detected(name), serial=None) for name in ("DP-1", "DP-2")}
        self.config.write_text('output "DP-1" { scale 1; }')
        edits = {"DP-1": {"scale": 2}}
        updates, approvals = Config(self.config).plan(edits, devices)
        self.assertEqual(updates[self.config], 'output "DP-1" { scale 2; }')
        self.assertFalse(approvals)
        self.config.write_text('output "EXAMPLE Panel Unknown" { scale 1; }')
        with self.assertRaisesRegex(ValueError, "Ambiguous"):
            Config(self.config).plan(edits, devices)

    def test_internal_and_unidentified_heads_keep_connector_rules(self):
        for name, make in (("eDP-1", "Example"), ("DP-1", None)):
            self.config.write_text("")
            devices = {name: dict(detected(name), make=make)}
            updates, approvals = Config(self.config).plan({name: {"scale": 2}}, devices)
            self.assertIn(f'output "{name}"', updates[self.config])
            self.assertEqual(approvals, [str(self.config)])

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
                             "identities": {"DP-1": identity(self.devices["DP-1"])},
                             "persisted": values, "approvals": approvals, "files": files}, lambda _: None)
        self.assertEqual(previews[0], previews[1])
        self.assertEqual(self.config.read_text(), 'output "Example Panel DP-1" {\n    position x=60 y=0\n}\n')
