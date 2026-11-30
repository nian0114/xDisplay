import Foundation
import Observation
import XDisplayProtocol

public struct SceneRun: Equatable, Sendable {
    public var id: String
    /// 当前执行到的动作下标；等于动作总数表示全部完成。
    public var index: Int
}

/// 菜单栏图标 / 状态标签对应的总体状态。
public enum MenuBarState: Equatable, Sendable {
    case systemLocked, appLocked, awakeAndOff, signalOff, awake, normal

    public var title: String {
        switch self {
        case .systemLocked: return "系统锁屏中"
        case .appLocked: return "应用锁保护中"
        case .awakeAndOff: return "防休眠 + 断屏挂机中"
        case .signalOff: return "物理屏已断开"
        case .awake: return "防休眠保持中"
        case .normal: return "正常输出"
        }
    }
}

/// xDisplay 的核心状态机与业务规则。UI 只读取其状态并调用其方法。
@MainActor
@Observable
public final class XDisplayController {
    // MARK: 可观察状态
    public private(set) var displays: [PhysicalDisplay] = []
    public private(set) var virtuals: [VirtualDisplayConfig] = []
    public private(set) var awake = AwakeState()
    public private(set) var lockState: LockState = .none
    /// 应用锁升级系统锁的倒计时（秒）。
    public private(set) var appLockRemain: Int?
    public private(set) var settings = AppSettings()
    public private(set) var scenes: [SceneDefinition] = SceneDefinition.builtins
    public private(set) var sceneRun: SceneRun?
    public private(set) var logs: [LogEntry] = []
    public private(set) var toasts: [Toast] = []
    public private(set) var proximity = ProximitySettings()
    public private(set) var devices: [PairedDevice] = []
    /// 本机标识，首次启动时生成并持久化；用于配对与蓝牙广播中识别「我的 Mac」。
    public private(set) var macID: String = ""
    /// 展示给用户与设备的 Mac 名称，由应用层设置。
    public var macName: String = ProcessInfo.processInfo.hostName

    // MARK: 配置
    /// 场景相邻动作之间的间隔，用于界面展示执行进度；测试中设为 0。
    @ObservationIgnored public var sceneStepDelay: Duration = .milliseconds(550)
    @ObservationIgnored public var onScenesChanged: (() -> Void)?
    @ObservationIgnored public var onSettingsChanged: ((AppSettings) -> Void)?

    // MARK: 依赖
    @ObservationIgnored private let displayBackend: DisplayBackend
    @ObservationIgnored private let virtualBackend: VirtualDisplayBackend
    @ObservationIgnored private let power: PowerBackend
    @ObservationIgnored private let systemLock: SystemLockBackend
    @ObservationIgnored private let appLockPresenter: AppLockPresenter
    @ObservationIgnored private let store: StateStore?
    @ObservationIgnored private let scheduler: Scheduler

    /// 被 xDisplay 断开的屏幕 ID。变化时立即保存，这样应用重启甚至崩溃后仍能找回它们。
    @ObservationIgnored private var intentionallyOff: Set<String> = [] {
        didSet { if !isLoading, intentionallyOff != oldValue { persist() } }
    }
    /// 因息屏/DarkWake/系统锁屏导致恢复失败的物理屏 ID；在屏幕唤醒或系统解锁后自动补恢复。
    @ObservationIgnored private var pendingRestoreIDs: Set<String> = []
    /// 回座场景中因物理屏恢复失败而暂缓执行的「卸载挂机虚拟屏」与「延迟释放防休眠」，待物理屏补恢复完成后补齐。
    @ObservationIgnored private var pendingUnmountAwayVirtual = false
    @ObservationIgnored private var pendingReleaseAwake = false
    /// 由场景 `.vscreenOn` 自动启用的虚拟屏 ID（可能复用用户已配置的虚拟屏，或自动新建默认挂机虚拟屏）。
    @ObservationIgnored private var autoMountedVirtualID: String?
    @ObservationIgnored private var pendingRestoreRetry: Cancellable?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var awakeTick: Cancellable?
    @ObservationIgnored private var releaseTimer: Cancellable?
    @ObservationIgnored private var appLockTick: Cancellable?
    @ObservationIgnored private let maxLogs = 500
    /// 近场离座联动有独立的「是否锁屏」开关，执行期间不应再触发「断屏后自动锁屏」通用策略。
    @ObservationIgnored private var bypassAutoLock = false

    public init(displayBackend: DisplayBackend,
                virtualBackend: VirtualDisplayBackend,
                power: PowerBackend,
                systemLock: SystemLockBackend,
                appLockPresenter: AppLockPresenter,
                store: StateStore? = nil,
                scheduler: Scheduler = TimerScheduler()) {
        self.displayBackend = displayBackend
        self.virtualBackend = virtualBackend
        self.power = power
        self.systemLock = systemLock
        self.appLockPresenter = appLockPresenter
        self.store = store
        self.scheduler = scheduler
    }

    // MARK: - 派生状态

    public var externals: [PhysicalDisplay] { displays.filter { !$0.isBuiltin } }
    public var externalOnlineCount: Int { externals.filter(\.online).count }
    public var enabledVirtualCount: Int { virtuals.filter(\.enabled).count }
    public var hasPendingRestore: Bool { !pendingRestoreIDs.isEmpty }

