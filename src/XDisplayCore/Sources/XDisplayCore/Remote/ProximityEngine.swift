import Foundation
import Observation
import XDisplayProtocol

public enum ProximityPhase: String, Sendable {
    /// 在座
    case near
    /// 传感设备断开，处于防抖窗口
    case leaving
    /// 传感设备断开，但检测到 Mac 活跃（键鼠操作或视频播放），暂缓断屏与锁屏
    case deferred
    /// 已判定离座并执行了联动
    case away
    /// 传感设备重新出现，正在校验 RSSI
    case returning
}

/// 近场离座 / 回座状态机。输入是设备上报的 RSSI（`report`）与链路丢失事件（`linkLost`）。
///
/// 规则（沿用原型 v1.5）：
/// - 离开：传感设备失联，或信号弱于离开阈值（`threshold - 10 dBm`，滞回防抖）→ 进入防抖窗口（默认 5 秒）→ 期间恢复近场则取消 → 到期校验电脑活跃防误锁。
/// - 活跃防误锁（默认开启）：若检测到键鼠操作（空闲时长小于设定阈值）或正在播放视频（防显示休眠断言），
///   则进入 `deferred`（活跃暂缓）不执行断屏/锁屏；期间设备重连或回到近场直接回 `near`，若持续离座且恢复空闲无视频再补发离座联动。
/// - 触发优先级：手表优先时，手表仍在座（已连接且未低于离开阈值）则忽略手机离开（反之亦然）；关闭「手表独立近场」则忽略手表。
/// - 回座：离开过的设备信号连续 3 次高于靠近阈值 → 执行回座联动。
/// - 近场自动化关闭时只更新状态，不执行任何联动。
@MainActor
@Observable
public final class ProximityEngine {
    public struct Sensor: Equatable, Sendable {
        public var connected = false
        public var rssi: Int?
    }

    public private(set) var sensors: [DeviceKind: Sensor] = [.watch: Sensor(), .phone: Sensor()]
    public private(set) var phase: ProximityPhase = .near
    public private(set) var countdown = 0
    public private(set) var activeSensor: DeviceKind?
    /// 处于 `.deferred` 状态时的具体暂缓原因（供界面展示与远程快照同步）。
    public private(set) var deferReason: String?

    /// 连续多少次上报才算稳定靠近。
    public static let returnSamples = 3
    /// 超过多少秒没有上报视为失联。
    public static let heartbeatTimeout = 5
    /// 离开阈值相对靠近阈值的滞回差值（dBm），防止在阈值边缘反复触发。
    public static let leaveHysteresis = 10

    @ObservationIgnored private weak var controller: XDisplayController?
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private let activityDetector: ActivityDetector
    @ObservationIgnored private var ticker: Cancellable?
    @ObservationIgnored private var silence: [DeviceKind: Int] = [.watch: 0, .phone: 0]
    @ObservationIgnored private var returnStreak = 0
    /// 本次离座期间失联或走远过的设备，只有它们重新靠近才算回座。
    @ObservationIgnored private var lostDuringAway: Set<DeviceKind> = []

    public init(controller: XDisplayController,
                scheduler: Scheduler = TimerScheduler(),
                activityDetector: ActivityDetector = IdleActivityDetector()) {
        self.controller = controller
        self.scheduler = scheduler
        self.activityDetector = activityDetector
        controller.onProximityChanged = { [weak self] _ in
            self?.handleProximitySettingsChanged()
        }
    }

    public func start() {
        ticker?.cancel()
        ticker = scheduler.every(1) { [weak self] in self?.tick() }
    }

    public func stop() {
        ticker?.cancel()
        ticker = nil
    }

    /// 供本地诊断 UI 查询当前 Mac 活跃状态。
    public func currentActivityStatus() -> ActivityStatus {
        activityDetector.currentActivity()
    }

    private var settings: ProximitySettings { controller?.proximity ?? ProximitySettings() }
    /// 低于该 RSSI（dBm）即视为已走出近场范围。
    public var leaveThreshold: Int { settings.threshold - Self.leaveHysteresis }

    private func source(_ k: DeviceKind) -> EventSource { k == .watch ? .watch : .phone }
    private func name(_ k: DeviceKind) -> String { k == .watch ? "Apple Watch" : "手机" }

    /// 设备当前是否处于“在工位近场”状态（蓝牙在线且未弱于离开阈值）。
    private func isPresent(_ kind: DeviceKind) -> Bool {
        guard let s = sensors[kind], s.connected else { return false }
        if let rssi = s.rssi, rssi < leaveThreshold { return false }
        return true
    }

    // MARK: - 输入

