import CryptoKit
import Foundation

/// 配对密码学（Mac 与设备两侧共用）。
///
/// 1. Mac 生成临时 X25519 密钥对与 6 位配对码，公钥与配对码通过二维码（或屏幕）展示。
/// 2. 设备生成自己的 X25519 密钥对，计算 `proof = HMAC(code, "xd-pair-v1" ‖ macPk ‖ devPk ‖ devId)` 证明持有配对码。
/// 3. 双方对 ECDH 共享秘密做 HKDF（salt = 配对码，info 含设备 ID）得到 32 字节长期密钥。
/// 4. Mac 回送 `confirm = HMAC(secret, "xd-pair-ok" ‖ macPk ‖ devPk)`，设备据此确认对端确实掌握同一密钥。
public enum PairingCrypto {
    public static func makeKeyPair() -> Curve25519.KeyAgreement.PrivateKey { .init() }

    public static func proof(code: String, macPublicKey: Data, devicePublicKey: Data, deviceID: String) -> Data {
        var msg = Data("xd-pair-v1".utf8)
        msg += macPublicKey; msg += devicePublicKey; msg += Data(deviceID.utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: Data(code.utf8))))
    }

    public static func verifyProof(_ proof: Data, code: String, macPublicKey: Data, devicePublicKey: Data, deviceID: String) -> Bool {
        let expected = Self.proof(code: code, macPublicKey: macPublicKey, devicePublicKey: devicePublicKey, deviceID: deviceID)
        // 常数时间比较
        guard expected.count == proof.count else { return false }
        return zip(expected, proof).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public static func deriveSecret(privateKey: Curve25519.KeyAgreement.PrivateKey, peerPublicKey: Data,
                                    code: String, deviceID: String) throws -> Data {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(code.utf8),
                                                 sharedInfo: Data("xdisplay-v1 device-key|\(deviceID)".utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    public static func confirm(secret: Data, macPublicKey: Data, devicePublicKey: Data) -> Data {
        var msg = Data("xd-pair-ok".utf8)
        msg += macPublicKey; msg += devicePublicKey
        return Data(HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: secret)))
    }

    public static func generateCode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }
}

/// 二维码内容：`xdisplay://pair?v=1&mac=<id>&name=<name>&host=<host>&port=<port>&pk=<b64url>&code=<6 位>`
public struct PairingURL: Equatable, Sendable {
    public var macID: String
    public var macName: String
    public var host: String
    public var port: UInt16
    public var publicKey: Data
    public var code: String

    public init(macID: String, macName: String, host: String, port: UInt16, publicKey: Data, code: String) {
        self.macID = macID; self.macName = macName; self.host = host; self.port = port
        self.publicKey = publicKey; self.code = code
    }

    public var string: String {
        var c = URLComponents()
        c.scheme = "xdisplay"
        c.host = "pair"
        c.queryItems = [
            .init(name: "v", value: String(XDProtocol.version)),
            .init(name: "mac", value: macID),
            .init(name: "name", value: macName),
            .init(name: "host", value: host),
            .init(name: "port", value: String(port)),
            .init(name: "pk", value: publicKey.b64url()),
            .init(name: "code", value: code),
        ]
        return c.string ?? ""
    }

    public init?(string: String) {
        guard let c = URLComponents(string: string), c.scheme == "xdisplay", c.host == "pair" else { return nil }
        let q = Dictionary((c.queryItems ?? []).compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { a, _ in a })
        guard q["v"] == String(XDProtocol.version),
              let mac = q["mac"], let name = q["name"], let host = q["host"],
              let port = q["port"].flatMap(UInt16.init),
              let pk = q["pk"].flatMap({ Data(b64url: $0) }), pk.count == 32,
              let code = q["code"], code.count == 6 else { return nil }
        self.init(macID: mac, macName: name, host: host, port: port, publicKey: pk, code: code)
    }
}