    public var menuBarState: MenuBarState {
        if lockState == .system { return .systemLocked }
        if lockState == .app { return .appLocked }
        if externalOnlineCount == 0 && !externals.isEmpty { return awake.on ? .awakeAndOff : .signalOff }
        if awake.on { return .awake }
        return .normal
    }

    // MARK: - 生命周期

    /// 启动：读取持久化状态、枚举显示器、恢复已启用的虚拟屏。
    public func start() {
        var needsSave = false
        var savedOffIDs: Set<String> = []
        isLoading = true
        defer { isLoading = false }
        if let saved = store?.load() {
            settings = saved.settings
            proximity = saved.proximity
            devices = saved.devices
            macID = saved.macID
            awake.mode = saved.awakeMode
            if saved.scenesVersion >= 2 {
                // 保存的列表就是全部：用户可能编辑或删除了默认场景，不能再把它们补回来。
                scenes = saved.scenes
            } else {
                // 早期版本：内置场景以代码为准，仅合并用户当时可改的快捷键与锁屏方式；自定义场景原样恢复。
                var restored = SceneDefinition.builtins
                for i in restored.indices {
                    if let s = saved.scenes.first(where: { $0.id == restored[i].id }) {
                        restored[i].shortcut = s.shortcut
                        restored[i].lockOverride = s.lockOverride
                    }
                }
                scenes = restored + saved.scenes.filter(\.custom)
                needsSave = true   // 等全部状态载入后再保存，升级到新格式
            }
            if let sid = ProximitySettings.sceneID(from: proximity.awayAction), scene(id: sid) == nil {
                proximity.awayAction = ProximitySettings.defaultAction
                needsSave = true
            }
            if let sid = ProximitySettings.sceneID(from: proximity.returnAction), scene(id: sid) == nil {
                proximity.returnAction = ProximitySettings.defaultAction
                needsSave = true
            }
            virtuals = saved.virtuals
            savedOffIDs = Set(saved.disabledDisplays.map(\.id))
            restorePersistedDisabledDisplays(saved.disabledDisplays)
            for i in virtuals.indices where virtuals[i].enabled {
                do { try virtualBackend.mount(virtuals[i]) } catch {
                    virtuals[i].enabled = false
                    log(.sys, "恢复虚拟屏「\(virtuals[i].name)」失败：\(error.localizedDescription)")
                }
            }
            if let id = saved.autoMountedVirtualID,
               virtuals.contains(where: { $0.id == id && $0.enabled }) {
                autoMountedVirtualID = id
            } else if saved.autoMountedVirtualID != nil {
                needsSave = true
            }
        }
        if macID.isEmpty {
            macID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            needsSave = true
        }
        refreshDisplays()
        // 启动期间丢弃了过期记录、或系统已自行恢复了某块屏：同步保存，避免下次启动重复处理
        if needsSave || savedOffIDs != intentionallyOff { persist() }
        log(.sys, "xDisplay 已启动 · 检测到 \(displays.count) 台物理显示器")
    }

    /// 应用退出前调用：释放电源断言与虚拟屏。
    public func shutdown() {
        awakeTick?.cancel()
        releaseTimer?.cancel()
        appLockTick?.cancel()
        pendingRestoreRetry?.cancel()
        // 先恢复被断开的屏幕，再卸载虚拟屏：虚拟屏可能是此刻唯一的画面输出。
        // 退出后断开状态仍会保留在系统里，不恢复的话屏幕会一直黑着，而用来恢复它们的应用已经不在了。
        restoreDisabledDisplays()
        power.release()
        for v in virtuals where v.enabled { virtualBackend.unmount(id: v.id) }
        appLockPresenter.hide()
    }

    /// 重新连接全部被 xDisplay 断开的屏幕（内建屏优先）。返回失败的数量。
    @discardableResult
    func restoreDisabledDisplays() -> Int {
        let off = displays.filter { !$0.online && intentionallyOff.contains($0.id) }
        var failed = 0
        for d in off.sorted(by: { $0.isBuiltin && !$1.isBuiltin }) {
            do {
                try displayBackend.setEnabled(d, true)
                if let i = displays.firstIndex(where: { $0.id == d.id }) { displays[i].online = true }
                intentionallyOff.remove(d.id)
                log(.sys, "已恢复：\(d.name)")
            } catch {
                failed += 1
                log(.sys, "恢复失败：\(d.name) — \(error.localizedDescription)")
            }
        }
        return failed
    }

    /// 启动时把上次遗留的「被断开的屏幕」放回列表，使它们可以被看到、被重新连接。
    private func restorePersistedDisabledDisplays(_ saved: [PhysicalDisplay]) {
        var kept: [PhysicalDisplay] = []
        for var d in saved {
            guard displayBackend.canRestore(d) else {
                log(.sys, "上次断开的屏幕「\(d.name)」已不可恢复（系统已自行恢复或已被拔出），已忽略")
                continue
            }
            d.online = false
            kept.append(d)
        }
        guard !kept.isEmpty else { return }
        displays = kept
        intentionallyOff = Set(kept.map(\.id))
        log(.sys, "检测到上次被断开、尚未恢复的屏幕：\(kept.map(\.name).joined(separator: "、"))")
    }

    // MARK: - 日志 / 提示

    public func log(_ source: EventSource, _ text: String) {
        logs.append(LogEntry(date: Date(), source: source, text: text))
        if logs.count > maxLogs { logs.removeFirst(logs.count - maxLogs) }
    }

    public func clearLogs() { logs.removeAll() }