    /// 设备上报一次 RSSI（约每秒一次）。
    public func report(sensor kind: DeviceKind, rssi: Int) {
        guard let controller else { return }
        silence[kind] = 0
        let wasConnected = sensors[kind]?.connected ?? false
        sensors[kind] = Sensor(connected: true, rssi: rssi)

        if !wasConnected {
            controller.log(.ble, "\(name(kind)) 蓝牙已连接（RSSI \(rssi) dBm）")
        }

        // 防抖窗口或活跃暂缓期间：设备重连（且不弱于离开阈值）或信号恢复高于靠近阈值 → 取消离开。
        let recoveredNear = (!wasConnected && rssi >= leaveThreshold) || (wasConnected && rssi > settings.threshold)
        if phase == .leaving, activeSensor == kind, recoveredNear {
            phase = .near
            countdown = 0
            deferReason = nil
            lostDuringAway.removeAll()
            controller.log(.ble, "防抖窗口内 \(name(kind)) 回到近场（\(rssi) dBm）→ 取消熄屏指令（防抖生效）")
            return
        }
        if phase == .deferred, activeSensor == kind, recoveredNear {
            phase = .near
            countdown = 0
            deferReason = nil
            lostDuringAway.removeAll()
            controller.log(.ble, "活跃暂缓期间 \(name(kind)) 回到近场（\(rssi) dBm）→ 取消离座联动，保持在座")
            return
        }

        // 在座期间信号跌破离开阈值 → 按与断连相同的优先级规则触发离座流程。
        if rssi < leaveThreshold {
            if phase == .near {
                triggerDeparture(sensor: kind, reason: "信号低于离开阈值（\(rssi) < \(leaveThreshold) dBm）")
                return
            }
            if phase == .leaving || phase == .deferred || (phase == .away && wasConnected) {
                lostDuringAway.insert(kind)
                return
            }
        }

        // 已离座后：曾离开的设备重新连接，或弱信号离座后重新走近（高于靠近阈值）→ 进入回座校验。
        if phase == .away, lostDuringAway.contains(kind), (!wasConnected || rssi > settings.threshold) {
            phase = .returning
            returnStreak = 0
            controller.log(.ble, "\(name(kind)) 回到范围，开始 RSSI 采样（需连续 \(Self.returnSamples) 次高于 \(settings.threshold) dBm）")
        }

        guard phase == .returning, lostDuringAway.contains(kind) else { return }
        if rssi > settings.threshold {
            returnStreak += 1
        } else {
            returnStreak = 0
        }
        if returnStreak >= Self.returnSamples {
            completeReturn(by: kind)
        }
    }

    /// 链路丢失（蓝牙断开或心跳超时）。
    public func linkLost(sensor kind: DeviceKind) {
        guard let controller, sensors[kind]?.connected == true else { return }
        sensors[kind] = Sensor(connected: false, rssi: nil)
        controller.log(.ble, "\(name(kind)) 蓝牙链路断开（离开范围）")
        triggerDeparture(sensor: kind, reason: nil)
    }

    private func triggerDeparture(sensor kind: DeviceKind, reason: String?) {
        guard let controller else { return }
        if phase == .leaving || phase == .deferred || phase == .away || phase == .returning {
            // 已处于离座流程：只记录，回座时该设备也有资格触发。
            lostDuringAway.insert(kind)
            if phase == .returning, kind == activeSensor { phase = .away; returnStreak = 0 }
            return
        }
        let s = settings
        if kind == .watch && !s.watchProximity {
            controller.log(.ble, "Apple Watch 独立贴身近场已关闭，忽略手表离开事件")
            return
        }
        if s.priority == .watch, kind == .phone, isPresent(.watch), s.watchProximity {
            controller.log(.ble, "当前触发优先级为「手表优先」，Apple Watch 仍在工位，忽略手机离开")
            return
        }
        if s.priority == .phone, kind == .watch, isPresent(.phone) {
            controller.log(.ble, "当前触发优先级为「手机优先」，手机仍在工位，忽略手表离开")
            return
        }

        activeSensor = kind
        lostDuringAway = [kind]
        returnStreak = 0
        deferReason = nil
        guard s.automation else {
            phase = .away
            controller.log(.ble, "近场自动化已暂停，不触发联动")
            return
        }
        phase = .leaving
        countdown = s.debounce
        let detail = reason.map { "\($0)，" } ?? ""
        controller.log(.ble, "[\(name(kind))] \(detail)进入防抖窗口：\(s.debounce)s 内未恢复近场则下发熄屏指令")
    }

    // MARK: - 时钟与活跃防误锁

