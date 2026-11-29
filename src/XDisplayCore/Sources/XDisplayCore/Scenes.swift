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
    /// 内建屏幕（笔记本自带屏）。合盖模式下没有内建屏时会被跳过。
    case builtinOff = "builtin-off"
    case builtinOn = "builtin-on"
    /// 自定义屏幕：由用户在场景里勾选具体的物理屏 / 虚拟屏（见 `SceneAction.targets`）。
    case customOff = "custom-off"
    case customOn = "custom-on"
    /// 按场景自己的锁屏方式（`lockOverride`）锁屏，未指定时跟随系统偏好。
    case lockDefault = "lock-default"
    /// 按「系统偏好」里的延迟时间释放防休眠（用于恢复场景）。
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
        case .builtinOff: return "断开内建屏幕"
        case .builtinOn: return "连接内建屏幕"
        case .customOff: return "断开自定义屏幕"
        case .customOn: return "连接自定义屏幕"
        case .lockDefault: return "锁定屏幕"
        case .awakeReleaseAuto: return "延迟释放防休眠"
        }
    }

    /// 自定义场景编辑器中可选的动作。
    public static var userSelectable: [SceneActionKey] {
        [.awakeOn, .awakeOff, .vscreenOn, .vscreenOff, .extOff, .extOn,
         .builtinOff, .builtinOn, .customOff, .customOn, .lockApp, .lockSys, .unlockApp, .lockDefault, .awakeReleaseAuto]
    }

    /// 需要用户指定目标屏幕的动作。
    public var needsTargets: Bool { self == .customOff || self == .customOn }
}

/// 场景中的一个步骤：动作 + 可选的目标屏幕（仅 `customOff` / `customOn` 使用，元素是物理屏或虚拟屏的 id）。
///
/// 编码时没有目标的步骤仍写成单个字符串，与早期版本保存的状态文件完全兼容。
public struct SceneAction: Codable, Equatable, Hashable, Sendable {
    public var key: SceneActionKey
    public var targets: [String]

    public init(_ key: SceneActionKey, targets: [String] = []) {
        self.key = key
        self.targets = targets
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let k = try? single.decode(SceneActionKey.self) {
            key = k
            targets = []
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(SceneActionKey.self, forKey: .key)
        targets = try c.decodeIfPresent([String].self, forKey: .targets) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        if targets.isEmpty {
            var c = encoder.singleValueContainer()
            try c.encode(key)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(key, forKey: .key)
            try c.encode(targets, forKey: .targets)
        }
    }

    private enum CodingKeys: String, CodingKey { case key, targets }

    /// 不含目标名称的通用文案；带目标的动作请用 `XDisplayController.label(for:)` 以显示屏幕名称。
    public var label: String { key.label }

    public static var awakeOn: SceneAction { .init(.awakeOn) }
    public static var awakeOff: SceneAction { .init(.awakeOff) }
    public static var vscreenOn: SceneAction { .init(.vscreenOn) }
    public static var vscreenOff: SceneAction { .init(.vscreenOff) }
    public static var extOff: SceneAction { .init(.extOff) }
    public static var extOn: SceneAction { .init(.extOn) }
    public static var builtinOff: SceneAction { .init(.builtinOff) }
    public static var builtinOn: SceneAction { .init(.builtinOn) }
    public static var lockApp: SceneAction { .init(.lockApp) }
    public static var lockSys: SceneAction { .init(.lockSys) }
    public static var unlockApp: SceneAction { .init(.unlockApp) }
    public static var lockDefault: SceneAction { .init(.lockDefault) }
    public static var awakeReleaseAuto: SceneAction { .init(.awakeReleaseAuto) }
    public static func customOff(_ ids: [String]) -> SceneAction { .init(.customOff, targets: ids) }
    public static func customOn(_ ids: [String]) -> SceneAction { .init(.customOn, targets: ids) }
}

/// 自定义屏幕动作里可勾选的一块屏幕。
public struct ScreenChoice: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case builtin, external, virtual }
    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    public var kindTitle: String {
        switch kind {
        case .builtin: return "内建"
        case .external: return "外接"
        case .virtual: return "虚拟"
        }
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
    public var actions: [SceneAction]

    public init(id: String, name: String, icon: SceneIcon, shortcut: KeyCombo? = nil,
                lockOverride: LockMode? = nil, custom: Bool, actions: [SceneAction]) {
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