    public func toast(_ text: String, _ kind: Toast.Kind = .info) {
        let t = Toast(text: text, kind: kind)
        toasts.append(t)
        scheduler.after(3) { [weak self] in
            self?.toasts.removeAll { $0.id == t.id }
        }
    }

    // MARK: - 物理显示器

    /// 与系统同步显示器列表。被我们主动断开的显示器保留在列表中（标记为已断开），被物理拔掉的则移除。
    public func refreshDisplays() {
        let active = displayBackend.enumerate()
        var result: [PhysicalDisplay] = []
        for var d in active {
            d.online = true
            intentionallyOff.remove(d.id)
            pendingRestoreIDs.remove(d.id)
            result.append(d)
        }
        for old in displays where !active.contains(where: { $0.id == old.id }) {
            if intentionallyOff.contains(old.id) {
                var d = old
                d.online = false
                result.append(d)
            }
        }
        // 内置屏排最前，其余保持稳定顺序（先按旧列表顺序，再按新增顺序）。
        let order = displays.map(\.id)
        result.sort { a, b in
            if a.isBuiltin != b.isBuiltin { return a.isBuiltin }
            let ia = order.firstIndex(of: a.id) ?? Int.max
            let ib = order.firstIndex(of: b.id) ?? Int.max
            return ia < ib
        }
        if result != displays { displays = result }
        let knownIDs = Set(displays.map(\.id))
        pendingRestoreIDs.formIntersection(knownIDs)
        if pendingRestoreIDs.isEmpty {
            pendingRestoreRetry?.cancel()
            pendingRestoreRetry = nil
            finishDeferredSceneCleanup()
        }
        restoreIfNoOutput()
    }

    @ObservationIgnored private var restoring = false

    /// 安全兜底：被我们断开的屏幕是唯一的画面来源时（例如内建屏已断开，外接屏又被拔掉），立刻恢复它们，
    /// 否则 Mac 会没有任何可用显示器，用户无法操作。
    private func restoreIfNoOutput() {
        guard !restoring, !displays.contains(where: \.online), enabledVirtualCount == 0 else { return }
        let off = displays.filter { !$0.online && intentionallyOff.contains($0.id) }
        guard !off.isEmpty else { return }
        restoring = true
        defer { restoring = false }
        var restored = false
        // 优先恢复内建屏
        for d in off.sorted(by: { $0.isBuiltin && !$1.isBuiltin }) {
            do {
                try displayBackend.setEnabled(d, true)
                intentionallyOff.remove(d.id)
                pendingRestoreIDs.remove(d.id)
                restored = true
                log(.sys, "没有可用的显示器，已自动恢复：\(d.name)")
            } catch {
                pendingRestoreIDs.insert(d.id)
                log(.sys, "自动恢复显示器失败：\(d.name) — \(error.localizedDescription)（已加入唤醒/解锁自动补恢复队列）")
            }
        }
        guard restored else { return }
        toast("没有可用的显示器，已自动恢复被断开的屏幕", .warn)
        refreshDisplays()
    }

    /// 屏幕唤醒或系统原生解锁后，自动重试之前因息屏/DarkWake/锁屏失败的物理屏恢复请求。
    public func retryPendingRestores(reason: String) {
        attemptPendingRestores(reason: reason, remainingDelays: [1, 2])
    }

    private func attemptPendingRestores(reason: String, remainingDelays: [TimeInterval]) {
        let targets = displays
            .filter { !$0.online && intentionallyOff.contains($0.id) && pendingRestoreIDs.contains($0.id) }
            .sorted { $0.isBuiltin && !$1.isBuiltin }
        guard !targets.isEmpty else {
            pendingRestoreIDs.removeAll()
            pendingRestoreRetry?.cancel()
            pendingRestoreRetry = nil
            return
        }
        let wasAllOff = externalOnlineCount == 0
        var succeeded = 0
        var failed = 0
        for d in targets {
            do {
                try displayBackend.setEnabled(d, true)
                if let i = displays.firstIndex(where: { $0.id == d.id }) { displays[i].online = true }
                intentionallyOff.remove(d.id)
                pendingRestoreIDs.remove(d.id)
                succeeded += 1
                log(.sys, "已自动补恢复物理屏：\(d.name)（\(reason)）")
            } catch {
                failed += 1
                log(.sys, "自动补恢复物理屏仍失败：\(d.name)（\(reason)）— \(error.localizedDescription)")
            }
        }
        if succeeded > 0 {
            toast("已自动恢复 \(succeeded) 台物理显示器")
            afterDisplayChange(source: .sys, wasAllOff: wasAllOff)
        }
        if pendingRestoreIDs.isEmpty {
            pendingRestoreRetry?.cancel()
            pendingRestoreRetry = nil
            finishDeferredSceneCleanup()
        } else if failed > 0, let nextDelay = remainingDelays.first {
            // 唤醒瞬间 WindowServer / DP 热插拔可能需要 1~3 秒完成重配，按退避表自动补试。
            let rest = Array(remainingDelays.dropFirst())
            pendingRestoreRetry?.cancel()
            pendingRestoreRetry = scheduler.after(nextDelay) { [weak self] in
                self?.pendingRestoreRetry = nil
                self?.attemptPendingRestores(reason: "\(reason)延迟重试", remainingDelays: rest)
            }
        }
    }

