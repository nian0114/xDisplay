import CryptoKit
import XCTest
@testable import XDisplayProtocol

final class EnvelopeTests: XCTestCase {
    private let secret = Data((0..<32).map { UInt8($0) })

    func testRoundTrip() throws {
        let keys = SessionKeys(secret: secret)
        let env = try keys.seal(Data("hello".utf8), device: "dev-1", direction: .deviceToMac)
        XCTAssertEqual(try keys.open(env, direction: .deviceToMac), Data("hello".utf8))
    }

    func testWrongDirectionFails() throws {
        let keys = SessionKeys(secret: secret)
        let env = try keys.seal(Data("x".utf8), device: "d", direction: .deviceToMac)
        XCTAssertThrowsError(try keys.open(env, direction: .macToDevice)) { XCTAssertEqual($0 as? ProtocolError, .authFailed) }
    }

    func testTamperedFieldsFail() throws {
        let keys = SessionKeys(secret: secret)
        let env = try keys.seal(Data("payload".utf8), device: "d", direction: .deviceToMac)
        var t1 = env; t1.dev = "other"
        var t2 = env; t2.ts += 1
        var raw = Data(b64: env.c)!; raw[0] ^= 1
        var t3 = env; t3.c = raw.b64()
        for t in [t1, t2, t3] {
            XCTAssertThrowsError(try keys.open(t, direction: .deviceToMac))
        }
    }

    func testWrongKeyFails() throws {
        let env = try SessionKeys(secret: secret).seal(Data("x".utf8), device: "d", direction: .deviceToMac)
        let other = SessionKeys(secret: Data(repeating: 9, count: 32))
        XCTAssertThrowsError(try other.open(env, direction: .deviceToMac))
    }

    func testClockSkewRejectedWithServerTime() throws {
        let keys = SessionKeys(secret: secret)
        let past = Date().addingTimeInterval(-120)
        let env = try keys.seal(Data("x".utf8), device: "d", direction: .deviceToMac, now: past)
        XCTAssertThrowsError(try keys.open(env, direction: .deviceToMac)) {
            guard case .clockSkew(let t)? = $0 as? ProtocolError else { return XCTFail("\($0)") }
            XCTAssertEqual(Double(t) / 1000, Date().timeIntervalSince1970, accuracy: 2)
        }
    }

    func testReplayRejected() throws {
        let keys = SessionKeys(secret: secret)
        let guardian = ReplayGuard()
        let env = try keys.seal(Data("x".utf8), device: "d", direction: .deviceToMac)
        XCTAssertNoThrow(try keys.open(env, direction: .deviceToMac, replay: guardian))
        XCTAssertThrowsError(try keys.open(env, direction: .deviceToMac, replay: guardian)) {
            XCTAssertEqual($0 as? ProtocolError, .replay)
        }
    }

    func testForgedMessageDoesNotPoisonReplayCache() throws {
        let keys = SessionKeys(secret: secret)
        let guardian = ReplayGuard()
        let env = try keys.seal(Data("x".utf8), device: "d", direction: .deviceToMac)
        var forged = env; forged.dev = "evil"
        XCTAssertThrowsError(try keys.open(forged, direction: .deviceToMac, replay: guardian))
        XCTAssertNoThrow(try keys.open(env, direction: .deviceToMac, replay: guardian))
    }

    func testMalformedEnvelope() {
        let keys = SessionKeys(secret: secret)
        let bad = Envelope(dev: "d", ts: SessionKeys.nowMillis(), n: "AAAA", c: "AAAA")
        XCTAssertThrowsError(try keys.open(bad, direction: .deviceToMac)) { XCTAssertEqual($0 as? ProtocolError, .badEnvelope) }
        var v2 = bad; v2.v = 2
        XCTAssertThrowsError(try keys.open(v2, direction: .deviceToMac)) { XCTAssertEqual($0 as? ProtocolError, .unsupportedVersion) }
    }

    /// 固定测试向量：另外两个平台的实现必须得到完全相同的密文（见 docs/PROTOCOL.md）。
    func testKnownVector() throws {
        let keys = SessionKeys(secret: secret)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let nonce = Data((0..<12).map { UInt8(0xA0 + $0) })
        let plain = Data(#"{"t":"ping"}"#.utf8)
        let env = try keys.seal(plain, device: "dev-1", direction: .deviceToMac, now: now, nonce: nonce)
        XCTAssertEqual(env.ts, 1_700_000_000_000)
        XCTAssertEqual(env.n, nonce.b64())
        XCTAssertEqual(try keys.open(env, direction: .deviceToMac, now: now), plain)
        XCTAssertEqual(env.c, "MmGNzvJWlwl5v/gk3aIp1GHv4eVz5piPjEPlcQ==")
    }
}

final class PairingTests: XCTestCase {
    func testBothSidesDeriveSameSecretAndConfirm() throws {
        let mac = PairingCrypto.makeKeyPair()
        let dev = PairingCrypto.makeKeyPair()
        let macPk = mac.publicKey.rawRepresentation, devPk = dev.publicKey.rawRepresentation
        let code = "482913"

        let proof = PairingCrypto.proof(code: code, macPublicKey: macPk, devicePublicKey: devPk, deviceID: "dev-1")
        XCTAssertTrue(PairingCrypto.verifyProof(proof, code: code, macPublicKey: macPk, devicePublicKey: devPk, deviceID: "dev-1"))

        let s1 = try PairingCrypto.deriveSecret(privateKey: mac, peerPublicKey: devPk, code: code, deviceID: "dev-1")
        let s2 = try PairingCrypto.deriveSecret(privateKey: dev, peerPublicKey: macPk, code: code, deviceID: "dev-1")
        XCTAssertEqual(s1, s2)
        XCTAssertEqual(s1.count, 32)
        XCTAssertEqual(PairingCrypto.confirm(secret: s1, macPublicKey: macPk, devicePublicKey: devPk),
                       PairingCrypto.confirm(secret: s2, macPublicKey: macPk, devicePublicKey: devPk))
    }

