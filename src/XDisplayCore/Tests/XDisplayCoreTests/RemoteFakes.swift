import CryptoKit
import Foundation
import XDisplayProtocol
@testable import XDisplayCore

final class MemorySecrets: SecretStore {
    var items: [String: Data] = [:]
    var failWrites = false
    func secret(for deviceID: String) -> Data? { items[deviceID] }
    func setSecret(_ secret: Data, for deviceID: String) throws {
        if failWrites { throw DisplayError.failed("keychain") }
        items[deviceID] = secret
    }
    func deleteSecret(for deviceID: String) { items[deviceID] = nil }
}

@MainActor
final class FakeTransport: Transport {
    let channel: ChannelKind
    weak var delegate: TransportDelegate?
    private(set) var sent: [(ConnectionID, Data)] = []
    private(set) var closed: [ConnectionID] = []
    private var next: UInt64 = 1

    init(_ channel: ChannelKind = .lan) { self.channel = channel }

    func start() { delegate?.transport(self, didChange: .ready("fake")) }
    func stop() {}
    func send(_ data: Data, to id: ConnectionID) { sent.append((id, data)) }
    func close(_ id: ConnectionID) { closed.append(id) }

    func connect() -> ConnectionID {
        let id = ConnectionID(channel: channel, raw: next); next += 1
        delegate?.transport(self, didOpen: id)
        return id
    }

    func receive(_ data: Data, from id: ConnectionID) { delegate?.transport(self, didReceive: data, from: id) }
    func disconnect(_ id: ConnectionID) { delegate?.transport(self, didClose: id) }

    func drain(_ id: ConnectionID) -> [Data] {
        let mine = sent.filter { $0.0 == id }.map(\.1)
        sent.removeAll { $0.0 == id }
        return mine
    }
}

/// 扮演手机 / 手表的测试替身，使用与真实客户端相同的协议代码。
@MainActor
final class TestDevice {
    let info: DeviceInfo
    let transport: FakeTransport
    var conn: ConnectionID
    var secret: Data?
    var keys: SessionKeys? { secret.map(SessionKeys.init) }
    private var counter = 0

    init(kind: DeviceKind = .phone, id: String = "dev-1", transport: FakeTransport) {
        info = DeviceInfo(id: id, name: kind == .phone ? "iPhone" : "Apple Watch", kind: kind,
                          platform: kind == .phone ? .ios : .watchos)
        self.transport = transport
        conn = transport.connect()
    }

    /// 走完整配对流程。`code` 为 nil 时使用 Mac 显示的正确配对码。
    @discardableResult
    func pair(hub: RemoteHub, code: String? = nil) throws -> PairingOutcome {
        // 连接建立时 Mac 会下发 challenge；若配对码是之后才生成，则重连。
        var challenge = transport.drain(conn).compactMap { try? Wire.decode(PairChallenge.self, from: $0) }.first
        if challenge == nil {
            conn = transport.connect()
            challenge = transport.drain(conn).compactMap { try? Wire.decode(PairChallenge.self, from: $0) }.first
        }
        guard let ch = challenge, let macPk = Data(b64: ch.pk) else { return .noChallenge }
        let myKey = PairingCrypto.makeKeyPair()
        let myPk = myKey.publicKey.rawRepresentation
        let useCode = code ?? hub.pairing.offer?.code ?? "000000"
        let proof = PairingCrypto.proof(code: useCode, macPublicKey: macPk, devicePublicKey: myPk, deviceID: info.id)
        let req = PairRequest(dev: info, pk: myPk.b64(), proof: proof.b64())
        transport.receive(try Wire.encode(req), from: conn)
        guard let reply = transport.drain(conn).first else { return .noReply }
        if let ok = try? Wire.decode(PairOK.self, from: reply), ok.t == "pair.ok" {
            let s = try PairingCrypto.deriveSecret(privateKey: myKey, peerPublicKey: macPk, code: useCode, deviceID: info.id)
            let expected = PairingCrypto.confirm(secret: s, macPublicKey: macPk, devicePublicKey: myPk).b64()
            guard expected == ok.confirm else { return .badConfirm }
            secret = s
            return .paired
        }
        if let err = try? Wire.decode(PairError.self, from: reply) { return .rejected(err.code) }
        return .noReply
    }

    enum PairingOutcome: Equatable { case paired, rejected(String), noChallenge, noReply, badConfirm }

    func send(_ msg: WireMessage, now: Date = Date()) throws {
        let env = try keys!.seal(Wire.encode(msg), device: info.id, direction: .deviceToMac, now: now)
        transport.receive(try Wire.encode(env), from: conn)
    }

    func sendRaw(_ envelope: Envelope) throws { transport.receive(try Wire.encode(envelope), from: conn) }

    func inbox() throws -> [WireMessage] {
        try transport.drain(conn).compactMap { data in
            guard let env = try? Wire.decode(Envelope.self, from: data) else { return nil }
            return try Wire.decode(WireMessage.self, from: keys!.open(env, direction: .macToDevice))
        }
    }

    func command(_ c: Command) throws -> WireMessage? {
        counter += 1
        try send(.cmd(id: "r\(counter)", c))
        return try inbox().first { $0.t == "ack" }
    }
}

final class FakeActivityDetector: ActivityDetector {
    var status = ActivityStatus.idle
    func currentActivity() -> ActivityStatus { status }
}

@MainActor
struct RemoteHarness {
    let base: Harness
    let secrets = MemorySecrets()
    let transport: FakeTransport
    let pairing = PairingManager()
    let activity = FakeActivityDetector()
    let engine: ProximityEngine
    let hub: RemoteHub
    var controller: XDisplayController { base.controller }
    var clock: ManualScheduler { base.clock }

    init(displays: [PhysicalDisplay] = [.builtin, .dell, .lg], channel: ChannelKind = .lan,
         settings: ((inout AppSettings) -> Void)? = nil) {
        base = Harness(displays: displays, settings: settings)
        transport = FakeTransport(channel)
        engine = ProximityEngine(controller: base.controller, scheduler: base.clock, activityDetector: activity)
        hub = RemoteHub(controller: base.controller, engine: engine, pairing: pairing, secrets: secrets, scheduler: base.clock)
        hub.attach(transport)
        hub.start()
        hub.setTransportsEnabled(true)
    }

    /// 创建并配对一台设备。
    func pairedDevice(kind: DeviceKind = .phone, id: String = "dev-1") throws -> TestDevice {
        hub.pairing.begin()
        let d = TestDevice(kind: kind, id: id, transport: transport)
        guard try d.pair(hub: hub) == .paired else { throw DisplayError.failed("pairing failed") }
        return d
    }
}
