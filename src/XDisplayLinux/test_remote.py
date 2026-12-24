import json
import unittest
from unittest.mock import Mock, patch

from remote import Hub, Soup, GLib, local
from wire import Channel, encode


class RemoteTests(unittest.TestCase):
    def test_addresses(self):
        self.assertTrue(local("::ffff:192.168.1.1"))
        self.assertFalse(local("203.0.113.40"))

    @patch.object(Hub, "publish")
    def test_websocket(self, publish):
        app = Mock(settings={"devices": {"a": {}}}, mac={"id": "12345678"})
        hub = Hub(app)
        self.addCleanup(hub.stop)
        hub.start_pair()
        client = Channel("a", bytes(32))
        hub.channels["a"] = Channel("a", bytes(32))
        session = Soup.Session()
        request = Soup.Message.new("GET", f"ws://127.0.0.1:{hub.port}/xd/v1")
        loop = GLib.MainLoop()
        messages = []

        def receive(ws, kind, raw):
            packet = json.loads(raw.get_data())
            if not messages:
                messages.append(packet["t"])
                cmd = dict(t="cmd", id="1", a="lock")
                ws.send_text(encode(client.send(cmd, "d2m")).decode())
            else:
                messages.append(client.receive(packet, "m2d"))
                loop.quit()

        def connected(session, result):
            self.ws = session.websocket_connect_finish(result)
            self.ws.connect("message", receive)

        session.websocket_connect_async(request, None, None, 0, None, connected)
        source = GLib.timeout_add_seconds(3, loop.quit)
        loop.run()
        self.assertEqual(messages, ["pair.challenge", dict(t="ack", id="1", ok=True)])
        GLib.source_remove(source)
        app.command.assert_called_once_with("lock", {})
