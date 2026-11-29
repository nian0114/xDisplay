import XCTest
@testable import XDisplayCore

@MainActor
final class ScreenActionTests: XCTestCase {
    private func run(_ h: Harness, _ actions: [SceneAction]) async {
        let s = h.controller.createCustomScene(name: "t", icon: .bolt, actions: actions, shortcut: nil)!
        await h.controller.runScene(id: s.id)
    }

    private func online(_ h: Harness, _ id: String) -> Bool? { h.controller.displays.first { $0.id == id }?.online }

    // MARK: 内建屏

    func testBuiltinOffAndOnFromScene() async {
        let h = Harness()
        await run(h, [.builtinOff])
        XCTAssertEqual(online(h, "builtin"), false)
        XCTAssertEqual(online(h, "dell"), true, "外接屏不受影响")
        await run(h, [.builtinOn])
        XCTAssertEqual(online(h, "builtin"), true)
    }

    func testBuiltinStillProtectedFromManualAndRemoteToggle() {
        let h = Harness()
        h.controller.setDisplay(id: "builtin", on: false)
        XCTAssertEqual(online(h, "builtin"), true, "手动开关与手机遥控仍受合盖保护策略限制")
    }

    func testBuiltinIsSkippedWhenLidClosed() async {
        // 合盖模式：系统不会列出内建屏
        let h = Harness(displays: [.dell, .lg])
        await run(h, [.builtinOff, .awakeOn])
        XCTAssertNil(online(h, "builtin"))
        XCTAssertTrue(h.controller.awake.on, "后续步骤照常执行")
        XCTAssertTrue(h.controller.logs.contains { $0.text.contains("未检测到内建屏幕") })
    }

    func testBuiltinOffRefusedWhenItWouldLeaveNoOutput() async {
        let h = Harness(displays: [.builtin])
        await run(h, [.builtinOff])
        XCTAssertEqual(online(h, "builtin"), true, "不能断开最后一块可用的屏幕")
    }

    func testBuiltinOffAllowedWhenAVirtualDisplayExists() async {
        let h = Harness(displays: [.builtin])
        h.controller.addVirtual(AwayVirtualDisplay.makeConfig())
        await run(h, [.builtinOff])
        XCTAssertEqual(online(h, "builtin"), false)
    }

    // MARK: 自定义屏幕

