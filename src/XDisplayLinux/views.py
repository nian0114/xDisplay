import secrets
import subprocess

from gi.repository import Gdk, GLib, Gtk

from runtime import ACTIONS
from desktop import bind_shortcut, recorder


def column(spacing, margin=0):
    return Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=spacing,
                   margin_top=margin, margin_bottom=margin, margin_start=margin, margin_end=margin)


def button(icon, title, callback):
    widget = Gtk.Button(icon_name=icon, tooltip_text=title)
    widget.connect("clicked", lambda _: callback())
    return widget


def toggle(active, callback, sensitive=True):
    switch = Gtk.Switch(active=active, sensitive=sensitive)
    switch.connect("notify::active", lambda s, _: callback(s.get_active()))
    return switch


def select(options, current, callback=None):
    menu = Gtk.DropDown.new_from_strings(list(options.values()))
    keys = list(options)
    if current in keys:
        menu.set_selected(keys.index(current))
    if callback:
        menu.connect("notify::selected", lambda m, _: callback(keys[m.get_selected()]))
    return menu


def spin(low, high, value):
    field = Gtk.SpinButton.new_with_range(low, high, 1)
    field.set_value(value)
    return field


def row(group, title, *widgets, detail="", icon=None):
    box = Gtk.Box(spacing=10)
    if icon:
        box.append(Gtk.Image(icon_name=icon, pixel_size=22))
    labels = column(3)
    labels.set_hexpand(True)
    labels.append(Gtk.Label(label=title, wrap=True, xalign=0))
    if detail:
        sub = Gtk.Label(label=detail, wrap=True, xalign=0)
        sub.add_css_class("dim-label")
        labels.append(sub)
    box.append(labels)
    for widget in widgets:
        widget.set_valign(Gtk.Align.CENTER)
        box.append(widget)
    group.append(box)


