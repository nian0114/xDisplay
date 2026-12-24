"""BlueZ GATT peripheral. All notifications contain authenticated envelopes."""
import dbus
import dbus.service as service
from gi.repository import GLib

from remote import Peer
from wire import encode

ROOT = "/io/xdisplay/gatt"
SVC = ROOT + "/service0"
PROP = dbus.PROPERTIES_IFACE
OBJECTS = "org.freedesktop.DBus.ObjectManager"
CHAR = "org.bluez.GattCharacteristic1"
ADV = "org.bluez.LEAdvertisement1"
GATT = "org.bluez.GattManager1"
ADVERT = "org.bluez.LEAdvertisingManager1"


def uuid(index):
    return f"7a1c000{index}-5d2e-4b8a-9c3f-0e5d1a2b3c4d"


def split(data, number, size=17):
    count = (len(data) + size - 1) // size
    if not 1 <= count <= 255 or len(data) > 65536:
        raise ValueError("BLE 消息过长")
    for i in range(count):
        yield bytes((number, i, count)) + data[i * size:(i + 1) * size]


class Receiver:
    def __init__(self):
        self.parts = {}

    def feed(self, data):
        number, index, count = data[:3]
        if index >= count or len(data) <= 3:
            raise ValueError()
        if index == 0:
            if len(self.parts) >= 8:
                self.parts.clear()
            self.parts[number] = [None] * count
        parts = self.parts.get(number)
        if not parts or len(parts) != count:
            return
        parts[index] = data[3:]
        if all(parts):
            del self.parts[number]
            packet = b"".join(parts)
            if len(packet) <= 65536:
                return packet


class Node(service.Object):
    def __init__(self, owner, path, interface, **props):
        super().__init__(owner.bus, path)
        self.owner = owner
        self.interface = interface
        self.props = props

    @service.method(PROP, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return self.props if self.interface == interface else {}

    @service.method(PROP, in_signature="ss", out_signature="v")
    def Get(self, interface, key):
        return self.GetAll(interface)[key]

    @service.signal(PROP, signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, invalidated):
        pass


class Advertisement(Node):
    @service.method(ADV)
    def Release(self):
        pass


class Characteristic(Node):
    @service.method(CHAR, in_signature="a{sv}", out_signature="ay")
    def ReadValue(self, options):
        data = encode(dict(v=1, mac=self.owner.hub.mac["id"]))
        return dbus.ByteArray(data[int(options.get("offset", 0)):])

    @service.method(CHAR, in_signature="aya{sv}", byte_arrays=True)
    def WriteValue(self, value, options):
        self.owner.write(bytes(value), options)

    @service.method(CHAR)
    def StartNotify(self):
        self.props["Notifying"] = True

    @service.method(CHAR)
    def StopNotify(self):
        self.props["Notifying"] = False
        self.owner.clear()


class Peripheral(service.Object):
    def __init__(self, hub, failure):
        self.hub = hub
        self.bus = dbus.SystemBus()
        root = dbus.Interface(self.bus.get_object("org.bluez", "/"), OBJECTS)
        adapter = next((path for path, obj in root.GetManagedObjects().items()
                        if GATT in obj and ADVERT in obj), None)
        if not adapter:
            raise RuntimeError("未找到支持 BLE 外设模式的蓝牙适配器")
        super().__init__(self.bus, ROOT)
        self.proxy = self.bus.get_object("org.bluez", adapter)
        self.clients = {}
        self.number = 0
        self.running = True
        self.nodes = [Node(self, SVC, "org.bluez.GattService1", UUID=uuid(1), Primary=True)]
        for i, flag in enumerate(["write", "notify", "read"], 2):
            self.nodes.append(Characteristic(self, SVC + f"/char{i}", CHAR, UUID=uuid(i),
                              Service=dbus.ObjectPath(SVC), Flags=[flag], Notifying=False))
        self.adv = Advertisement(self, "/io/xdisplay/ad", ADV, Type="peripheral",
                                 ServiceUUIDs=["00007a1c-0000-1000-8000-00805f9b34fb", uuid(1)],
                                 LocalName="xDisplay-" + hub.mac["id"][:4])
        self.watch = self.bus.add_signal_receiver(self.device, "PropertiesChanged", PROP,
                        bus_name="org.bluez", path_keyword="path", arg0="org.bluez.Device1")

        def failed(error):
            if self.running:
                self.stop()
                failure(str(error))

        def registered():
            if self.running:
                dbus.Interface(self.proxy, ADVERT).RegisterAdvertisement(
                    self.adv, {}, reply_handler=lambda: None, error_handler=failed)

        dbus.Interface(self.proxy, GATT).RegisterApplication(
            self, {}, reply_handler=registered, error_handler=failed)

    @service.method(OBJECTS, out_signature="a{oa{sa{sv}}}")
    def GetManagedObjects(self):
        return {node.__dbus_object_path__: {node.interface: node.props} for node in self.nodes}

    def device(self, interface, changes, invalidated, path):
        if path in self.clients and not changes.get("Connected", True):
            self.hub.drop(self.clients[path][0])

    def write(self, data, options):
        path = options["device"]
        if path not in self.clients:
            if len(self.clients) >= 16:
                return
            peer = Peer(self.send, lambda: self.clients.pop(path, None), True)
            self.hub.peers.add(peer)
            self.clients[path] = peer, Receiver(), max(17, min(506, int(options.get("mtu", 23)) - 6))
        peer, receiver, _ = self.clients[path]
        packet = receiver.feed(data)
        if packet:
            GLib.idle_add(self.hub.receive, peer, packet)

    def send(self, data):
        size = min((value[2] for value in self.clients.values()), default=17)
        self.number = (self.number + 1) % 256
        for part in split(data, self.number, size):
            self.nodes[2].PropertiesChanged(CHAR, {"Value": dbus.ByteArray(part)}, [])

    def clear(self):
        for peer, _, _ in list(self.clients.values()):
            self.hub.drop(peer)

    def stop(self):
        if not self.running:
            return
        self.running = False
        self.watch.remove()
        self.clear()
        for interface, method, obj in [(ADVERT, "UnregisterAdvertisement", self.adv),
                                         (GATT, "UnregisterApplication", self)]:
            self.proxy.get_dbus_method(method, interface)(obj, reply_handler=lambda: None,
                                                         error_handler=lambda _: None)
        for obj in self.nodes + [self.adv, self]:
            obj.remove_from_connection()
