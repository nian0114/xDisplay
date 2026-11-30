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

    // MARK: - 电脑活跃防误锁（v1.5）

    func testActivityGuardDefaultsAreEnabled() {
        let s = ProximitySettings()
        XCTAssertTrue(s.guardActive)
        XCTAssertTrue(s.guardInput)
        XCTAssertTrue(s.guardVideo)
        XCTAssertEqual(s.idleTimeout, 30)
    }

    func testInputActivityDefersAwayUntilIdleTimeout() {
        let h = harness(prox: { $0.idleTimeout = 30 })
        h.activity.status = ActivityStatus(idleSeconds: 2, videoApp: nil)
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)

        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.engine.deferReason, "近期有键鼠操作")
        XCTAssertEqual(h.engine.deferIdleSeconds, 2)
        XCTAssertEqual(h.engine.deferDetailText, "距上次键鼠操作 2s（再静置 28s 后自动锁屏）")
        XCTAssertEqual(h.controller.externalOnlineCount, 2, "键鼠活跃时不应断开物理屏")
        XCTAssertEqual(h.controller.lockState, .none, "键鼠活跃时不应锁屏")

        // 持续操作期间一直暂缓
        h.activity.status = ActivityStatus(idleSeconds: 29, videoApp: nil)
        h.clock.advance(10)
        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.engine.deferIdleSeconds, 29)
        XCTAssertEqual(h.engine.deferDetailText, "距上次键鼠操作 29s（再静置 1s 后自动锁屏）")
        XCTAssertEqual(h.controller.lockState, .none)

        // 空闲达到判定时长后自动补发离座联动
        h.activity.status = ActivityStatus(idleSeconds: 30, videoApp: nil)
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertNil(h.engine.deferReason)
        XCTAssertNil(h.engine.deferIdleSeconds)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testVideoPlaybackDefersAwayUntilStopped() {
        let h = harness()
        h.activity.status = ActivityStatus(idleSeconds: 600, videoApp: "Google Chrome")
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)

        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.engine.deferReason, "正在播放视频（Google Chrome）")
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.lockState, .none)

        // 持续看视频，即使 10 分钟未动键鼠也不锁屏
        h.clock.advance(60)
        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.controller.lockState, .none)

        // 停止播放视频且键鼠已空闲 → 立即补发离座断屏与锁屏
        h.activity.status = ActivityStatus(idleSeconds: 660, videoApp: nil)
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertNil(h.engine.deferReason)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testBothInputAndVideoShowCombinedReasonAndTrackTransitions() {
        let h = harness()
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: "IINA")
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)

        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.engine.deferReason, "键鼠活跃 · 正在播放视频（IINA）")

        // 关掉视频但仍在操作键鼠 → 原因更新为键鼠活跃，继续暂缓
        h.activity.status = ActivityStatus(idleSeconds: 5, videoApp: nil)
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.engine.deferReason, "近期有键鼠操作")

        // 键鼠也空闲后 → 执行离座
        h.activity.status = ActivityStatus(idleSeconds: 35, videoApp: nil)
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testReconnectDuringDeferredCancelsWithoutLocking() {
        let h = harness()
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: "Safari")
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .deferred)

        h.engine.report(sensor: .watch, rssi: -55)
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertNil(h.engine.deferReason)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.lockState, .none)

        // 重连后即使电脑变空闲也不应锁屏
        h.activity.status = .idle
        run(h, seconds: 10, alive: [.watch, .phone])
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testGuardActiveOffLocksImmediatelyEvenWhenActive() {
        let h = harness(prox: { $0.guardActive = false })
        h.activity.status = ActivityStatus(idleSeconds: 0, videoApp: "IINA")
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)

        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testGuardSubTogglesActIndependently() {
        // 仅开启视频检测（关闭键鼠检测）
        let h1 = harness(prox: { $0.guardInput = false; $0.guardVideo = true })
        h1.activity.status = ActivityStatus(idleSeconds: 0, videoApp: nil)
        connect(h1)
        h1.engine.linkLost(sensor: .watch)
        h1.clock.advance(5)
        XCTAssertEqual(h1.engine.phase, .away, "关闭键鼠检测时，仅键鼠活跃不应暂缓")

        // 仅开启键鼠检测（关闭视频检测）
        let h2 = harness(prox: { $0.guardInput = true; $0.guardVideo = false })
        h2.activity.status = ActivityStatus(idleSeconds: 600, videoApp: "IINA")
        connect(h2)
        h2.engine.linkLost(sensor: .watch)
        h2.clock.advance(5)
        XCTAssertEqual(h2.engine.phase, .away, "关闭视频检测时，仅播放视频不应暂缓")
    }

    func testDisablingGuardDuringDeferredSafelyReturnsToNear() {
        let h = harness()
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: nil)
        connect(h, watch: true, phone: false)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .deferred)

        // 用户正在操作电脑并主动关闭防误锁 → 安全取消本次暂缓，不应立刻锁屏
        h.controller.updateProximity { $0.guardActive = false }
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertNil(h.engine.deferReason)
        XCTAssertEqual(h.controller.lockState, .none)
        h.clock.advance(10)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testSecondSensorLostDuringDeferredCanTriggerReturnAfterAway() {
        let h = harness(prox: { $0.priority = .any })
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: nil)
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .deferred)

        h.engine.linkLost(sensor: .phone)
        XCTAssertEqual(h.engine.phase, .deferred, "第二个设备断连不应覆盖暂缓状态")

        h.activity.status = .idle
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)

        // 手机先回来也能触发回座恢复
        for _ in 0..<3 { h.engine.report(sensor: .phone, rssi: -45) }
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testLegacyProximitySettingsDecodesWithGuardDefaultsEnabled() throws {
        let legacyJSON = """
        {"automation":true,"autoLock":true,"watchProximity":true,"priority":"watch","threshold":-60,"debounce":5}
        """
        let decoded = try JSONDecoder().decode(ProximitySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.guardActive)
        XCTAssertTrue(decoded.guardInput)
        XCTAssertTrue(decoded.guardVideo)
        XCTAssertEqual(decoded.idleTimeout, 30)
    }

    // MARK: - RSSI 弱信号离开判定（滞回防抖）

    func testWeakRssiTriggersLeaveDebounceAndLocks() {
        let h = harness(prox: { $0.threshold = -70; $0.debounce = 5 })
        h.engine.report(sensor: .phone, rssi: -55)
        XCTAssertEqual(h.engine.phase, .near)

        // 手机蓝牙仍连着，但信号跌至 -91 dBm（< 离开阈值 -80 dBm）
        h.engine.report(sensor: .phone, rssi: -91)
        XCTAssertEqual(h.engine.phase, .leaving)
        XCTAssertEqual(h.engine.countdown, 5)

        // 持续弱信号上报 5 秒 → 防抖结束，断屏锁屏
        for _ in 0..<5 {
            h.engine.report(sensor: .phone, rssi: -91)
            h.clock.advance(1)
        }
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testHysteresisDeadbandDoesNotTriggerLeave() {
        let h = harness(prox: { $0.threshold = -70 })
        h.engine.report(sensor: .phone, rssi: -55)
        // -75 / -80 处于滞回死区 [-80, -70]，不应误触发离开
        h.engine.report(sensor: .phone, rssi: -75)
        h.engine.report(sensor: .phone, rssi: -80)
        XCTAssertEqual(h.engine.phase, .near)
    }

    func testWeakRssiLeaveCancelsOnlyWhenAboveReturnThreshold() {
        let h = harness(prox: { $0.threshold = -70; $0.debounce = 5 })
        h.engine.report(sensor: .phone, rssi: -55)
        h.engine.report(sensor: .phone, rssi: -91)
        XCTAssertEqual(h.engine.phase, .leaving)

        // 仅回到死区（-76）不应取消防抖，避免边缘抖动反复重置
        h.engine.report(sensor: .phone, rssi: -76)
        XCTAssertEqual(h.engine.phase, .leaving)

        // 真正回到靠近阈值以上（-65 > -70）→ 取消离座
        h.engine.report(sensor: .phone, rssi: -65)
        XCTAssertEqual(h.engine.phase, .near)
    }

    func testWeakRssiAwayUnlocksWhenSignalRecovers() {
        let h = harness(prox: { $0.threshold = -70; $0.debounce = 5 })
        h.engine.report(sensor: .phone, rssi: -55)
        h.engine.report(sensor: .phone, rssi: -91)
        for _ in 0..<5 {
            h.engine.report(sensor: .phone, rssi: -91)
            h.clock.advance(1)
        }
        XCTAssertEqual(h.engine.phase, .away)
        XCTAssertEqual(h.controller.lockState, .app)

        // 持续弱信号不触发回座
        h.engine.report(sensor: .phone, rssi: -88)
        XCTAssertEqual(h.engine.phase, .away)

        // 走近工位：连续 3 次高于 -70 dBm → 恢复屏幕并免密解除应用锁
        h.engine.report(sensor: .phone, rssi: -65)
        XCTAssertEqual(h.engine.phase, .returning)
        h.engine.report(sensor: .phone, rssi: -62)
        XCTAssertEqual(h.controller.lockState, .app)
        h.engine.report(sensor: .phone, rssi: -58)
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testWeakRssiLeaveRespectsActivityGuardAndRecoversOnReturn() {
        let h = harness(prox: { $0.threshold = -70; $0.debounce = 5 })
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: nil)
        h.engine.report(sensor: .phone, rssi: -55)
        h.engine.report(sensor: .phone, rssi: -91)
        for _ in 0..<5 {
            h.engine.report(sensor: .phone, rssi: -91)
            h.clock.advance(1)
        }
        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.controller.lockState, .none)

        // 手机走回近场 → 立即解除暂缓回到在座
        h.engine.report(sensor: .phone, rssi: -60)
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertNil(h.engine.deferReason)
    }

    func testWatchPriorityIgnoresWeakPhoneWhileWatchPresent() {
        let h = harness(prox: { $0.priority = .watch; $0.threshold = -70 })
        h.engine.report(sensor: .watch, rssi: -50)
        h.engine.report(sensor: .phone, rssi: -55)
        h.engine.report(sensor: .phone, rssi: -91)
        XCTAssertEqual(h.engine.phase, .near, "手表仍在近场时应忽略手机信号变弱")
    }

    // MARK: - 自定义离座 / 回座场景绑定（v1.6）

    func testAwayAndReturnCanRunBoundScenes() async throws {
        let h = harness(prox: {
            $0.awayAction = ProximitySettings.sceneAction("away")
            $0.returnAction = ProximitySettings.sceneAction("back")
            $0.autoLock = false // 离座是否锁屏应由所选场景决定，不受默认开关影响
        })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .away)
        for _ in 0..<30 where h.controller.sceneRun != nil || h.controller.lockState == .none {
            try await Task.sleep(for: .milliseconds(10))
        }
        // 「AI 离座挂机」场景：防休眠 + 挂虚拟屏 + 断外接屏 + 锁屏
        XCTAssertTrue(h.controller.awake.on)
        XCTAssertEqual(h.controller.enabledVirtualCount, 1)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)

        // 回座执行「办公恢复模式」场景：解应用锁 + 恢复外接屏 + 停用挂机虚拟屏
        for _ in 0..<3 { h.engine.report(sensor: .watch, rssi: -45) }
        XCTAssertEqual(h.engine.phase, .near)
        for _ in 0..<30 where h.controller.sceneRun != nil || h.controller.enabledVirtualCount > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(h.controller.lockState, .none)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.controller.enabledVirtualCount, 0)
    }

    func testReturnActionNoneOnlyUpdatesPhase() {
        let h = harness(prox: { $0.returnAction = ProximitySettings.noneAction })
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)

        for _ in 0..<3 { h.engine.report(sensor: .watch, rssi: -45) }
        XCTAssertEqual(h.engine.phase, .near)
        XCTAssertEqual(h.controller.externalOnlineCount, 0, "回座动作设为不执行时不应亮屏")
        XCTAssertEqual(h.controller.lockState, .app, "回座动作设为不执行时不应解锁")
    }

    func testDeletingBoundSceneFallsBackToDefaultAction() {
        let h = harness()
        let custom = h.controller.createCustomScene(name: "仅锁屏", icon: .shield, actions: [.init(.lockApp)], shortcut: nil)!
        h.controller.updateProximity {
            $0.awayAction = ProximitySettings.sceneAction(custom.id)
            $0.returnAction = ProximitySettings.sceneAction(custom.id)
        }
        XCTAssertEqual(h.controller.proximity.awayAction, "scene:\(custom.id)")

        h.controller.deleteScene(id: custom.id)
        XCTAssertEqual(h.controller.proximity.awayAction, ProximitySettings.defaultAction)
        XCTAssertEqual(h.controller.proximity.returnAction, ProximitySettings.defaultAction)
    }

    func testActivityGuardStillProtectsBoundAwayScene() async throws {
        let h = harness(prox: { $0.awayAction = ProximitySettings.sceneAction("away") })
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: nil)
        connect(h)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        XCTAssertEqual(h.engine.phase, .deferred)
        XCTAssertEqual(h.controller.enabledVirtualCount, 0, "活跃暂缓期间不应触发离座场景")

        h.activity.status = .idle
        h.clock.advance(1)
        XCTAssertEqual(h.engine.phase, .away)
        for _ in 0..<30 where h.controller.sceneRun != nil || h.controller.enabledVirtualCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(h.controller.enabledVirtualCount, 1, "恢复空闲后应补发绑定的离座场景")
    }
}

