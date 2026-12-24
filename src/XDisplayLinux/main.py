import sys
import time

import dbus
import gi
from dbus.mainloop.glib import DBusGMainLoop

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk, Gdk, GLib

from ble import Peripheral
from desktop import Overlay, Tray
from displays import backend
from remote import Hub
from runtime import Runtime
from views import Pages, button, column


class App(Gtk.Application, Pages):
    def __init__(self):
        DBusGMainLoop(set_as_default=True)
        super().__init__(application_id="io.xdisplay.Linux",
                         flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)
        self.hub = self.ble = self.tray = None
        self.message = ""
        self.previous = None

    def do_command_line(self, command):
        args = command.get_arguments()[1:]
        if not hasattr(self, "window"):
            self.build()
        if not self.runtime.overlay.active:
            self.window.present()
        if not args:
            self.refresh()
            return 0
        cmd = args[0]
        if cmd == "unlock":
            return self.execute(self.runtime.unlock)
        if cmd == "lock":
            return self.execute(self.runtime.lock)
        if cmd in self.runtime.scenes:
            return self.execute(lambda: self.runtime.run(cmd))
        return 2

    def build(self):
        self.runtime = Runtime(Overlay(self), self.changed)
        self.settings = self.runtime.settings
        self.window = Gtk.ApplicationWindow(application=self, title="xDisplay",
                                            default_width=680, default_height=620)
        self.window.connect("close-request", self.close_window)
        self.set_accels_for_action("app.emergency", ["<Ctrl><Alt>Escape"])
        escape = Gio.SimpleAction.new("emergency", None)
        escape.connect("activate", lambda *_: self.execute(self.runtime.unlock))
        self.add_action(escape)
        css = Gtk.CssProvider()
        css.load_from_data(b""".privacy { background: black; color: #46515d; }
        .group { border-radius: 7px; border: 1px solid alpha(currentColor,.14); }
        .group row { padding: 10px 14px; }
        .heading { font-weight: bold; margin-top: 8px; }
        .error { color: #d04d3b; }""")
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, 600)
        header = Gtk.HeaderBar()
        header.pack_start(button("view-refresh-symbolic", "刷新", self.refresh))
        header.pack_end(button("system-lock-screen-symbolic", "锁屏",
                               lambda: self.execute(self.runtime.lock)))
        self.window.set_titlebar(header)
        box = column(8)
        self.window.set_child(box)
        self.stack = Gtk.Stack(vexpand=True)
        tabs = Gtk.StackSwitcher(stack=self.stack, halign=Gtk.Align.CENTER, margin_top=12)
        box.append(tabs)
        self.notice = Gtk.Label(wrap=True, selectable=True)
        self.notice.add_css_class("error")
        box.append(self.notice)
        box.append(self.stack)
        for name, title in [("monitors", "显示器"), ("scenes", "场景"), ("connection", "连接"),
                            ("proximity", "近场"), ("options", "设置"), ("logs", "日志")]:
            scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
            self.stack.add_titled(scroll, name, title)
        self.stack.connect("notify::visible-child", lambda *_: self.refresh())
        try:
            self.tray = Tray(self)
            self.services()
        except Exception as exc:
            self.error(exc)
        GLib.timeout_add_seconds(1, self.tick)
        self.connect("shutdown", self.cleanup)

    def close_window(self, *_):
        if self.settings["tray"] and self.tray and self.tray.registered:
            self.window.set_visible(False)
        else:
            self.execute(self.exit_app)
        return True

    def exit_app(self):
        if self.runtime.virtual.active:
            self.runtime.control.restore(self.runtime.control.saved)
            for uid in list(self.runtime.virtual.active):
                self.runtime.virtual.disable(uid)
        self.quit()

    def cleanup(self, *_):
        if self.ble:
            self.ble.stop()
        if self.hub:
            self.hub.stop()
        self.runtime.control.power.awake(False)
        for lease in self.runtime.virtual.active.values():
            lease.stop()

    def services(self):
        if self.ble:
            self.ble.stop()
            self.ble = None
        if self.hub and not self.settings["remote"]:
            self.hub.stop()
            self.hub = None
            self.runtime.prox.reset()
        if self.settings["remote"]:
            if not self.hub:
                self.hub = Hub(self.runtime)
            if self.settings["bluetooth"]:
                self.ble = Peripheral(self.hub, self.ble_error)

    def ble_error(self, error):
        self.ble = None
        self.error(error)
        self.refresh()

    def error(self, error):
        self.message = str(error) or "操作失败"
        self.runtime.log(self.message)

    def execute(self, callback):
        self.message = ""
        try:
            callback()
        except Exception as exc:
            self.error(exc)
        self.changed()
        return int(bool(self.message))

    def changed(self):
        self.refresh()
        if self.hub:
            self.hub.push()

    def tick(self):
        try:
            self.runtime.tick()
            if self.hub:
                self.hub.tick()
                if self.hub.pair and not self.hub.pair.active:
                    self.hub.pair = None
                    self.refresh()
            if self.stack.get_visible_child_name() == "proximity":
                self.update_sensors()
            if int(time.monotonic()) % 4 == 0:
                self.poll()
        except Exception as exc:
            self.error(exc)
            self.refresh()
        return True

    def poll(self):
        try:
            obj = dbus.SystemBus().get_object("org.freedesktop.login1",
                                             "/org/freedesktop/login1/session/auto")
            locked = bool(dbus.Interface(obj, dbus.PROPERTIES_IFACE).Get(
                "org.freedesktop.login1.Session", "LockedHint", timeout=1))
            if locked and self.runtime.overlay.active:
                self.runtime.unlock()
        except dbus.DBusException:
            locked = self.runtime.system_locked
        try:
            state = backend().read(), locked
        except Exception:
            return
        self.runtime.system_locked = locked
        if state != self.previous:
            self.previous = state
            self.changed()

    def refresh(self):
        self.notice.set_label(self.message)
        self.notice.set_visible(bool(self.message))
        self.body = column(8, 22)
        self.stack.get_visible_child().set_child(self.body)
        try:
            getattr(self, self.stack.get_visible_child_name())()
        except Exception as exc:
            self.body.append(Gtk.Label(label=str(exc), wrap=True))


if __name__ == "__main__":
    sys.exit(App().run(sys.argv))
