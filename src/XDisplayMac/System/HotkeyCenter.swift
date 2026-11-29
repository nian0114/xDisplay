import AppKit
import Carbon.HIToolbox
import Observation
import XDisplayCore

extension KeyCombo {
    /// 转换为 Carbon 修饰键掩码。
    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if modifiers.contains(.command) { m |= UInt32(cmdKey) }
        if modifiers.contains(.option) { m |= UInt32(optionKey) }
        if modifiers.contains(.control) { m |= UInt32(controlKey) }
        if modifiers.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    init?(event: NSEvent) {
        var m: Modifiers = []
        let f = event.modifierFlags
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.shift) { m.insert(.shift) }
        self.init(keyCode: Int(event.keyCode), modifiers: m)
    }
}

/// 基于 Carbon `RegisterEventHotKey` 的全局快捷键，无需辅助功能权限。
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private struct Entry { let ref: EventHotKeyRef; let combo: KeyCombo; let handler: () -> Void }
    private var entries: [UInt32: Entry] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    private static let signature: OSType = 0x78446B79 // 'xDky'

    /// 注册快捷键。返回 nil 表示已被系统或其他 App 占用。
    @discardableResult
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> UInt32? {
        installHandlerIfNeeded()
        let id = nextID
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(UInt32(combo.keyCode), combo.carbonModifiers, hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        nextID += 1
        entries[id] = Entry(ref: ref, combo: combo, handler: handler)
        return id
    }

    func unregister(_ id: UInt32) {
        guard let e = entries.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(e.ref)
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let id = hkID.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotkeyCenter.shared.fire(id) } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private func fire(_ id: UInt32) { entries[id]?.handler() }

    #if DEBUG
    /// 自检用：该组合键当前是否由本进程注册。
    func isRegistered(_ combo: KeyCombo) -> Bool { entries.values.contains { $0.combo == combo } }

    /// 自检用：向系统热键通道发送一个真实的「热键被按下」事件，走完整的 Carbon 处理器 → 回调路径。
    func simulatePress(_ combo: KeyCombo) -> Bool {
        guard let id = entries.first(where: { $0.value.combo == combo })?.key else { return false }
        var event: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event) == noErr, let event else { return false }
        var hk = EventHotKeyID(signature: 0x78446B79, id: id)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          MemoryLayout<EventHotKeyID>.size, &hk)
        let r = SendEventToEventTarget(event, GetApplicationEventTarget())
        ReleaseEvent(event)
        return r == noErr
    }
    #endif
}

/// 管理场景快捷键与应用锁应急解除键的注册生命周期。
@MainActor
@Observable
final class ShortcutManager {
    @ObservationIgnored private let controller: XDisplayController
    @ObservationIgnored private var sceneIDs: [UInt32] = []
    @ObservationIgnored private var emergencyID: UInt32?
    /// 被占用而未能注册的场景 ID，界面据此提示冲突。
    private(set) var failedSceneIDs: Set<String> = []
    /// 录制快捷键期间挂起全部场景热键，否则已注册的组合键会直接触发场景而无法被录制。
    @ObservationIgnored private var suspended = false

    func setSuspended(_ value: Bool) {
        suspended = value
        reloadSceneShortcuts()
    }

    init(controller: XDisplayController) { self.controller = controller }

    func reloadSceneShortcuts() {
        sceneIDs.forEach(HotkeyCenter.shared.unregister)
        sceneIDs = []
        failedSceneIDs = []
        guard controller.settings.shortcutsOn, !suspended else { return }
        for scene in controller.scenes {
            guard let combo = scene.shortcut else { continue }
            let id = scene.id
            if let hk = HotkeyCenter.shared.register(combo, handler: { [controller] in
                Task { await controller.runScene(id: id, source: .mac) }
            }) {
                sceneIDs.append(hk)
            } else {
                failedSceneIDs.insert(id)
                controller.log(.sys, "快捷键 \(combo.display) 已被系统或其他应用占用（场景「\(scene.name)」）")
            }
        }
    }

    /// 应用锁激活期间才注册应急解除键，避免平时占用 ⌥Esc。
    func setEmergencyKeyActive(_ active: Bool) {
        if let id = emergencyID { HotkeyCenter.shared.unregister(id); emergencyID = nil }
        guard active else { return }
        emergencyID = HotkeyCenter.shared.register(controller.settings.appUnlockKey) { [controller] in
            controller.unlockAppLock(source: .mac)
        }
        if emergencyID == nil {
            controller.log(.sys, "应急解除键 \(controller.settings.appUnlockKey.display) 注册失败，请使用「升级为系统锁」后原生解锁")
        }
    }
}
