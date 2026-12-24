import unittest
from ble import Receiver, split


class Framing(unittest.TestCase):
    def test_reassembly(self):
        receiver = Receiver()
        packet = bytes(range(255))
        first, *others = split(packet, 8)
        receiver.feed(first)
        for part in reversed(others):
            result = receiver.feed(part)
        self.assertEqual(result, packet)

    def test_restart(self):
        receiver = Receiver()
        receiver.feed(next(split(bytes(50), 0)))
        self.assertEqual(receiver.feed(next(split(b"ok", 0))), b"ok")

    def test_limit(self):
        with self.assertRaises(ValueError):
            list(split(bytes(256 * 17), 1))