    func tick() {
        for kind in [DeviceKind.watch, .phone] where sensors[kind]?.connected == true {
            silence[kind, default: 0] += 1
            if silence[kind, default: 0] > Self.heartbeatTimeout { linkLost(sensor: kind) }
        }
        guard let controller, let kind = activeSensor else { return }

        if phase == .leaving {
            countdown -= 1
            guard countdown <= 0 else { return }
            countdown = 0
            if let reason = evaluateActivityGuard() {
                phase = .deferred
                deferReason = reason
                controller.log(.sys, "电脑活跃防误锁生效（\(reason)）→ 暂缓断开物理屏与锁屏")
                controller.toast("防误锁生效：\(reason)，已暂缓自动锁屏")
                return
            }
            executeAway(kind: kind, prefix: "防抖完成")
            return
        }

        if phase == .deferred {
            guard settings.automation else {
                phase = .away
                deferReason = nil
                controller.log(.ble, "近场自动化已暂停，退出活跃暂缓")
                return
            }
            if !isAnyGuardEnabled {
                cancelDeferDueToGuardDisabled()
                return
            }
            if let reason = evaluateActivityGuard() {
                if reason != deferReason {
                    deferReason = reason
                    controller.log(.sys, "活跃暂缓状态更新：\(reason)")
                }
                return
            }
            deferReason = nil
            executeAway(kind: kind, prefix: "本机已恢复空闲且无视频播放")
        }
    }

    /// 偏好设置变更时的即时处理：若在 `.deferred` 期间关闭防误锁，安全取消本次暂缓回到 `.near`，避免立刻误锁正在操作的桌面。
    public func handleProximitySettingsChanged() {
        guard phase == .deferred else { return }
        if !settings.automation {
            phase = .away
            deferReason = nil
            controller?.log(.ble, "近场自动化已暂停，退出活跃暂缓")
            return
        }
        if !isAnyGuardEnabled {
            cancelDeferDueToGuardDisabled()
        } else if let reason = evaluateActivityGuard(), reason != deferReason {
            deferReason = reason
        }
    }

    private var isAnyGuardEnabled: Bool {
        settings.guardActive && (settings.guardInput || settings.guardVideo)
    }

    private func cancelDeferDueToGuardDisabled() {
        phase = .near
        countdown = 0
        deferReason = nil
        lostDuringAway.removeAll()
        controller?.log(.sys, "电脑活跃防误锁已关闭 → 取消本次暂缓（待下次离座按新策略生效）")
    }

    /// 评估当前 Mac 是否满足活跃防误锁条件。命中时返回离散的可读原因，否则返回 nil。
    private func evaluateActivityGuard() -> String? {
        let s = settings
        guard s.guardActive, (s.guardInput || s.guardVideo) else { return nil }
        let status = activityDetector.currentActivity()
        let inputHit = s.guardInput && (status.idleSeconds.map { $0 < TimeInterval(s.idleTimeout) } ?? false)
        let videoApp = s.guardVideo ? status.videoApp : nil
        let videoHit = videoApp != nil
        switch (inputHit, videoHit) {
        case (true, true):
            if let app = videoApp, !app.isEmpty { return "键鼠活跃 · 正在播放视频（\(app)）" }
            return "键鼠活跃 · 正在播放视频"
        case (true, false):
            return "检测到键鼠操作活跃"
        case (false, true):
            if let app = videoApp, !app.isEmpty { return "正在播放视频（\(app)）" }
            return "正在播放视频"
        case (false, false):
            return nil
        }
    }

    private func executeAway(kind: DeviceKind, prefix: String) {
        guard let controller else { return }
        phase = .away
        deferReason = nil
        let lock = settings.autoLock
        controller.log(source(kind), "\(prefix) → 下发指令：断开物理屏" + (lock ? " + 锁屏" : ""))
        controller.performAwayAction(source: source(kind), lock: lock)
        controller.toast("\(name(kind)) 离座联动：已断开物理屏" + (lock ? "并锁屏" : ""))
    }

    private func completeReturn(by kind: DeviceKind) {
        guard let controller else { return }
        phase = .near
        returnStreak = 0
        deferReason = nil
        lostDuringAway.removeAll()
        controller.log(source(kind), "\(name(kind)) RSSI 连续满足靠近阈值 → 下发指令：恢复物理屏信号")
        guard settings.automation else {
            controller.log(.ble, "近场自动化已暂停，仅更新状态，不恢复显示")
            return
        }
        let wasAppLocked = controller.lockState == .app
        let wasSystemLocked = controller.lockState == .system
        controller.performReturnAction(source: source(kind))
        if wasAppLocked {
            // performReturnAction 已解除应用锁并提示
        } else if wasSystemLocked {
            controller.toast("\(name(kind)) 回座联动：物理屏已恢复，系统锁屏界面已点亮")
        } else {
            controller.toast("\(name(kind)) 回座联动：物理屏已恢复")
        }
    }
}
