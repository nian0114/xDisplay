#!/usr/bin/env python3
"""
Android 应用与真实 Mac 应用的端到端回归（模拟器 + 局域网）。

前置条件：
  - Mac 上已构建 Debug 版 xDisplay（见 src/README.md）
  - 一个已启动的 Android 模拟器（adb devices 里能看到）
  - Android 调试版 APK 已构建：./gradlew :app:assembleDebug

用法：python3 scripts/e2e_emulator.py [--apk PATH] [--mac PATH] [--serial emulator-5554]

测试内容都不会改动显示器或锁屏：配对 → 状态同步 → 防休眠开关 → 近场设置 → 通道策略 → 忘记。
测试结束时会恢复所有被改动的设置，并确认 Mac 端不再保留该设备。
"""
import argparse, json, os, re, subprocess, sys, time
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser()
ap.add_argument("--apk", default=f"{ROOT}/app/build/outputs/apk/debug/app-debug.apk")
ap.add_argument("--mac", default=os.path.abspath(f"{ROOT}/../build/Build/Products/Debug/xDisplay.app/Contents/MacOS/xDisplay"))
ap.add_argument("--serial", default="emulator-5554")
ap.add_argument("--adb", default=os.path.expanduser("~/Library/Android/sdk/platform-tools/adb"))
args = ap.parse_args()

PKG = "com.xdisplay.android"
STATE = os.path.expanduser("~/Library/Application Support/xDisplay/state.json")
failures = 0


def adb(*a, binary=False):
    r = subprocess.run([args.adb, "-s", args.serial, *a], capture_output=True)
    return r.stdout if binary else r.stdout.decode(errors="replace")


def check(ok, name, detail=""):
    global failures
    print(("PASS  " if ok else "FAIL  ") + name + (f" — {detail}" if detail else ""))
    failures += 0 if ok else 1
    return ok


def nodes():
    adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
    root = ET.fromstring(adb("exec-out", "cat", "/sdcard/ui.xml"))
    for n in root.iter("node"):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get("bounds", ""))
        if m:
            yield n.get("text", ""), tuple(map(int, m.groups()))


def texts():
    return [t for t, _ in nodes() if t]


def wait_text(text, timeout=15):
    end = time.time() + timeout
    while time.time() < end:
        if any(text in t for t in texts()):
            return True
        time.sleep(1)
    return False


def tap(text, exact=True, last=False, dx=None):
    hits = [b for t, b in nodes() if (t == text if exact else text in t)]
    if not hits:
        print(f"  (找不到控件：{text})")
        return False
    l, t, r, b = sorted(hits, key=lambda x: x[1])[-1 if last else 0]
    adb("shell", "input", "tap", str(dx if dx else (l + r) // 2), str((t + b) // 2))
    time.sleep(1.5)
    return True


def mac_state():
    return json.load(open(STATE))


def assertions():
    return subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout.count("xDisplay keep awake")


def wait_until(fn, timeout=8):
    end = time.time() + timeout
    while time.time() < end:
        if fn():
            return True
        time.sleep(0.5)
    return False


# ---- 准备 ----
if "device" not in subprocess.run([args.adb, "-s", args.serial, "get-state"], capture_output=True, text=True).stdout:
    sys.exit(f"找不到设备 {args.serial}")
subprocess.run(["pkill", "-x", "xDisplay"])
time.sleep(1)
log = open("/tmp/xdisplay-e2e-mac.log", "w")
mac = subprocess.Popen([args.mac, "--print-pairing"], stdout=log, stderr=subprocess.STDOUT)
try:
    url = None
    for _ in range(30):
        time.sleep(1)
        m = re.search(r"PAIRING_URL=(xdisplay://\S+)", open("/tmp/xdisplay-e2e-mac.log").read())
        if m:
            url = m.group(1)
            break
    if not url or "unavailable" in url:
        sys.exit("Mac 应用没有给出配对链接")

    print(adb("install", "-r", "-g", args.apk).strip())
    adb("shell", "am", "force-stop", PKG)

    # ---- 1. 深链配对 ----
    adb("shell", f"am start -a android.intent.action.VIEW -d '{url}' {PKG}")
    check(wait_text("在线 · 局域网直连", 20), "深链触发配对并连上 Mac")
    check(any(d["platform"] == "android" for d in mac_state()["devices"]), "Mac 端记录了这台 Android 设备")
    check(any("防休眠" in t for t in texts()) and any("物理屏信号" in t for t in texts()), "状态遥控页显示 Mac 的真实状态")

    # ---- 2. 防休眠：手机 → Mac → 推送回手机 ----
    tap("开启防休眠")
    check(wait_until(lambda: assertions() == 1), "手机开启防休眠 → Mac 上出现电源断言")
    check(wait_text("关闭防休眠", 6), "状态变化推送回手机（按钮变为「关闭防休眠」）")
    tap("关闭防休眠")
    check(wait_until(lambda: assertions() == 0), "手机关闭防休眠 → Mac 断言释放")

    # ---- 3. 近场设置 ----
    tap("近场自动化")
    orig = mac_state()["proximity"]
    rows = [b for t, b in nodes() if t == "离开时自动锁屏"]
    if rows:
        adb("shell", "input", "tap", "940", str((rows[0][1] + rows[0][3]) // 2))
    ok = wait_until(lambda: mac_state()["proximity"]["autoLock"] != orig["autoLock"])
    check(ok, "手机修改「离开时自动锁屏」→ Mac 设置同步")
    rows = [b for t, b in nodes() if t == "离开时自动锁屏"]
    if rows:
        adb("shell", "input", "tap", "940", str((rows[0][1] + rows[0][3]) // 2))
    check(wait_until(lambda: mac_state()["proximity"] == orig), "设置已恢复原值", str(mac_state()["proximity"]))

    # ---- 4. 通道策略 ----
    tap("设备与通道")
    rows = [b for t, b in nodes() if t == "强制 BLE 蓝牙直连"]
    adb("shell", "input", "tap", "940", str((rows[0][1] + rows[0][3]) // 2))
    check(wait_text("未连接", 8), "强制 BLE 后断开局域网（模拟器没有蓝牙，因此显示未连接）")
    rows = [b for t, b in nodes() if t == "强制 BLE 蓝牙直连"]
    adb("shell", "input", "tap", "940", str((rows[0][1] + rows[0][3]) // 2))
    check(wait_text("在线 · 局域网直连", 15), "恢复局域网优先后自动重连")

    # ---- 5. 忘记 ----
    tap("忘记", exact=True)
    tap("忘记", exact=True, last=True)
    check(wait_text("连接你的 Mac", 8), "忘记后回到配对页")
    check(wait_until(lambda: mac_state()["devices"] == []), "Mac 端同步移除了该设备")
    kc = subprocess.run(["security", "find-generic-password", "-s", "com.xdisplay.mac.pairing"], capture_output=True, text=True)
    check(kc.returncode != 0, "Mac 钥匙串中的配对密钥已删除")
finally:
    mac.terminate()

print("\n" + ("全部通过" if failures == 0 else f"有 {failures} 项失败"))
sys.exit(1 if failures else 0)
