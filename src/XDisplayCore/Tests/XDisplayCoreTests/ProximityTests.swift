import XCTest
import XDisplayProtocol
@testable import XDisplayCore

@MainActor
final class ProximityTests: XCTestCase {
    private func harness(prox tweak: ((inout ProximitySettings) -> Void)? = nil,
                         settings: ((inout AppSettings) -> Void)? = nil) -> RemoteHarness {
        let h = RemoteHarness(settings: settings)
        if let tweak { h.controller.updateProximity(tweak) }
        return h
    }

    private func connect(_ h: RemoteHarness, watch: Bool = true, phone: Bool = true) {
        if watch { h.engine.report(sensor: .watch, rssi: -46) }
        if phone { h.engine.report(sensor: .phone, rssi: -54) }
    }

    /// 推进时间，同时让仍在座的设备持续上报（模拟约 1Hz 的真实心跳）。
    private func run(_ h: RemoteHarness, seconds: Int, alive: [DeviceKind]) {
        for _ in 0..<seconds {
            h.clock.advance(1)
            for k in alive { h.engine.report(sensor: k, rssi: -50) }
        }
    }

    func testLeaveAfterDebounceDisconnectsAndLocks() {
        let h = harness()
        connect(h)
        h.engine.linkLost(sensor: .watch)
        XCTAssertEqual(h.engine.phase, .leaving)
        XCTAssertEqual(h.engine.countdown, 5)
        h.clock.advance(4)
        XCTAssertEqual(h.controller.externalOnlineCount, 2, "防抖未结束不应断屏")
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testAutoLockOffOnlyDisconnects() {
        let h = harness(prox: { $0.autoLock = false })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testReconnectWithinDebounceCancels() {
        let h = harness()
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(3)
        h.engine.report(sensor: .watch, rssi: -50)
        XCTAssertEqual(h.engine.phase, .near)
        run(h, seconds: 10, alive: [.watch, .phone])
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testWatchPriorityIgnoresPhoneLossWhileWatchPresent() {
        let h = harness(prox: { $0.priority = .watch })
        connect(h)
        h.engine.linkLost(sensor: .phone)
        XCTAssertEqual(h.engine.phase, .near)
        run(h, seconds: 20, alive: [.watch])
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testPhonePriorityIgnoresWatchLossWhilePhonePresent() {
        let h = harness(prox: { $0.priority = .phone })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        XCTAssertEqual(h.engine.phase, .near)
    }

    func testPhoneLossTriggersWhenWatchAlreadyGone() {
        let h = harness(prox: { $0.priority = .watch })
        connect(h, watch: false, phone: true)
        h.engine.linkLost(sensor: .phone)
        XCTAssertEqual(h.engine.phase, .leaving)
    }

    func testWatchProximityDisabledIgnoresWatch() {
        let h = harness(prox: { $0.watchProximity = false })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        XCTAssertEqual(h.engine.phase, .near)
    }

    func testAutomationOffDoesNothingOnLeaveOrReturn() {
        let h = harness(prox: { $0.automation = false })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        XCTAssertEqual(h.engine.phase, .away)
        h.clock.advance(30)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        // 用户手动断屏后回座，不应被自动恢复
        h.controller.setAllExternal(false, source: .scene)
        for _ in 0..<3 { h.engine.report(sensor: .watch, rssi: -40) }
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
    }

    func testReturnNeedsThreeConsecutiveStrongSamplesAndRestores() {
        let h = harness(prox: { $0.threshold = -60 })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.controller.lockState, .app)

        h.engine.report(sensor: .watch, rssi: -80)
        XCTAssertEqual(h.engine.phase, .returning)
        h.engine.report(sensor: .watch, rssi: -55)
        h.engine.report(sensor: .watch, rssi: -50)
        h.engine.report(sensor: .watch, rssi: -75)   // 中断连续性
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        h.engine.report(sensor: .watch, rssi: -50)
        h.engine.report(sensor: .watch, rssi: -50)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        h.engine.report(sensor: .watch, rssi: -50)
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.lockState, .none, "应用锁免密撤除")
    }

    func testReturnDoesNotUnlockSystemLock() {
        let h = harness(settings: { $0.lockMode = .system })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.controller.lockState, .system)
        for _ in 0..<4 { h.engine.report(sensor: .watch, rssi: -40) }
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.lockState, .system)
    }

    func testStayingDeviceDoesNotTriggerReturnInAnyMode() {
        let h = harness(prox: { $0.priority = .any })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .away)
        // 手机一直在桌上持续上报强信号：不能被当作回座
        for _ in 0..<10 { h.engine.report(sensor: .phone, rssi: -40) }
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
    }

    func testAnySensorLostDuringAwayCanBringYouBack() {
        let h = harness(prox: { $0.priority = .any })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.engine.linkLost(sensor: .phone)   // 同时离开
        h.clock.advance(5)
        for _ in 0..<3 { h.engine.report(sensor: .phone, rssi: -45) }
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testHeartbeatTimeoutCountsAsLinkLoss() {
        let h = harness()
        connect(h, watch: true, phone: false)
        h.clock.advance(ProximityEngine.heartbeatTimeout)
        XCTAssertEqual(h.engine.sensors[.watch]?.connected, true)
        h.clock.advance(1)
        XCTAssertEqual(h.engine.sensors[.watch]?.connected, false)
        XCTAssertEqual(h.engine.phase, .leaving)
    }

    func testRegularReportsKeepSensorAlive() {
        let h = harness()
        connect(h, watch: true, phone: false)
        for _ in 0..<30 {
            h.clock.advance(1)
            h.engine.report(sensor: .watch, rssi: -50)
        }
        XCTAssertEqual(h.engine.phase, .near)
    }

    func testSecondLeaveEventDuringAwayIsIgnored() {
        let h = harness(prox: { $0.priority = .any })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        let calls = h.base.display.calls.count
        h.engine.linkLost(sensor: .phone)
        h.clock.advance(10)
        XCTAssertEqual(h.base.display.calls.count, calls)
    }
}

