import dbus
import dbus.service as service
import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gtk, Gdk, GLib


class Overlay:
    def __init__(self, app):
        self.app = app
        self.windows = []
        self.monitors = Gdk.Display.get_default().get_monitors()
        self.monitors.connect("items-changed", self.rebuild)

    @property
    def active(self):
        return bool(self.windows)

    def rebuild(self, *_):
        if self.active:
            GLib.idle_add(self.show)

    def show(self):
        self.hide()
        for monitor in self.monitors:
            window = Gtk.ApplicationWindow(application=self.app, decorated=False)
            window.add_css_class("privacy")
            window.set_child(Gtk.Image(icon_name="system-lock-screen-symbolic", pixel_size=52))
            window.connect("close-request", lambda *_: True)
            window.fullscreen_on_monitor(monitor)
            window.present()
            self.windows.append(window)

    def hide(self):
        for window in self.windows:
            window.destroy()
        self.windows.clear()


SNI = "org.kde.StatusNotifierItem"


class Tray(service.Object):
    def __init__(self, app):
        self.app = app
        bus = dbus.SessionBus()
        self.bus = bus
        super().__init__(bus, "/StatusNotifierItem")
        self.registered = False
        self.watch = bus.watch_name_owner("org.kde.StatusNotifierWatcher", self.register)

    def register(self, owner):
        self.registered = False
        if owner:
            proxy = self.bus.get_object(owner, "/StatusNotifierWatcher")
            dbus.Interface(proxy, "org.kde.StatusNotifierWatcher").RegisterStatusNotifierItem(
                "/StatusNotifierItem", reply_handler=self.ready, error_handler=lambda _: None)
        elif hasattr(self.app, "window") and not self.app.window.get_visible():
            self.app.window.present()

    def ready(self):
        self.registered = True

    @service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return dict(Category="ApplicationStatus", Id="xdisplay", Title="xDisplay",
                    Status="Active", IconName="video-display", ItemIsMenu=False,
                    Menu=dbus.ObjectPath("/NO_DBUSMENU"))

    @service.method(dbus.PROPERTIES_IFACE, in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        return self.GetAll(interface)[name]

    @service.method(SNI, in_signature="ii")
    def Activate(self, x, y):
        self.app.window.present()

    @service.method(SNI, in_signature="ii")
    def ContextMenu(self, x, y):
        self.app.window.present()

    @service.method(SNI, in_signature="ii")
    def SecondaryActivate(self, x, y):
        self.app.execute(lambda: self.app.runtime.run("back"))