    private func finishDeferredSceneCleanup() {
        guard pendingRestoreIDs.isEmpty else { return }
        if pendingUnmountAwayVirtual {
            pendingUnmountAwayVirtual = false
            if displays.contains(where: \.online) {
                unmountSceneVirtual(source: .sys)
            }
        }
        if pendingReleaseAwake {
            pendingReleaseAwake = false
            if awake.on && externalOnlineCount > 0 {
                awake.auto = true
                afterDisplayChange(source: .sys, wasAllOff: false)
            }
        }
    }

    /// 断开某显示器后是否仍有可用的画面输出（内置屏在线或有已挂载虚拟屏）。
    private func hasOutput(afterDisabling ids: Set<String>) -> Bool {
        let physical = displays.contains { $0.online && !ids.contains($0.id) }
        return physical || enabledVirtualCount > 0
    }

    /// - Parameter allowBuiltin: 手动开关与手机遥控不允许动内建屏（受合盖保护策略管理）；场景里用户明确选择了内建屏时才放开。
    public func setDisplay(id: String, on: Bool, source: EventSource = .mac, allowBuiltin: Bool = false) {
        guard let idx = displays.firstIndex(where: { $0.id == id }) else { return }
        let d = displays[idx]
        guard d.online != on else { return }
        // 断开内建屏只能在场景里明确选择；连接（恢复）则始终允许，否则断开后就没有手动恢复的入口了。
        if d.isBuiltin && !on && !allowBuiltin {
            toast("内置显示器受合盖保护策略管理，无法手动断开（可在场景里设置）", .warn)
            return
        }
        let wasAllOff = externalOnlineCount == 0
        if !on && !hasOutput(afterDisabling: [id]) {
            reject(.wouldLeaveNoDisplay)
            return
        }
        do {
            try displayBackend.setEnabled(d, on)
        } catch {
            if on {
                pendingRestoreIDs.insert(id)
                toast("恢复失败：\(error.localizedDescription)（唤醒/解锁后将自动重试）", .error)
                log(.sys, "恢复物理屏失败：\(d.name) — \(error.localizedDescription)（已加入唤醒/解锁自动补恢复队列）")
            } else {
                toast("断开失败：\(error.localizedDescription)", .error)
                log(.sys, "断开物理屏失败：\(d.name) — \(error.localizedDescription)")
            }
            return
        }
        displays[idx].online = on
        if on {
            intentionallyOff.remove(id)
            pendingRestoreIDs.remove(id)
        } else {
            intentionallyOff.insert(id)
            pendingRestoreIDs.remove(id)
            pendingUnmountAwayVirtual = false
            pendingReleaseAwake = false
        }
        log(source, "\(on ? "恢复" : "断开")物理屏信号：\(d.name)（\(d.connection)）")
        afterDisplayChange(source: source, wasAllOff: wasAllOff)
        if on && pendingRestoreIDs.isEmpty { finishDeferredSceneCleanup() }
    }

    public func setAllExternal(_ on: Bool, source: EventSource = .mac) {
        let targets = externals.filter { $0.online != on }
        guard !targets.isEmpty else { return }
        let wasAllOff = externalOnlineCount == 0
        if !on && !hasOutput(afterDisabling: Set(targets.map(\.id))) {
            reject(.wouldLeaveNoDisplay)
            return
        }
        var failed = 0
        for d in targets {
            do {
                try displayBackend.setEnabled(d, on)
                if let i = displays.firstIndex(where: { $0.id == d.id }) { displays[i].online = on }
                if on {
                    intentionallyOff.remove(d.id)
                    pendingRestoreIDs.remove(d.id)
                } else {
                    intentionallyOff.insert(d.id)
                    pendingRestoreIDs.remove(d.id)
                    pendingUnmountAwayVirtual = false
                    pendingReleaseAwake = false
                }
            } catch {
                failed += 1
                if on { pendingRestoreIDs.insert(d.id) }
                let suffix = on ? "（已加入唤醒/解锁自动补恢复队列）" : ""
                log(.sys, "\(on ? "恢复" : "断开")物理屏失败：\(d.name) — \(error.localizedDescription)\(suffix)")
            }
        }
        if failed > 0 {
            toast(on ? "\(failed) 台显示器恢复失败，唤醒/解锁后将自动重试" : "\(failed) 台显示器操作失败，详见日志", .error)
        }
        log(source, on ? "批量恢复全部外接物理屏信号" : "批量断开全部外接物理屏信号")
        afterDisplayChange(source: source, wasAllOff: wasAllOff)
        if on && pendingRestoreIDs.isEmpty { finishDeferredSceneCleanup() }
    }

    private func reject(_ error: DisplayError) {
        toast(error.localizedDescription, .warn)
        log(.sys, "已阻止：\(error.localizedDescription)")
    }

    private func afterDisplayChange(source: EventSource, wasAllOff: Bool) {
        let allOff = externalOnlineCount == 0 && !externals.isEmpty
        if allOff {
            releaseTimer?.cancel()
            if !awake.on {
                if settings.autoAwake {
                    setAwake(true, mode: .forever, source: .sys)
                    log(.sys, "联动策略：全部物理屏已断开 → 自动激活防休眠")
                } else {
                    toast("全部外接屏已断开且防休眠未激活，合盖可能导致系统睡眠", .warn)
                    log(.sys, "合盖保护校验：防休眠未激活（自动联动已关闭），仅提示")
                }
            }
            if !wasAllOff, settings.autoLock, !bypassAutoLock, [.mac, .watch, .phone].contains(source) {
                lock(source: source)
            }
        } else if awake.on && awake.auto && settings.releaseDelay > 0 {
            let delay = settings.releaseDelay
            log(.sys, "物理屏已恢复 → 防休眠将在 \(delay)s 后按策略释放")
            releaseTimer?.cancel()
            releaseTimer = scheduler.after(TimeInterval(delay)) { [weak self] in
                guard let self, self.externalOnlineCount > 0, self.awake.on else { return }
                self.setAwake(false, mode: nil, source: .sys)
                self.log(.sys, "延迟释放防休眠完成")
            }
        }
    }

