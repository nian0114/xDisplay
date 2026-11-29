import Foundation
@testable import XDisplayCore

final class FakeDisplayBackend: DisplayBackend {
    var active: [PhysicalDisplay]
    var failOn: Set<String> = []
    /// 模拟「重启 / 被拔出」后不可再恢复的屏幕。
    var unrestorable: Set<String> = []
    /// 每次真正连接 / 断开前触发，用于检查调用顺序。
    var onSetEnabled: ((PhysicalDisplay, Bool) -> Void)?
    private(set) var calls: [(String, Bool)] = []

    init(_ displays: [PhysicalDisplay]) { active = displays }

    func enumerate() -> [PhysicalDisplay] { active }
    func canRestore(_ display: PhysicalDisplay) -> Bool { !unrestorable.contains(display.id) }

    func setEnabled(_ display: PhysicalDisplay, _ enabled: Bool) throws {
        if failOn.contains(display.id) { throw DisplayError.failed("boom") }
        onSetEnabled?(display, enabled)
        calls.append((display.id, enabled))
        if enabled {
            if !active.contains(where: { $0.id == display.id }) { active.append(display) }
        } else {
            active.removeAll { $0.id == display.id }
        }
    }
}

final class FakeVirtualBackend: VirtualDisplayBackend {
    private(set) var mounted: [String] = []
    var failMount = false

    func mount(_ config: VirtualDisplayConfig) throws {
        if failMount { throw DisplayError.unsupported("virtual") }
        mounted.append(config.id)
    }

    func unmount(id: String) { mounted.removeAll { $0 == id } }
}

final class FakePower: PowerBackend {
    private(set) var held = false
    private(set) var acquireCount = 0
    func acquire(reason: String) throws { held = true; acquireCount += 1 }
    func release() { held = false }
}

final class FakeLock: SystemLockBackend {
    private(set) var lockCount = 0
    var fail = false
    func lockSession() throws {
        if fail { throw DisplayError.failed("lock") }
        lockCount += 1
    }
}

@MainActor
final class FakePresenter: AppLockPresenter {
    private(set) var visible = false
    func show() { visible = true }
    func hide() { visible = false }
}

final class MemoryStore: StateStore {
    var saved: PersistedState?
    func load() -> PersistedState? { saved }
    func save(_ state: PersistedState) { saved = state }
}

/// 手动推进时间的调度器。
final class ManualScheduler: Scheduler {
    final class Job: Cancellable {
        var remaining: TimeInterval
        let interval: TimeInterval
        let repeats: Bool
        let action: @MainActor () -> Void
        var cancelled = false
        init(_ t: TimeInterval, _ repeats: Bool, _ action: @escaping @MainActor () -> Void) {
            remaining = t; interval = t; self.repeats = repeats; self.action = action
        }
        func cancel() { cancelled = true }
    }

    private var jobs: [Job] = []

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable {
        let j = Job(seconds, false, action); jobs.append(j); return j
    }

    func every(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable {
        let j = Job(seconds, true, action); jobs.append(j); return j
    }

    /// 以 1 秒为步长推进。
    @MainActor func advance(_ seconds: Int) {
        for _ in 0..<seconds {
            for j in jobs where !j.cancelled {
                j.remaining -= 1
                if j.remaining <= 0 {
                    j.action()
                    if j.repeats { j.remaining = j.interval } else { j.cancelled = true }
                }
            }
            jobs.removeAll { $0.cancelled }
        }
    }
}

extension PhysicalDisplay {
    static let builtin = PhysicalDisplay(id: "builtin", cgID: 1, name: "内建显示器", connection: "内置",
                                         width: 3024, height: 1964, refreshRate: 120, isBuiltin: true)
    static let dell = PhysicalDisplay(id: "dell", cgID: 2, name: "DELL U2723QE", connection: "HDMI",
                                      width: 3840, height: 2160, refreshRate: 60, isBuiltin: false)
    static let lg = PhysicalDisplay(id: "lg", cgID: 3, name: "LG UltraFine 5K", connection: "DisplayPort",
                                    width: 2560, height: 1440, refreshRate: 60, isBuiltin: false)
}

@MainActor
struct Harness {
    let display: FakeDisplayBackend
    let virtual = FakeVirtualBackend()
    let power = FakePower()
    let lock = FakeLock()
    let presenter = FakePresenter()
    let store = MemoryStore()
    let clock = ManualScheduler()
    let controller: XDisplayController

    init(displays: [PhysicalDisplay] = [.builtin, .dell, .lg], settings: ((inout AppSettings) -> Void)? = nil) {
        display = FakeDisplayBackend(displays)
        controller = XDisplayController(displayBackend: display, virtualBackend: virtual, power: power,
                                        systemLock: lock, appLockPresenter: presenter, store: store, scheduler: clock)
        controller.sceneStepDelay = .zero
        controller.start()
        if let settings { controller.updateSettings(settings) }
    }
}
