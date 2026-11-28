import AppKit
import Observation
import XDisplayCore

/// 录制键盘组合键。同一时间只允许一个录制目标。
@MainActor
@Observable
final class ShortcutRecorder {
    /// 正在录制的目标标识（场景 ID、"appUnlockKey" 或 "newScene"）。
    private(set) var target: String?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var onComplete: ((KeyCombo) -> Bool)?

    /// `onComplete` 返回 true 表示接受并结束录制，false 表示继续等待下一次按键。
    func start(target: String, onComplete: @escaping (KeyCombo) -> Bool) {
        stop()
        self.target = target
        self.onComplete = onComplete
        AppEnvironment.shared.shortcuts.setSuspended(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // 在主线程回调中处理，吞掉按键以免触发系统提示音。
            MainActor.assumeIsolated { self.handle(event) }
            return nil
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if target != nil { AppEnvironment.shared.shortcuts.setSuspended(false) }
        target = nil
        onComplete = nil
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            stop()   // 单独按 Esc 取消
            return
        }
        guard let combo = KeyCombo(event: event) else { return }
        if onComplete?(combo) == true { stop() }
    }
}
