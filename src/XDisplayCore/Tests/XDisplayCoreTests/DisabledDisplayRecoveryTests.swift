import XCTest
@testable import XDisplayCore

/// 「断开只在登录会话内有效，应用退出后屏幕仍是黑的」：重启后必须还能找到并恢复被断开的屏幕。
@MainActor
final class DisabledDisplayRecoveryTests: XCTestCase {
    /// 模拟应用重启：同一个系统（FakeDisplayBackend 的 active 列表保留）+ 同一份磁盘状态。
    private func relaunch(_ h: Harness, unrestorable: Set<String> = []) -> (XDisplayController, FakeVirtualBackend) {
        h.display.unrestorable = unrestorable
        let v = FakeVirtualBackend()
        let c = XDisplayController(displayBackend: h.display, virtualBackend: v, power: FakePower(), systemLock: FakeLock(),
                                   appLockPresenter: FakePresenter(), store: h.store, scheduler: ManualScheduler())
        c.sceneStepDelay = .zero
        c.start()
        return (c, v)
    }

    private func awayWithBuiltinOff(_ h: Harness) async {
        let s = h.controller.createCustomScene(name: "away", icon: .moon, actions: [.vscreenOn, .extOff, .builtinOff], shortcut: nil)!
        await h.controller.runScene(id: s.id)
    }

    // MARK: 复现事故

    func testBuiltinCanBeReconnectedAfterTheAppIsRestarted() async {
        let h = Harness(displays: [.builtin, .dell, .lg])
        await awayWithBuiltinOff(h)
        XCTAssertTrue(h.display.active.isEmpty, "三块物理屏都已断开，只剩虚拟屏")

        let (c, _) = relaunch(h)                  // 应用被杀 / 重启，系统里的屏幕仍然是断开的
        XCTAssertEqual(c.displays.map(\.id), ["builtin", "dell", "lg"], "重启后仍能看到被断开的屏幕")
        XCTAssertEqual(c.displays.map(\.online), [false, false, false])

        c.setDisplay(id: "builtin", on: true)     // 总览页上的开关
        XCTAssertEqual(c.displays.first { $0.id == "builtin" }?.online, true)
        XCTAssertTrue(h.display.active.contains { $0.id == "builtin" })
    }

    func testRestoreScenesWorkAfterRestart() async {
        let h = Harness(displays: [.builtin, .dell, .lg])
        await awayWithBuiltinOff(h)
        let (c, _) = relaunch(h)
        let back = c.createCustomScene(name: "back", icon: .sun, actions: [.extOn, .builtinOn], shortcut: nil)!
        await c.runScene(id: back.id)
        XCTAssertEqual(Set(h.display.active.map(\.id)), ["builtin", "dell", "lg"], "「恢复」场景在重启后依然有效")
        XCTAssertTrue(c.displays.allSatisfy(\.online))
    }

    func testDisabledRecordIsWrittenImmediatelyNotOnlyOnQuit() {
        let h = Harness(settings: { $0.autoLock = false })
        h.controller.setDisplay(id: "dell", on: false)
        XCTAssertEqual(h.store.saved?.disabledDisplays.map(\.id), ["dell"], "进程被强杀时没有退出钩子，必须在断开当下就保存")
        h.controller.setDisplay(id: "dell", on: true)
        XCTAssertEqual(h.store.saved?.disabledDisplays, [])
    }