class Pages:
    def section(self, title, parent=None):
        parent = parent or self.body
        label = Gtk.Label(label=title, xalign=0)
        label.add_css_class("heading")
        parent.append(label)
        group = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE, show_separators=True)
        group.add_css_class("group")
        parent.append(group)
        return group

    def edit(self, title, save):
        window = Gtk.Window(title=title, transient_for=self.window, modal=True, default_width=460)
        box = column(10, 18)
        scroll = Gtk.ScrolledWindow(min_content_height=340, hscrollbar_policy=Gtk.PolicyType.NEVER)
        scroll.set_child(box)
        window.set_child(scroll)
        header = Gtk.HeaderBar()
        header.pack_end(button("object-select-symbolic", "保存",
                               lambda: window.destroy() if not self.execute(save) else None))
        window.set_titlebar(header)
        window.present()
        return box

    def monitors(self):
        rt = self.runtime
        group = self.section("显示器")
        try:
            outputs = rt.outputs()
            total = sum(o.active for o in outputs.values()) + len(rt.virtual.active)
            for name, output in outputs.items():
                control = toggle(output.active, lambda on, n=name: self.execute(
                    lambda: rt.control.toggle(n, on)), not output.active or total > 1)
                row(group, name, control, detail=(output.mode or "已连接") if output.active else "未启用",
                    icon="computer-symbolic" if output.builtin else "video-display-symbolic")
            if not outputs:
                row(group, "没有物理输出")
        except Exception as error:
            row(group, str(error))
        group = self.section("虚拟显示器")
        for uid, spec in rt.virtual.specs.items():
            active = uid in rt.virtual.active
            switch = toggle(active, lambda _, key=uid: self.execute(
                lambda: rt.command("virtual.toggle", dict(id=key))))
            delete = button("user-trash-symbolic", "删除", lambda key=uid: self.remove(rt.virtual.specs, key))
            delete.set_sensitive(not active)
            row(group, spec["name"], switch, delete, detail="{w} × {h} · {hz} Hz".format(**spec),
                icon="video-display-symbolic")
        row(group, "新建虚拟屏", button("list-add-symbolic", "新建", self.new_virtual))
        group = self.section("电源与场景")
        mode = select({"forever": "持续", "2h": "2 小时", "4h": "4 小时"}, rt.mode,
                      lambda m: self.execute(lambda: rt.awake(True, m)))
        row(group, "防止休眠", mode, toggle(rt.control.power.fd is not None,
            lambda on: self.execute(lambda: rt.awake(on, rt.mode))), icon="battery-good-symbolic")
        for key in ("away", "back"):
            row(group, rt.scenes[key]["name"], self.play(key),
                icon="weather-clear-night-symbolic" if key == "away" else "weather-clear-symbolic",
                detail=f"待恢复 {len(rt.control.saved)} 个输出" if key == "back" else "")

    def remove(self, items, uid):
        def delete():
            if items is self.runtime.scenes and items[uid].get("shortcut"):
                bind_shortcut(uid, "", "")
            items.pop(uid)
            for key in ("awayAction", "returnAction"):
                if self.settings["prox"][key] == "scene:" + uid:
                    self.settings["prox"][key] = "default"
            self.runtime.save()
        self.execute(delete)

    def new_virtual(self):
        name = Gtk.Entry(max_length=64)
        width, height = spin(640, 7680, 1920), spin(480, 4320, 1080)
        rate = select({60: "60 Hz", 120: "120 Hz"}, 60)
        dpi = Gtk.Switch()

        def save():
            self.runtime.command("virtual.add", dict(name=name.get_text(), w=width.get_value_as_int(),
                h=height.get_value_as_int(), hz=[60, 120][rate.get_selected()], hidpi=dpi.get_active()))

        group = self.section("新建并挂载", self.edit("虚拟显示器", save))
        row(group, "名称", name)
        row(group, "分辨率", width, height)
        row(group, "刷新率", rate)
        row(group, "HiDPI", dpi)

    def play(self, key):
        return button("media-playback-start-symbolic", "执行", lambda: self.execute(
            lambda: self.runtime.run(key)))

    def scenes(self):
        group = self.section("场景")
        for key, scene in self.runtime.scenes.items():
            widgets = [self.play(key), button("document-edit-symbolic", "编辑",
                                             lambda k=key: self.edit_scene(k))]
            if scene["custom"]:
                widgets.append(button("user-trash-symbolic", "删除",
                    lambda k=key: self.remove(self.runtime.scenes, k)))
            row(group, scene["name"], *widgets, detail=" → ".join(
                ACTIONS.get(a, a) for a in scene["actions"]))
        row(group, "新建场景", button("list-add-symbolic", "新建", self.edit_scene))

    def edit_scene(self, key=None):
        scenes = self.runtime.scenes
        scene = scenes.get(key, dict(name="", actions=[], custom=True, icon="bolt"))
        actions = scene["actions"].copy()
        name = Gtk.Entry(text=scene["name"], max_length=48)
        choices = ACTIONS.copy()
        try:
            for n in self.runtime.outputs():
                choices["output:off:" + n] = "断开 " + n
                choices["output:on:" + n] = "恢复 " + n
        except Exception:
            pass
        menu = select(choices, "awake-on")
        shortcut = recorder(scene.get("shortcut", ""))

        def save():
            if not name.get_text().strip() or not actions:
                raise ValueError("需要场景名称和操作")
            uid = key or secrets.token_hex(5)
            if shortcut.value != scene.get("shortcut", ""):
                bind_shortcut(uid, name.get_text(), shortcut.value)
            scenes[uid] = dict(scene, name=name.get_text(), actions=actions, shortcut=shortcut.value)
            self.runtime.save()

        def update(i=None, move=0):
            if i is None:
                actions.append(list(choices)[menu.get_selected()])
            elif move and 0 <= i+move < len(actions):
                actions[i], actions[i+move] = actions[i+move], actions[i]
            elif not move:
                actions.pop(i)
            draw()

        def draw():
            while child := steps.get_first_child():
                steps.remove(child)
            for i, action in enumerate(actions):
                row(steps, choices.get(action, action),
                    button("go-up-symbolic", "上移", lambda j=i: update(j, -1)),
                    button("go-down-symbolic", "下移", lambda j=i: update(j, 1)),
                    button("list-remove-symbolic", "移除", lambda j=i: update(j)))

        box = self.edit("场景编辑", save)
        group = self.section("场景", box)
        row(group, "名称", name)
        row(group, "全局快捷键", shortcut)
        row(group, "操作", menu, button("list-add-symbolic", "添加", update))
        steps = self.section("执行顺序", box)
        draw()

    def setting(self, key, value):
        def change():
            self.settings[key] = value
            self.runtime.save()
            if key in ("remote", "bluetooth"):
                self.services()
        self.execute(change)

    def connection(self):
        group = self.section(self.runtime.mac["name"] + " · " + self.runtime.mac["id"])
        row(group, "远程控制", toggle(bool(self.hub), lambda v: self.setting("remote", v)))
        if not self.hub:
            return
        row(group, "蓝牙外设", toggle(bool(self.ble), lambda v: self.setting("bluetooth", v)))
        row(group, f"局域网 · {self.hub.port}", button("list-add-symbolic", "开始配对",
            lambda: self.execute(self.hub.start_pair)), detail=self.hub.warning)
        pair = self.hub.pair
        if pair and pair.active:
            addresses = subprocess.check_output(["hostname", "-I"], text=True).split()
            host = next((ip for ip in addresses if "." in ip), "127.0.0.1")
            row(group, "配对码   " + pair.code, button("window-close-symbolic", "取消配对",
                lambda: self.execute(lambda: setattr(self.hub, "pair", None))), detail=host)
            png = subprocess.run(["qrencode", "-o", "-", "-s", "4"],
                input=pair.url(host, self.hub.port).encode(), capture_output=True, check=True).stdout
            image = Gdk.Texture.new_from_bytes(GLib.Bytes.new(png))
            self.body.append(Gtk.Picture(paintable=image, can_shrink=False))
        group = self.section("已配对设备")
        for uid, device in self.settings["devices"].items():
            row(group, device["name"], button("user-trash-symbolic", "取消配对",
                lambda k=uid: self.execute(lambda: self.hub.revoke(k))), detail=device["platform"])
        if not self.settings["devices"]:
            row(group, "暂无设备")

    def update_sensors(self):
        prox = self.runtime.prox
        phase = dict(near="在座", leaving="离座倒计时", deferred="已暂缓", away="离座",
                     returning="回座中")[prox.phase]
        self.sensor.set_label("   ·   ".join([phase, prox.reason or ""] + [
            f"{s['kind']}  {s['rssi']} dBm" if s["connected"] else "失联" for s in prox.sensors()]))

    def proximity(self):
        self.sensor = Gtk.Label()
        self.body.append(self.sensor)
        self.update_sensors()
        cfg = self.settings["prox"]
        group = self.section("自动化")

        def set_value(key, value):
            self.execute(lambda: self.runtime.command("prox.settings", {"prox": {key: value}}))

        for key, title in [("automation", "近场自动化"), ("autoLock", "离座锁屏"),
                           ("watchProximity", "手表近场"), ("guardActive", "活跃保护"),
                           ("guardInput", "键鼠活动"), ("guardVideo", "媒体播放")]:
            row(group, title, toggle(cfg[key], lambda v, k=key: set_value(k, v)))
        actions = {"scene:" + k: s["name"] for k, s in self.runtime.scenes.items()}
        for key, title, items in [
                ("priority", "传感器优先级", {"watch": "手表", "phone": "手机", "any": "任一"}),
                ("awayAction", "离座", {"default": "默认", **actions}),
                ("returnAction", "回座", {"default": "默认", "none": "无", **actions})]:
            row(group, title, select(items, cfg[key], lambda v, k=key: set_value(k, v)))
        for key, title, low, high in [("threshold", "靠近阈值 (dBm)", -100, -30),
                                       ("debounce", "防抖 (秒)", 1, 60),
                                       ("idleTimeout", "空闲时间 (秒)", 5, 300)]:
            field = spin(low, high, cfg[key])
            row(group, title, field, button("object-select-symbolic", "保存",
                lambda k=key, f=field: set_value(k, f.get_value_as_int())))

    def options(self):
        group = self.section("系统")
        row(group, "默认锁屏", select({"system": "系统锁", "app": "应用遮罩"},
            self.settings["lockMode"], lambda m: self.setting("lockMode", m)))
        for key, title in [("virtualAway", "离座挂载虚拟屏"), ("tray", "关闭时驻留托盘")]:
            row(group, title, toggle(self.settings[key], lambda v, k=key: self.setting(k, v)))
        for key, title in [("lockTimeout", "遮罩升级为系统锁 (秒)"), ("delay", "防休眠延迟释放 (秒)")]:
            field = spin(0, 7200, self.settings[key])
            row(group, title, field, button("object-select-symbolic", "保存",
                lambda k=key, f=field: self.setting(k, f.get_value_as_int())))
        row(group, "退出 xDisplay", button("application-exit-symbolic", "退出",
                                           lambda: self.execute(self.exit_app)))

    def logs(self):
        group = self.section("本次运行")
        for line in self.runtime.logs or ["暂无记录"]:
            row(group, line)
