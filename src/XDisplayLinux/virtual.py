"""Virtual output lifetime follows a local Mutter screencast or a KWin lease."""
import subprocess
import time

import dbus
from gi.repository import Gio, GLib

from displays import Mutter, KScreen, backend


class Stream:
    def __init__(self):
        self.process = None
        self.session = None
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        self.service = "org.gnome.Mutter.ScreenCast"

    def call(self, path, suffix, method, args=None):
        return self.bus.call_sync(self.service, path, self.service + suffix, method,
                                  args, None, Gio.DBusCallFlags.NONE, 4000, None)

    def start(self, spec):
        path = "/org/gnome/Mutter/ScreenCast"
        self.session = self.call(path, "", "CreateSession", GLib.Variant("(a{sv})", ({},)))[0]
        opts = {"is-platform": GLib.Variant("b", True)}
        stream = self.call(self.session, ".Session", "RecordVirtual",
                           GLib.Variant("(a{sv})", (opts,)))[0]
        context = GLib.MainContext.new()
        context.push_thread_default()
        nodes = []
        sub = self.bus.signal_subscribe(self.service, self.service + ".Stream", "PipeWireStreamAdded",
            stream, None, Gio.DBusSignalFlags.NONE, lambda *args: nodes.append(args[5][0]))
        try:
            self.call(self.session, ".Session", "Start")
            deadline = time.monotonic() + 3
            while not nodes and time.monotonic() < deadline:
                context.iteration(False)
                time.sleep(0.01)
        finally:
            self.bus.signal_unsubscribe(sub)
            context.pop_thread_default()
        if not nodes:
            raise RuntimeError("PipeWire 虚拟屏启动超时")
        caps = "video/x-raw,width={w},height={h},framerate=0/1,max-framerate={hz}/1".format(**spec)
        self.process = subprocess.Popen(["gst-launch-1.0", "-q", "pipewiresrc",
            f"path={nodes[0]}", "!", caps, "!", "fakesink", "sync=false"])

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(2)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        if self.session:
            try:
                self.call(self.session, ".Session", "Stop")
            except GLib.Error:
                pass


class KWin:
    def __init__(self):
        proxy = dbus.SessionBus().get_object("org.kde.KWin", "/VirtualOutput")
        self.api = dbus.Interface(proxy, "org.kde.KWin.VirtualOutput")
        self.handle = None

    def start(self, spec):
        self.handle = self.api.createOutput(spec["w"], spec["h"], 2.0 if spec["hidpi"] else 1.0)

    def stop(self):
        if self.handle is not None:
            self.api.removeOutput(self.handle)


def attach(spec):
    driver = backend()
    before = driver.read()
    if isinstance(driver, Mutter):
        lease = Stream()
    elif isinstance(driver, KScreen):
        lease = KWin()
    else:
        raise RuntimeError("当前桌面无法动态创建虚拟输出")
    try:
        lease.start(spec)
        for _ in range(35):
            time.sleep(0.1)
            outputs = driver.read()
            added = [n for n in outputs.keys() - before.keys() if outputs[n].active
                     and n.lower().startswith(("meta-", "virtual", "virtual-"))]
            if len(added) == 1:
                lease.name = added[0]
                if isinstance(driver, Mutter) and spec["hidpi"]:
                    if 2.0 not in driver.modes[lease.name][5]:
                        raise RuntimeError("当前分辨率不支持 2 倍缩放")
                    driver.apply(outputs[lease.name], True, None, 2.0)
                return lease
        raise RuntimeError("虚拟输出未生效")
    except Exception:
        lease.stop()
        raise


class Virtuals:
    def __init__(self, specs):
        self.specs = specs
        self.active = {}
        self.automatic = None

    @property
    def names(self):
        return {lease.name for lease in self.active.values()}

    def enable(self, uid):
        if uid not in self.active:
            self.active[uid] = attach(self.specs[uid])

    def disable(self, uid):
        lease = self.active[uid]
        if not any(o.active and n != lease.name for n, o in backend().read().items()):
            raise RuntimeError("请先恢复物理输出")
        lease.stop()
        del self.active[uid]
        if uid == self.automatic:
            self.automatic = None

    def away(self):
        if self.active:
            return
        if not self.specs:
            self.specs["v-away"] = dict(name="挂机虚拟屏", w=1920, h=1080, hz=60, hidpi=False)
        uid = next(iter(self.specs))
        self.enable(uid)
        self.automatic = uid

    def back(self):
        if self.automatic:
            self.disable(self.automatic)
