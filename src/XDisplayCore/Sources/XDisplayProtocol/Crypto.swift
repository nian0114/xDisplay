import CryptoKit
import Foundation

public enum ProtocolError: Error, Equatable {
    case badEnvelope
    case unsupportedVersion
    case clockSkew(serverTime: Int64)
    case replay
    case authFailed
    case tooLarge
}

public enum Direction: String, Sendable {
    case deviceToMac = "d2m"
    case macToDevice = "m2d"
}

/// 加密信封。除 `dev`、`ts` 外全部内容均在密文中。
///
/// `c` = Base64(密文 ‖ 16 字节 GCM 标签)，`n` = Base64(12 字节随机数)。
/// AAD = "xd1|<dev>|<ts>|<direction>"。
public struct Envelope: Codable, Equatable, Sendable {
    public var v: Int
    public var dev: String
    public var ts: Int64
    public var n: String
    public var c: String

    public init(v: Int = XDProtocol.version, dev: String, ts: Int64, n: String, c: String) {
        self.v = v; self.dev = dev; self.ts = ts; self.n = n; self.c = c
    }
}

/// 防重放：记录时间窗口内见过的随机数。
public final class ReplayGuard {
    private var seen: [String: Date] = [:]
    private let window: TimeInterval

    public init(window: TimeInterval = XDProtocol.maxClockSkew * 2) { self.window = window }

    /// 返回 false 表示重复。
    public func register(_ nonce: String, at now: Date = Date()) -> Bool {
        if seen.count > 2048 { prune(now) }
        if let t = seen[nonce], now.timeIntervalSince(t) < window { return false }
        seen[nonce] = now
        return true
    }

    private func prune(_ now: Date) {
        seen = seen.filter { now.timeIntervalSince($0.value) < window }
    }
}

/// 由配对得到的 32 字节共享密钥派生出两个方向独立的会话密钥。
public struct SessionKeys {
    private let d2m: SymmetricKey
    private let m2d: SymmetricKey

    public init(secret: Data) {
        let root = SymmetricKey(data: secret)
        d2m = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data(), info: Data("xdisplay-v1 d2m".utf8), outputByteCount: 32)
        m2d = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data(), info: Data("xdisplay-v1 m2d".utf8), outputByteCount: 32)
    }

    private func key(_ d: Direction) -> SymmetricKey { d == .deviceToMac ? d2m : m2d }

    private static func aad(dev: String, ts: Int64, _ d: Direction) -> Data {
        Data("xd1|\(dev)|\(ts)|\(d.rawValue)".utf8)
    }

    public static func nowMillis(_ date: Date = Date()) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// `nonce` 仅用于测试向量，生产环境必须使用随机值（默认）。
    public func seal(_ plaintext: Data, device: String, direction: Direction,
                     now: Date = Date(), nonce: Data? = nil) throws -> Envelope {
        let ts = Self.nowMillis(now)
        let gcmNonce = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(plaintext, using: key(direction), nonce: gcmNonce,
                                   authenticating: Self.aad(dev: device, ts: ts, direction))
        return Envelope(dev: device, ts: ts, n: Data(gcmNonce).b64(), c: (box.ciphertext + box.tag).b64())
    }

    public func open(_ env: Envelope, direction: Direction, now: Date = Date(), replay: ReplayGuard? = nil) throws -> Data {
        guard env.v == XDProtocol.version else { throw ProtocolError.unsupportedVersion }
        let nowMs = Self.nowMillis(now)
        if abs(Double(nowMs - env.ts)) > XDProtocol.maxClockSkew * 1000 { throw ProtocolError.clockSkew(serverTime: nowMs) }
        guard let nonceData = Data(b64: env.n), nonceData.count == 12,
              let ct = Data(b64: env.c), ct.count >= 16 else { throw ProtocolError.badEnvelope }
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData),
                                            ciphertext: ct.dropLast(16), tag: ct.suffix(16))
            plain = try AES.GCM.open(box, using: key(direction),
                                     authenticating: Self.aad(dev: env.dev, ts: env.ts, direction))
        } catch {
            throw ProtocolError.authFailed
        }
        // 认证通过后才登记随机数，避免未认证流量污染缓存。
        if let replay, !replay.register(env.n, at: now) { throw ProtocolError.replay }
        return plain
    }
}
