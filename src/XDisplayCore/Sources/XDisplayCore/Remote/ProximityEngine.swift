import Foundation
import Observation
import XDisplayProtocol

public enum ProximityPhase: String, Sendable {
    /// 在座
    case near
    /// 传感设备断开，处于防抖窗口
    case leaving
    /// 已判定离座并执行了联动
    case away
    /// 传感设备重新出现，正在校验 RSSI
    case returning
}

/// 近场离座 / 回座状态机。输入是设备上报的 RSSI（`report`）与链路丢失事件（`linkLost`）。
///
/// 规则（沿用原型）：
/// - 离开：传感设备失联 → 进入防抖窗口（默认 5 秒）→ 期间重连则取消 → 到期执行离座联动。
/// - 触发优先级：手表优先时，手表仍在座则忽略手机断连（反之亦然）；关闭「手表独立近场」则忽略手表。
/// - 回座：失联的设备重新上报，且 RSSI 连续 3 次高于阈值 → 执行回座联动。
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

    /// 连续多少次上报才算稳定靠近。
    public static let returnSamples = 3
    /// 超过多少秒没有上报视为失联。
    public static let heartbeatTimeout = 5

    @ObservationIgnored private weak var controller: XDisplayController?
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private var ticker: Cancellable?
    @ObservationIgnored private var silence: [DeviceKind: Int] = [.watch: 0, .phone: 0]
    @ObservationIgnored private var returnStreak = 0
    /// 本次离座期间失联过的设备，只有它们重新靠近才算回座。
    @ObservationIgnored private var lostDuringAway: Set<DeviceKind> = []

    public init(controller: XDisplayController, scheduler: Scheduler = TimerScheduler()) {
        self.controller = controller
        self.scheduler = scheduler
    }

    public func start() {
        ticker?.cancel()
        ticker = scheduler.every(1) { [weak self] in self?.tick() }
    }

    public func stop() {
        ticker?.cancel()
        ticker = nil
    }

    private var settings: ProximitySettings { controller?.proximity ?? ProximitySettings() }

    private func source(_ k: DeviceKind) -> EventSource { k == .watch ? .watch : .phone }
    private func name(_ k: DeviceKind) -> String { k == .watch ? "Apple Watch" : "手机" }

    // MARK: - 输入

    /// 设备上报一次 RSSI（约每秒一次）。
    public func report(sensor kind: DeviceKind, rssi: Int) {
        guard let controller else { return }
        silence[kind] = 0
        let wasConnected = sensors[kind]?.connected ?? false
        sensors[kind] = Sensor(connected: true, rssi: rssi)

        if !wasConnected {
            controller.log(.ble, "\(name(kind)) 蓝牙已连接（RSSI \(rssi) dBm）")
            if phase == .leaving, activeSensor == kind {
                phase = .near
                countdown = 0
                lostDuringAway.removeAll()
                controller.log(.ble, "防抖窗口内 \(name(kind)) 重连 → 取消熄屏指令（防抖生效）")
                return
            }
            if phase == .away, lostDuringAway.contains(kind) {
                phase = .returning
                returnStreak = 0
                controller.log(.ble, "\(name(kind)) 重连，开始 RSSI 采样（需连续 \(Self.returnSamples) 次高于 \(settings.threshold) dBm）")
            }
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

        if phase == .leaving || phase == .away || phase == .returning {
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
        if s.priority == .watch, kind == .phone, sensors[.watch]?.connected == true, s.watchProximity {
            controller.log(.ble, "当前触发优先级为「手表优先」，Apple Watch 仍在工位，忽略手机断连")
            return
        }
        if s.priority == .phone, kind == .watch, sensors[.phone]?.connected == true {
            controller.log(.ble, "当前触发优先级为「手机优先」，手机仍在工位，忽略手表断连")
            return
        }

        activeSensor = kind
        lostDuringAway = [kind]
        returnStreak = 0
        guard s.automation else {
            phase = .away
            controller.log(.ble, "近场自动化已暂停，不触发联动")
            return
        }
        phase = .leaving
        countdown = s.debounce
        controller.log(.ble, "[\(name(kind))] 进入防抖窗口：\(s.debounce)s 内未重连则下发熄屏指令")
    }

    // MARK: - 时钟

    func tick() {
        for kind in [DeviceKind.watch, .phone] where sensors[kind]?.connected == true {
            silence[kind, default: 0] += 1
            if silence[kind, default: 0] > Self.heartbeatTimeout { linkLost(sensor: kind) }
        }
        guard phase == .leaving, let controller, let kind = activeSensor else { return }
        countdown -= 1
        guard countdown <= 0 else { return }
        countdown = 0
        phase = .away
        let lock = settings.autoLock
        controller.log(source(kind), "防抖完成 → 下发指令：断开物理屏" + (lock ? " + 锁屏" : ""))
        controller.performAwayAction(source: source(kind), lock: lock)
        controller.toast("\(name(kind)) 离座联动：已断开物理屏" + (lock ? "并锁屏" : ""))
    }

    private func completeReturn(by kind: DeviceKind) {
        guard let controller else { return }
        phase = .near
        returnStreak = 0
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
