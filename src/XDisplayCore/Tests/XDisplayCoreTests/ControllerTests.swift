import XCTest
@testable import XDisplayCore

@MainActor
final class DisplayTests: XCTestCase {
    func testStartEnumeratesDisplays() {
        let h = Harness()
        XCTAssertEqual(h.controller.displays.map(\.id), ["builtin", "dell", "lg"])
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testDisconnectOneExternalKeepsItListedAsOffline() {
        let h = Harness(settings: { $0.autoLock = false })
        h.controller.setDisplay(id: "dell", on: false)
        XCTAssertEqual(h.controller.externalOnlineCount, 1)
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
        // 系统枚举不再返回它，但刷新后仍保留（因为是我们主动断开的）
        h.controller.refreshDisplays()
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
        XCTAssertFalse(h.power.held, "还有一台外接屏在线，不应自动防休眠")
    }

    func testPhysicallyUnpluggedDisplayIsRemoved() {
        let h = Harness()
        h.display.active.removeAll { $0.id == "lg" }
        h.controller.refreshDisplays()
        XCTAssertEqual(h.controller.displays.map(\.id), ["builtin", "dell"])
    }

    func testReenabledBySystemClearsOfflineMark() {
        let h = Harness(settings: { $0.autoLock = false })
        h.controller.setDisplay(id: "dell", on: false)
        h.display.active.append(.dell)
        h.controller.refreshDisplays()
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, true)
    }

    func testBuiltinCannotBeToggled() {
        let h = Harness()
        h.controller.setDisplay(id: "builtin", on: false)
        XCTAssertTrue(h.display.calls.isEmpty)
        XCTAssertEqual(h.controller.toasts.last?.kind, .warn)
    }

    func testAllExternalOffAutoAwakesAndAutoLocksOnManual() {
        let h = Harness()
        h.controller.setAllExternal(false, source: .mac)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertTrue(h.power.held, "断屏自动防休眠")
        XCTAssertEqual(h.controller.awake.auto, true)
        XCTAssertEqual(h.controller.lockState, .app, "手动断屏自动锁屏（默认应用锁）")
        XCTAssertTrue(h.presenter.visible)
    }

    func testAutoLockNotTriggeredBySceneSource() {
        let h = Harness()
        h.controller.setAllExternal(false, source: .scene)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testAutoAwakeDisabledOnlyWarns() {
        let h = Harness(settings: { $0.autoAwake = false; $0.autoLock = false })
        h.controller.setAllExternal(false)
        XCTAssertFalse(h.power.held)
        XCTAssertEqual(h.controller.toasts.last?.kind, .warn)
    }

    func testRefusesToLeaveNoDisplay() {
        // Mac mini：没有内置屏，也没有虚拟屏
        let h = Harness(displays: [.dell, .lg])
        h.controller.setAllExternal(false)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertTrue(h.display.calls.isEmpty)
        h.controller.setDisplay(id: "dell", on: false)
        h.controller.setDisplay(id: "lg", on: false)
        XCTAssertEqual(h.controller.externalOnlineCount, 1, "最后一块屏不能被断开")
    }

    func testVirtualDisplayAllowsDisconnectingAllPhysical() {
        let h = Harness(displays: [.dell])
        XCTAssertTrue(h.controller.addVirtual(AwayVirtualDisplay.makeConfig()))
        h.controller.setAllExternal(false, source: .scene)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
    }

    func testBackendFailureLeavesStateUnchanged() {
        let h = Harness()
        h.display.failOn = ["dell"]
        h.controller.setDisplay(id: "dell", on: false)
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, true)
        XCTAssertEqual(h.controller.toasts.last?.kind, .error)
    }

    func testRestoreReleasesAutoAwakeAfterDelay() {
        let h = Harness(settings: { $0.autoLock = false; $0.releaseDelay = 5 })
        h.controller.setAllExternal(false)
        XCTAssertTrue(h.power.held)
        h.controller.setAllExternal(true)
        h.clock.advance(4)
        XCTAssertTrue(h.power.held)
        h.clock.advance(1)
        XCTAssertFalse(h.power.held)
        XCTAssertFalse(h.controller.awake.on)
    }

