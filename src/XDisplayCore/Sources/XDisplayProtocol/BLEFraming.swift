import Foundation

/// BLE 单次写入 / 通知长度受 MTU 限制，长消息按 3 字节头分片：
/// `[msgID: u8][index: u8][total: u8][payload…]`。
public enum BLEChunker {
    public static let headerSize = 3

    /// `maxPacket` 为单个 BLE 数据包的最大长度（含头）。
    public static func split(_ data: Data, msgID: UInt8, maxPacket: Int) -> [Data]? {
        let body = maxPacket - headerSize
        guard body > 0 else { return nil }
        let total = max(1, (data.count + body - 1) / body)
        guard total <= 255 else { return nil }
        return (0..<total).map { i in
            let slice = data.dropFirst(i * body).prefix(body)
            return Data([msgID, UInt8(i), UInt8(total)]) + slice
        }
    }
}

/// 重组分片。同一 `msgID` 的新消息（index 0）会丢弃未完成的旧残片。
public final class BLEReassembler {
    private struct Partial {
        var total: Int
        var parts: [Int: Data] = [:]
        var bytes = 0
    }

    private var partials: [UInt8: Partial] = [:]
    private let maxBytes: Int

    public init(maxBytes: Int = XDProtocol.maxMessageBytes) { self.maxBytes = maxBytes }

    /// 收齐后返回完整消息，否则返回 nil。
    public func feed(_ packet: Data) -> Data? {
        guard packet.count > BLEChunker.headerSize else { return nil }
        let bytes = [UInt8](packet.prefix(BLEChunker.headerSize))
        let id = bytes[0], index = Int(bytes[1]), total = Int(bytes[2])
        guard total >= 1, index < total else { return nil }
        let payload = packet.dropFirst(BLEChunker.headerSize)

        if index == 0 || partials[id] == nil || partials[id]?.total != total {
            partials[id] = Partial(total: total)
        }
        guard var p = partials[id] else { return nil }
        if p.parts[index] == nil {
            p.bytes += payload.count
            p.parts[index] = Data(payload)
        }
        guard p.bytes <= maxBytes else { partials[id] = nil; return nil }
        if p.parts.count == total {
            partials[id] = nil
            var out = Data()
            for i in 0..<total { out += p.parts[i] ?? Data() }
            return out
        }
        partials[id] = p
        return nil
    }

    public func reset() { partials.removeAll() }
}
