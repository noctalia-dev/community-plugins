from contextlib import ExitStack
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from backend.display_manager import Session
from backend.dwl import DwlBackend
from backend.hyprland import normalize as hypr_outputs
from backend.hyprland_adapter import HyprlandBackend
from backend.kde import KdeReader
from backend.labwc import LabwcBackend, LabwcReader
from backend.mango import MangoBackend
from backend.scroll import ScrollBackend
from backend.sway import SwayBackend
from backend.umbriel import UmbrielBackend, normalize as umbriel_outputs
from backend.umbriel_write import UmbrielWritableBackend
from backend.wlr_randr import normalize as wlr_outputs
from test_hyprland import monitor
from test_labwc import output as wlr
from test_sway import output as sway
from test_umbriel import OUTPUT
from backend.niri import NiriBackend
from backend.hotplug import Hotplug, watch
from backend.rollback_session import session_pinned
from test_display_manager import detected


PANEL = "eDP-1"
HDMI = "HDMI-A-1"


def disabled(name):
    return {**detected(name), "logical": None, "current_mode": None}


class HotplugTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        folder = stack.enter_context(tempfile.TemporaryDirectory())
        stack.enter_context(patch.dict(os.environ, XDG_RUNTIME_DIR=folder))
        self.lid = stack.enter_context(patch("backend.hotplug.lid_open", return_value=True))
        stack.enter_context(patch("backend.hotplug.locked", return_value=False))
        stack.enter_context(patch("backend.hotplug.kanshi_running", return_value=False))
        self.session = Session(NiriBackend(folder + "/niri.sock"))
        self.live = {PANEL: disabled(PANEL), HDMI: detected(HDMI)}
        self.session.detect = lambda: self.live.copy()
        self.commands = []

        def command(name, action):
            self.commands.append((name, action))
            self.live[name] = detected(name) if action == "on" else disabled(name)

        self.session.backend.switch_panel = lambda n, on, outputs: command(n, "on" if on else "off")
        self.monitor = Hotplug(self.session)
        self.monitor.check()

    def test_unplug_and_return_only_touch_panel_once(self):
        del self.live[HDMI]
        self.assertEqual(self.monitor.check()[PANEL]["current_mode"], 0)
        self.monitor.check()
        self.live[HDMI] = disabled(HDMI)
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])
        self.live[HDMI] = detected(HDMI)
        self.assertIsNone(self.monitor.check()[PANEL]["current_mode"])
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on"), (PANEL, "off")])

    def test_lid_reopens_without_output_event(self):
        del self.live[HDMI]
        self.lid.return_value = False
        self.monitor.check()
        self.assertFalse(self.commands)
        self.lid.return_value = True
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_pending_preview_defers_rescue(self):
        del self.live[HDMI]
        self.session.record({"id": "preview"})
        self.assertEqual(self.monitor.check(), self.live)
        self.assertFalse(self.commands)
        self.session.marker.unlink()
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_manual_panel_change_releases_ownership(self):
        del self.live[HDMI]
        self.monitor.check()
        self.live[PANEL]["logical"]["scale"] = 1.25
        self.live[HDMI] = detected(HDMI)
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_another_monitor_on_same_port_does_not_disable_panel(self):
        del self.live[HDMI]
        self.monitor.check()
        self.live[HDMI] = {**detected(HDMI), "serial": "other"}
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_unknown_monitor_on_same_port_cannot_turn_off_recovered_panel(self):
        unknown = dict(detected(HDMI), make=None, model=None, serial=None)
        self.live[HDMI] = unknown
        self.monitor.check()
        del self.live[HDMI]
        self.monitor.check()
        self.live[HDMI] = unknown
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_other_active_output_or_no_panel(self):
        del self.live[HDMI]
        self.live["DP-1"] = detected("DP-1")
        self.monitor.check()
        self.live = {HDMI: disabled(HDMI)}
        self.monitor.check()
        self.assertFalse(self.commands)

    def test_manual_external_toggle_is_not_a_reconnect(self):
        self.live[HDMI] = disabled(HDMI)
        self.monitor.check()
        self.live[HDMI] = detected(HDMI)
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_cli_watch_uses_native_ipc_and_waits_for_readback(self):
        from backend.display_manager import cli
        del self.session.backend.switch_panel
        dark = {"Outputs": {PANEL: disabled(PANEL)}}
        lit = {"Outputs": {PANEL: detected(PANEL)}}
        with (patch("sys.argv", ["display_manager.py", "watch"]),
              patch("backend.display_manager.select_backend", return_value=self.session.backend),
              patch("backend.hotplug.capture_endpoints", return_value={"socket": []}),
              patch("backend.polling.select.poll") as poll,
              patch("backend.niri.ipc") as ipc, patch("builtins.print") as notify):
            poll.return_value.poll.side_effect = [[(1, 16)]]
            ipc.side_effect = [dark, dark, {"OutputConfigChanged": "Applied"}, dark, lit]
            cli()
            notify.assert_called_once_with("outputs", flush=True)
            self.assertEqual([call.args[0] for call in ipc.call_args_list], [
                "Outputs", "Outputs", {"Output": {"output": PANEL, "action": "On"}},
                "Outputs", "Outputs"])

    def test_replacement_lost_before_off(self):
        del self.live[HDMI]
        self.monitor.check()
        stale = {**self.live, HDMI: detected(HDMI)}
        self.monitor.reconcile(stale)
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_replacement_lost_during_off(self):
        del self.live[HDMI]
        self.monitor.check()
        self.live[HDMI] = detected(HDMI)
        command = self.session.backend.switch_panel

        def disconnect(name, action, outputs):
            command(name, action, outputs)
            self.live.pop(HDMI, None)

        self.session.backend.switch_panel = disconnect
        self.assertEqual(self.monitor.check()[PANEL]["current_mode"], 0)
        self.assertEqual(self.commands, [(PANEL, "on"), (PANEL, "off"), (PANEL, "on")])

    def test_unverified_on_never_grants_permission_to_disable(self):
        del self.live[HDMI]
        with patch.object(self.session.backend, "switch_panel"), patch("backend.verification.time.sleep"):
            self.monitor.check()
        self.live = {PANEL: detected(PANEL), HDMI: detected(HDMI)}
        self.monitor.check()
        self.assertFalse(self.commands)

    def test_startup_with_no_screen_pins_session_and_deduplicates(self):
        del self.live[HDMI]

        switch = self.session.backend.switch_panel

        def command(name, action, outputs):
            self.assertTrue(session_pinned())
            switch(name, action, outputs)

        with (patch("backend.hotplug.capture_endpoints", return_value={"socket": []}),
              patch("backend.polling.select.poll") as poll, patch("builtins.print") as notify):
            poll.return_value.poll.side_effect = [[], [(1, 16)]]
            self.session.backend.switch_panel = command
            watch(self.session)
            notify.assert_called_once_with("outputs", flush=True)
        self.assertEqual(self.commands, [(PANEL, "on")])
        self.assertFalse(session_pinned())

    def test_lock_and_kanshi_defer_until_safe(self):
        del self.live[HDMI]
        for guard in ("locked", "kanshi_running"):
            with patch("backend.hotplug." + guard, return_value=True):
                self.monitor.check()
                self.assertFalse(self.commands)
        self.monitor.check()
        self.assertEqual(self.commands, [(PANEL, "on")])

    def test_sleep_missing_mode_and_mirror_are_not_replacements(self):
        del self.live[HDMI]
        self.monitor.check()
        for extra in ({"powered": False}, {"current_mode": None, "enabled": True}, {"mirror": PANEL}):
            self.live[HDMI] = {**detected(HDMI), **extra}
            self.monitor.check()
            self.assertEqual(self.commands, [(PANEL, "on")])

    def test_unsupported_backends_have_no_switch(self):
        for adapter in (DwlBackend, MangoBackend, LabwcReader, UmbrielBackend, KdeReader):
            self.assertFalse(hasattr(adapter, "switch_panel"))

    def test_sway_and_scroll_native_commands_respect_power(self):
        for cls in (SwayBackend, ScrollBackend):
            backend = cls("/fixture")
            live = [sway(PANEL, False), sway(HDMI)]
            commands = []

            def ipc(action, *args):
                if action == "get_outputs":
                    return live
                commands.append(args[0])
                live[0] = sway(PANEL, args[0].endswith("enable"))
                return [{"success": True}]

            with self.subTest(cls=cls), patch.object(backend, "ipc", ipc):
                guard = Hotplug(Session(backend))
                guard.check()
                live.pop()
                guard.check()
                live.append(sway(HDMI, power=False))
                guard.check()
                self.assertEqual(commands, ["output eDP-1 enable"])
                live[1]["power"] = True
                guard.check()
                self.assertEqual(commands, ["output eDP-1 enable", "output eDP-1 disable"])

    def test_hyprland_checks_version_enrollment_and_power_before_eval(self):
        backend = HyprlandBackend(Path("/fixture"))
        live = [monitor(PANEL, 1, disabled=True), monitor(HDMI, 2)]
        commands = []

        def apply(wanted, names):
            self.assertEqual(names, [PANEL])
            commands.append(wanted[PANEL]["enabled"])
            live[0]["disabled"] = not commands[-1]

        with (patch.object(backend.hypr, "outputs", side_effect=lambda: hypr_outputs(live)),
              patch.object(backend.hypr, "verify_version") as version,
              patch.object(backend.hypr, "config", return_value=({}, "source")) as config,
              patch.object(backend.hypr, "apply", apply), patch("sys.stderr")):
            guard = Hotplug(Session(backend))
            guard.check()
            live.pop()
            guard.check()
            version.assert_called_once()
            self.assertFalse(commands)
            config.return_value = ({PANEL: {"enabled": False}}, "source")
            guard.check()
            live.append({**monitor(HDMI, 2), "dpmsStatus": False})
            guard.check()
            self.assertEqual(commands, [True])
            live[1]["dpmsStatus"] = True
            guard.check()
            self.assertEqual(commands, [True, False])

    def test_wlr_writers_dry_run_only_the_panel_and_preserve_external(self):
        with patch.object(LabwcBackend, "socket_identity", return_value=(1, 2)):
            labwc = LabwcBackend(Path("/wayland"), "pid")
        for backend in (labwc, UmbrielWritableBackend("/umbriel")):
            def inventory(on):
                if backend is labwc:
                    return wlr_outputs([wlr(PANEL, on), wlr(HDMI)])
                return umbriel_outputs([{**OUTPUT, "name": PANEL, "enabled": on, "powered": on},
                                        {**OUTPUT, "name": HDMI, "powered": True}])

            live = inventory(False)
            calls = []

            def run(*args):
                calls.append(args)
                if "--dryrun" not in args:
                    live[PANEL] = inventory("--on" in args)[PANEL]

            with (self.subTest(backend=backend.id), patch.object(backend, "outputs", side_effect=live.copy),
                  patch("backend.wlr_session.kanshi_running", return_value=False),
                  patch("backend.wlr_session.command", side_effect=run)):
                guard = Hotplug(Session(backend))
                if backend is labwc:
                    external = live.pop(HDMI)
                    guard.check()
                    self.assertFalse(calls)
                    live[HDMI] = external
                guard.check()
                external = live.pop(HDMI)
                guard.check()
                live[HDMI] = external
                guard.check()
                self.assertEqual(len(calls), 4)
                for i, verb in ((0, "--on"), (2, "--off")):
                    self.assertEqual(calls[i][0:5], ("wlr-randr", "--dryrun", "--output", PANEL, verb))
                    self.assertEqual(calls[i + 1], ("wlr-randr", *calls[i][2:]))
                    self.assertNotIn(HDMI, calls[i])

    def test_kanshi_start_after_dry_run_blocks_apply(self):
        backend = UmbrielWritableBackend("/umbriel")
        live = {PANEL: disabled(PANEL)}
        with (patch.object(backend, "outputs", return_value=live),
              patch("backend.wlr_session.kanshi_running", side_effect=[False, True]),
              patch("backend.wlr_session.command") as command):
            with self.assertRaisesRegex(ValueError, "after the dry run"):
                backend.switch_panel(PANEL, True, live)
            command.assert_called_once()
            self.assertIn("--dryrun", command.call_args.args)

    def test_read_only_watch_keeps_observational_events(self):
        from backend.display_manager import cli
        reader = UmbrielBackend("/fixture")
        with (patch("sys.argv", ["display_manager.py", "watch"]),
              patch("backend.display_manager.select_backend", return_value=reader),
              patch.object(reader, "events") as events, patch("backend.display_manager.watch") as recovery):
            cli()
            events.assert_called_once()
            recovery.assert_not_called()

    def test_session_replaced_during_write_ends_watcher(self):
        from backend.rollback_session import SessionReplaced
        del self.live[HDMI]
        with (patch.object(self.session.backend, "switch_panel", side_effect=SessionReplaced()),
              self.assertRaises(SessionReplaced)):
            self.monitor.check()

    def test_subscription_is_only_a_hint_for_fresh_inventory(self):
        from contextlib import nullcontext
        import select
        backend = SwayBackend("/fixture")
        session = Session(backend)
        first = {PANEL: disabled(PANEL), HDMI: detected(HDMI)}
        second = {PANEL: disabled(PANEL)}
        lit = {PANEL: detected(PANEL)}
        with (patch("backend.hotplug.capture_endpoints", return_value={"socket": []}),
              patch.object(backend, "hotplug_events", return_value=nullcontext(3)),
              patch.object(session, "detect", side_effect=[first, second, second, lit]),
              patch.object(backend, "run_commands") as commands,
              patch("backend.polling.select.poll") as poll, patch("backend.polling.os.read", return_value=b"hint"),
              patch("builtins.print") as notify):
            poll.return_value.poll.side_effect = [[(3, select.POLLIN)], [(1, select.POLLHUP)]]
            watch(session)
            commands.assert_called_once_with(["output eDP-1 enable"])
            self.assertEqual(notify.call_count, 2)
