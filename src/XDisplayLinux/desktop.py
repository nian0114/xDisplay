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


def bind_shortcut(uid, scene, shortcut):
    import os
    import re
    from gi.repository import Gio
    if "gnome" not in os.getenv("XDG_CURRENT_DESKTOP", "").lower():
        raise RuntimeError("请在当前桌面的快捷键设置中绑定 xdisplay " + uid)
    if not re.fullmatch("[a-z0-9]+", uid):
        raise ValueError()
    schema = "org.gnome.settings-daemon.plugins.media-keys"
    if not Gio.SettingsSchemaSource.get_default().lookup(schema, True):
        raise RuntimeError("缺少 GNOME 快捷键组件")
    root = Gio.Settings.new(schema)
    path = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/xdisplay-" + uid + "/"
    item = Gio.Settings.new_with_path(schema + ".custom-keybinding", path)
    key = "custom-keybindings"
    paths = [p for p in root.get_strv(key) if p != path]
    if shortcut:
        item.set_string("name", "xDisplay · " + scene)
        item.set_string("command", "xdisplay " + uid)
        item.set_string("binding", shortcut)
        paths.append(path)
    else:
        for name in ("name", "command", "binding"):
            item.reset(name)
    if not root.set_strv(key, paths):
        raise RuntimeError("无法写入快捷键")
    Gio.Settings.sync()


def recorder(value):
    button = Gtk.Button(label=value or "录制")
    button.value = value
    button.recording = False

    def start(*_):
        button.recording = True
        button.grab_focus()
        button.set_label("…")

    def pressed(_, key, code, state):
        if not button.recording:
            return False
        mods = state & Gtk.accelerator_get_default_mod_mask()
        if key == Gdk.KEY_BackSpace:
            button.value = ""
        elif key != Gdk.KEY_Escape:
            if not mods or not Gtk.accelerator_valid(key, mods):
                return True
            button.value = Gtk.accelerator_name(Gdk.keyval_to_lower(key), mods)
        button.set_label(button.value or "录制")
        button.recording = False
        return True

    keys = Gtk.EventControllerKey()
    keys.connect("key-pressed", pressed)
    button.add_controller(keys)
    button.connect("clicked", start)
    return button
