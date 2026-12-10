from pathlib import Path
import unittest
from unittest.mock import patch

from backend.umbriel_mirror import APP_ID, UmbrielMirror


OUTPUTS = {name: {"logical": {}} for name in ("eDP-1", "DP-1", "HDMI-A-1")}
GROUP = {"source": "eDP-1", "targets": ["DP-1", "HDMI-A-1"]}


class MemoryMirror(UmbrielMirror):
    def state(self):
        return dict(self.saved)

    def save(self, state):
        self.saved = dict(state)


class UmbrielMirrorTest(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.units = {}
        self.mirror = MemoryMirror(Path("/fixture"), self.command, lambda: list(self.units.values()))
        self.mirror.save({"status": "idle"})
        for mock in (
            patch("backend.mirror.find_mirror", return_value="/test/wl-mirror"),
            patch("backend.umbriel_mirror.find_mirror", return_value="/test/wl-mirror"),
            patch.dict("os.environ", {"WAYLAND_DISPLAY": "wayland-3", "XDG_RUNTIME_DIR": "/fixture"}),
        ):
            mock.start()
            self.addCleanup(mock.stop)

    def command(self, *args):
        self.calls.append(args)
        if args[0] == "systemd-run":
            unit = next(arg.removeprefix("--unit=") for arg in args if arg.startswith("--unit="))
            self.units[unit] = {"title": args[args.index("--title") + 1],
                                "output": args[args.index("--fullscreen-output") + 1],
                                "app_id": APP_ID, "fullscreen": True, "visible": True}
            self.assertEqual(args[-1], "eDP-1")
        elif args[0:3] == ("systemctl", "--user", "is-active"):
            return "active" if args[3] in self.units else "inactive"
        elif args[0:3] == ("systemctl", "--user", "stop"):
            for unit in args[3:]:
                self.units.pop(unit, None)
        else:
            self.fail(f"Unexpected command: {args}")

    def test_verified_targets_and_scoped_hotplug_cleanup(self):
        self.mirror.apply(GROUP, OUTPUTS)
        self.assertEqual(self.mirror.view(OUTPUTS)["targets"], ["DP-1", "HDMI-A-1"])
        self.assertEqual(len(self.units), 2)
        surviving = {name: OUTPUTS[name] for name in ("eDP-1", "DP-1")}
        self.assertEqual(self.mirror.view(surviving)["targets"], ["DP-1"])
        self.assertEqual(len(self.units), 1)
        self.assertEqual(self.mirror.view({"DP-1": OUTPUTS["DP-1"]})["status"], "disconnected")
        self.assertFalse(self.units)

    def test_unverified_window_fails_and_stops_all_spawned_units(self):
        for changed in ({"fullscreen": False}, {"visible": False}, {"app_id": "lookalike"}, {"output": "eDP-1"}):
            with (self.subTest(changed=changed),
                  patch("backend.umbriel_mirror.time.monotonic", side_effect=[0, 0, 4]),
                  patch("backend.umbriel_mirror.time.sleep")):
                self.mirror.windows = lambda: [{**window, **changed} for window in self.units.values()]
                with self.assertRaisesRegex(ValueError, "did not open visibly"):
                    self.mirror.apply(GROUP, OUTPUTS)
                self.assertFalse(self.units)
                self.assertEqual(self.mirror.state(), {"status": "idle"})

    def test_abandoned_launch_only_cleans_its_scoped_units(self):
        self.mirror.apply(GROUP, OUTPUTS)
        self.units["unrelated.service"] = {}
        state = self.mirror.state()
        self.mirror.save({**state, "status": "starting", "units": {**state["units"], "other": "unrelated.service"}})
        self.assertEqual(self.mirror.view(OUTPUTS)["status"], "ended")
        self.assertEqual(set(self.units), {"unrelated.service"})
        self.assertFalse(any("unrelated.service" in args for args in self.calls))
