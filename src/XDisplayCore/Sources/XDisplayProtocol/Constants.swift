import Foundation

/// 线上协议常量。详见 docs/PROTOCOL.md。
public enum XDProtocol {
    public static let version = 1

    // 局域网
    public static let bonjourType = "_xdisplay._tcp"
    public static let defaultPort: UInt16 = 8420
    public static let webSocketPath = "/xd/v1"

    // BLE GATT
    public static let bleService = "7A1C0001-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    /// 16-bit 精简发现 UUID（仅占广播包 2 字节）。当同机其他 Mac App 占满 128-bit 广播位时，
    /// CoreBluetooth 会将 128-bit UUID 移入 Apple 私有 Overflow Area（Android 无法解析），
    /// 附带该 16-bit UUID 可确保始终留在明文广播包中供 Android 发现。
    public static let bleDiscoveryService = "7A1C"
    /// 设备 → Mac：写入（带响应）。
    public static let bleCommandCharacteristic = "7A1C0002-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    /// Mac → 设备：通知。
    public static let bleNotifyCharacteristic = "7A1C0003-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    /// 只读，明文 JSON：`{"v":1,"mac":"<macId>"}`，用于在广播中识别「我的 Mac」。
    public static let bleInfoCharacteristic = "7A1C0004-5D2E-4B8A-9C3F-0E5D1A2B3C4D"

    // 安全参数
    /// 时间戳允许的最大偏差。
    public static let maxClockSkew: TimeInterval = 60
    /// 配对码有效期。
    public static let pairingCodeLifetime: TimeInterval = 300
    /// 单个配对码允许的错误尝试次数。
    public static let pairingMaxAttempts = 5
    /// 单条消息的最大字节数。
    public static let maxMessageBytes = 64 * 1024
}

public enum DeviceKind: String, Codable, Sendable {
    case phone, watch
}

public enum Platform: String, Codable, Sendable {
    case ios, android, watchos
}

public enum ChannelKind: String, Codable, Sendable {
    case lan, ble
}

extension Data {
    public func b64() -> String { base64EncodedString() }

    public init?(b64 string: String) {
        guard let d = Data(base64Encoded: string) else { return nil }
        self = d
    }

    /// URL 安全的 Base64（无填充），用于二维码。
    public func b64url() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(b64url string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s) else { return nil }
        self = d
    }
}