    func testRestoredEntriesKeepEnoughInfoToReconnect() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        let saved = h.store.saved!.disabledDisplays.first { $0.id == "builtin" }
        XCTAssertEqual(saved?.cgID, PhysicalDisplay.builtin.cgID)
        XCTAssertEqual(saved?.isBuiltin, true)
        XCTAssertEqual(saved?.name, PhysicalDisplay.builtin.name)
    }

    // MARK: 过期记录

    func testStaleRecordsAreDroppedWhenNoLongerRestorable() async {
        let h = Harness(displays: [.builtin, .dell, .lg])
        await awayWithBuiltinOff(h)
        let (c, _) = relaunch(h, unrestorable: ["dell"])        // dell 在重启期间被拔掉了
        XCTAssertEqual(c.displays.map(\.id), ["builtin", "lg"])
        XCTAssertEqual(h.store.saved?.disabledDisplays.map(\.id).sorted(), ["builtin", "lg"], "过期记录也要从磁盘清掉")
    }

    func testDisplayThatCameBackBySystemIsNotLeftAsOffline() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        h.display.active = [.builtin, .dell]                   // 例如重新登录后系统恢复了全部屏幕
        let (c, _) = relaunch(h, unrestorable: ["builtin", "dell"])
        XCTAssertTrue(c.displays.allSatisfy(\.online))
        XCTAssertEqual(h.store.saved?.disabledDisplays, [])
    }

    func testCorruptOrOldStateWithoutRecordsStillLoads() throws {
        let json = #"{"settings":{},"scenes":[],"virtuals":[],"awakeMode":"forever"}"#
        XCTAssertEqual(try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8)).disabledDisplays, [])
    }

    func testRestartDoesNotWipeVirtualDisplaysOrScenes() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        let before = h.store.saved!
        _ = relaunch(h)
        XCTAssertEqual(h.store.saved?.virtuals, before.virtuals)
        XCTAssertEqual(h.store.saved?.scenes, before.scenes)
    }

    // MARK: 退出时恢复

    func testQuitRestoresDisabledDisplaysBeforeUnmountingTheVirtualOne() async {
        let h = Harness(displays: [.builtin, .dell, .lg])
        await awayWithBuiltinOff(h)
        var mountedWhenRestoring: [Int] = []
        h.display.onSetEnabled = { _, enabled in if enabled { mountedWhenRestoring.append(h.virtual.mounted.count) } }
        h.controller.shutdown()
        XCTAssertEqual(Set(h.display.active.map(\.id)), ["builtin", "dell", "lg"])
        XCTAssertTrue(h.virtual.mounted.isEmpty)
        XCTAssertEqual(mountedWhenRestoring, [1, 1, 1], "必须先恢复物理屏，再卸载虚拟屏，否则中途会没有任何画面")
        XCTAssertEqual(h.store.saved?.disabledDisplays, [], "已恢复就不再留记录")
    }

    func testQuitRestoresBuiltinFirst() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        var order: [String] = []
        h.display.onSetEnabled = { d, enabled in if enabled { order.append(d.id) } }
        h.controller.shutdown()
        XCTAssertEqual(order.first, "builtin")
    }

    func testQuitKeepsRecordWhenRestoreFailsSoRelaunchCanRetry() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        h.display.failOn = ["builtin"]
        h.controller.shutdown()
        XCTAssertEqual(h.store.saved?.disabledDisplays.map(\.id), ["builtin"])
        h.display.failOn = []
        let (c, _) = relaunch(h)
        XCTAssertEqual(c.displays.first { $0.id == "builtin" }?.online, false)
        c.setDisplay(id: "builtin", on: true)
        XCTAssertEqual(c.displays.first { $0.id == "builtin" }?.online, true)
    }

    func testQuitWithNothingDisabledDoesNothing() {
        let h = Harness()
        h.controller.shutdown()
        XCTAssertTrue(h.display.calls.isEmpty)
    }

    func testShutdownTwiceIsHarmless() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        h.controller.shutdown()
        let n = h.display.calls.count
        h.controller.shutdown()
        XCTAssertEqual(h.display.calls.count, n)
    }

    // MARK: 手动连接内建屏

    func testBuiltinCanBeReconnectedManuallyButNotDisconnectedManually() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        h.controller.setDisplay(id: "builtin", on: true)
        XCTAssertEqual(h.controller.displays.first { $0.id == "builtin" }?.online, true)
        h.controller.setDisplay(id: "builtin", on: false)
        XCTAssertEqual(h.controller.displays.first { $0.id == "builtin" }?.online, true, "手动断开仍被拦截")
        XCTAssertEqual(h.controller.toasts.last?.kind, .warn)
    }

    func testPhoneCanReconnectBuiltinButNotDisconnectIt() async throws {
        let h = RemoteHarness(displays: [.builtin, .dell])
        await h.controller.runScene(id: h.controller.createCustomScene(name: "x", icon: .bolt, actions: [.builtinOff], shortcut: nil)!.id)
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.displaySet(id: "builtin", on: true))?.ok, true)
        XCTAssertEqual(h.controller.displays.first { $0.id == "builtin" }?.online, true)
        XCTAssertEqual(try d.command(.displaySet(id: "builtin", on: false))?.code, "blocked")
    }

    func testFailedReconnectGivesAClearErrorAndKeepsTheRecord() async {
        let h = Harness(displays: [.builtin, .dell])
        await awayWithBuiltinOff(h)
        h.display.failOn = ["builtin"]
        h.controller.setDisplay(id: "builtin", on: true)
        XCTAssertEqual(h.controller.toasts.last?.kind, .error)
        XCTAssertEqual(h.controller.displays.first { $0.id == "builtin" }?.online, false)
        XCTAssertEqual(h.store.saved?.disabledDisplays.map(\.id).contains("builtin"), true, "失败时仍要保留记录，以便重试")
    }
}
