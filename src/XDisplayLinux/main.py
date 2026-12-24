import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk

from controller import Controller
from displays import backend


def button(icon, title, callback):
    widget = Gtk.Button(icon_name=icon, tooltip_text=title)
    widget.connect("clicked", lambda _: callback())
    return widget


def row(icon, title, detail, control):
    box = Gtk.Box(spacing=14, margin_start=14, margin_end=14,
                  margin_top=12, margin_bottom=12)
    box.append(Gtk.Image(icon_name=icon, pixel_size=24))
    labels = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4, hexpand=True)
    labels.append(Gtk.Label(label=title, xalign=0))
    subtitle = Gtk.Label(label=detail, xalign=0, wrap=True)
    subtitle.add_css_class("dim-label")
    labels.append(subtitle)
    box.append(labels)
    control.set_valign(Gtk.Align.CENTER)
    box.append(control)
    return box


class App(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="io.xdisplay.Linux",
                         flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)

    def do_command_line(self, command):
        args = command.get_arguments()[1:]
        if args and args not in (["away"], ["back"], ["lock"]):
            return 2
        if not self.get_active_window():
            self.build()
        self.window.present()
        if not args:
            self.refresh()
            return 0
        return self.execute(getattr(self.control.power if args[0] == "lock"
                                    else self.control, args[0]))

    def build(self):
        self.control = Controller()
        self.window = Gtk.ApplicationWindow(application=self, title="xDisplay",
                                            default_width=490, default_height=510)
        header = Gtk.HeaderBar()
        header.pack_start(button("view-refresh-symbolic", "刷新", self.refresh))
        header.pack_end(button("system-lock-screen-symbolic", "系统锁屏",
                               lambda: self.execute(self.control.power.lock)))
        self.window.set_titlebar(header)
        scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
        self.window.set_child(scroll)
        self.body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10,
                            margin_top=18, margin_bottom=18, margin_start=22, margin_end=22)
        scroll.set_child(self.body)

    def execute(self, callback):
        try:
            callback()
        except Exception as error:
            self.refresh(str(error))
            return 1
        self.refresh()
        return 0

    def section(self, title):
        label = Gtk.Label(label=title, xalign=0, margin_top=6)
        label.add_css_class("heading")
        self.body.append(label)
        group = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE, show_separators=True)
        group.add_css_class("boxed-list")
        self.body.append(group)
        return group

    def display_row(self, output, last):
        switch = Gtk.Switch(active=output.active, sensitive=not last)
        switch.set_tooltip_text("保留最后一个输出" if last else "切换显示输出")
        switch.connect("notify::active", lambda s, _: self.execute(
            lambda: self.control.toggle(output.name, s.get_active())))
        detail = (output.mode or "已开启") if output.active else "已停用"
        icon = "computer-symbolic" if output.builtin else "video-display-symbolic"
        return row(icon, output.name, detail, switch)

    def refresh(self, message=""):
        while child := self.body.get_first_child():
            self.body.remove(child)
        try:
            driver = backend()
            outputs = driver.read()
            group = self.section("显示器    ·    " + driver.title)
            active = sum(o.active for o in outputs.values())
            for output in outputs.values():
                group.append(self.display_row(output, output.active and active == 1))
            if not outputs:
                group.append(Gtk.Label(label="未检测到显示器", margin_top=12, margin_bottom=12))
        except Exception as error:
            message = message or str(error)

        group = self.section("电源与场景")
        switch = Gtk.Switch(active=self.control.power.fd is not None)
        switch.connect("notify::active", self.set_awake)
        group.append(row("battery-good-symbolic", "防止系统休眠", "退出时释放", switch))
        for title, detail, icon, action in [
            ("AI 离座挂机", "防休眠、停用多余外接屏并锁屏", "weather-clear-night-symbolic",
             self.control.away),
            ("办公恢复模式", f"待恢复输出 {len(self.control.saved)} 个", "weather-clear-symbolic",
             self.control.back),
        ]:
            play = button("media-playback-start-symbolic", title,
                          lambda fn=action: self.execute(fn))
            group.append(row(icon, title, detail, play))
        if message:
            label = Gtk.Label(label=message, wrap=True, selectable=True, xalign=0)
            label.add_css_class("error")
            self.body.append(label)

    def set_awake(self, switch, _):
        self.control.auto_awake = False
        self.execute(lambda: self.control.power.awake(switch.get_active()))


if __name__ == "__main__":
    sys.exit(App().run(sys.argv))