    func testManualAwakeIsNotAutoReleased() {
        let h = Harness(settings: { $0.autoLock = false; $0.releaseDelay = 5 })
        h.controller.setAwake(true, mode: .forever, source: .mac)
        h.controller.setAllExternal(false)
        h.controller.setAllExternal(true)
        h.clock.advance(30)
        XCTAssertTrue(h.power.held)
    }

    func testRedisconnectCancelsPendingRelease() {
        let h = Harness(settings: { $0.autoLock = false; $0.releaseDelay = 5 })
        h.controller.setAllExternal(false)
        h.controller.setAllExternal(true)
        h.clock.advance(3)
        h.controller.setAllExternal(false)
        h.clock.advance(10)
        XCTAssertTrue(h.power.held)
    }
}

@MainActor
final class AwakeTests: XCTestCase {
    func testTimedAwakeCountsDownAndExpires() {
        let h = Harness()
        h.controller.setAwake(true, mode: .twoHours)
        XCTAssertEqual(h.controller.awake.remain, 7200)
        h.clock.advance(10)
        XCTAssertEqual(h.controller.awake.remain, 7190)
        h.clock.advance(7190)
        XCTAssertFalse(h.controller.awake.on)
        XCTAssertFalse(h.power.held)
        XCTAssertNil(h.controller.awake.remain)
    }

    func testForeverHasNoCountdown() {
        let h = Harness()
        h.controller.setAwake(true, mode: .forever)
        XCTAssertNil(h.controller.awake.remain)
    }

    func testChangingModeWhileOnRestartsCountdown() {
        let h = Harness()
        h.controller.setAwake(true, mode: .forever)
        h.controller.setAwakeMode(.fourHours)
        XCTAssertEqual(h.controller.awake.remain, 14400)
    }
}

@MainActor
final class LockTests: XCTestCase {
    func testAppLockShowsOverlayAndEscalates() {
        let h = Harness(settings: { $0.appLockEscalate = 10 })
        h.controller.lock()
        XCTAssertEqual(h.controller.lockState, .app)
        XCTAssertTrue(h.presenter.visible)
        XCTAssertEqual(h.controller.appLockRemain, 10)
        h.clock.advance(9)
        XCTAssertEqual(h.controller.lockState, .app)
        h.clock.advance(1)
        XCTAssertEqual(h.controller.lockState, .system)
        XCTAssertEqual(h.lock.lockCount, 1)
        XCTAssertFalse(h.presenter.visible)
        XCTAssertNil(h.controller.appLockRemain)
    }

