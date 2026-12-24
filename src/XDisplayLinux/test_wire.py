import hmac
import unittest
from unittest.mock import patch

from wire import Channel, Pairing, X25519PrivateKey, public, derive, b64, decode


class WireTests(unittest.TestCase):
    @patch("wire.millis", return_value=1700000000000)
    def test_protocol_vector(self, clock):
        channel = Channel("dev-1", bytes(range(32)))
        packet = dict(v=1, dev="dev-1", ts=clock(), n="oKGio6Slpqeoqaqr",
                      c="MmGNzvJWlwl5v/gk3aIp1GHv4eVz5piPjEPlcQ==")
        self.assertEqual(channel.receive(packet), {"t": "ping"})
        with self.assertRaisesRegex(ValueError, "replay"):
            channel.receive(packet)

    def test_lockout(self):
        pair = Pairing({})
        for _ in range(5):
            with self.assertRaises(KeyError):
                pair.accept({})
        self.assertFalse(pair.active)

    def test_pair(self):
        pair = Pairing({})
        client = X25519PrivateKey.generate()
        code = pair.code.encode()
        keys = pair.pk + public(client)
        proof = hmac.digest(code, b"xd-pair-v1" + keys + b"phone", "sha256")
        dev = dict(id="phone", name="A", kind="phone", platform="android")
        request = dict(dev=dev, pk=b64(public(client)), proof=b64(proof))
        secret, ok = pair.accept(request)
        shared = client.exchange(pair.key.public_key())
        self.assertEqual(secret, derive(shared, b"device-key|phone", code))
        self.assertEqual(decode(ok["confirm"]), hmac.digest(secret, b"xd-pair-ok" + keys, "sha256"))
        self.assertFalse(pair.active)
        channel = Channel("phone", secret)
        self.assertEqual(channel.receive(channel.send({"t": "pong"}), "m2d"), {"t": "pong"})