    func testCustomOffAndOnMixesPhysicalAndVirtualTargets() async {
        let h = Harness()
        let v = VirtualDisplayConfig(name: "V", width: 1920, height: 1080)
        h.controller.addVirtual(v)
        await run(h, [.customOff(["dell", v.id])])
        XCTAssertEqual(online(h, "dell"), false)
        XCTAssertEqual(online(h, "lg"), true, "只动被勾选的屏幕")
        XCTAssertEqual(h.controller.virtuals.first?.enabled, false)
        await run(h, [.customOn(["dell", v.id])])
        XCTAssertEqual(online(h, "dell"), true)
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)
    }

    func testCustomTargetsCanIncludeBuiltin() async {
        let h = Harness()
        await run(h, [.customOff(["builtin", "lg"])])
        XCTAssertEqual(online(h, "builtin"), false)
        XCTAssertEqual(online(h, "lg"), false)
        XCTAssertEqual(online(h, "dell"), true)
    }

    func testCustomLastOutputIsProtected() async {
        let h = Harness(displays: [.dell, .lg])
        await run(h, [.customOff(["dell", "lg"])])
        XCTAssertEqual([online(h, "dell"), online(h, "lg")], [false, true], "第二块会被拒绝，至少保留一块")
    }

    func testStaleTargetIsSkippedAndOthersStillRun() async {
        let h = Harness()
        await run(h, [.customOff(["unplugged-id", "lg"])])
        XCTAssertEqual(online(h, "lg"), false)
        XCTAssertTrue(h.controller.logs.contains { $0.text.contains("目标屏幕已不存在") })
    }

    func testCustomActionRequiresTargets() {
        let h = Harness()
        XCTAssertNil(h.controller.createCustomScene(name: "x", icon: .bolt, actions: [.customOff([])], shortcut: nil))
        XCTAssertNil(h.controller.createCustomScene(name: "x", icon: .bolt, actions: [.awakeOn, .customOn([])], shortcut: nil))
    }

    func testTargetsAreDeduplicatedAndIgnoredOnNonCustomActions() {
        let h = Harness()
        let s = h.controller.createCustomScene(
            name: "x", icon: .bolt,
            actions: [.customOff(["dell", "lg", "dell"]), SceneAction(.extOff, targets: ["lg"])], shortcut: nil)
        XCTAssertEqual(s?.actions[0].targets, ["dell", "lg"])
        XCTAssertEqual(s?.actions[1].targets, [], "普通动作不带目标")
    }

    // MARK: 文案

    func testLabelsResolveScreenNamesAndMarkRemovedOnes() {
        let h = Harness()
        XCTAssertEqual(h.controller.label(for: .customOff(["dell"])), "断开自定义屏幕：DELL U2723QE")
        XCTAssertEqual(h.controller.label(for: .customOn(["dell", "gone"])), "连接自定义屏幕：DELL U2723QE、已移除的屏幕")
        XCTAssertEqual(h.controller.label(for: .builtinOff), "断开内建屏幕")
        XCTAssertEqual(h.controller.label(for: .extOff), "断开全部外接屏")
    }

    func testScreenChoicesListEverything() {
        let h = Harness()
        h.controller.addVirtual(VirtualDisplayConfig(name: "V", width: 1920, height: 1080))
        let c = h.controller.screenChoices
        XCTAssertEqual(c.map(\.kindTitle), ["内建", "外接", "外接", "虚拟"])
    }

    // MARK: 安全兜底

    func testBuiltinIsRestoredWhenTheOnlyExternalIsUnplugged() async {
        let h = Harness(displays: [.builtin, .dell])
        await run(h, [.builtinOff])
        XCTAssertEqual(online(h, "builtin"), false)
        h.display.active.removeAll { $0.id == "dell" }      // 外接屏被拔掉
        h.controller.refreshDisplays()
        XCTAssertEqual(online(h, "builtin"), true, "没有任何可用屏幕时必须自动恢复内建屏")
        XCTAssertEqual(h.controller.toasts.last?.kind, .warn)
        XCTAssertEqual(h.display.active.map(\.id), ["builtin"])
    }

    func testNoRestoreWhileAnotherScreenIsStillOnline() async {
        let h = Harness(displays: [.builtin, .dell, .lg])
        await run(h, [.builtinOff])
        h.display.active.removeAll { $0.id == "dell" }
        h.controller.refreshDisplays()
        XCTAssertEqual(online(h, "builtin"), false, "还有外接屏在线，不应擅自恢复")
    }

    func testNoRestoreWhenAVirtualDisplayIsMounted() async {
        let h = Harness(displays: [.builtin, .dell])
        h.controller.addVirtual(AwayVirtualDisplay.makeConfig())
        await run(h, [.builtinOff, .extOff])
        h.controller.refreshDisplays()
        XCTAssertEqual(online(h, "builtin"), false, "虚拟屏本身就是画面输出")
    }

    func testRestoreFailureDoesNotLoop() async {
        let h = Harness(displays: [.builtin, .dell])
        await run(h, [.builtinOff])
        h.display.failOn = ["builtin"]
        h.display.active.removeAll { $0.id == "dell" }
        h.controller.refreshDisplays()       // 恢复失败也不能死循环 / 崩溃
        XCTAssertEqual(online(h, "builtin"), false)
    }
}

@MainActor
final class SceneActionCodingTests: XCTestCase {
    func testPlainActionEncodesAsStringForBackwardCompatibility() throws {
        let data = try JSONEncoder().encode([SceneAction.awakeOn, .extOff])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"["awake-on","ext-off"]"#)
    }

    func testLegacyStringActionsStillDecode() throws {
        let json = #"{"id":"c","name":"n","icon":"bolt","custom":true,"actions":["awake-on","lock-app"]}"#
        let s = try JSONDecoder().decode(SceneDefinition.self, from: Data(json.utf8))
        XCTAssertEqual(s.actions, [.awakeOn, .lockApp])
    }

    func testTargetsRoundTrip() throws {
        let original: [SceneAction] = [.awakeOn, .customOff(["a", "b"]), .builtinOn]
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode([SceneAction].self, from: data), original)
        XCTAssertTrue(String(data: data, encoding: .utf8)!.contains(#"{"key":"custom-off","targets":["a","b"]}"#)
                      || String(data: data, encoding: .utf8)!.contains(#""targets":["a","b"]"#))
    }

    func testStateFileWithCustomTargetsSurvivesRestart() {
        let h = Harness()
        h.controller.createCustomScene(name: "S", icon: .bolt, actions: [.customOff(["lg"]), .builtinOff], shortcut: nil)
        let again = XDisplayController(displayBackend: FakeDisplayBackend([.builtin, .dell, .lg]), virtualBackend: FakeVirtualBackend(),
                                       power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                       store: h.store, scheduler: ManualScheduler())
        again.start()
        let restored = again.scenes.last
        XCTAssertEqual(restored?.actions, [.customOff(["lg"]), .builtinOff])
    }
}