    func testNoEscalationWhenDisabled() {
        let h = Harness(settings: { $0.appLockEscalate = 0 })
        h.controller.lock()
        XCTAssertNil(h.controller.appLockRemain)
        h.clock.advance(5000)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testUnlockAppLock() {
        let h = Harness()
        h.controller.lock()
        h.controller.unlockAppLock(source: .ble)
        XCTAssertEqual(h.controller.lockState, .none)
        XCTAssertFalse(h.presenter.visible)
        h.clock.advance(5000)
        XCTAssertEqual(h.lock.lockCount, 0, "解除后不应再升级")
    }

    func testSystemLockFailureKeepsAppLock() {
        let h = Harness()
        h.controller.lock()
        h.lock.fail = true
        h.controller.escalateToSystemLock()
        XCTAssertEqual(h.controller.lockState, .app)
        XCTAssertEqual(h.controller.toasts.last?.kind, .error)
    }

    func testSystemLockCannotDowngradeToAppLock() {
        let h = Harness(settings: { $0.lockMode = .system })
        h.controller.lock()
        XCTAssertEqual(h.controller.lockState, .system)
        h.controller.lock(override: .app)
        XCTAssertEqual(h.controller.lockState, .system)
        XCTAssertFalse(h.presenter.visible)
    }

    func testSystemLockNotificationsSyncState() {
        let h = Harness()
        h.controller.systemLockChanged(locked: true)
        XCTAssertEqual(h.controller.lockState, .system)
        h.controller.systemLockChanged(locked: false)
        XCTAssertEqual(h.controller.lockState, .none)
    }

    func testExternalSystemLockWhileAppLockedSupersedesOverlay() {
        let h = Harness()
        h.controller.lock()
        h.controller.systemLockChanged(locked: true)
        XCTAssertEqual(h.controller.lockState, .system)
        XCTAssertFalse(h.presenter.visible)
        h.clock.advance(5000)
        XCTAssertEqual(h.lock.lockCount, 0)
    }
}

@MainActor
final class VirtualDisplayTests: XCTestCase {
    func testAddToggleRemove() {
        let h = Harness()
        let cfg = VirtualDisplayConfig(name: "测试", width: 1920, height: 1080)
        XCTAssertTrue(h.controller.addVirtual(cfg))
        XCTAssertEqual(h.virtual.mounted, [cfg.id])
        h.controller.toggleVirtual(id: cfg.id)
        XCTAssertTrue(h.virtual.mounted.isEmpty)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, false)
        h.controller.toggleVirtual(id: cfg.id)
        XCTAssertEqual(h.virtual.mounted, [cfg.id])
        h.controller.removeVirtual(id: cfg.id)
        XCTAssertTrue(h.virtual.mounted.isEmpty)
        XCTAssertTrue(h.controller.virtuals.isEmpty)
    }

    func testMountFailureDoesNotAddConfig() {
        let h = Harness()
        h.virtual.failMount = true
        XCTAssertFalse(h.controller.addVirtual(VirtualDisplayConfig(name: "x", width: 1, height: 1)))
        XCTAssertTrue(h.controller.virtuals.isEmpty)
    }

    func testCannotDisableLastOutput() {
        let h = Harness(displays: [.dell])
        let cfg = VirtualDisplayConfig(name: "v", width: 1920, height: 1080)
        h.controller.addVirtual(cfg)
        h.controller.setAllExternal(false, source: .scene)   // 现在只剩虚拟屏
        h.controller.toggleVirtual(id: cfg.id)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)
    }
}

@MainActor
final class SceneTests: XCTestCase {
    func testAwayScenePipeline() async {
        let h = Harness()
        await h.controller.runScene(id: SceneDefinition.awayID)
        let c = h.controller
        XCTAssertTrue(c.awake.on)
        XCTAssertEqual(c.virtuals.first?.name, AwayVirtualDisplay.name)
        XCTAssertEqual(c.virtuals.first?.enabled, true)
        XCTAssertEqual(c.externalOnlineCount, 0)
        XCTAssertEqual(c.lockState, .app)
        XCTAssertNil(c.sceneRun)
    }

