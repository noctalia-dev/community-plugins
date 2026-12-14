import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.niri_mirror import NiriMirror
from test_display_manager import detected


ENABLED = detected("eDP-1")
OUTPUTS = {name: ENABLED for name in ("eDP-1", "HDMI-A-1", "DP-1")}
GROUP = {"source": "eDP-1", "targets": ["DP-1", "HDMI-A-1"]}


class MirrorTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.calls = []
        self.active = {}
        self.window_id = 40
        self.mirror = NiriMirror(Path(temp.name), self.run_command)
        for patcher in (
            patch("backend.mirror.find_mirror", return_value="/test/wl-mirror"),
            patch.dict("os.environ", {"WAYLAND_DISPLAY": "wayland-test", "XDG_RUNTIME_DIR": temp.name}),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def run_command(self, *args):
        self.calls.append(args)
        if args[0] == "systemd-run":
            unit = next(arg.split("=", 1)[1] for arg in args if arg.startswith("--unit="))
            self.window_id += 1
            self.active[unit] = {"id": self.window_id, "title": args[args.index("--title") + 1], "output": "eDP-1"}
        elif args[0] == "systemctl":
            if args[2] == "stop":
                for unit in args[3:]:
                    del self.active[unit]
            elif args[-1] in self.active:
                return "active\n"
            else:
                raise ValueError("inactive")
        elif args == ("niri", "msg", "-j", "windows"):
            return json.dumps([{"id": 1, "title": "Other window", "workspace_id": 1},
                               *[{**window, "workspace_id": window["id"]} for window in self.active.values()]])
        elif args == ("niri", "msg", "-j", "workspaces"):
            return json.dumps([{"id": window["id"], "output": window["output"]} for window in self.active.values()])
        elif args[:4] == ("niri", "msg", "action", "move-window-to-monitor"):
            window = next(window for window in self.active.values() if window["id"] == int(args[-2]))
            window["output"] = args[-1]

    def test_one_source_creates_independent_fitted_windows_on_two_targets(self):
        self.mirror.apply(GROUP, OUTPUTS)
        launches = [args for args in self.calls if args[0] == "systemd-run"]
        self.assertEqual(len(launches), 2)
        self.assertEqual({item["output"] for item in self.active.values()}, set(GROUP["targets"]))
        for launch in launches:
            self.assertIn("--setenv=WAYLAND_DISPLAY=wayland-test", launch)
            self.assertEqual(launch[launch.index("--scaling") + 1], "fit")
            self.assertEqual(launch[-1], "eDP-1")
        self.assertNotIn(("niri", "msg", "action", "move-window-to-monitor", "--id", "1", "DP-1"), self.calls)
        self.assertEqual(self.mirror.plan(OUTPUTS), GROUP)
        self.mirror.apply(None, OUTPUTS)
        self.assertEqual(self.active, {})
        self.assertEqual(self.mirror.view(OUTPUTS)["status"], "idle")

    def test_launch_is_not_running_until_all_targets_are_observed_together(self):
        first, second = GROUP["targets"]
        observations = iter([{first}, {second}, {first, second}])

        def placed(*args):
            self.assertEqual(self.mirror.state()["status"], "starting")
            return next(observations)

        with (patch.object(self.mirror, "placed_targets", side_effect=placed) as probe,
              patch("backend.verification.time.sleep")):
            self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(probe.call_count, 3)
        self.assertEqual(self.mirror.state()["status"], "running")

    def test_second_launch_failure_cleans_first_target(self):
        def launch(*args):
            if args[0] == "systemd-run" and self.active:
                raise ValueError("second target failed")
            return self.run_command(*args)

        self.mirror.command = launch
        with self.assertRaisesRegex(ValueError, "second target failed"):
            self.mirror.apply(GROUP, OUTPUTS)
        self.assertFalse(self.active)
        self.assertEqual(self.mirror.state(), {"status": "idle"})

    def test_abandoned_launch_ignores_unrelated_and_foreign_backend_units(self):
        with patch("backend.verification.time.sleep"):
            self.mirror.apply(GROUP, OUTPUTS)
        foreign = "display-manager-umbriel-mirror-" + "a" * 32 + ".service"
        state = self.mirror.state()
        state["units"].update(other=foreign, unrelated="unrelated.service")
        self.mirror.save({**state, "status": "starting"})
        self.assertEqual(self.mirror.view(OUTPUTS)["status"], "ended")
        self.assertFalse(self.active)
        self.assertFalse(any(foreign in args or "unrelated.service" in args for args in self.calls))

    def test_dashed_source_is_rejected_before_any_launch(self):
        with self.assertRaisesRegex(ValueError, "source"):
            self.mirror.apply({**GROUP, "source": "--help"}, {**OUTPUTS, "--help": ENABLED})
        self.assertFalse(self.calls)

    def test_direct_launch_pins_inventory_and_window_commands(self):
        from backend.display_manager import main
        from backend.niri import NiriBackend
        from backend.rollback_session import session_pinned

        backend = NiriBackend("/test/niri")
        def start(group, detected):
            self.assertTrue(session_pinned())
            self.assertEqual(group, GROUP)
            self.assertEqual(detected, OUTPUTS)

        with (patch("backend.display_manager.select_backend", return_value=backend),
              patch("backend.display_manager.capture_endpoints", return_value={"/test/niri": [1, 2, 3, 4]}),
              patch.object(backend, "outputs", return_value=OUTPUTS),
              patch.object(backend, "duplication", return_value=None),
              patch.object(backend, "apply_window_mirror", side_effect=start) as apply,
              patch.object(NiriBackend, "persistent", False)):
            main("mirror-start", json.dumps(GROUP))
            apply.assert_called_once()
        self.assertFalse(session_pinned())

    def test_sleep_blocks_new_mirror_without_stopping_existing_units(self):
        asleep = {**OUTPUTS, "DP-1": {**ENABLED, "powered": False}}
        with self.assertRaisesRegex(ValueError, "must be enabled"):
            self.mirror.apply(GROUP, asleep)
        self.assertFalse(self.active)
        self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(self.mirror.plan(asleep), GROUP)
        self.assertEqual(len(self.active), 2)

    def test_unplug_one_target_preserves_the_other_until_source_goes_away(self):
        self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(
            self.mirror.plan({"eDP-1": ENABLED, "DP-1": ENABLED, "HDMI-A-1": {"logical": None}}),
            {"source": "eDP-1", "targets": ["DP-1"]},
        )
        self.assertEqual([item["output"] for item in self.active.values()], ["DP-1"])
        self.assertEqual(self.mirror.view({"DP-1": ENABLED})["status"], "disconnected")
        self.assertEqual(self.active, {})

    def test_failed_placement_stops_all_transient_processes(self):
        with patch("backend.mirror.time.monotonic", side_effect=[0, 4]):
            with self.assertRaisesRegex(ValueError, "did not open on"):
                self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(self.active, {})
        self.assertEqual(self.mirror.state()["status"], "idle")

    def test_handles_activity_started_by_previous_single_target_release(self):
        self.mirror.apply(GROUP, OUTPUTS)
        old_unit = self.mirror.state()["units"]["HDMI-A-1"]
        self.mirror.save({"status": "running", "source": "eDP-1", "target": "HDMI-A-1", "unit": old_unit})
        self.assertEqual(self.mirror.plan(OUTPUTS), {"source": "eDP-1", "targets": ["HDMI-A-1"]})
        del self.active[old_unit]
        self.assertEqual(self.mirror.view(OUTPUTS)["status"], "ended")

    def test_invalid_or_unavailable_groups_never_start_a_process(self):
        with self.assertRaisesRegex(ValueError, "must be distinct"):
            self.mirror.apply({"source": "eDP-1", "targets": ["eDP-1"]}, OUTPUTS)
        with self.assertRaisesRegex(ValueError, "must be enabled"):
            self.mirror.apply(GROUP, {"eDP-1": ENABLED})
        with patch("backend.mirror.find_mirror", return_value=None):
            with self.assertRaisesRegex(ValueError, "not installed"):
                self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(self.calls, [])


class ProfileDuplicationTest(unittest.TestCase):
    def test_profile_with_only_duplication_changes_does_not_write_kdl(self):
        from backend.display_manager import Session
        from test_display_manager import detected

        hardware = {name: detected(name, index * 1920)
                    for index, name in enumerate(("eDP-1", "DP-1", "HDMI-A-1"))}
        with (
            tempfile.TemporaryDirectory() as directory,
            patch.dict("os.environ", {"XDG_RUNTIME_DIR": directory, "NIRI_SOCKET": "/test", "WAYLAND_DISPLAY": "test"}),
            patch("backend.niri.outputs", return_value=hardware),
            patch("backend.niri.Config") as config,
            patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
            patch("backend.display_manager.verify_endpoints"),
            patch("backend.display_manager.command") as command,
            patch("backend.niri.NiriMirror") as mirror_class,
            patch.object(Session, "stop_timer"),
        ):
            session = Session()
            mirror = mirror_class.return_value
            mirror.plan.return_value = None
            mirror.check.return_value = GROUP
            self.assertTrue(session.preview({"eDP-1": {"enabled": True}}, profile=True, duplication=GROUP))
            pending = session.pending()
            self.assertEqual(command.call_args.args[0], "systemd-run")
            entry, operation, transaction = command.call_args.args[-3:]
            self.assertEqual(Path(entry), session.path / "rollback" / "display_manager.py")
            self.assertTrue(Path(entry).is_file())
            self.assertEqual((operation, transaction), ("timeout", pending["id"]))
            self.assertFalse(pending["changed"])
            mirror.apply.assert_not_called()
            session.keep(pending, False)
            normalized = {name: {**output, "vrrPolicyBackend": True} for name, output in hardware.items()}
            mirror.apply.assert_called_once_with(GROUP, normalized)
            self.assertIsNone(session.pending())
            config.assert_not_called()

    def test_canceled_profile_leaves_running_duplication_group_untouched(self):
        from backend.display_manager import Session
        from test_display_manager import detected

        hardware = {name: detected(name, index * 1920)
                    for index, name in enumerate(("eDP-1", "DP-1", "HDMI-A-1"))}
        with (
            tempfile.TemporaryDirectory() as directory,
            patch.dict("os.environ", {"XDG_RUNTIME_DIR": directory, "NIRI_SOCKET": "/test", "WAYLAND_DISPLAY": "test"}),
            patch("backend.niri.outputs", return_value=hardware),
            patch("backend.display_manager.capture_endpoints", return_value={"/test/socket": [1, 2, 3, 4]}),
            patch("backend.display_manager.verify_endpoints"),
            patch("backend.display_manager.command"),
            patch("backend.niri.NiriMirror") as mirror_class,
        ):
            session = Session()
            mirror = mirror_class.return_value
            mirror.plan.return_value = GROUP
            mirror.check.return_value = None
            self.assertTrue(session.preview({name: {"enabled": True} for name in hardware}, profile=True))
            mirror.apply.assert_not_called()
            session.restore(session.pending())
            # The prior group is still running, so do not replace it on cancel.
            mirror.apply.assert_not_called()
            self.assertIsNone(session.pending())
