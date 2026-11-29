import XCTest
@testable import XDisplayCore

@MainActor
final class SceneManagementTests: XCTestCase {
    private func restart(_ h: Harness) -> XDisplayController {
        let c = XDisplayController(displayBackend: FakeDisplayBackend([.builtin, .dell, .lg]), virtualBackend: FakeVirtualBackend(),
                                   power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                   store: h.store, scheduler: ManualScheduler())
        c.start()
        return c
    }

    // MARK: 删除

    func testDefaultScenesCanBeDeleted() {
        let h = Harness()
        h.controller.deleteScene(id: SceneDefinition.awayID)
        XCTAssertNil(h.controller.scene(id: SceneDefinition.awayID))
        XCTAssertEqual(h.controller.scenes.map(\.id), [SceneDefinition.backID])
        XCTAssertEqual(h.controller.missingDefaultScenes.map(\.id), [SceneDefinition.awayID])
    }

    func testDeletedDefaultStaysDeletedAfterRestart() {
        let h = Harness()
        h.controller.deleteScene(id: SceneDefinition.awayID)
        let again = restart(h)
        XCTAssertNil(again.scene(id: SceneDefinition.awayID), "重启后不能被代码里的默认值补回来")
        XCTAssertNotNil(again.scene(id: SceneDefinition.backID))
    }

    func testAllScenesCanBeDeletedAndStayEmpty() {
        let h = Harness()
        h.controller.scenes.map(\.id).forEach { h.controller.deleteScene(id: $0) }
        XCTAssertTrue(h.controller.scenes.isEmpty)
        XCTAssertTrue(restart(h).scenes.isEmpty, "用户删光了就应保持为空")
    }

    func testCannotDeleteWhileASceneIsRunning() async {
        let h = Harness()
        h.controller.sceneStepDelay = .milliseconds(40)
        async let run: Void = h.controller.runScene(id: SceneDefinition.awayID)
        try? await Task.sleep(for: .milliseconds(20))
        h.controller.deleteScene(id: SceneDefinition.backID)
        XCTAssertNotNil(h.controller.scene(id: SceneDefinition.backID))
        await run
    }

    // MARK: 恢复默认

    func testRestoreDefaultsBringsBackOnlyMissingOnesAndKeepsEdits() {
        let h = Harness()
        h.controller.updateScene(id: SceneDefinition.backID, name: "我的恢复", icon: .cup, actions: [.extOn], shortcut: nil)
        h.controller.deleteScene(id: SceneDefinition.awayID)
        h.controller.restoreDefaultScenes()
        XCTAssertEqual(h.controller.scenes.map(\.id), [SceneDefinition.awayID, SceneDefinition.backID])
        XCTAssertEqual(h.controller.scene(id: SceneDefinition.backID)?.name, "我的恢复", "已存在的不被覆盖")
        XCTAssertEqual(h.controller.scene(id: SceneDefinition.awayID)?.actions, SceneDefinition.builtins[0].actions)
        XCTAssertTrue(h.controller.missingDefaultScenes.isEmpty)
    }

    func testRestoreDropsShortcutWhenItIsNowUsedByAnotherScene() {
        let h = Harness()
        h.controller.deleteScene(id: SceneDefinition.awayID)
        h.controller.createCustomScene(name: "占用", icon: .bolt, actions: [.awakeOn], shortcut: .awayDefault)
        h.controller.restoreDefaultScenes()
        XCTAssertNil(h.controller.scene(id: SceneDefinition.awayID)?.shortcut)
        XCTAssertEqual(h.controller.scenes.filter { $0.shortcut == .awayDefault }.count, 1, "快捷键不能重复")
    }

    func testRestoreKeepsCustomScenesAfterDefaults() {
        let h = Harness()
        let c = h.controller.createCustomScene(name: "C", icon: .bolt, actions: [.awakeOn], shortcut: nil)!
        h.controller.deleteScene(id: SceneDefinition.awayID)
        h.controller.deleteScene(id: SceneDefinition.backID)
        h.controller.restoreDefaultScenes()
        XCTAssertEqual(h.controller.scenes.map(\.id), [SceneDefinition.awayID, SceneDefinition.backID, c.id])
    }

    // MARK: 编辑

    func testEditDefaultScene() {
        let h = Harness()
        let ok = h.controller.updateScene(id: SceneDefinition.awayID, name: " 去开会 ", icon: .shield,
                                          actions: [.extOff, .customOff(["lg"]), .lockDefault],
                                          shortcut: KeyCombo(keyCode: 40, modifiers: [.control, .option]))
        XCTAssertTrue(ok)
        let s = h.controller.scene(id: SceneDefinition.awayID)
        XCTAssertEqual(s?.name, "去开会")
        XCTAssertEqual(s?.icon, .shield)
        XCTAssertEqual(s?.actions, [.extOff, .customOff(["lg"]), .lockDefault])
        XCTAssertEqual(s?.custom, false, "来源标记不变")
    }

    func testEditPersistsAcrossRestartForDefaultAndCustomScenes() {
        let h = Harness()
        h.controller.updateScene(id: SceneDefinition.backID, name: "改过", icon: .moon, actions: [.awakeOn, .builtinOff], shortcut: nil)
        let c = h.controller.createCustomScene(name: "C", icon: .bolt, actions: [.awakeOn], shortcut: nil)!
        h.controller.updateScene(id: c.id, name: "C2", icon: .sun, actions: [.customOn(["dell"])], shortcut: nil)
        let again = restart(h)
        XCTAssertEqual(again.scene(id: SceneDefinition.backID)?.name, "改过")
        XCTAssertEqual(again.scene(id: SceneDefinition.backID)?.actions, [.awakeOn, .builtinOff])
        XCTAssertEqual(again.scene(id: c.id)?.actions, [.customOn(["dell"])])
    }

