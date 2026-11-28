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

    public init() {}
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
