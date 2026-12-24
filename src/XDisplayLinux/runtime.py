import json
import secrets
import socket
import time

from controller import Controller
from displays import backend, Mutter
from proximity import Proximity, DEFAULTS
from virtual import Virtuals

ACTIONS = {"awake-on": "开启防休眠", "awake-off": "释放防休眠", "awake-release-auto": "延迟释放",
           "vscreen-on": "挂载虚拟屏", "vscreen-off": "释放挂机虚拟屏",
           "ext-off": "断开外接屏", "ext-on": "恢复外接屏", "builtin-off": "断开内建屏",
           "builtin-on": "恢复内建屏", "lock-default": "默认锁屏", "lock-app": "应用锁",
           "lock-sys": "系统锁", "unlock-app": "解除应用锁"}


def defaults():
    return dict(id=secrets.token_hex(4), devices={}, virtuals={}, prox=DEFAULTS.copy(),
                remote=False, bluetooth=False, lockMode="system", lockTimeout=300,
                delay=0, virtualAway=True, tray=True, scenes={
        "away": dict(name="AI 离座挂机", icon="moon", custom=False,
                     actions=["awake-on", "vscreen-on", "ext-off", "lock-default"]),
        "back": dict(name="办公恢复模式", icon="sun", custom=False,
                     actions=["unlock-app", "ext-on", "builtin-on", "vscreen-off", "awake-release-auto"])})


