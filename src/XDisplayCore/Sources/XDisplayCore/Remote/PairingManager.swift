import CryptoKit
import Foundation
import Observation
import XDisplayProtocol

/// 管理配对码的生命周期与配对握手校验。
@MainActor
@Observable
public final class PairingManager {
    public struct Offer: Equatable, Sendable {
        public let code: String
        public let expiresAt: Date
        public let publicKey: Data
    }

    public struct Success {
        public let device: DeviceInfo
        public let secret: Data
        public let reply: PairOK
    }

    /// 当前有效的配对码；nil 表示未处于配对状态。
    public private(set) var offer: Offer?

    @ObservationIgnored private var privateKey: Curve25519.KeyAgreement.PrivateKey?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// 开始配对：生成新的临时密钥与配对码（旧的立即作废）。
    @discardableResult
    public func begin() -> Offer {
        let key = PairingCrypto.makeKeyPair()
        privateKey = key
        failures = 0
        let o = Offer(code: PairingCrypto.generateCode(),
                      expiresAt: now().addingTimeInterval(XDProtocol.pairingCodeLifetime),
                      publicKey: key.publicKey.rawRepresentation)
        offer = o
        return o
    }

    public func cancel() {
        offer = nil
        privateKey = nil
        failures = 0
    }

    /// 当前有效的 offer（过期则清除）。
    public var activeOffer: Offer? {
        guard let o = offer else { return nil }
        if now() >= o.expiresAt { cancel(); return nil }
        return o
    }

    public func challenge(mac: MacInfo) -> PairChallenge? {
        guard let o = activeOffer else { return nil }
        return PairChallenge(mac: mac, pk: o.publicKey.b64())
    }

    public func handle(_ req: PairRequest, mac: MacInfo) -> Result<Success, PairError> {
        guard let o = activeOffer, let key = privateKey else {
            return .failure(PairError(code: "not_pairing", msg: "Mac 当前不在配对模式或配对码已过期"))
        }
        guard failures < XDProtocol.pairingMaxAttempts else {
            cancel()
            return .failure(PairError(code: "locked", msg: "错误次数过多，请在 Mac 上重新生成配对码"))
        }
        guard !req.dev.id.isEmpty, req.dev.id.count <= 64, !req.dev.name.isEmpty, req.dev.name.count <= 64,
              let devPk = Data(b64: req.pk), devPk.count == 32,
              let proof = Data(b64: req.proof) else {
            return .failure(PairError(code: "bad_request", msg: "配对请求格式错误"))
        }
        guard PairingCrypto.verifyProof(proof, code: o.code, macPublicKey: o.publicKey, devicePublicKey: devPk, deviceID: req.dev.id) else {
            failures += 1
            if failures >= XDProtocol.pairingMaxAttempts { cancel() }
            return .failure(PairError(code: "bad_proof", msg: "配对码不正确"))
        }
        do {
            let secret = try PairingCrypto.deriveSecret(privateKey: key, peerPublicKey: devPk, code: o.code, deviceID: req.dev.id)
            let confirm = PairingCrypto.confirm(secret: secret, macPublicKey: o.publicKey, devicePublicKey: devPk)
            cancel()   // 配对码一次有效
            return .success(Success(device: req.dev, secret: secret, reply: PairOK(mac: mac, confirm: confirm.b64())))
        } catch {
            return .failure(PairError(code: "bad_request", msg: "密钥协商失败"))
        }
    }
}