    // MARK: - 防休眠

    public func setAwakeMode(_ mode: AwakeMode) {
        awake.mode = mode
        if awake.on { setAwake(true, mode: mode, source: .mac) }
        persist()
    }

    public func setAwake(_ on: Bool, mode: AwakeMode?, source: EventSource = .mac) {
        if on {
            do { try power.acquire(reason: "xDisplay keep awake") } catch {
                toast("激活防休眠失败：\(error.localizedDescription)", .error)
                log(.sys, "激活防休眠失败：\(error.localizedDescription)")
                return
            }
        } else {
            power.release()
        }
        awake.on = on
        awake.auto = source == .sys
        if let mode { awake.mode = mode }
        awake.remain = on ? awake.mode.duration : nil
        awakeTick?.cancel()
        awakeTick = nil
        if on, awake.remain != nil {
            awakeTick = scheduler.every(1) { [weak self] in
                guard let self, var r = self.awake.remain else { return }
                r -= 1
                if r <= 0 {
                    self.setAwake(false, mode: nil, source: .sys)
                    self.log(.sys, "防休眠定时到期，自动释放")
                } else {
                    self.awake.remain = r
                }
            }
        }
        let suffix = awake.mode == .forever ? "" : " · 定时 \(awake.mode.title)"
        log(source, on ? "激活防休眠断言（PreventSystemSleep\(suffix)）" : "释放防休眠断言")
        if !on { releaseTimer?.cancel() }
        persist()
    }

    // MARK: - 锁屏

    /// `override` 为 nil 时使用系统偏好。
    public func lock(source: EventSource = .mac, override: LockMode? = nil) {
        let mode = override ?? settings.lockMode
        if mode == .system {
            guard lockState != .system else { return }
            do { try systemLock.lockSession() } catch {
                toast("系统锁屏失败：\(error.localizedDescription)", .error)
                log(.sys, "系统锁屏失败：\(error.localizedDescription)")
                return
            }
            stopAppLockTimer()
            appLockPresenter.hide()
            lockState = .system
            log(source, "调用 macOS 系统锁屏锁定会话（需 Touch ID / Apple Watch / 密码解锁）")
            return
        }
        guard lockState != .app else { return }
        if lockState == .system {
            toast("当前处于 macOS 系统锁屏状态，无法降级为应用锁", .warn)
            return
        }
        lockState = .app
        appLockPresenter.show()
        stopAppLockTimer()
        if settings.appLockEscalate > 0 {
            appLockRemain = settings.appLockEscalate
            appLockTick = scheduler.every(1) { [weak self] in
                guard let self, var r = self.appLockRemain else { return }
                r -= 1
                if r <= 0 {
                    self.log(.sys, "应用锁超时未回座 → 自动升级为 macOS 系统锁（双保险生效）")
                    self.toast("应用锁超时，已自动升级为 macOS 系统锁", .warn)
                    self.escalateToSystemLock(source: .sys)
                } else {
                    self.appLockRemain = r
                }
            }
        }
        log(source, "激活 xDisplay 应用锁（全屏防窥遮罩 · 应急解除键 \(settings.appUnlockKey.display)）")
    }

    /// 应用锁立即升级为系统锁。系统锁失败时保持应用锁不变。
    public func escalateToSystemLock(source: EventSource = .mac) {
        guard lockState == .app else { return }
        lock(source: source, override: .system)
        // lock(.system) 在 lockState == .app 时会执行真实锁屏并把状态切到 .system
    }

    public func unlockAppLock(source: EventSource = .mac) {
        guard lockState == .app else { return }
        stopAppLockTimer()
        appLockPresenter.hide()
        lockState = .none
        switch source {
        case .ble: log(.ble, "蓝牙靠近验证通过，自动免密撤除应用锁")
        case .watch: log(.watch, "Apple Watch 腕上指令（BLE GATT）解除应用锁")
        case .phone: log(.phone, "iPhone 远程指令解除应用锁")
        default: log(source, "按下应急解除键（\(settings.appUnlockKey.display)）解除应用锁")
        }
        toast(source == .ble ? "蓝牙靠近：已免密解除应用锁，恢复桌面" : "已解除 xDisplay 应用锁")
    }

    /// 系统锁屏状态变化（来自 com.apple.screenIsLocked / screenIsUnlocked 通知）。
    public func systemLockChanged(locked: Bool) {
        if locked {
            guard lockState != .system else { return }
            stopAppLockTimer()
            appLockPresenter.hide()
            lockState = .system
            log(.mac, "检测到 macOS 系统锁屏")
        } else {
            if lockState == .system {
                lockState = .none
                log(.mac, "系统原生解锁完成（Touch ID / Apple Watch / 密码）")
                toast("已通过系统原生方式解锁")
            }
            retryPendingRestores(reason: "系统解锁")
        }
    }

    private func stopAppLockTimer() {
        appLockTick?.cancel()
        appLockTick = nil
        appLockRemain = nil
    }