    func testAwaySceneRespectsLockOverride() async {
        let h = Harness()
        h.controller.setLockOverride(sceneID: SceneDefinition.awayID, .system)
        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.lockState, .system)
        XCTAssertEqual(h.lock.lockCount, 1)
    }

    func testBackSceneRestoresEverything() async {
        let h = Harness(settings: { $0.releaseDelay = 5 })
        await h.controller.runScene(id: SceneDefinition.awayID)
        await h.controller.runScene(id: SceneDefinition.backID)
        let c = h.controller
        XCTAssertEqual(c.lockState, .none)
        XCTAssertEqual(c.externalOnlineCount, 2)
        XCTAssertEqual(c.virtuals.first?.enabled, false)
        XCTAssertTrue(c.awake.on, "延迟释放：尚未到时间")
        h.clock.advance(5)
        XCTAssertFalse(c.awake.on)
    }

    func testBackSceneDefersCleanupWhenRestoreFailsAndRecoversOnUnlock() async {
        // 模拟合盖模式（无内建屏）：离座系统锁屏后，回座时物理屏因 DarkWake/锁屏恢复失败
        let h = Harness(displays: [.dell, .lg], settings: { $0.lockMode = .system; $0.releaseDelay = 5 })
        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)
        XCTAssertEqual(h.controller.lockState, .system)

        h.display.failOn = ["dell", "lg"]
        await h.controller.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertTrue(h.controller.hasPendingRestore)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true, "物理屏未恢复时不应卸载挂机虚拟屏")
        h.clock.advance(30)
        XCTAssertTrue(h.controller.awake.on, "物理屏未恢复时不应提前释放防休眠")

        // 系统解锁后自动补恢复，随后卸载挂机虚拟屏并按策略延迟释放防休眠
        h.display.failOn = []
        h.controller.systemLockChanged(locked: false)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertFalse(h.controller.hasPendingRestore)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, false, "物理屏恢复完成后自动卸载挂机虚拟屏")
        XCTAssertTrue(h.controller.awake.on, "进入延迟释放阶段")
        h.clock.advance(5)
        XCTAssertFalse(h.controller.awake.on)
    }

    func testPendingRestoreFollowsUpAcrossMultipleWakeDelays() {
        let h = Harness(settings: { $0.autoLock = false })
        h.controller.setDisplay(id: "dell", on: false)
        h.display.failOn = ["dell"]
        h.controller.setDisplay(id: "dell", on: true)
        XCTAssertTrue(h.controller.hasPendingRestore)

        // 唤醒瞬间及 +1s 时 WindowServer 仍在重配，+3s（第二档退避）后成功补恢复
        h.controller.retryPendingRestores(reason: "屏幕唤醒")
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
        h.clock.advance(1)
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
        h.display.failOn = []
        h.clock.advance(2)
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, true)
        XCTAssertFalse(h.controller.hasPendingRestore)
    }

    func testAwaySceneReusesExistingAwayVirtualDisplay() async {
        let h = Harness()
        await h.controller.runScene(id: SceneDefinition.awayID)
        await h.controller.runScene(id: SceneDefinition.backID)
        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.virtuals.count, 1)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)
    }

    func testAwaySceneReusesAlreadyMountedUserVirtualDisplayAndPreservesItOnReturn() async {
        let h = Harness()
        let userVirtual = VirtualDisplayConfig(name: "虚拟屏 93", width: 1920, height: 1080)
        XCTAssertTrue(h.controller.addVirtual(userVirtual))

        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.virtuals.map(\.name), ["虚拟屏 93"], "已有已挂载虚拟屏时不应新建挂机虚拟屏")
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)

        await h.controller.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true, "场景前用户已主动开启的虚拟屏，回座时应保留开启状态")
    }

    func testAwaySceneReusesDisabledUserVirtualDisplayAndDisablesItOnReturn() async {
        let h = Harness()
        let userVirtual = VirtualDisplayConfig(name: "虚拟屏 93", width: 1920, height: 1080)
        XCTAssertTrue(h.controller.addVirtual(userVirtual))
        h.controller.toggleVirtual(id: userVirtual.id)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, false)

        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.virtuals.map(\.name), ["虚拟屏 93"], "已有已配置虚拟屏时应直接复用，不新建挂机虚拟屏")
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)

        await h.controller.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, false, "由离座场景自动启用的虚拟屏，回座时应自动停用")
    }

    func testAwayScenePrefersAwayVirtualDisplayOverOtherDisabledVirtuals() async {
        let h = Harness()
        let userVirtual = VirtualDisplayConfig(name: "虚拟屏 93", width: 1920, height: 1080)
        let awayVirtual = AwayVirtualDisplay.makeConfig()
        XCTAssertTrue(h.controller.addVirtual(userVirtual))
        XCTAssertTrue(h.controller.addVirtual(awayVirtual))
        h.controller.toggleVirtual(id: userVirtual.id)
        h.controller.toggleVirtual(id: awayVirtual.id)

        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.virtuals.count, 2)
        XCTAssertEqual(h.controller.virtuals.first { $0.id == awayVirtual.id }?.enabled, true)
        XCTAssertEqual(h.controller.virtuals.first { $0.id == userVirtual.id }?.enabled, false)

        await h.controller.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(h.controller.virtuals.first { $0.id == awayVirtual.id }?.enabled, false)
    }

    func testAutoMountedVirtualIDPersistsAcrossRestart() async {
        let h = Harness()
        let userVirtual = VirtualDisplayConfig(name: "虚拟屏 93", width: 1920, height: 1080)
        XCTAssertTrue(h.controller.addVirtual(userVirtual))
        h.controller.toggleVirtual(id: userVirtual.id)

        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.store.saved?.autoMountedVirtualID, userVirtual.id)

        // 模拟离座期间重启应用后回座，仍应自动停用该被复用的虚拟屏
        let restarted = XDisplayController(displayBackend: FakeDisplayBackend([.builtin]), virtualBackend: FakeVirtualBackend(),
                                           power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                           store: h.store, scheduler: ManualScheduler())
        restarted.sceneStepDelay = .zero
        restarted.start()
        XCTAssertEqual(restarted.virtuals.first?.enabled, true)
        await restarted.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(restarted.virtuals.first?.enabled, false)
    }

    func testCustomSceneValidation() {
        let h = Harness()
        XCTAssertNil(h.controller.createCustomScene(name: "  ", icon: .bolt, actions: [.awakeOn], shortcut: nil))
        XCTAssertNil(h.controller.createCustomScene(name: "x", icon: .bolt, actions: [], shortcut: nil))
        let s = h.controller.createCustomScene(name: " 会议防窥 ", icon: .shield, actions: [.lockApp, .lockDefault, .awakeOn], shortcut: nil)
        XCTAssertEqual(s?.name, "会议防窥")
        XCTAssertEqual(s?.actions, [.lockApp, .lockDefault, .awakeOn])
        XCTAssertEqual(s?.custom, true)
    }

    func testCustomSceneRunsInOrderAndCanBeDeleted() async {
        let h = Harness()
        let s = h.controller.createCustomScene(name: "纯挂机", icon: .moon, actions: [.awakeOn, .extOff], shortcut: nil)!
        await h.controller.runScene(id: s.id)
        XCTAssertTrue(h.controller.awake.on)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        h.controller.deleteScene(id: s.id)
        XCTAssertNil(h.controller.scene(id: s.id))
    }

    func testShortcutConflictDetection() {
        let h = Harness()
        XCTAssertEqual(h.controller.sceneUsing(shortcut: .awayDefault)?.id, SceneDefinition.awayID)
        XCTAssertNil(h.controller.sceneUsing(shortcut: .awayDefault, excluding: SceneDefinition.awayID))
    }

    func testConcurrentSceneIsRejected() async {
        let h = Harness()
        h.controller.sceneStepDelay = .milliseconds(30)
        async let first: Void = h.controller.runScene(id: SceneDefinition.awayID)
        try? await Task.sleep(for: .milliseconds(10))
        await h.controller.runScene(id: SceneDefinition.backID)
        XCTAssertEqual(h.controller.toasts.last?.kind, .warn)
        await first
    }
}