    /// 固定的配对向量：Android / iOS 实现必须得到完全相同的 proof / secret / confirm。
    func testKnownPairingVector() throws {
        let macPriv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((1...32).map { UInt8($0) }))
        let devPriv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((33...64).map { UInt8($0) }))
        let macPk = macPriv.publicKey.rawRepresentation, devPk = devPriv.publicKey.rawRepresentation
        let proof = PairingCrypto.proof(code: "482913", macPublicKey: macPk, devicePublicKey: devPk, deviceID: "dev-1")
        let secret = try PairingCrypto.deriveSecret(privateKey: devPriv, peerPublicKey: macPk, code: "482913", deviceID: "dev-1")
        let confirm = PairingCrypto.confirm(secret: secret, macPublicKey: macPk, devicePublicKey: devPk)
        XCTAssertEqual(macPk.b64(), "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=")
        XCTAssertEqual(devPk.b64(), "WGmv9FBUlzLLqu1eXfmzCm2jHLDldCutWtShp2jxpns=")
        XCTAssertEqual(proof.b64(), "viKdrgWJoadYUo0WAIOoE+UpJtAo/72odE5bI9aW44o=")
        XCTAssertEqual(secret.b64(), "wV0rGkZDr/txHtj1B8cBnKEMcn5jSqF9gsvwv6wV6lc=")
        XCTAssertEqual(confirm.b64(), "Xg9tXI7kvmQFUQSyhgyWWhJ0xcIxri7mfMTBGdWOmsU=")
    }

    func testWrongCodeOrDeviceBreaksProof() {
        let macPk = Data(repeating: 1, count: 32), devPk = Data(repeating: 2, count: 32)
        let proof = PairingCrypto.proof(code: "111111", macPublicKey: macPk, devicePublicKey: devPk, deviceID: "a")
        XCTAssertFalse(PairingCrypto.verifyProof(proof, code: "111112", macPublicKey: macPk, devicePublicKey: devPk, deviceID: "a"))
        XCTAssertFalse(PairingCrypto.verifyProof(proof, code: "111111", macPublicKey: macPk, devicePublicKey: devPk, deviceID: "b"))
        XCTAssertFalse(PairingCrypto.verifyProof(Data(), code: "111111", macPublicKey: macPk, devicePublicKey: devPk, deviceID: "a"))
    }

    func testDifferentDevicesGetDifferentSecrets() throws {
        let mac = PairingCrypto.makeKeyPair(), dev = PairingCrypto.makeKeyPair()
        let pk = dev.publicKey.rawRepresentation
        XCTAssertNotEqual(try PairingCrypto.deriveSecret(privateKey: mac, peerPublicKey: pk, code: "1", deviceID: "a"),
                          try PairingCrypto.deriveSecret(privateKey: mac, peerPublicKey: pk, code: "1", deviceID: "b"))
    }

    func testPairingURLRoundTrip() {
        let url = PairingURL(macID: "ab12cd34", macName: "nian 的 Mac", host: "nian-mac.local", port: 8420,
                             publicKey: Data((0..<32).map { UInt8($0 * 7) }), code: "004213")
        XCTAssertEqual(PairingURL(string: url.string), url)
        XCTAssertNil(PairingURL(string: "https://example.com"))
        XCTAssertNil(PairingURL(string: "xdisplay://pair?v=2&mac=a"))
    }

    func testGeneratedCodeIsSixDigits() {
        for _ in 0..<200 {
            let c = PairingCrypto.generateCode()
            XCTAssertEqual(c.count, 6)
            XCTAssertTrue(c.allSatisfy(\.isNumber))
        }
    }
}

