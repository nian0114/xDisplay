import Foundation

/// 场景宏可组合的原子动作。
public enum SceneActionKey: String, Codable, CaseIterable, Sendable {
    case awakeOn = "awake-on"
    case awakeOff = "awake-off"
    case vscreenOn = "vscreen-on"
    case vscreenOff = "vscreen-off"
    case extOff = "ext-off"
    case extOn = "ext-on"
    case lockApp = "lock-app"
    case lockSys = "lock-sys"
    case unlockApp = "unlock-app"
    /// 仅用于内置场景：按场景的 lockOverride 或系统偏好锁屏。
    case lockDefault = "lock-default"
    /// 仅用于内置场景：若防休眠由联动自动激活，则按偏好延迟释放。
    case awakeReleaseAuto = "awake-release-auto"

    public var label: String {
        switch self {
        case .awakeOn: return "激活防休眠"
        case .awakeOff: return "释放防休眠"
        case .vscreenOn: return "挂载挂机虚拟屏"
        case .vscreenOff: return "停用挂机虚拟屏"
        case .extOff: return "断开全部外接屏"
        case .extOn: return "恢复全部外接屏"
        case .lockApp: return "触发应用锁"
        case .lockSys: return "触发系统锁"
        case .unlockApp: return "解除应用锁"
        case .lockDefault: return "锁定屏幕"
        case .awakeReleaseAuto: return "延迟释放防休眠"
        }
    }

    /// 自定义场景编辑器中可选的动作。
    public static var userSelectable: [SceneActionKey] {
        [.awakeOn, .awakeOff, .vscreenOn, .vscreenOff, .extOff, .extOn, .lockApp, .lockSys, .unlockApp]
    }
}

public enum SceneIcon: String, Codable, CaseIterable, Sendable {
    case sliders, shield, cup, moon, sun, bolt

    public var title: String {
        switch self {
        case .sliders: return "控制面板"
        case .shield: return "防窥盾牌"
        case .cup: return "防休眠杯"
        case .moon: return "夜间挂机"
        case .sun: return "日间恢复"
        case .bolt: return "快捷宏"
        }
    }

    /// 对应的 SF Symbol 名称。
    public var symbol: String {
        switch self {
        case .sliders: return "slider.horizontal.3"
        case .shield: return "checkmark.shield"
        case .cup: return "cup.and.saucer"
        case .moon: return "moon"
        case .sun: return "sun.max"
        case .bolt: return "bolt"
        }
    }
}

public struct SceneDefinition: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var icon: SceneIcon
    public var shortcut: KeyCombo?
    /// 仅 `lock-default` 动作使用；nil 表示跟随系统偏好。
    public var lockOverride: LockMode?
    public var custom: Bool
    public var actions: [SceneActionKey]

    public init(id: String, name: String, icon: SceneIcon, shortcut: KeyCombo? = nil,
                lockOverride: LockMode? = nil, custom: Bool, actions: [SceneActionKey]) {
        self.id = id
        self.name = name
        self.icon = icon
        self.shortcut = shortcut
        self.lockOverride = lockOverride
        self.custom = custom
        self.actions = actions
    }

    public static let awayID = "away"
    public static let backID = "back"

    public static var builtins: [SceneDefinition] {
        [
            SceneDefinition(id: awayID, name: "AI 离座挂机", icon: .moon, shortcut: .awayDefault, custom: false,
                            actions: [.awakeOn, .vscreenOn, .extOff, .lockDefault]),
            SceneDefinition(id: backID, name: "办公恢复模式", icon: .sun, shortcut: .backDefault, custom: false,
                            actions: [.unlockApp, .extOn, .vscreenOff, .awakeReleaseAuto]),
        ]
    }
}

/// 「挂机虚拟屏」的固定名称与默认规格，场景动作按名称查找。
public enum AwayVirtualDisplay {
    public static let name = "挂机虚拟屏"
    public static func makeConfig() -> VirtualDisplayConfig {
        VirtualDisplayConfig(name: name, width: 3840, height: 2160, hidpi: true, hz: 60)
    }
}
