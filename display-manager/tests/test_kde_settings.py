import subprocess
import unittest
from unittest.mock import patch

from backend.kde_settings import launch


class KdeSettingsLaunchTest(unittest.TestCase):
    @patch("backend.kde_settings.subprocess.Popen")
    def test_early_nonzero_exit_reports_failure(self, popen):
        popen.return_value.wait.return_value = 2
        self.assertEqual(launch(), 1)

    @patch("backend.kde_settings.subprocess.Popen")
    def test_early_zero_exit_allows_activation_of_existing_window(self, popen):
        popen.return_value.wait.return_value = 0
        self.assertEqual(launch(), 0)

    @patch("backend.kde_settings.subprocess.Popen")
    def test_spawn_failure_reports_failure(self, popen):
        popen.side_effect = FileNotFoundError("kcmshell6")
        self.assertEqual(launch(), 1)

    @patch("backend.kde_settings.subprocess.Popen")
    def test_running_gui_is_not_killed_or_connected_to_capture_pipes(self, popen):
        child = popen.return_value
        child.wait.side_effect = subprocess.TimeoutExpired("kcmshell6", 2)
        self.assertEqual(launch(), 0)
        popen.assert_called_once_with(
            ["kcmshell6", "kcm_kscreen"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        child.kill.assert_not_called()
        child.terminate.assert_not_called()