    // MARK: - 虚拟显示器

    @discardableResult
    public func addVirtual(_ config: VirtualDisplayConfig, source: EventSource = .mac) -> Bool {
        var cfg = config
        cfg.enabled = true
        do { try virtualBackend.mount(cfg) } catch {
            toast("创建虚拟屏失败：\(error.localizedDescription)", .error)
            log(.sys, "创建虚拟屏「\(cfg.name)」失败：\(error.localizedDescription)")
            return false
        }
        virtuals.append(cfg)
        log(source, "新建虚拟屏：\(cfg.name)（\(cfg.resolutionText)\(cfg.hidpi ? " · HiDPI" : "") · \(cfg.hz)Hz）")
        persist()
        return true
    }

    public func removeVirtual(id: String, source: EventSource = .mac) {
        guard let v = virtuals.first(where: { $0.id == id }) else { return }
        if v.enabled { virtualBackend.unmount(id: id) }
        virtuals.removeAll { $0.id == id }
        if autoMountedVirtualID == id { autoMountedVirtualID = nil }
        log(source, "删除虚拟屏：\(v.name)")
        persist()
    }

    public func toggleVirtual(id: String, source: EventSource = .mac) {
        guard let i = virtuals.firstIndex(where: { $0.id == id }) else { return }
        if virtuals[i].enabled {
            // 禁用虚拟屏前同样要保证仍有画面输出。
            if !displays.contains(where: \.online) && enabledVirtualCount <= 1 {
                reject(.wouldLeaveNoDisplay)
                return
            }
            virtualBackend.unmount(id: id)
            virtuals[i].enabled = false
            if autoMountedVirtualID == id { autoMountedVirtualID = nil }
        } else {
            do { try virtualBackend.mount(virtuals[i]) } catch {
                toast("挂载虚拟屏失败：\(error.localizedDescription)", .error)
                log(.sys, "挂载虚拟屏失败：\(error.localizedDescription)")
                return
            }
            virtuals[i].enabled = true
        }
        log(source, "\(virtuals[i].enabled ? "启用" : "禁用")虚拟屏：\(virtuals[i].name)（配置保留）")
        persist()
    }

    // MARK: - 场景动作的屏幕目标

    /// 「自定义屏幕」动作可勾选的全部屏幕：内建屏、外接屏与虚拟屏。
    public var screenChoices: [ScreenChoice] {
        displays.map { ScreenChoice(id: $0.id, name: $0.name, kind: $0.isBuiltin ? .builtin : .external) }
            + virtuals.map { ScreenChoice(id: $0.id, name: $0.name, kind: .virtual) }
    }

    private func screenName(_ id: String) -> String? {
        displays.first { $0.id == id }?.name ?? virtuals.first { $0.id == id }?.name
    }

    /// 步骤的显示文案。自定义屏幕会带上屏幕名称，已不存在的屏幕标注为「已移除」。
    public func label(for action: SceneAction) -> String {
        guard action.key.needsTargets else { return action.key.label }
        let names = action.targets.map { screenName($0) ?? "已移除的屏幕" }
        return names.isEmpty ? action.key.label : "\(action.key.label)：\(names.joined(separator: "、"))"
    }

