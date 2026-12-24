from unittest.mock import Mock, patch

import unittest
import test_controller
from runtime import Runtime


class RuntimeTests(test_controller.Fixture, unittest.TestCase):
    def setUp(self):
        super().setUp()
        patcher = patch("runtime.backend", return_value=self.driver)
        self.addCleanup(patcher.stop)
        patcher.start()
        self.runtime = Runtime(Mock(active=False), Mock(), self.control)

    def test_scenes(self):
        self.runtime.run("away")
        self.power.lock.assert_called_once()
        self.assertFalse(self.driver.outputs["DP"].active)
        self.runtime.run("back")
        self.assertTrue(self.driver.outputs["DP"].active)
        self.power.awake.assert_called_with(False)

    def test_reject_builtin(self):
        with self.assertRaises(RuntimeError):
            self.runtime.command("display.set", dict(id="eDP", on=False))

    def test_system_lock(self):
        self.runtime.command("lock", dict(mode="system"))
        with self.assertRaises(RuntimeError):
            self.runtime.command("unlock", {})
        self.assertEqual(self.runtime.snapshot()["lock"], "system")

    def test_expire(self):
        self.runtime.command("awake.set", dict(on=True, mode="2h"))
        with patch("runtime.time.monotonic", return_value=self.runtime.release+1):
            self.runtime.tick()
        self.power.awake.assert_called_with(False)
