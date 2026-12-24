import json
import os
from dataclasses import asdict
from pathlib import Path

import dbus

from displays import backend, run


class Power:
    fd = None

    def awake(self, enabled):
        if enabled and self.fd is None:
            login = dbus.SystemBus().get_object("org.freedesktop.login1",
                                                "/org/freedesktop/login1")
            manager = dbus.Interface(login, "org.freedesktop.login1.Manager")
            self.fd = manager.Inhibit("sleep:idle", "xDisplay", "AI 离座挂机",
                                      "block", timeout=5).take()
        elif not enabled and self.fd is not None:
            os.close(self.fd)
            self.fd = None

    def lock(self):
        run("loginctl", "lock-session", os.getenv("XDG_SESSION_ID") or "self")


class Controller:
    def __init__(self, path=None, power=None):
        root = Path(os.getenv("XDG_STATE_HOME") or Path.home() / ".local/state")
        self.path = path or root / "xdisplay" / "outputs.json"
        self.power = power or Power()
        self.saved = json.loads(self.path.read_text()) if self.path.exists() else {}
        self.auto_awake = False

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temp = self.path.with_suffix(".tmp")
        temp.write_text(json.dumps(self.saved))
        temp.replace(self.path)

    def toggle(self, name, enabled):
        driver = backend()
        if not enabled:
            outputs = driver.read()
            if name not in outputs or not outputs[name].active:
                raise RuntimeError("显示器状态已变化，请刷新")
            if sum(o.active for o in outputs.values()) < 2:
                raise RuntimeError("必须保留至少一个显示输出")
            self.saved[name] = asdict(outputs[name])
            if outputs[name].layout:
                original = next((s["layout"] for s in self.saved.values() if s.get("layout")), None)
                self.saved[name]["layout"] = original
            self.save()
        driver.change(name, enabled, self.saved.get(name))
        if enabled and name in self.saved:
            del self.saved[name]
            self.save()

    def restore(self, names):
        errors = []
        for name in list(names):
            try:
                self.toggle(name, True)
            except Exception as error:
                errors.append(f"{name} · {error}")
        if errors:
            raise RuntimeError("恢复未完成\n" + "\n".join(errors))

    def away(self):
        previous = set(self.saved)
        acquired = self.power.fd is None
        self.power.awake(True)
        try:
            outputs = [o for o in backend().read().values() if o.active]
            keep = next((o for o in outputs if o.builtin), None)
            keep = keep or next((o for o in outputs if o.primary), None)
            keep = keep or next(iter(outputs), None)
            for output in outputs:
                if not output.builtin and output != keep:
                    self.toggle(output.name, False)
            self.power.lock()
            self.auto_awake |= acquired
        except Exception as error:
            if acquired:
                self.power.awake(False)
            try:
                self.restore(set(self.saved) - previous)
            except Exception as failure:
                raise RuntimeError(f"{error}\n{failure}") from error
            raise

    def back(self):
        self.restore(self.saved)
        if self.auto_awake:
            self.power.awake(False)
            self.auto_awake = False