    func testEditKeepsLockOverride() {
        let h = Harness()
        h.controller.setLockOverride(sceneID: SceneDefinition.awayID, .system)
        h.controller.updateScene(id: SceneDefinition.awayID, name: "x", icon: .moon, actions: [.lockDefault], shortcut: nil)
        XCTAssertEqual(h.controller.scene(id: SceneDefinition.awayID)?.lockOverride, .system)
    }

    func testEditedSceneRunsWithNewActions() async {
        let h = Harness()
        h.controller.updateScene(id: SceneDefinition.awayID, name: "只断一块", icon: .moon, actions: [.customOff(["lg"])], shortcut: nil)
        await h.controller.runScene(id: SceneDefinition.awayID)
        XCTAssertEqual(h.controller.displays.first { $0.id == "lg" }?.online, false)
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, true)
        XCTAssertFalse(h.controller.awake.on, "原来的步骤不应再执行")
    }

    func testEditRejectsInvalidInputAndLeavesSceneUntouched() {
        let h = Harness()
        let before = h.controller.scene(id: SceneDefinition.awayID)
        XCTAssertFalse(h.controller.updateScene(id: SceneDefinition.awayID, name: "  ", icon: .bolt, actions: [.awakeOn], shortcut: nil))
        XCTAssertFalse(h.controller.updateScene(id: SceneDefinition.awayID, name: "x", icon: .bolt, actions: [], shortcut: nil))
        XCTAssertFalse(h.controller.updateScene(id: SceneDefinition.awayID, name: "x", icon: .bolt, actions: [.customOff([])], shortcut: nil))
        XCTAssertFalse(h.controller.updateScene(id: "nope", name: "x", icon: .bolt, actions: [.awakeOn], shortcut: nil))
        XCTAssertEqual(h.controller.scene(id: SceneDefinition.awayID), before)
    }

    func testEditRejectsShortcutUsedByAnotherSceneButAllowsKeepingItsOwn() {
        let h = Harness()
        XCTAssertFalse(h.controller.updateScene(id: SceneDefinition.awayID, name: "x", icon: .bolt, actions: [.awakeOn], shortcut: .backDefault))
        XCTAssertTrue(h.controller.updateScene(id: SceneDefinition.awayID, name: "x", icon: .bolt, actions: [.awakeOn], shortcut: .awayDefault),
                      "保留自己原有的快捷键不算冲突")
    }

    func testCannotEditWhileRunning() async {
        let h = Harness()
        h.controller.sceneStepDelay = .milliseconds(40)
        async let run: Void = h.controller.runScene(id: SceneDefinition.awayID)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(h.controller.updateScene(id: SceneDefinition.backID, name: "x", icon: .bolt, actions: [.awakeOn], shortcut: nil))
        await run
    }

    func testOnSceneChangedFiresForEditDeleteRestore() {
        let h = Harness()
        var n = 0
        h.controller.onScenesChanged = { n += 1 }
        h.controller.updateScene(id: SceneDefinition.backID, name: "x", icon: .bolt, actions: [.awakeOn], shortcut: nil)
        h.controller.deleteScene(id: SceneDefinition.awayID)
        h.controller.restoreDefaultScenes()
        XCTAssertEqual(n, 3, "快捷键需要随之重新注册")
    }

    // MARK: 旧版本迁移

    func testPhase1StateIsMigratedWithoutLosingVirtualDisplaysOrCustomScenes() throws {
        let legacy = PersistedState(
            settings: AppSettings(),
            scenes: SceneDefinition.builtins + [SceneDefinition(id: "custom_1", name: "旧自定义", icon: .bolt, custom: true, actions: [.awakeOn])],
            virtuals: [VirtualDisplayConfig(id: "v9", name: "旧虚拟屏", width: 1920, height: 1080, enabled: false)],
            // macID 已存在：这样启动时唯一的保存就是「迁移保存」，早保存造成的数据丢失不会被后面的保存掩盖
            awakeMode: .forever, macID: "abcd1234", scenesVersion: 1)
        var edited = legacy
        edited.scenes[0].shortcut = nil                    // 旧版本里用户清除过的快捷键
        edited.scenes[0].lockOverride = .system
        edited.scenes[0].name = "旧版本里不可能被改名"      // 旧版本以代码为准，这里应被忽略
        let store = MemoryStore(); store.saved = edited
        let c = XDisplayController(displayBackend: FakeDisplayBackend([.builtin]), virtualBackend: FakeVirtualBackend(),
                                   power: FakePower(), systemLock: FakeLock(), appLockPresenter: FakePresenter(),
                                   store: store, scheduler: ManualScheduler())
        c.start()
        XCTAssertEqual(c.scenes.map(\.id), ["away", "back", "custom_1"])
        XCTAssertEqual(c.scene(id: "away")?.name, "AI 离座挂机")
        XCTAssertNil(c.scene(id: "away")?.shortcut)
        XCTAssertEqual(c.scene(id: "away")?.lockOverride, .system)
        XCTAssertEqual(c.virtuals.map(\.id), ["v9"], "迁移保存不能清空虚拟屏")
        XCTAssertEqual(store.saved?.scenesVersion, PersistedState.currentScenesVersion, "已升级到新格式")
        XCTAssertEqual(store.saved?.virtuals.map(\.id), ["v9"])
    }

    func testMissingVersionDecodesAsLegacy() throws {
        let json = #"{"settings":{},"scenes":[],"virtuals":[],"awakeMode":"forever"}"#
        let s = try JSONDecoder().decode(PersistedState.self, from: Data(json.utf8))
        XCTAssertEqual(s.scenesVersion, 1)
    }
}
