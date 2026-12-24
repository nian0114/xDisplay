"""Display adapters. Always re-read the server before changing an output."""
import json
import os
import re
import subprocess
from dataclasses import dataclass

import dbus


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=5,
                            env=dict(os.environ, LC_ALL="C"))
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or args[0])
    return result.stdout


@dataclass
class Output:
    name: str
    active: bool
    builtin: bool
    mode: str = ""
    position: str = ""
    primary: bool = False
    layout: tuple = ()


def internal(name):
    return name.lower().startswith(("edp", "lvds", "dsi"))


class Backend:
    def change(self, name, enabled, saved=None):
        outputs = self.read()
        if name not in outputs:
            raise RuntimeError(f"{name} 未连接")
        current = outputs[name]
        if current.active == enabled:
            return
        if not enabled and sum(o.active for o in outputs.values()) <= 1:
            raise RuntimeError("必须保留至少一个显示输出")
        self.apply(current, enabled, saved)
        actual = self.read().get(name)
        if not actual or actual.active != enabled:
            raise RuntimeError(f"{name} 状态未生效，请刷新检查")


class RandR(Backend):
    title = "X11 · XRandR"

    def read(self):
        outputs = {}
        for line in run("xrandr", "--query").splitlines():
            match = re.match(r"^(\S+) connected\b(.*)", line)
            if match:
                name, info = match.groups()
                geo = re.search(r"(\d+x\d+)\+(\d+)\+(\d+)", info)
                outputs[name] = Output(name, bool(geo), internal(name),
                                       geo[1] if geo else "",
                                       f"{geo[2]}x{geo[3]}" if geo else "",
                                       " primary " in info)
        return outputs

    def apply(self, output, enabled, saved):
        args = ["xrandr", "--output", output.name]
        if not enabled:
            run(*args, "--off")
        elif saved and saved.get("mode"):
            try:
                run(*args, "--mode", saved["mode"], "--pos", saved["position"],
                    *(["--primary"] if saved["primary"] else []))
            except RuntimeError:
                run(*args, "--auto")
        else:
            run(*args, "--auto")


class KScreen(Backend):
    title = "Wayland · KDE"

    def read(self):
        outputs = {}
        for item in json.loads(run("kscreen-doctor", "-j"))["outputs"]:
            if item["connected"]:
                name = item["name"]
                mode = next((m["name"] for m in item["modes"]
                             if m["id"] == item.get("currentModeId")), "")
                outputs[name] = Output(name, item["enabled"], internal(name), mode)
        return outputs

    def apply(self, output, enabled, saved):
        action = "enable" if enabled else "disable"
        run("kscreen-doctor", f"output.{output.name}.{action}")


class Mutter(Backend):
    title = "Wayland · GNOME"

    def read(self):
        interface = "org.gnome.Mutter.DisplayConfig"
        proxy = dbus.SessionBus().get_object(interface, "/org/gnome/Mutter/DisplayConfig")
        self.service = dbus.Interface(proxy, interface)
        self.serial, monitors, self.groups, self.props = self.service.GetCurrentState(timeout=5)
        self.modes = {}
        outputs = {}
        for spec, modes, props in monitors:
            name = str(spec[0])
            current = next((m for m in modes if m[-1].get("is-current")), None)
            preferred = next((m for m in modes if m[-1].get("is-preferred")), None)
            self.modes[name] = current or preferred or next(iter(modes), None)
            outputs[name] = Output(name, current is not None,
                                   bool(props.get("is-builtin", internal(name))),
                                   str(current[0]) if current else "")
        for group in self.groups:
            for spec in group[5]:
                outputs[spec[0]].primary = bool(group[4])
        layout = tuple((int(x), int(y), float(scale), int(transform), bool(primary),
                        [(str(s[0]), outputs[s[0]].mode, {}) for s in specs])
                       for x, y, scale, transform, primary, specs, _ in self.groups)
        for output in outputs.values():
            output.layout = layout
        return outputs

    def apply(self, output, enabled, saved, scale_override=None):
        if enabled and saved and saved.get("layout"):
            original = saved["layout"]
            names = {entry[0] for group in original for entry in group[5]}
            current = {s[0] for g in self.groups for s in g[5]}
            if names == current | {output.name}:
                try:
                    self.service.ApplyMonitorsConfig(self.serial, 1, original, {}, timeout=5)
                    return
                except dbus.DBusException:
                    self.read()
        # Preserve mirror groups, scaling and rotation. Close gaps in the
        # remaining desktop so Mutter accepts removal of a middle monitor.
        groups = []
        for x, y, scale, transform, primary, specs, _ in self.groups:
            names = [s[0] for s in specs if s[0] != output.name]
            if names:
                groups.append((x, y, scale, transform, primary, names))
        groups.sort(key=lambda g: (g[0], g[1]))
        if enabled:
            mode = self.modes[output.name]
            if not mode:
                raise RuntimeError("找不到可用显示模式")
            groups.append((0, 0, scale_override or mode[4], 0, output.primary, [output.name]))
        layout = []
        left = 0
        has_primary = any(g[4] for g in groups)
        logical = self.props.get("layout-mode", 1) == 1
        for _, _, scale, transform, primary, names in groups:
            config = [(n, self.modes[n][0], {}) for n in names]
            layout.append((left, 0, float(scale), transform,
                           bool(primary or (not layout and not has_primary)), config))
            width = self.modes[names[0]][2 if transform % 2 else 1]
            left += round(width / scale) if logical else int(width)
        self.service.ApplyMonitorsConfig(self.serial, 1, layout, {}, timeout=5)


def backend():
    if os.getenv("WAYLAND_DISPLAY") or os.getenv("XDG_SESSION_TYPE") == "wayland":
        desktop = os.getenv("XDG_CURRENT_DESKTOP", "").lower().split(":")
        if "kde" in desktop:
            return KScreen()
        if "gnome" in desktop:
            return Mutter()
        raise RuntimeError("当前 Wayland 桌面暂不支持显示器控制")
    return RandR()
