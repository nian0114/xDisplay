import unittest
from unittest.mock import patch

from proximity import Proximity, DEFAULTS


class Sensors(unittest.TestCase):
    def setUp(self):
        self.prox = Proximity(dict(DEFAULTS, automation=True))

    @patch("proximity.time.monotonic", return_value=0)
    def test_absence(self, clock):
        p = self.prox
        p.sample("a", "phone", -44)
        clock.return_value = 6
        p.tick()
        self.assertEqual(p.phase, "leaving")
        clock.return_value = 11
        p.tick(lambda _: "video")
        self.assertEqual(p.phase, "deferred")
        self.assertEqual(p.tick(lambda _: None), "away")
        for i in range(3):
            p.sample("a", "phone", -44)
            self.assertEqual(p.tick(), "back" if i == 2 else None)

    def test_priority(self):
        p = self.prox
        p.sample("w", "watch", -40)
        p.sample("a", "phone", -80)
        p.tick()
        self.assertEqual(p.phase, "near")
        p.configure(dict(priority="any"), {})
        p.tick()
        self.assertEqual(p.phase, "leaving")
        p.sample("a", "phone", -40)
        p.tick()
        self.assertEqual(p.phase, "near")
        p.configure(dict(automation=False), {})
        self.assertFalse(p.samples)

    def test_validation(self):
        with self.assertRaises(ValueError):
            self.prox.configure(dict(debounce=True), {})
