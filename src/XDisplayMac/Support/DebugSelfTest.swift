#if DEBUG
import AppKit
import XDisplayCore

/// 开发辅助：`xDisplay --selftest` 在真实系统上依次验证虚拟屏、断开/恢复非主显示器、防休眠、应用锁、热键。
/// 每步结束后复原；看门狗到点会强制恢复全部显示器并退出。
@MainActor
enum DebugSelfTest {
    static func run() {
        let env = AppEnvironment.shared
        let c = env.controller
        func say(_ s: String) { print("selftest: \(s)"); fflush(stdout) }
        func activeCount() -> Int {
            var n: UInt32 = 0
            CGGetActiveDisplayList(0, nil, &n)
            return Int(n)
        }
        func check(_ name: String, _ ok: Bool) { say("\(ok ? "PASS" : "FAIL") \(name)") }

        // 看门狗：无论卡在哪一步，40 秒后恢复全部显示器。
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
            MainActor.assumeIsolated {
                say("WATCHDOG: restoring")
                c.unlockAppLock()
                c.setAllExternal(true)
                NSApp.terminate(nil)
            }
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            let before = activeCount()
            say("displays: \(c.displays.map { "\($0.name)#\($0.cgID)\($0.online ? "" : "(off)")" }) active=\(before) main=\(CGMainDisplayID())")

            let only = CommandLine.arguments.first { $0.hasPrefix("--only=") }?.dropFirst(7)
            // 1. 虚拟屏
            if only == nil {
            let ok = c.addVirtual(VirtualDisplayConfig(name: "selftest", width: 1920, height: 1080))
            try? await Task.sleep(for: .seconds(2))
            check("virtual mounted", ok && activeCount() == before + 1)
            c.refreshDisplays()
            check("virtual excluded from physical list", c.displays.count == before)
            if let v = c.virtuals.first {
                c.toggleVirtual(id: v.id)
                try? await Task.sleep(for: .seconds(1.5))
                check("virtual unmounted by toggle", activeCount() == before)
                c.removeVirtual(id: v.id)
            }

            // 2. 断开 / 恢复一台非主显示器
            if let target = c.externals.first(where: { $0.cgID != CGMainDisplayID() && $0.online }), c.externalOnlineCount >= 2 {
                c.updateSettings { $0.autoLock = false }
                c.setDisplay(id: target.id, on: false)
                try? await Task.sleep(for: .seconds(3))
                check("physical disabled", activeCount() == before - 1)
                c.refreshDisplays()
                check("disabled display kept in list as offline", c.displays.first { $0.id == target.id }?.online == false)
                c.setDisplay(id: target.id, on: true)
                try? await Task.sleep(for: .seconds(4))
                c.refreshDisplays()
                check("physical restored", activeCount() == before && c.displays.first { $0.id == target.id }?.online == true)
            } else {
                say("SKIP physical toggle (需要至少 2 台外接屏且其一非主屏)")
            }

            }
            // 3. 防休眠
            c.setAwake(true, mode: .forever, source: .mac)
            let held = Self.shell("/usr/bin/pmset", ["-g", "assertions"]).contains("xDisplay keep awake")
            check("power assertion visible in pmset", held)
            c.setAwake(false, mode: nil, source: .mac)
            let released = !Self.shell("/usr/bin/pmset", ["-g", "assertions"]).contains("xDisplay keep awake")
            check("power assertion released", released)

            // 4. 应用锁遮罩（3 秒后自动解除）
            c.lock(source: .mac, override: .app)
            try? await Task.sleep(for: .seconds(1))
            let overlays = NSApp.windows.filter { $0.level.rawValue >= Int(CGShieldingWindowLevel()) }.count
            check("app lock overlay windows == screens", overlays == NSScreen.screens.count)
            try? await Task.sleep(for: .seconds(2))
            c.unlockAppLock()
            try? await Task.sleep(for: .seconds(0.5))
            let left = NSApp.windows.filter { $0.level.rawValue >= Int(CGShieldingWindowLevel()) && $0.isVisible }.count
            check("overlay removed after unlock", c.lockState == .none && left == 0)

            // 5. 热键注册
            check("scene hotkeys registered", env.shortcuts.failedSceneIDs.isEmpty)

            say("done")
            NSApp.terminate(nil)
        }
    }

    private static func shell(_ path: String, _ args: [String]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe
        try? p.run(); p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
#endif
