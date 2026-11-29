#if DEBUG
import AppKit
import XDisplayCore

/// 开发辅助：`XDISPLAY_STATE_DIR=<临时目录> xDisplay --hotkey-test`
/// 端到端验证全局快捷键：录制 → 保存 → 注册 → 按下触发 → 清除 / 总开关。使用合成键盘事件，不需要任何系统权限。
/// 只使用「开启防休眠」这种无副作用的场景，不会动显示器。
@MainActor
enum DebugHotkeyTest {
    static func run() {
        let env = AppEnvironment.shared
        let c = env.controller
        let hk = HotkeyCenter.shared
        var failures = 0
        func check(_ ok: Bool, _ name: String) { print("hotkey-test: \(ok ? "PASS" : "FAIL") \(name)"); fflush(stdout); if !ok { failures += 1 } }
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

        /// 合成一次按键并交给应用的事件分发（本地监视器能收到，与真实按键走同一条路径）。
        func press(keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: NSApp.windows.first?.windowNumber ?? 0, context: nil,
                                           characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: keyCode) else { return }
            NSApp.sendEvent(e)
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            let probe = c.createCustomScene(name: "自检", icon: .bolt, actions: [.awakeOn], shortcut: nil)!
            await settle()
            let recorder = ShortcutRecorder()
            let K = KeyCombo(keyCode: 40, modifiers: [.control, .option])       // ⌃⌥K
            let J = KeyCombo(keyCode: 38, modifiers: [.control, .option])       // ⌃⌥J

            // 0. 启动时默认快捷键已注册
            check(hk.isRegistered(.awayDefault) && hk.isRegistered(.backDefault), "启动后默认快捷键 ⌥⇧A / ⌥⇧B 已注册")

            // 1. 录制：与界面里「录制」按钮相同的调用
            recorder.start(target: probe.id) { combo in
                guard combo.isValidGlobalShortcut, c.sceneUsing(shortcut: combo, excluding: probe.id) == nil else { return false }
                c.setShortcut(sceneID: probe.id, combo)
                return true
            }
            check(recorder.target == probe.id, "点击录制后进入录制状态")
            check(!hk.isRegistered(.awayDefault), "录制期间已暂停所有场景热键（否则已占用的组合键录不进去）")
            press(keyCode: 40, [.control, .option])
            await settle()
            check(recorder.target == nil, "按下组合键后录制结束")
            check(c.scene(id: probe.id)?.shortcut == K, "快捷键已保存到场景")
            check(hk.isRegistered(K), "新快捷键 ⌃⌥K 已注册到系统")
            check(hk.isRegistered(.awayDefault) && hk.isRegistered(.backDefault), "录制结束后其他场景的热键已恢复")

            // 2. 按下：真实走 Carbon 处理器 → 回调 → 执行场景
            check(!c.awake.on, "（前置）防休眠未开启")
            check(hk.simulatePress(K), "向系统热键通道发送「⌃⌥K 被按下」")
            for _ in 0..<40 where !c.awake.on { try? await Task.sleep(for: .milliseconds(50)) }
            check(c.awake.on, "按下快捷键后场景被执行（防休眠已开启）")
            c.setAwake(false, mode: nil)
            for _ in 0..<60 where c.sceneRun != nil { try? await Task.sleep(for: .milliseconds(50)) }   // 场景执行期间不能编辑

            // 3. 修改：换成另一个组合键，旧的必须释放
            recorder.start(target: probe.id) { combo in c.setShortcut(sceneID: probe.id, combo); return true }
            press(keyCode: 38, [.control, .option])
            await settle()
            check(c.scene(id: probe.id)?.shortcut == J && hk.isRegistered(J) && !hk.isRegistered(K), "改成 ⌃⌥J 后旧组合键已释放、新组合键已注册")

            // 4. 通过「编辑场景」保存快捷键
            check(c.updateScene(id: probe.id, name: "自检", icon: .bolt, actions: [.awakeOn], shortcut: K), "编辑场景时修改快捷键")
            await settle()
            check(hk.isRegistered(K) && !hk.isRegistered(J), "编辑保存后快捷键立即生效")

            // 5. 清除
            c.setShortcut(sceneID: probe.id, nil)
            await settle()
            check(!hk.isRegistered(K), "清除后组合键已释放")

            // 6. 总开关
            c.setShortcut(sceneID: probe.id, K)
            await settle()
            c.updateSettings { $0.shortcutsOn = false }
            await settle()
            check(!hk.isRegistered(K) && !hk.isRegistered(.awayDefault), "总开关关闭后全部释放")
            c.updateSettings { $0.shortcutsOn = true }
            await settle()
            check(hk.isRegistered(K) && hk.isRegistered(.awayDefault), "总开关重新打开后全部恢复")

            // 7. 录制期间按 Esc 取消，且不丢失原有设置
            recorder.start(target: probe.id) { combo in c.setShortcut(sceneID: probe.id, combo); return true }
            press(keyCode: 53, [])
            await settle()
            check(recorder.target == nil && c.scene(id: probe.id)?.shortcut == K && hk.isRegistered(K), "录制时按 Esc 取消，原快捷键不变且仍然有效")

            // 8. 删除场景后释放
            c.deleteScene(id: probe.id)
            await settle()
            check(!hk.isRegistered(K), "删除场景后快捷键已释放")

            if CommandLine.arguments.contains("--real-keys") { await realDelivery(c) }

            print("hotkey-test: \(failures == 0 ? "全部通过" : "有 \(failures) 项失败")")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    /// 向系统发送真实的按键事件（HID 层），检查各种修饰键组合的热键是否真的会被系统交付给本应用。
    /// 全部使用 F19，避免在其他窗口里打出字符。第一项是对照组，对照组不触发则说明这个环境无法发送按键，其余结果无效。
    private static func realDelivery(_ c: XDisplayController) async {
        c.sceneStepDelay = .zero
        let F19: UInt16 = 80
        let cases: [(String, KeyCombo.Modifiers, CGEventFlags, [(CGKeyCode, CGEventFlags)])] = [
            ("⌘⇧F19（对照组）", [.command, .shift], [.maskCommand, .maskShift], [(56, .maskShift), (55, .maskCommand)]),
            ("⌃⌥F19", [.control, .option], [.maskControl, .maskAlternate], [(59, .maskControl), (58, .maskAlternate)]),
            ("⌥⇧F19（xDisplay 默认的 ⌥⇧A / ⌥⇧B 就是这一类）", [.option, .shift], [.maskAlternate, .maskShift], [(56, .maskShift), (58, .maskAlternate)]),
            ("⌥F19（仅 Option）", [.option], [.maskAlternate], [(58, .maskAlternate)]),
        ]
        for (name, mods, flags, keys) in cases {
            let combo = KeyCombo(keyCode: Int(F19), modifiers: mods)
            guard let scene = c.createCustomScene(name: "按键投递", icon: .bolt, actions: [.awakeOn], shortcut: combo) else { continue }
            try? await Task.sleep(for: .milliseconds(200))
            c.setAwake(false, mode: nil)
            let src = CGEventSource(stateID: .hidSystemState)
            var held: CGEventFlags = []
            func send(_ e: CGEvent) { e.post(tap: .cghidEventTap) }
            for (code, f) in keys { held.insert(f); let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)!; e.flags = held; send(e) }
            for down in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: F19, keyDown: down)!; e.flags = flags; send(e) }
            for (code, f) in keys.reversed() { held.remove(f); let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)!; e.flags = held; send(e) }
            for _ in 0..<20 where !c.awake.on { try? await Task.sleep(for: .milliseconds(50)) }
            print("hotkey-test: 真实按键 \(c.awake.on ? "✅ 触发" : "❌ 未触发") \(name)")
            c.setAwake(false, mode: nil)
            c.deleteScene(id: scene.id)
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}
#endif