final class MessageTests: XCTestCase {
    func testCommandRoundTrip() throws {
        let cmds: [Command] = [
            .stateGet, .displaySet(id: "x", on: false), .displayAll(on: true), .awakeSet(on: true, mode: "2h"),
            .lock(mode: nil), .lock(mode: "system"), .unlock, .sceneRun(id: "away"), .virtualToggle(id: "v1"),
            .proximity(ProximityPatch(automation: false, threshold: -70)), .unpairSelf,
            .virtualAdd(name: nil, width: 1920, height: 1080, hidpi: nil, hz: nil),
            .virtualAdd(name: "挂机", width: 3840, height: 2160, hidpi: false, hz: 120),
        ]
        for c in cmds {
            let data = try Wire.encode(WireMessage.cmd(id: "1", c))
            let back = try Wire.decode(WireMessage.self, from: data)
            XCTAssertEqual(Command(action: back.a ?? "", payload: back.p), c)
        }
    }

    func testInvalidCommandsAreRejected() {
        XCTAssertNil(Command(action: "display.set", payload: Payload(id: "x")))
        XCTAssertNil(Command(action: "awake.set", payload: nil))
        XCTAssertNil(Command(action: "rm -rf", payload: nil))
        XCTAssertNil(Command(action: "virtual.add", payload: Payload(w: 1920)))
    }

    func testPeekTypeDistinguishesPairingFromEnvelope() throws {
        let pair = try Wire.encode(PairRequest(dev: DeviceInfo(id: "d", name: "n", kind: .phone, platform: .ios), pk: "a", proof: "b"))
        XCTAssertEqual(Wire.peekType(pair), "pair.req")
        let env = try Wire.encode(Envelope(dev: "d", ts: 1, n: "n", c: "c"))
        XCTAssertNil(Wire.peekType(env))
        XCTAssertNil(Wire.peekType(Data("not json".utf8)))
    }

    func testBase64URL() {
        let d = Data([0xfb, 0xff, 0xfe, 0x00, 0x01])
        XCTAssertEqual(Data(b64url: d.b64url()), d)
        XCTAssertFalse(d.b64url().contains("+") || d.b64url().contains("/") || d.b64url().contains("="))
    }
}

final class BLEFramingTests: XCTestCase {
    func testRoundTripVariousSizes() {
        for size in [1, 17, 180, 181, 182, 1000, 4000] {
            let data = Data((0..<size).map { UInt8($0 % 251) })
            let chunks = BLEChunker.split(data, msgID: 7, maxPacket: 20)!
            XCTAssertTrue(chunks.allSatisfy { $0.count <= 20 })
            let r = BLEReassembler()
            var out: Data?
            for c in chunks { out = r.feed(c) ?? out }
            XCTAssertEqual(out, data, "size \(size)")
        }
    }

    func testTypicalMTULargeMessage() {
        // iOS 常见 MTU：单包 182 字节，可承载约 45 KB
        let data = Data(count: 40_000)
        let chunks = BLEChunker.split(data, msgID: 1, maxPacket: 182)!
        let r = BLEReassembler()
        var out: Data?
        for c in chunks { out = r.feed(c) ?? out }
        XCTAssertEqual(out?.count, 40_000)
    }

    func testTooLargeForChunkCount() {
        XCTAssertNil(BLEChunker.split(Data(count: 10_000), msgID: 1, maxPacket: 23))
    }

    func testNewMessageSupersedesPartial() {
        let a = BLEChunker.split(Data(repeating: 1, count: 100), msgID: 5, maxPacket: 23)!
        let b = BLEChunker.split(Data(repeating: 2, count: 30), msgID: 5, maxPacket: 23)!
        let r = BLEReassembler()
        _ = r.feed(a[0])
        var out: Data?
        for c in b { out = r.feed(c) ?? out }
        XCTAssertEqual(out, Data(repeating: 2, count: 30))
    }

    func testInterleavedMessagesWithDifferentIDs() {
        let a = BLEChunker.split(Data(repeating: 1, count: 50), msgID: 1, maxPacket: 23)!
        let b = BLEChunker.split(Data(repeating: 2, count: 50), msgID: 2, maxPacket: 23)!
        let r = BLEReassembler()
        var results: [Data] = []
        for i in 0..<max(a.count, b.count) {
            if i < a.count, let o = r.feed(a[i]) { results.append(o) }
            if i < b.count, let o = r.feed(b[i]) { results.append(o) }
        }
        XCTAssertEqual(Set(results), [Data(repeating: 1, count: 50), Data(repeating: 2, count: 50)])
    }

    func testGarbageIsIgnored() {
        let r = BLEReassembler()
        XCTAssertNil(r.feed(Data()))
        XCTAssertNil(r.feed(Data([1, 2])))
        XCTAssertNil(r.feed(Data([1, 5, 3, 9])))   // index >= total
        XCTAssertNil(r.feed(Data([1, 0, 0, 9])))   // total = 0
    }

    func testOversizedMessageDropped() {
        let r = BLEReassembler(maxBytes: 50)
        let chunks = BLEChunker.split(Data(count: 200), msgID: 3, maxPacket: 23)!
        var out: Data?
        for c in chunks { out = r.feed(c) ?? out }
        XCTAssertNil(out)
    }
}
