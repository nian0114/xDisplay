import Network
import XCTest
import XDisplayProtocol
@testable import XDisplayCore

/// 通过真实 WebSocket 与真实 LANServer 走完整条链路：配对 → 鉴权 → 命令 → 状态推送。
@MainActor
final class LANServerTests: XCTestCase {
    private func makeStack() async throws -> (RemoteHarness, LANServer) {
        let h = RemoteHarness()
        let server = LANServer(preferredPort: nil, serviceName: "test", txt: [:], advertise: false)
        h.hub.attach(server)
        server.start()
        for _ in 0..<100 where server.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(server.port, "LANServer 应当启动并取得端口")
        return (h, server)
    }

    private func connect(_ server: LANServer) -> URLSessionWebSocketTask {
        let t = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(server.port!)\(XDProtocol.webSocketPath)")!)
        t.resume()
        return t
    }

    struct Timeout: Error, CustomStringConvertible { let step: String; var description: String { "timeout waiting for \(step)" } }

    /// 带超时的接收：超时后放弃等待（URLSession 的 receive 不响应取消，所以不能放进任务组里等）。
    private func receive(_ t: URLSessionWebSocketTask, _ step: String = "message") async throws -> Data {
        var result: Result<URLSessionWebSocketTask.Message, Error>?
        Task { @MainActor in
            do { result = .success(try await t.receive()) } catch { result = .failure(error) }
        }
        for _ in 0..<100 {
            if let r = result {
                switch try r.get() {
                case .string(let s): return Data(s.utf8)
                case .data(let d): return d
                @unknown default: return Data()
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Timeout(step: step)
    }

    func testEndToEndPairingCommandAndPush() async throws {
        let (h, server) = try await makeStack()
        defer { server.stop() }
        let offer = h.hub.pairing.begin()

        let ws = connect(server)
        defer { ws.cancel(with: .goingAway, reason: nil) }

        // 1. 收到 challenge（与二维码里的公钥一致）
        let ch = try Wire.decode(PairChallenge.self, from: try await receive(ws, "challenge"))
        XCTAssertEqual(ch.pk, offer.publicKey.b64())
        XCTAssertEqual(ch.mac.id, h.controller.macID)

        // 2. 配对
        let macPk = Data(b64: ch.pk)!
        let key = PairingCrypto.makeKeyPair()
        let myPk = key.publicKey.rawRepresentation
        let info = DeviceInfo(id: "real-phone", name: "iPhone", kind: .phone, platform: .ios)
        let proof = PairingCrypto.proof(code: offer.code, macPublicKey: macPk, devicePublicKey: myPk, deviceID: info.id)
        try await ws.send(.string(String(decoding: try Wire.encode(PairRequest(dev: info, pk: myPk.b64(), proof: proof.b64())), as: UTF8.self)))
        let ok = try Wire.decode(PairOK.self, from: try await receive(ws, "pair.ok"))
        let secret = try PairingCrypto.deriveSecret(privateKey: key, peerPublicKey: macPk, code: offer.code, deviceID: info.id)
        XCTAssertEqual(ok.confirm, PairingCrypto.confirm(secret: secret, macPublicKey: macPk, devicePublicKey: myPk).b64())
        XCTAssertEqual(h.controller.devices.map(\.id), ["real-phone"])

        // 3. 加密通道：hello → state
        let keys = SessionKeys(secret: secret)
        func send(_ m: WireMessage) async throws {
            let env = try keys.seal(Wire.encode(m), device: info.id, direction: .deviceToMac)
            try await ws.send(.string(String(decoding: try Wire.encode(env), as: UTF8.self)))
        }
        func read(_ step: String) async throws -> WireMessage {
            let env = try Wire.decode(Envelope.self, from: try await receive(ws, step))
            return try Wire.decode(WireMessage.self, from: keys.open(env, direction: .macToDevice))
        }
        try await send(.hello(app: "test", channel: .lan))
        let state = try await read("state after hello")
        XCTAssertEqual(state.t, "state")
        XCTAssertEqual(state.s?.displays.count, 3)

        // 4. 命令 → ack → 状态推送
        try await send(.cmd(id: "c1", .displaySet(id: "dell", on: false)))
        try await Task.sleep(for: .milliseconds(100))
        h.clock.advance(1)   // Hub 使用手动时钟：让 100ms 的推送合并计时器到期
        var gotAck = false, gotPush = false
        for _ in 0..<4 where !(gotAck && gotPush) {
            let m = try await read("ack/push (ack=\(gotAck) push=\(gotPush))")
            if m.t == "ack", m.id == "c1" { gotAck = m.ok == true }
            if m.t == "state", m.s?.displays.first(where: { $0.id == "dell" })?.online == false { gotPush = true }
        }
        XCTAssertTrue(gotAck, "应收到成功 ack")
        XCTAssertTrue(gotPush, "状态变化应推送给在线设备")
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
    }

    func testUnauthenticatedGarbageDoesNotAffectAndServerSurvives() async throws {
        let (h, server) = try await makeStack()
        defer { server.stop() }
        let ws = connect(server)
        defer { ws.cancel(with: .goingAway, reason: nil) }
        try await ws.send(.string("{\"dev\":\"x\",\"ts\":1}"))
        try await ws.send(.string("garbage"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(h.controller.externalOnlineCount, 2)

        // 服务仍可接受新的连接
        h.hub.pairing.begin()
        let ws2 = connect(server)
        defer { ws2.cancel(with: .goingAway, reason: nil) }
        let ch = try Wire.decode(PairChallenge.self, from: try await receive(ws2))
        XCTAssertEqual(ch.t, "pair.challenge")
    }

    func testClosingSocketNotifiesHub() async throws {
        let (h, server) = try await makeStack()
        defer { server.stop() }
        h.hub.pairing.begin()
        let ws = connect(server)
        _ = try await receive(ws)
        ws.cancel(with: .goingAway, reason: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(h.hub.onlineDeviceIDs.isEmpty)
    }

    func testPortFallbackWhenPreferredIsBusy() async throws {
        let first = LANServer(preferredPort: nil, serviceName: "a", txt: [:], advertise: false)
        let h1 = RemoteHarness(); h1.hub.attach(first); first.start()
        for _ in 0..<100 where first.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        defer { first.stop() }
        let busy = try XCTUnwrap(first.port)

        let second = LANServer(preferredPort: busy, serviceName: "b", txt: [:], advertise: false)
        let h2 = RemoteHarness(); h2.hub.attach(second); second.start()
        defer { second.stop() }
        for _ in 0..<150 where second.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(second.port)
        XCTAssertNotEqual(second.port, busy, "首选端口被占用时应自动换端口")
    }

    func testLocalAddressClassification() {
        func v4(_ s: String) -> NWEndpoint { .hostPort(host: .ipv4(IPv4Address(s)!), port: 1) }
        func v6(_ s: String) -> NWEndpoint { .hostPort(host: .ipv6(IPv6Address(s)!), port: 1) }
        for ok in ["127.0.0.1", "10.1.2.3", "192.168.0.8", "172.16.0.1", "172.31.255.1", "169.254.1.1"] {
            XCTAssertTrue(LANServer.isLocal(v4(ok)), ok)
        }
        for bad in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "100.64.0.1", "1.1.1.1"] {
            XCTAssertFalse(LANServer.isLocal(v4(bad)), bad)
        }
        XCTAssertTrue(LANServer.isLocal(v6("::1")))
        XCTAssertTrue(LANServer.isLocal(v6("fe80::1")))
        XCTAssertTrue(LANServer.isLocal(v6("fd12:3456::1")))
        XCTAssertTrue(LANServer.isLocal(v6("::ffff:192.168.1.5")))
        XCTAssertFalse(LANServer.isLocal(v6("2001:4860:4860::8888")))
        XCTAssertFalse(LANServer.isLocal(v6("::ffff:8.8.8.8")))
        XCTAssertFalse(LANServer.isLocal(.hostPort(host: .name("example.com", nil), port: 1)))
    }
}
