"""xDisplay v1 pairing and authenticated envelopes shared by both transports."""
import base64
import hmac
import json
import secrets
import time
from urllib.parse import urlencode

import gi
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

gi.require_version("Secret", "1")
from gi.repository import Secret


def encode(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode()


def b64(data):
    return base64.b64encode(data).decode()


def decode(value):
    return base64.b64decode(value, validate=True)


def derive(key, info, salt=None):
    return HKDF(hashes.SHA256(), 32, salt, b"xdisplay-v1 " + info).derive(key)


def public(key):
    return key.public_key().public_bytes(serialization.Encoding.Raw,
                                         serialization.PublicFormat.Raw)


class Pairing:
    def __init__(self, mac):
        self.key = X25519PrivateKey.generate()
        self.pk = public(self.key)
        self.mac = mac
        self.code = f"{secrets.randbelow(1000000):06}"
        self.until = time.monotonic() + 300
        self.attempts = 5

    @property
    def active(self):
        return self.attempts > 0 and time.monotonic() < self.until

    def url(self, host, port):
        pk = base64.urlsafe_b64encode(self.pk).decode().rstrip("=")
        return "xdisplay://pair?" + urlencode(dict(v=1, mac=self.mac["id"],
            name=self.mac["name"], host=host, port=port, pk=pk, code=self.code))

    def challenge(self):
        return dict(t="pair.challenge", v=1, mac=self.mac, pk=b64(self.pk))

    def accept(self, request):
        if not self.active:
            raise ValueError("not_pairing")
        self.attempts -= 1
        dev = request["dev"]
        for field in ("id", "name", "kind", "platform"):
            if not isinstance(dev[field], str) or not 1 <= len(dev[field]) <= 64 or "\0" in dev[field]:
                raise ValueError("bad_request")
        if dev["kind"] not in ("phone", "watch") or dev["platform"] not in ("android", "ios", "watchos"):
            raise ValueError("bad_request")
        peer = decode(request["pk"])
        keys = self.pk + peer
        uid = dev["id"].encode()
        code = self.code.encode()
        proof = hmac.digest(code, b"xd-pair-v1" + keys + uid, "sha256")
        if not hmac.compare_digest(proof, decode(request["proof"])):
            raise ValueError("bad_proof" if self.attempts else "locked")
        shared = self.key.exchange(X25519PublicKey.from_public_bytes(peer))
        secret = derive(shared, b"device-key|" + uid, code)
        self.attempts = 0
        confirm = hmac.digest(secret, b"xd-pair-ok" + keys, "sha256")
        return secret, dict(t="pair.ok", mac=self.mac, confirm=b64(confirm))


class ClockSkew(ValueError):
    pass


def millis():
    return time.time_ns() // 1000000


class Channel:
    def __init__(self, uid, secret):
        self.uid = uid
        self.keys = {d: AESGCM(derive(secret, d.encode())) for d in ("m2d", "d2m")}
        self.seen = {}

    def aad(self, ts, direction):
        return f"xd1|{self.uid}|{ts}|{direction}".encode()

    def send(self, message, direction="m2d"):
        ts = millis()
        nonce = secrets.token_bytes(12)
        data = self.keys[direction].encrypt(nonce, encode(message), self.aad(ts, direction))
        return dict(v=1, dev=self.uid, ts=ts, n=b64(nonce), c=b64(data))

    def receive(self, envelope, direction="d2m"):
        ts = envelope["ts"]
        nonce = decode(envelope["n"])
        if (envelope["dev"] != self.uid or envelope["v"] != 1 or
                type(ts) is not int or len(nonce) != 12):
            raise ValueError("bad_request")
        data = self.keys[direction].decrypt(nonce, decode(envelope["c"]), self.aad(ts, direction))
        now = millis()
        if abs(ts - now) > 60000:
            raise ClockSkew()
        while self.seen and next(iter(self.seen.values())) < now - 120000:
            del self.seen[next(iter(self.seen))]
        if nonce in self.seen:
            raise ValueError("replay")
        self.seen[nonce] = now
        return json.loads(data)


class Keyring:
    schema = Secret.Schema.new("io.xdisplay.Device", Secret.SchemaFlags.NONE,
                               {"device": Secret.SchemaAttributeType.STRING})

    def load(self, uid):
        return Channel(uid, decode(Secret.password_lookup_sync(self.schema, {"device": uid}, None)))

    def store(self, uid, secret):
        if not Secret.password_store_sync(self.schema, {"device": uid}, Secret.COLLECTION_DEFAULT,
                                          "xDisplay · " + uid, b64(secret), None):
            raise RuntimeError("无法写入系统密钥环")

    def remove(self, uid):
        Secret.password_clear_sync(self.schema, {"device": uid}, None)
