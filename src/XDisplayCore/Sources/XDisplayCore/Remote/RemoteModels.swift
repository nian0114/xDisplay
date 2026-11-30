import Foundation
import XDisplayProtocol

public struct PairedDevice: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: DeviceKind
    public var platform: Platform
    public var pairedAt: Date
    /// 最近一次收到该设备消息的时间（仅内存使用，重启后清空）。
    public var lastSeen: Date?

    public init(id: String, name: String, kind: DeviceKind, platform: Platform, pairedAt: Date = Date(), lastSeen: Date? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.platform = platform
        self.pairedAt = pairedAt; self.lastSeen = lastSeen
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, platform, pairedAt }
}

public enum ProximityPriority: String, Codable, CaseIterable, Sendable {
    case watch, phone, any

    public var title: String {
        switch self {
        case .watch: return "手表优先"
        case .phone: return "手机优先"
        case .any: return "任一设备离开即触发"
        }
    }
}

public struct ProximitySettings: Codable, Equatable, Sendable {
    /// 近场自动化总开关。
    public var automation = true
    /// 离座联动时同时锁屏。
    public var autoLock = true
    /// Apple Watch 独立贴身近场。
    public var watchProximity = true
    public var priority: ProximityPriority = .watch
    /// 靠近阈值（dBm），高于该值才算回座。
    public var threshold = -60
    /// 离开防抖（秒）。
    public var debounce = 5
    /// 电脑活跃防误锁总开关（默认开启）。
    public var guardActive = true
    /// 键鼠操作检测（默认开启）。
    public var guardInput = true
    /// 视频播放检测（默认开启）。
    public var guardVideo = true
    /// 键鼠无操作判定时长（秒，默认 30 秒）。
    public var idleTimeout = 30
    /// 离开时执行：`"default"`（断开外接屏 + 按开关锁屏）或 `"scene:<id>"`。
    public var awayAction = ProximitySettings.defaultAction
    /// 回座时执行：`"default"`（恢复外接屏 + 解除应用锁）、`"none"`（不执行）或 `"scene:<id>"`。
    public var returnAction = ProximitySettings.defaultAction

    public static let defaultAction = "default"
    public static let noneAction = "none"
    private static let scenePrefix = "scene:"

    public static func sceneAction(_ sceneID: String) -> String { scenePrefix + sceneID }

    public static func sceneID(from action: String) -> String? {
        guard action.hasPrefix(scenePrefix) else { return nil }
        let id = String(action.dropFirst(scenePrefix.count))
        return id.isEmpty ? nil : id
    }

    public init() {}

    // 兼容旧版本写下的状态文件：缺失的新字段使用默认值。
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        automation = try c.decodeIfPresent(Bool.self, forKey: .automation) ?? automation
        autoLock = try c.decodeIfPresent(Bool.self, forKey: .autoLock) ?? autoLock
        watchProximity = try c.decodeIfPresent(Bool.self, forKey: .watchProximity) ?? watchProximity
        priority = try c.decodeIfPresent(ProximityPriority.self, forKey: .priority) ?? priority
        threshold = try c.decodeIfPresent(Int.self, forKey: .threshold) ?? threshold
        debounce = try c.decodeIfPresent(Int.self, forKey: .debounce) ?? debounce
        guardActive = try c.decodeIfPresent(Bool.self, forKey: .guardActive) ?? guardActive
        guardInput = try c.decodeIfPresent(Bool.self, forKey: .guardInput) ?? guardInput
        guardVideo = try c.decodeIfPresent(Bool.self, forKey: .guardVideo) ?? guardVideo
        idleTimeout = try c.decodeIfPresent(Int.self, forKey: .idleTimeout) ?? idleTimeout
        awayAction = try c.decodeIfPresent(String.self, forKey: .awayAction) ?? awayAction
        returnAction = try c.decodeIfPresent(String.self, forKey: .returnAction) ?? returnAction
    }
}

/// 配对密钥存储（macOS 使用钥匙串）。
public protocol SecretStore: AnyObject {
    func secret(for deviceID: String) -> Data?
    func setSecret(_ secret: Data, for deviceID: String) throws
    func deleteSecret(for deviceID: String)
}

public enum ChannelStatus: Equatable, Sendable {
    case stopped
    case starting
    case ready(String)
    case unavailable(String)

    public var isReady: Bool { if case .ready = self { return true } else { return false } }
}

public struct ConnectionID: Hashable, Sendable {
    public let channel: ChannelKind
    public let raw: UInt64
    public init(channel: ChannelKind, raw: UInt64) { self.channel = channel; self.raw = raw }
}

@MainActor
public protocol TransportDelegate: AnyObject {
    func transport(_ t: Transport, didOpen id: ConnectionID)
    func transport(_ t: Transport, didReceive data: Data, from id: ConnectionID)
    func transport(_ t: Transport, didClose id: ConnectionID)
    func transport(_ t: Transport, didChange status: ChannelStatus)
}

@MainActor
public protocol Transport: AnyObject {
    var channel: ChannelKind { get }
    var delegate: TransportDelegate? { get set }
    func start()
    func stop()
    func send(_ data: Data, to id: ConnectionID)
    func close(_ id: ConnectionID)
}