@MainActor
final class PersistenceTests: XCTestCase {
    func testStateRoundTrip() {
        let h = Harness()
        h.controller.updateSettings { $0.lockMode = .system; $0.releaseDelay = 300 }
        h.controller.createCustomScene(name: "A", icon: .cup, actions: [.awakeOn], shortcut: KeyCombo(keyCode: 40, modifiers: [.control, .option]))
        h.controller.setShortcut(sceneID: SceneDefinition.awayID, nil)
        h.controller.addVirtual(VirtualDisplayConfig(name: "V", width: 2560, height: 1440))
        h.controller.setAwakeMode(.fourHours)

        let h2 = Harness2(store: h.store)
        let c = h2.controller
        XCTAssertEqual(c.settings.lockMode, .system)
        XCTAssertEqual(c.settings.releaseDelay, 300)
        XCTAssertEqual(c.scenes.count, 3)
        XCTAssertNil(c.scene(id: SceneDefinition.awayID)?.shortcut)
        XCTAssertEqual(c.scene(id: SceneDefinition.backID)?.shortcut, .backDefault)
        XCTAssertEqual(c.awake.mode, .fourHours)
        XCTAssertEqual(c.virtuals.map(\.name), ["V"])
        XCTAssertEqual(h2.virtual.mounted.count, 1, "已启用的虚拟屏在启动时恢复挂载")
    }

