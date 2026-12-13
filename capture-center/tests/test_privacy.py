"""Run from capture-center with python3 -B -m unittest discover -s tests."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import capture_center as cc


def graph(**props):
    return [
        {"type": cc.NODE, "id": 7, "info": {"props": {
            "media.class": "Video/Source", "object.serial": 123, **props}}},
        {"type": cc.NODE, "id": 8, "info": {"state": "running", "props": {
            "media.class": "Stream/Input/Video", "application.name": "Reader"}}},
        {"type": cc.LINK, "id": 9, "info": {
            "state": "active", "output-node-id": 7, "input-node-id": 8}},
    ]


class ScreenSharing(unittest.TestCase):
    def test_only_positive_screen_identification(self):
        for properties in ({}, {"media.role": "Video"}, {"media.role": "Camera"},
                           {"media.role": "Screen", "device.api": "v4l2"},
                           {"media.role": "Screen", "object.serial": None}):
            with self.subTest(properties=properties):
                objects = {}
                cc.apply_batch(objects, graph(**properties))
                self.assertEqual(cc.snapshot(objects, [])["screen"]["apps"], [])

    @patch("subprocess.call", return_value=0)
    @patch("subprocess.check_output")
    def test_recheck_before_destroy(self, dump, destroy):
        active = graph(**{"media.role": "Screen"})
        dump.return_value = json.dumps(active)
        self.assertEqual(cc.stop_sharing(7, 123), 0)
        destroy.assert_called_once_with(["pw-cli", "destroy", "7"])
        destroy.reset_mock()
        with patch("sys.stderr"):
            self.assertNotEqual(cc.stop_sharing(7, 122), 0)
            self.assertNotEqual(cc.stop_sharing(6, 123), 0)
            active[-1]["info"]["state"] = "paused"
            for batch in (active, graph(), graph(**{"media.role": "Camera"}), []):
                dump.return_value = json.dumps(batch)
                self.assertNotEqual(cc.stop_sharing(7, 123), 0)
        destroy.assert_not_called()


class CameraSelection(unittest.TestCase):
    def test_disconnect_during_call(self):
        objects = {}
        cc.apply_batch(objects, graph(**{"node.name": cc.VCAM_NODE_NAME}))
        first = {"name": "a", "serial": 100, "heldDirectly": False}
        other = {"name": "b", "serial": 200, "heldDirectly": False}
        for saved in (True, False):
            with self.subTest(saved=saved), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "framing.json"
                if saved:
                    path.write_text('{"source":"a"}')
                controller = cc.VirtualCamera(path)
                controller.ready = True
                controller.spawn = Mock()
                controller.send = Mock(return_value=True)
                controller.update(objects, [first, other], 1)
                controller.send.assert_called_once_with("start 100")
                controller.send.reset_mock()
                controller.update(objects, [other], 2)
                controller.update(objects, [other], 5)
                controller.send.assert_called_once_with("stop")
                self.assertIsNone(controller.input_serial)
                self.assertEqual(controller.info()["source"], "a")
                controller.send.reset_mock()
                path.write_text('{"source":"b"}')
                controller.framing_mtime = None
                controller.update(objects, [other], 6)
                controller.send.assert_called_once_with("start 200")
