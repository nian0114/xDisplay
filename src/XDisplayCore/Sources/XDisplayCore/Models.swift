import Foundation

/// 指令来源。日志与联动策略据此区分行为（例如蓝牙/手机来源的断屏不触发「手动断屏自动锁屏」）。
public enum EventSource: String, Codable, Sendable {
    case mac, scene, sys, ble, watch, phone
}

public enum LockMode: String, Codable, CaseIterable, Sendable {
    case app, system
}

public enum LockState: String, Codable, Sendable {
    case none, app, system
}

public enum AwakeMode: String, Codable, CaseIterable, Sendable {
    case forever, twoHours, fourHours

    /// 定时时长（秒），持续模式为 nil。
    public var duration: Int? {
        switch self {
        case .forever: return nil
        case .twoHours: return 7200
        case .fourHours: return 14400
        }
    }

    public var title: String {
        switch self {
        case .forever: return "持续"
        case .twoHours: return "2 小时"
        case .fourHours: return "4 小时"
        }
    }
}

public struct AwakeState: Equatable, Sendable {
    public var on = false
    public var mode: AwakeMode = .forever
    /// 剩余秒数，持续模式为 nil。
    public var remain: Int?
    /// 由系统联动自动激活（与用户手动激活区分，只有自动激活的才会在屏幕恢复后自动释放）。
    public var auto = false
    public init() {}
}

/// 物理显示器。`id` 为跨重连稳定的标识（厂商-型号-序列号），`cgID` 为当前 CGDirectDisplayID。
public struct PhysicalDisplay: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var cgID: UInt32
    public var name: String
    /// 连接类型文案，例如「HDMI」「DisplayPort」「内置」。
    public var connection: String
    public var width: Int
    public var height: Int
    public var refreshRate: Double
    public var isBuiltin: Bool
    public var online: Bool

    public init(id: String, cgID: UInt32, name: String, connection: String, width: Int, height: Int,
                refreshRate: Double, isBuiltin: Bool, online: Bool = true) {
        self.id = id
        self.cgID = cgID
        self.name = name
        self.connection = connection
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.isBuiltin = isBuiltin
        self.online = online
    }

    public var resolutionText: String {
        let hz = refreshRate > 0 ? " · \(Int(refreshRate.rounded()))Hz" : ""
        return "\(width) × \(height)\(hz)"
    }
}

public struct VirtualDisplayConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var width: Int
    public var height: Int
    public var hidpi: Bool
    public var hz: Int
    public var enabled: Bool

    public init(id: String = "v" + UUID().uuidString.prefix(8).lowercased(), name: String, width: Int, height: Int,
                hidpi: Bool = true, hz: Int = 60, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.hidpi = hidpi
        self.hz = hz
        self.enabled = enabled
    }

    public var resolutionText: String { "\(width) × \(height)" }
}

public struct AppSettings: Codable, Equatable, Sendable {
    /// 开机自启动。默认关闭，由用户在系统偏好中主动开启。
    public var autostart = false
    public var menubarOnly = false
    /// 断屏自动防休眠。
    public var autoAwake = true
    /// 手动 / 快捷键断开全部物理屏后自动锁屏。
    public var autoLock = true
    public var lockMode: LockMode = .app
    public var appUnlockKey = KeyCombo.emergencyUnlock
    /// 应用锁超时升级为系统锁的秒数，0 表示不升级。
    public var appLockEscalate = 900
    /// 物理屏恢复后释放自动防休眠的延迟秒数，0 表示不释放。
    public var releaseDelay = 30
    public var shortcutsOn = true
    /// 允许手机 / 手表通过局域网与蓝牙连接本机。关闭后不监听任何端口、不广播蓝牙。
    public var remoteEnabled = true

    public init() {}

    // 兼容旧版本写下的状态文件：缺失的新字段使用默认值。
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autostart = try c.decodeIfPresent(Bool.self, forKey: .autostart) ?? autostart
        menubarOnly = try c.decodeIfPresent(Bool.self, forKey: .menubarOnly) ?? menubarOnly
        autoAwake = try c.decodeIfPresent(Bool.self, forKey: .autoAwake) ?? autoAwake
        autoLock = try c.decodeIfPresent(Bool.self, forKey: .autoLock) ?? autoLock
        lockMode = try c.decodeIfPresent(LockMode.self, forKey: .lockMode) ?? lockMode
        appUnlockKey = try c.decodeIfPresent(KeyCombo.self, forKey: .appUnlockKey) ?? appUnlockKey
        appLockEscalate = try c.decodeIfPresent(Int.self, forKey: .appLockEscalate) ?? appLockEscalate
        releaseDelay = try c.decodeIfPresent(Int.self, forKey: .releaseDelay) ?? releaseDelay
        shortcutsOn = try c.decodeIfPresent(Bool.self, forKey: .shortcutsOn) ?? shortcutsOn
        remoteEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? remoteEnabled
    }
}

public struct LogEntry: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let date: Date
    public let source: EventSource
    public let text: String
}

public struct Toast: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case info, warn, error }
    public let id = UUID()
    public let text: String
    public let kind: Kind
}

public enum DisplayError: Error, Equatable, LocalizedError {
    case unsupported(String)
    case wouldLeaveNoDisplay
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let m): return "当前系统不支持：\(m)"
        case .wouldLeaveNoDisplay: return "此操作会导致没有任何可用显示器，已阻止"
        case .failed(let m): return m
        }
    }
}