    @MainActor
    struct Harness2 {
        let virtual = FakeVirtualBackend()
        let controller: XDisplayController
        init(store: MemoryStore) {
            controller = XDisplayController(displayBackend: FakeDisplayBackend([.builtin]), virtualBackend: virtual,
                                            power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                            store: store, scheduler: ManualScheduler())
            controller.start()
        }
    }
}

final class MigrationTests: XCTestCase {
    /// 第一阶段写下的状态文件没有 proximity / devices / macID，也没有 remoteEnabled。
    func testPhase1StateFileStillLoads() throws {
        let legacy = """
        {"settings":{"autostart":false,"menubarOnly":true,"autoAwake":true,"autoLock":false,"lockMode":"system",
         "appUnlockKey":{"keyCode":53,"modifiers":2},"appLockEscalate":1800,"releaseDelay":5,"shortcutsOn":true},
         "scenes":[],"virtuals":[],"awakeMode":"twoHours"}
        """
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(legacy.utf8))
        XCTAssertEqual(state.settings.lockMode, .system)
        XCTAssertEqual(state.settings.appLockEscalate, 1800)
        XCTAssertTrue(state.settings.menubarOnly)
        XCTAssertFalse(state.settings.autoLock)
        XCTAssertTrue(state.settings.remoteEnabled, "新增字段使用默认值")
        XCTAssertEqual(state.proximity, ProximitySettings())
        XCTAssertTrue(state.devices.isEmpty)
        XCTAssertEqual(state.macID, "")
        XCTAssertEqual(state.awakeMode, .twoHours)
    }

    @MainActor
    func testControllerGeneratesStableMacID() {
        let h = Harness()
        let id = h.controller.macID
        XCTAssertEqual(id.count, 8)
        XCTAssertEqual(h.store.saved?.macID, id)
        let again = XDisplayController(displayBackend: FakeDisplayBackend([.builtin]), virtualBackend: FakeVirtualBackend(),
                                       power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                       store: h.store, scheduler: ManualScheduler())
        again.start()
        XCTAssertEqual(again.macID, id, "重启后标识保持不变")
    }
}

final class KeyComboTests: XCTestCase {
    func testDisplay() {
        XCTAssertEqual(KeyCombo.awayDefault.display, "⌥⇧A")
        XCTAssertEqual(KeyCombo(keyCode: 11, modifiers: [.control, .option, .shift, .command]).display, "⌃⌥⇧⌘B")
        XCTAssertEqual(KeyCombo.emergencyUnlock.display, "⌥Esc")
    }

    func testOptionOnlyCombosAreFlaggedAsPossiblyBlocked() {
        XCTAssertTrue(KeyCombo(keyCode: 0, modifiers: [.option]).mayBeBlockedBySystem)
        XCTAssertTrue(KeyCombo.awayDefault.mayBeBlockedBySystem, "⌥⇧A")
        XCTAssertTrue(KeyCombo.emergencyUnlock.mayBeBlockedBySystem, "⌥Esc")
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: [.control, .option]).mayBeBlockedBySystem)
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: [.command, .shift]).mayBeBlockedBySystem)
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: [.control, .option, .shift]).mayBeBlockedBySystem)
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: []).mayBeBlockedBySystem)
    }

    func testGlobalShortcutValidity() {
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: []).isValidGlobalShortcut)
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: [.shift]).isValidGlobalShortcut)
        XCTAssertTrue(KeyCombo.awayDefault.isValidGlobalShortcut)
    }
}