class Runtime:
    def __init__(self, overlay, changed, control=None):
        self.control = control or Controller()
        self.path = self.control.path.with_name("settings.json")
        self.settings = defaults()
        if self.path.exists():
            self.settings.update(json.loads(self.path.read_text()))
        self.mac = dict(id=self.settings["id"], name=socket.gethostname())
        self.virtual = Virtuals(self.settings["virtuals"])
        self.prox = Proximity(self.settings["prox"])
        self.scenes = self.settings["scenes"]
        self.overlay = overlay
        self.changed = changed
        self.mode = "forever"
        self.release = self.escalate = 0
        self.rev = 0
        self.progress = None
        self.system_locked = False
        self.logs = []
        self.save()

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temp = self.path.with_suffix(".tmp")
        temp.write_text(json.dumps(self.settings, ensure_ascii=False, indent=2))
        temp.replace(self.path)

    def log(self, text):
        self.logs.insert(0, time.strftime("%H:%M:%S  ") + text)
        del self.logs[100:]

    def sample(self, uid, rssi):
        self.prox.sample(uid, self.settings["devices"][uid]["kind"], rssi)

    def awake(self, enabled, mode="forever", automatic=False):
        hours = {"forever": 0, "2h": 2, "4h": 4}[mode]
        if automatic and self.control.power.fd is not None:
            if self.control.auto_awake:
                self.release = 0
            return
        self.control.power.awake(enabled)
        self.control.auto_awake = automatic
        self.release = time.monotonic() + hours * 3600 if enabled and hours else 0
        self.mode = mode

    def lock(self, mode=None):
        mode = mode or self.settings["lockMode"]
        if mode == "app":
            self.overlay.show()
            delay = self.settings["lockTimeout"]
            self.escalate = time.monotonic() + delay if delay else 0
        elif mode == "system":
            self.control.power.lock()
            self.system_locked = True
            if self.overlay.active:
                self.escalate = time.monotonic() + 30
        else:
            raise ValueError()

    def unlock(self):
        self.overlay.hide()
        self.escalate = 0

    def outputs(self):
        return {n: o for n, o in backend().read().items() if n not in self.virtual.names}

    def displays(self, builtin, enable, keep_last=False):
        outputs = self.outputs()
        if enable:
            names = [n for n, o in self.control.saved.items() if o["builtin"] == builtin]
            self.control.restore(names)
            return
        active = [o for o in outputs.values() if o.active]
        targets = [o for o in active if o.builtin == builtin]
        if len(targets) == len(active) and targets and not self.virtual.names:
            if not keep_last:
                raise RuntimeError("请先挂载虚拟屏")
            targets.remove(next((o for o in targets if o.primary), targets[0]))
        for output in targets:
            self.control.toggle(output.name, False)

    def step(self, action):
        if action == "awake-on":
            self.awake(True, automatic=True)
        elif action == "awake-off":
            self.awake(False)
        elif action == "awake-release-auto" and self.control.auto_awake:
            if self.settings["delay"]:
                self.release = time.monotonic() + self.settings["delay"]
            else:
                self.awake(False)
        elif action == "vscreen-on" and self.settings["virtualAway"]:
            if isinstance(backend(), Mutter) or self.virtual.specs:
                self.virtual.away()
                self.save()
        elif action == "vscreen-off":
            self.virtual.back()
        elif action.startswith(("ext-", "builtin-")):
            self.displays(action.startswith("builtin"), action.endswith("-on"), True)
        elif action.startswith("output:"):
            _, state, name = action.split(":", 2)
            self.control.toggle(name, state == "on")
        elif action.startswith("lock-"):
            self.lock({"lock-default": None, "lock-sys": "system", "lock-app": "app"}[action])
        elif action == "unlock-app":
            self.unlock()

    def run(self, uid, skip_lock=False):
        scene = self.scenes[uid]
        previous = set(self.control.saved)
        manual = self.control.power.fd is not None
        old_virtual = self.virtual.automatic
        self.log(scene["name"])
        try:
            for index, action in enumerate(scene["actions"]):
                self.progress = dict(id=uid, index=index)
                if not (skip_lock and action.startswith("lock-")):
                    self.step(action)
        except Exception:
            if not manual and self.control.auto_awake:
                self.awake(False)
            self.control.restore(set(self.control.saved) - previous)
            if not old_virtual:
                self.virtual.back()
            raise
        finally:
            self.progress = None

    def command(self, action, p):
        if action in ("display.set", "display.all", "awake.set") and type(p["on"]) != bool:
            raise ValueError()
        if action == "display.set":
            if self.outputs()[p["id"]].builtin:
                raise RuntimeError("内建屏不支持远程开关")
            self.control.toggle(p["id"], p["on"])
        elif action == "display.all":
            self.displays(False, p["on"])
        elif action == "awake.set":
            self.awake(p["on"], p.get("mode") or "forever")
        elif action == "lock":
            self.lock(p.get("mode"))
        elif action == "unlock":
            if not self.overlay.active:
                raise RuntimeError("应用锁未开启")
            self.unlock()
        elif action == "scene.run":
            self.run(p["id"])
        elif action == "virtual.toggle":
            uid = p["id"]
            if uid in self.virtual.active:
                self.virtual.disable(uid)
            else:
                self.virtual.enable(uid)
        elif action == "virtual.add":
            w, h, hz = p["w"], p["h"], p.get("hz") or 60
            name = p.get("name") or f"虚拟屏 {w}×{h}"
            if (type(w) != int or type(h) != int or not 640 <= w <= 7680 or
                    not 480 <= h <= 4320 or hz not in (60, 120) or len(self.virtual.specs) >= 8
                    or not isinstance(name, str) or len(name) > 64):
                raise ValueError()
            uid = "v" + secrets.token_hex(4)
            self.virtual.specs[uid] = dict(w=w, h=h, name=name, hz=hz, hidpi=bool(p.get("hidpi")))
            try:
                self.virtual.enable(uid)
            except Exception:
                del self.virtual.specs[uid]
                raise
            self.save()
        elif action == "prox.settings":
            self.prox.configure(p["prox"], self.scenes)
            self.save()
        else:
            raise ValueError()
        self.log(action)

    def tick(self):
        now = time.monotonic()
        previous = self.prox.phase
        updated = False
        if self.release and now >= self.release:
            self.awake(False)
            updated = True
        if self.escalate and now >= self.escalate:
            self.escalate = now + 30
            self.lock("system")
            updated = True
        for uid, lease in list(self.virtual.active.items()):
            process = getattr(lease, "process", None)
            if process and process.poll() is not None:
                lease.stop()
                self.virtual.active.pop(uid)
                if self.virtual.automatic == uid:
                    self.virtual.automatic = None
                self.control.restore(self.control.saved)
                updated = True
        event = self.prox.tick()
        if event:
            cfg = self.prox.settings
            action = cfg["awayAction" if event == "away" else "returnAction"]
            if action == "default":
                self.run(event, skip_lock=not cfg["autoLock"])
            elif action != "none":
                self.run(action.split(":", 1)[1])
        if updated or previous != self.prox.phase:
            self.changed()

    def snapshot(self):
        self.rev += 1
        now = time.monotonic()
        prox = self.prox
        try:
            outputs = self.outputs()
        except Exception:
            outputs = {}
        lock = "system" if self.system_locked else ("app" if self.overlay.active else "none")
        return dict(rev=self.rev, mac=self.mac, lock=lock, lockMode=self.settings["lockMode"],
            displays=[dict(id=n, name=n, conn="内建" if o.builtin else "外接", res=o.mode,
                           builtin=o.builtin, online=o.active) for n, o in outputs.items()],
            awake=dict(on=self.control.power.fd is not None, mode=self.mode,
                       remain=max(0, int(self.release-now)) if self.release else None),
            virtuals=[dict(id=k, name=v["name"], hz=v["hz"], hidpi=v["hidpi"],
                           res="{w} × {h}".format(**v), enabled=k in self.virtual.active)
                      for k, v in self.virtual.specs.items()],
            scenes=[dict(id=k, name=v["name"], icon=v["icon"], custom=v["custom"],
                         shortcut=v.get("shortcut")) for k, v in self.scenes.items()],
            sceneRun=self.progress,
            prox=dict(**prox.settings, phase=prox.phase, deferReason=prox.reason,
                      countdown=max(0, int(prox.until-now)), sensors=prox.sensors()))
