import ipaddress
import json
import time

import dbus
import gi
from cryptography.exceptions import InvalidTag

gi.require_version("Soup", "3.0")
from gi.repository import GLib, Soup

from wire import Channel, ClockSkew, Keyring, Pairing, encode, millis


def local(ip):
    addr = ipaddress.ip_address(ip)
    if getattr(addr, "ipv4_mapped", None):
        addr = addr.ipv4_mapped
    return addr.is_loopback or addr.is_link_local or any(
        addr in ipaddress.ip_network(cidr)
        for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7"))


class Peer:
    def __init__(self, send, close, ble=False):
        self.send = send
        self.close = close
        self.ble = ble
        self.uid = None
        self.errors = 0
        self.last = time.monotonic()


class Hub:
    def __init__(self, app):
        self.app = app
        self.devices = app.settings["devices"]
        self.mac = app.mac
        self.store = Keyring()
        self.channels = {}
        self.peers = set()
        self.pair = None
        self.group = None
        self.warning = ""
        self.server = Soup.Server()
        self.server.add_websocket_handler("/xd/v1", None, None, self.connect)
        try:
            self.server.listen_all(8420, 0)
        except GLib.Error:
            self.server.listen_all(0, 0)
        self.port = self.server.get_uris()[0].get_port()
        try:
            self.publish()
        except dbus.DBusException:
            self.warning = "Avahi 不可用，请扫码连接"

    def publish(self):
        bus = dbus.SystemBus()
        service = "org.freedesktop.Avahi"
        root = dbus.Interface(bus.get_object(service, "/"), service + ".Server")
        self.group = dbus.Interface(bus.get_object(service, root.EntryGroupNew()),
                                    service + ".EntryGroup")
        txt = ["v=1", "mac=" + self.mac["id"], "name=" + self.mac["name"]]
        self.group.AddService(-1, -1, 0, "xDisplay-" + self.mac["id"], "_xdisplay._tcp",
                              "", "", self.port, [dbus.ByteArray(s.encode()) for s in txt])
        self.group.Commit()

    def connect(self, server, message, path, ws, *_):
        if not local(message.get_remote_host()) or len(self.peers) >= 32:
            ws.close(1008, "unavailable")
            return
        ws.set_max_incoming_payload_size(65536)
        peer = Peer(lambda data: ws.send_text(data.decode()), lambda: ws.close(1000, "bye"))
        self.peers.add(peer)
        ws.connect("closed", lambda _: self.peers.discard(peer))
        ws.connect("message", lambda _, kind, data: self.receive(peer, data.get_data())
                   if kind == Soup.WebsocketDataType.TEXT else self.drop(peer))
        if self.pair and self.pair.active:
            peer.send(encode(self.pair.challenge()))

    def drop(self, peer):
        if peer in self.peers:
            self.peers.remove(peer)
            peer.close()

    def stop(self):
        for peer in list(self.peers):
            self.drop(peer)
        self.server.disconnect()
        if self.group:
            try:
                self.group.Free()
            except dbus.DBusException:
                pass

    def start_pair(self):
        self.pair = Pairing(self.mac)
        return self.pair

    def revoke(self, uid):
        for peer in list(self.peers):
            if peer.uid == uid:
                self.drop(peer)
        self.channels.pop(uid, None)
        self.devices.pop(uid, None)
        self.app.prox.samples.pop(uid, None)
        if self.app.prox.target == uid:
            self.app.prox.reset()
        self.app.save()
        self.store.remove(uid)

    def pair_request(self, peer, packet):
        if not self.pair or not self.pair.active:
            return dict(t="pair.err", code="not_pairing", msg="配对已结束")
        try:
            secret, response = self.pair.accept(packet)
        except (KeyError, TypeError, ValueError) as exc:
            code = str(exc) if str(exc) in ("bad_proof", "locked") else "bad_request"
            return dict(t="pair.err", code=code, msg="配对失败")
        dev = packet["dev"]
        uid = dev["id"]
        try:
            self.store.store(uid, secret)
            for old in list(self.peers):
                if old.uid == uid:
                    self.drop(old)
            self.channels[uid] = Channel(uid, secret)
            self.devices[uid] = {k: dev[k] for k in ("name", "kind", "platform")}
            self.app.save()
        except Exception:
            return dict(t="pair.err", code="failed", msg="无法保存设备，请检查密钥环")
        self.app.changed()
        return response

    def receive(self, peer, raw):
        if peer not in self.peers:
            return
        peer.last = time.monotonic()
        try:
            packet = json.loads(raw)
            if not isinstance(packet, dict):
                raise ValueError()
            if packet.get("t") == "pair.req" and not peer.ble and not peer.uid:
                peer.send(encode(self.pair_request(peer, packet)))
                return
            uid = packet["dev"]
            if uid not in self.devices or (peer.uid and peer.uid != uid):
                raise ValueError()
            if uid not in self.channels:
                self.channels[uid] = self.store.load(uid)
            msg = self.channels[uid].receive(packet)
            if not isinstance(msg, dict):
                raise ValueError()
            peer.uid = uid
            self.dispatch(peer, msg)
        except ClockSkew:
            peer.send(encode(dict(t="err", code="clock_skew", serverTime=millis())))
        except (KeyError, TypeError, ValueError, InvalidTag, RecursionError, GLib.Error):
            peer.errors += 1
            if peer.errors >= 5:
                self.drop(peer)

    def reply(self, peer, msg):
        peer.send(encode(self.channels[peer.uid].send(msg)))

    def dispatch(self, peer, msg):
        kind = msg["t"]
        if kind == "hello":
            self.reply(peer, dict(t="state", s=self.app.snapshot()))
        elif kind == "ping":
            self.reply(peer, dict(t="pong"))
        elif kind == "prox":
            self.app.sample(peer.uid, msg["rssi"])
        elif kind == "cmd" and isinstance(msg["id"], str) and len(msg["id"]) <= 128:
            action = msg["a"]
            ack = dict(t="ack", id=msg["id"], ok=True)
            try:
                if action not in ("state.get", "device.unpair"):
                    self.app.command(action, msg.get("p") or {})
            except (TypeError, ValueError, KeyError, AttributeError):
                ack.update(ok=False, code="bad_request", err="参数错误")
            except Exception as exc:
                ack.update(ok=False, code="blocked", err=str(exc))
            self.reply(peer, ack)
            if action == "device.unpair":
                self.revoke(peer.uid)
            self.app.changed()
        else:
            raise ValueError()

    def tick(self):
        for peer in list(self.peers):
            if not peer.ble and time.monotonic() - peer.last > 90:
                self.drop(peer)

    def push(self):
        state = None
        for peer in list(self.peers):
            if peer.uid:
                state = state or self.app.snapshot()
                self.reply(peer, dict(t="state", s=state))
