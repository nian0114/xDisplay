import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from controller import Controller
from displays import Backend, Output, RandR


class Fake(Backend):
    def __init__(self):
        self.outputs = {"eDP": Output("eDP", True, True),
                        "DP": Output("DP", True, False)}

    def read(self):
        return self.outputs

    def apply(self, output, enabled, saved):
        output.active = enabled


class Fixture:
    def setUp(self):
        self.driver = Fake()
        patcher = patch("controller.backend", return_value=self.driver)
        patcher.start()
        self.addCleanup(patcher.stop)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.power = Mock(fd=None)
        self.control = Controller(Path(temp.name) / "outputs.json", self.power)


class Tests(Fixture, unittest.TestCase):
    def test_last_output(self):
        self.control.toggle("DP", False)
        with self.assertRaises(RuntimeError):
            self.control.toggle("eDP", False)
        self.assertEqual(list(self.control.saved), ["DP"])

    def test_restart(self):
        self.control.away()
        self.assertFalse(self.driver.outputs["DP"].active)
        Controller(self.control.path, self.power).back()
        self.assertTrue(self.driver.outputs["DP"].active)

    def test_failed_lock_rolls_back(self):
        self.power.lock.side_effect = RuntimeError("lock failed")
        with self.assertRaisesRegex(RuntimeError, "lock failed"):
            self.control.away()
        self.assertTrue(self.driver.outputs["DP"].active)
        self.power.awake.assert_called_with(False)

    def test_preserve_manual_inhibit(self):
        self.power.fd = 4
        self.control.away()
        self.control.back()
        self.power.awake.assert_called_once_with(True)

    def test_disconnected_retry(self):
        self.control.away()
        monitor = self.driver.outputs.pop("DP")
        with self.assertRaises(RuntimeError):
            self.control.back()
        self.assertIn("DP", self.control.saved)
        self.driver.outputs["DP"] = monitor
        self.control.back()
        self.power.awake.assert_called_with(False)

    @patch("displays.run", return_value="eDP connected primary 1920x1080+0+0\n"
                                       "DP connected (normal)\nHDMI disconnected")
    def test_randr(self, run):
        outputs = RandR().read()
        self.assertTrue(outputs["eDP"].primary)
        self.assertFalse(outputs["DP"].active)
        self.assertNotIn("HDMI", outputs)
