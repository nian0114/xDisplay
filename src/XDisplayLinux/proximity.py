import time

import dbus

DEFAULTS = dict(automation=False, autoLock=True, watchProximity=True, priority="watch",
                threshold=-60, debounce=5, guardActive=True, guardInput=True, guardVideo=True,
                idleTimeout=30, awayAction="default", returnAction="default")


def activity(settings):
    bus = dbus.SessionBus()
    if settings["guardInput"]:
        try:
            obj = bus.get_object("org.gnome.Mutter.IdleMonitor", "/org/gnome/Mutter/IdleMonitor/Core")
            idle = dbus.Interface(obj, "org.gnome.Mutter.IdleMonitor").GetIdletime(timeout=1)
            if idle < settings["idleTimeout"] * 1000:
                return "键鼠活动"
        except dbus.DBusException:
            try:
                obj = bus.get_object("org.freedesktop.ScreenSaver", "/ScreenSaver")
                idle = dbus.Interface(obj, "org.freedesktop.ScreenSaver").GetSessionIdleTime(timeout=1)
                if idle < settings["idleTimeout"]:
                    return "键鼠活动"
            except dbus.DBusException:
                return "无法读取空闲时间"
    if settings["guardVideo"]:
        for name in bus.list_names():
            if name.startswith("org.mpris.MediaPlayer2."):
                try:
                    player = bus.get_object(name, "/org/mpris/MediaPlayer2")
                    if dbus.Interface(player, dbus.PROPERTIES_IFACE).Get(
                            "org.mpris.MediaPlayer2.Player", "PlaybackStatus", timeout=1) == "Playing":
                        return "媒体播放"
                except dbus.DBusException:
                    continue


class Proximity:
    def __init__(self, settings):
        self.settings = settings
        self.reset()

    def reset(self):
        self.phase = "near"
        self.samples = {}
        self.until = 0
        self.reason = None
        self.target = None

    def configure(self, patch, scenes):
        for key, value in patch.items():
            if type(value) != type(DEFAULTS[key]):
                raise ValueError()
            if key in ("awayAction", "returnAction"):
                options = ["default"] + ["scene:" + x for x in scenes]
                if key == "returnAction":
                    options.append("none")
                if value not in options:
                    raise ValueError()
            if key == "priority" and value not in ("phone", "watch", "any"):
                raise ValueError()
            for field, low, high in [("threshold", -100, -30), ("debounce", 1, 60),
                                     ("idleTimeout", 5, 300)]:
                if key == field and not low <= value <= high:
                    raise ValueError()
        self.settings.update(patch)
        if not self.settings["automation"]:
            self.reset()

    def sample(self, uid, kind, rssi):
        if type(rssi) != int or not -120 <= rssi <= 0:
            raise ValueError()
        now = time.monotonic()
        old = self.samples.get(uid)
        count = old["count"] if old and now - old["time"] <= 5 else 0
        self.samples[uid] = dict(kind=kind, time=now, rssi=rssi,
            count=count + 1 if rssi > self.settings["threshold"] else 0)

    def sensors(self):
        return [dict(kind=s["kind"], rssi=s["rssi"], connected=time.monotonic()-s["time"] <= 5)
                for s in self.samples.values()]

    def tick(self, guard=activity):
        cfg = self.settings
        now = time.monotonic()
        if not cfg["automation"]:
            return
        eligible = {k: s for k, s in self.samples.items()
                    if cfg["watchProximity"] or s["kind"] == "phone"}
        if not eligible:
            return
        if self.phase == "near":
            first = {k: s for k, s in eligible.items() if s["kind"] == cfg["priority"]}
            for uid, sensor in (first or eligible).items():
                if now - sensor["time"] > 5 or sensor["rssi"] < cfg["threshold"] - 10:
                    self.target = uid
                    self.phase = "leaving"
                    self.until = now + cfg["debounce"]
                    break
            return
        sensor = eligible.get(self.target)
        if not sensor:
            self.reset()
            return
        close = now - sensor["time"] <= 5 and sensor["rssi"] > cfg["threshold"]
        if self.phase in ("leaving", "deferred"):
            if close:
                self.phase = "near"
                self.reason = None
            elif now >= self.until:
                self.reason = guard(cfg) if cfg["guardActive"] else None
                self.phase = "deferred" if self.reason else "away"
                if not self.reason:
                    sensor["count"] = 0
                    return "away"
        else:
            self.phase = "returning" if close else "away"
            if close and sensor["count"] >= 3:
                self.phase = "near"
                return "back"