    // MARK: - 设置

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var s = settings
        mutate(&s)
        guard s != settings else { return }
        settings = s
        persist()
        onSettingsChanged?(s)
    }

    // MARK: - 场景

    public func scene(id: String) -> SceneDefinition? { scenes.first { $0.id == id } }

    /// 校验并规整动作：只保留可选动作；自定义屏幕动作必须有目标（去重保序），其余动作不带目标。
    /// 任一步骤无效则整体返回 nil。
    private func normalized(_ actions: [SceneAction]) -> [SceneAction]? {
        var valid: [SceneAction] = []
        for var a in actions where SceneActionKey.userSelectable.contains(a.key) {
            if a.key.needsTargets {
                var seen = Set<String>()
                a.targets = a.targets.filter { seen.insert($0).inserted }
                guard !a.targets.isEmpty else { return nil }
            } else {
                a.targets = []
            }
            valid.append(a)
        }
        return valid.isEmpty ? nil : valid
    }

    @discardableResult
    public func createCustomScene(name: String, icon: SceneIcon, actions: [SceneAction], shortcut: KeyCombo?) -> SceneDefinition? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let valid = normalized(actions) else { return nil }
        let scene = SceneDefinition(id: "custom_" + UUID().uuidString.prefix(8).lowercased(), name: trimmed, icon: icon,
                                    shortcut: shortcut, custom: true, actions: valid)
        scenes.append(scene)
        log(.mac, "新建自定义场景「\(trimmed)」（\(valid.count) 个原子动作\(shortcut.map { " · 快捷键 \($0.display)" } ?? "")）")
        persist()
        onScenesChanged?()
        return scene
    }

    /// 编辑场景（默认场景与自定义场景一视同仁）。场景正在执行、内容无效或快捷键被其他场景占用时返回 false。
    @discardableResult
    public func updateScene(id: String, name: String, icon: SceneIcon, actions: [SceneAction], shortcut: KeyCombo?) -> Bool {
        guard sceneRun == nil, let i = scenes.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let valid = normalized(actions) else { return false }
        if let shortcut, sceneUsing(shortcut: shortcut, excluding: id) != nil { return false }
        scenes[i].name = trimmed
        scenes[i].icon = icon
        scenes[i].actions = valid
        scenes[i].shortcut = shortcut
        log(.mac, "编辑场景「\(trimmed)」（\(valid.count) 个原子动作）")
        persist()
        onScenesChanged?()
        return true
    }

    /// 删除场景（包括默认场景）。场景正在执行时不允许。
    public func deleteScene(id: String) {
        guard sceneRun == nil, let idx = scenes.firstIndex(where: { $0.id == id }) else { return }
        let removed = scenes.remove(at: idx)
        let token = ProximitySettings.sceneAction(id)
        var resetBound = false
        if proximity.awayAction == token {
            proximity.awayAction = ProximitySettings.defaultAction
            resetBound = true
        }
        if proximity.returnAction == token {
            proximity.returnAction = ProximitySettings.defaultAction
            resetBound = true
        }
        log(.mac, "删除场景「\(removed.name)」" + (resetBound ? "（绑定的近场动作已自动恢复默认）" : ""))
        toast(resetBound ? "已删除「\(removed.name)」，绑定的近场动作已恢复默认" : "已删除场景「\(removed.name)」")
        persist()
        onScenesChanged?()
        if resetBound { onProximityChanged?(proximity) }
    }

    /// 已被删除的默认场景。
    public var missingDefaultScenes: [SceneDefinition] {
        SceneDefinition.builtins.filter { b in !scenes.contains { $0.id == b.id } }
    }

    /// 找回被删除的默认场景（已存在的不动，包括你对它们做的修改）。默认场景排在最前，快捷键被占用时恢复为无快捷键。
    public func restoreDefaultScenes() {
        let missing = missingDefaultScenes
        guard sceneRun == nil, !missing.isEmpty else { return }
        let defaults: [SceneDefinition] = SceneDefinition.builtins.map { b in
            if let existing = scenes.first(where: { $0.id == b.id }) { return existing }
            var restored = b
            if let sc = restored.shortcut, sceneUsing(shortcut: sc) != nil { restored.shortcut = nil }
            return restored
        }
        let defaultIDs = Set(SceneDefinition.builtins.map(\.id))
        scenes = defaults + scenes.filter { !defaultIDs.contains($0.id) }
        log(.mac, "已恢复默认场景：\(missing.map(\.name).joined(separator: "、"))")
        toast("已恢复 \(missing.count) 个默认场景")
        persist()
        onScenesChanged?()
    }

    public func setShortcut(sceneID: String, _ combo: KeyCombo?) {
        guard let i = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[i].shortcut = combo
        persist()
        onScenesChanged?()
    }

    public func setLockOverride(sceneID: String, _ mode: LockMode?) {
        guard let i = scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        scenes[i].lockOverride = mode
        persist()
    }

    /// 某个快捷键是否已被其他场景占用。
    public func sceneUsing(shortcut: KeyCombo, excluding id: String? = nil) -> SceneDefinition? {
        scenes.first { $0.shortcut == shortcut && $0.id != id }
    }

    public func runScene(id: String, source: EventSource = .mac) async {
        guard sceneRun == nil else {
            toast("已有场景正在执行", .warn)
            return
        }
        guard let scene = scene(id: id), !scene.actions.isEmpty else { return }
        sceneRun = SceneRun(id: id, index: 0)
        let label: String
        switch source {
        case .watch: label = "Apple Watch 腕上控屏"
        case .phone: label = "iPhone 遥控"
        case .ble: label = "蓝牙联动"
        default: label = "Mac 快捷键/面板"
        }
        log(.scene, "触发场景「\(scene.name)」（来源：\(label)）")
        for (i, action) in scene.actions.enumerated() {
            sceneRun?.index = i
            if sceneStepDelay > .zero { try? await Task.sleep(for: sceneStepDelay) }
            perform(action, in: scene)
        }
        sceneRun?.index = scene.actions.count
        if sceneStepDelay > .zero { try? await Task.sleep(for: sceneStepDelay) }
        sceneRun = nil
        log(.scene, "场景「\(scene.name)」执行完成")
        toast("场景「\(scene.name)」执行完成")
    }

    private func perform(_ step: SceneAction, in scene: SceneDefinition) {
        switch step.key {
        case .awakeOn: setAwake(true, mode: .forever, source: .scene)
        case .awakeOff: setAwake(false, mode: .forever, source: .scene)
        case .vscreenOn:
            mountSceneVirtual()
        case .vscreenOff:
            if hasPendingRestore {
                pendingUnmountAwayVirtual = true
                log(.scene, "物理屏尚未恢复成功，暂保留当前虚拟屏（待恢复完成后自动停用）")
                return
            }
            unmountSceneVirtual(source: .scene)
        case .extOff: setAllExternal(false, source: .scene)
        case .extOn: setAllExternal(true, source: .scene)
        case .builtinOff, .builtinOn:
            guard let builtin = displays.first(where: \.isBuiltin) else {
                // 合盖模式下系统不会列出内建屏，这是正常情况
                log(.scene, "未检测到内建屏幕（可能处于合盖状态），已跳过：\(step.key.label)")
                return
            }
            setDisplay(id: builtin.id, on: step.key == .builtinOn, source: .scene, allowBuiltin: true)
        case .customOff, .customOn:
            let on = step.key == .customOn
            for id in step.targets {
                if let v = virtuals.first(where: { $0.id == id }) {
                    if v.enabled != on { toggleVirtual(id: id, source: .scene) }
                } else if displays.contains(where: { $0.id == id }) {
                    setDisplay(id: id, on: on, source: .scene, allowBuiltin: true)
                } else {
                    log(.scene, "目标屏幕已不存在，已跳过（\(step.key.label)）")
                }
            }
        case .lockApp: lock(source: .scene, override: .app)
        case .lockSys: lock(source: .scene, override: .system)
        case .unlockApp: unlockAppLock(source: .scene)
        case .lockDefault: lock(source: .scene, override: scene.lockOverride)
        case .awakeReleaseAuto:
            if hasPendingRestore {
                pendingReleaseAwake = true
                log(.scene, "物理屏尚未恢复成功，暂不释放防休眠断言")
                return
            }
            if awake.on {
                awake.auto = true
                afterDisplayChange(source: .scene, wasAllOff: false)
            }
        }
    }

    // MARK: - 近场联动入口（第二阶段由蓝牙模块调用）

    /// 传感设备离座并通过防抖后：断开全部外接屏，按需锁屏。
    public func performAwayAction(source: EventSource, lock shouldLock: Bool) {
        bypassAutoLock = true
        setAllExternal(false, source: source)
        bypassAutoLock = false
        if shouldLock { lock(source: source) }
    }

    /// 传感设备回座并通过 RSSI 校验后：恢复外接屏，应用锁免密撤除。
    public func performReturnAction(source: EventSource) {
        setAllExternal(true, source: source)
        if lockState == .app { unlockAppLock(source: .ble) }
    }

    // MARK: - 场景虚拟屏复用

    /// 场景触发「挂载虚拟屏」时优先复用已有虚拟屏，不重复新建：
    /// 1. 若已有处于挂载状态的虚拟屏，直接复用且不改动其生命周期；
    /// 2. 否则若已有已配置的虚拟屏（优先「挂机虚拟屏」，其次首个已有虚拟屏），直接启用并记录 ID；
    /// 3. 仅当列表里没有任何虚拟屏时，才新建默认「挂机虚拟屏」。
    private func mountSceneVirtual() {
        pendingUnmountAwayVirtual = false
        if let active = virtuals.first(where: \.enabled) {
            log(.scene, "检测到已挂载虚拟屏「\(active.name)」，直接复用")
            return
        }
        if let existing = virtuals.first(where: { $0.name == AwayVirtualDisplay.name }) ?? virtuals.first {
            toggleVirtual(id: existing.id, source: .scene)
            if virtuals.first(where: { $0.id == existing.id })?.enabled == true {
                autoMountedVirtualID = existing.id
                persist()
                if existing.name != AwayVirtualDisplay.name {
                    log(.scene, "已复用现有虚拟屏「\(existing.name)」作为挂机屏")
                }
            }
            return
        }
        let cfg = AwayVirtualDisplay.makeConfig()
        if addVirtual(cfg, source: .scene) {
            autoMountedVirtualID = cfg.id
            persist()
        }
    }

    /// 场景触发「停用挂机虚拟屏」时，精准停用由 `.vscreenOn` 启用的虚拟屏（或默认「挂机虚拟屏」）；
    /// 用户在场景之前就主动开启的其他虚拟屏保持原状，不擅自停用。
    private func unmountSceneVirtual(source: EventSource) {
        if let id = autoMountedVirtualID,
           let v = virtuals.first(where: { $0.id == id }) {
            if v.enabled {
                toggleVirtual(id: v.id, source: source)
            } else {
                autoMountedVirtualID = nil
                persist()
            }
            return
        }
        if let v = virtuals.first(where: { $0.name == AwayVirtualDisplay.name }), v.enabled {
            toggleVirtual(id: v.id, source: source)
            return
        }
        if let active = virtuals.first(where: \.enabled) {
            log(source, "虚拟屏「\(active.name)」在场景前已挂载，已保留不自动停用")
        }
    }

    // MARK: - 持久化

    private func persist() {
        store?.save(PersistedState(settings: settings, scenes: scenes, virtuals: virtuals, awakeMode: awake.mode,
                                   proximity: proximity, devices: devices, macID: macID,
                                   disabledDisplays: displays.filter { !$0.online && intentionallyOff.contains($0.id) },
                                   autoMountedVirtualID: autoMountedVirtualID))
    }

    // MARK: - 近场设置与已配对设备

    public var macInfo: MacInfo { MacInfo(id: macID, name: macName) }

    @ObservationIgnored public var onProximityChanged: ((ProximitySettings) -> Void)?

    public func updateProximity(_ mutate: (inout ProximitySettings) -> Void) {
        var p = proximity
        mutate(&p)
        p.threshold = min(-30, max(-100, p.threshold))
        p.debounce = min(60, max(1, p.debounce))
        p.idleTimeout = min(300, max(5, p.idleTimeout))
        guard p != proximity else { return }
        proximity = p
        persist()
        onProximityChanged?(p)
    }

    /// 新增或覆盖（重新配对）一台设备。
    public func addDevice(_ device: PairedDevice) {
        if let i = devices.firstIndex(where: { $0.id == device.id }) { devices[i] = device } else { devices.append(device) }
        log(.sys, "已配对设备：\(device.name)（\(device.kind == .watch ? "手表" : "手机")）")
        persist()
    }

    public func removeDevice(id: String) {
        guard let d = devices.first(where: { $0.id == id }) else { return }
        devices.removeAll { $0.id == id }
        log(.sys, "已解除配对：\(d.name)")
        persist()
    }

    public func touchDevice(id: String, at date: Date = Date()) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].lastSeen = date
    }
}
