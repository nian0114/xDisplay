import Foundation
import Network
import XDisplayProtocol

// 用法：
//   xdisplay-testclient discover
//   xdisplay-testclient live-test '<xdisplay://pair?...>'   完整的无破坏性联调（配对、命令、近场、重放、篡改、解除配对）

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func report(_ ok: Bool, _ name: String, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    if !ok { failures += 1 }
}

// MARK: - 连接

/// 常驻读取循环 + 邮箱，避免超时后遗留的 receive 吞掉下一条消息。
final class Socket {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var inbox: [Data] = []

    init(host: String, port: UInt16) {
        task = URLSession.shared.webSocketTask(with: URL(string: "ws://\(host):\(port)\(XDProtocol.webSocketPath)")!)
        task.resume()
        pump()
    }

    private func pump() {
        task.receive { [weak self] result in
            guard let self, case .success(let m) = result else { return }
            let d: Data
            switch m {
            case .string(let s): d = Data(s.utf8)
            case .data(let x): d = x
            @unknown default: d = Data()
            }
            self.lock.lock(); self.inbox.append(d); self.lock.unlock()
            self.pump()
        }
    }

    func send(_ data: Data) async throws { try await task.send(.string(String(decoding: data, as: UTF8.self))) }

    func next(timeout: TimeInterval = 3) async -> Data? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            lock.lock()
            if !inbox.isEmpty { let d = inbox.removeFirst(); lock.unlock(); return d }
            lock.unlock()
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    func drain() { lock.lock(); inbox.removeAll(); lock.unlock() }
    func close() { task.cancel(with: .goingAway, reason: nil) }
}

/// 已配对的会话。
final class Session {
    let socket: Socket
    let info: DeviceInfo
    let keys: SessionKeys
    private var n = 0

    init(socket: Socket, info: DeviceInfo, secret: Data) {
        self.socket = socket; self.info = info; self.keys = SessionKeys(secret: secret)
    }

    func envelope(_ m: WireMessage, now: Date = Date()) throws -> Envelope {
        try keys.seal(Wire.encode(m), device: info.id, direction: .deviceToMac, now: now)
    }

    func send(_ m: WireMessage) async throws { try await socket.send(Wire.encode(envelope(m))) }

    /// 读取下一条解密后的消息；超时返回 nil。
    func read(timeout: TimeInterval = 3) async -> WireMessage? {
        guard let d = await socket.next(timeout: timeout),
              let env = try? Wire.decode(Envelope.self, from: d),
              let plain = try? keys.open(env, direction: .macToDevice),
              let msg = try? Wire.decode(WireMessage.self, from: plain) else { return nil }
        return msg
    }

    /// 读取直到满足条件（期间丢弃其他消息）。
    func read(timeout: TimeInterval = 4, _ match: (WireMessage) -> Bool) async -> WireMessage? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            guard let m = await read(timeout: max(0.1, end.timeIntervalSinceNow)) else { return nil }
            if match(m) { return m }
        }
        return nil
    }

    func command(_ c: Command) async throws -> WireMessage? {
        n += 1
        let id = "t\(n)"
        try await send(.cmd(id: id, c))
        return await read { $0.t == "ack" && $0.id == id }
    }

    func state() async throws -> StateSnapshot? {
        socket.drain()
        try await send(.hello(app: "testclient", channel: .lan))
        return await read { $0.t == "state" }?.s
    }
}

// MARK: - 配对

enum PairResult { case ok(Session), rejected(String), failed(String) }

func pair(_ url: PairingURL, host: String, code: String, kind: DeviceKind = .phone, id: String = UUID().uuidString) async throws -> PairResult {
    let socket = Socket(host: host, port: url.port)
    guard let raw = await socket.next(), let ch = try? Wire.decode(PairChallenge.self, from: raw) else { return .failed("没有收到 challenge") }
    guard let macPk = Data(b64: ch.pk) else { return .failed("challenge 公钥无效") }
    guard macPk == url.publicKey else { return .failed("challenge 公钥与二维码不一致（可能存在中间人）") }
    let key = PairingCrypto.makeKeyPair()
    let myPk = key.publicKey.rawRepresentation
    let info = DeviceInfo(id: id, name: "测试客户端", kind: kind, platform: .ios)
    let proof = PairingCrypto.proof(code: code, macPublicKey: macPk, devicePublicKey: myPk, deviceID: id)
    try await socket.send(Wire.encode(PairRequest(dev: info, pk: myPk.b64(), proof: proof.b64())))
    guard let reply = await socket.next() else { return .failed("配对无响应") }
    if let err = try? Wire.decode(PairError.self, from: reply), err.t == "pair.err" { socket.close(); return .rejected(err.code) }
    guard let ok = try? Wire.decode(PairOK.self, from: reply), ok.t == "pair.ok" else { return .failed("无法解析配对回复") }
    let secret = try PairingCrypto.deriveSecret(privateKey: key, peerPublicKey: macPk, code: code, deviceID: id)
    guard PairingCrypto.confirm(secret: secret, macPublicKey: macPk, devicePublicKey: myPk).b64() == ok.confirm else {
        return .failed("Mac 的确认码不匹配")
    }
    return .ok(Session(socket: socket, info: info, secret: secret))
}

// MARK: - Bonjour

func discover(seconds: Double = 4) async -> [(name: String, txt: [String: String])] {
    final class Box: @unchecked Sendable { var found: [(String, [String: String])] = [] }
    let box = Box()
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: XDProtocol.bonjourType, domain: nil), using: .tcp)
    browser.browseResultsChangedHandler = { results, _ in
        box.found = results.compactMap { r in
            guard case .service(let name, _, _, _) = r.endpoint else { return nil }
            var txt: [String: String] = [:]
            if case .bonjour(let rec) = r.metadata { for (k, v) in rec.dictionary { txt[k] = v } }
            return (name, txt)
        }
    }
    browser.start(queue: .global())
    try? await Task.sleep(for: .seconds(seconds))
    browser.cancel()
    return box.found.map { (name: $0.0, txt: $0.1) }
}

// MARK: - 联调脚本

func liveTest(urlString: String) async throws {
    guard let url = PairingURL(string: urlString) else { print("无效的配对链接"); exit(2) }
    let host = "127.0.0.1"
    print("目标 Mac：\(url.macName)（\(url.macID)）  \(url.host):\(url.port)\n")

    // 1. Bonjour
    let services = await discover()
    let mine = services.first { $0.txt["mac"] == url.macID }
    report(mine != nil, "Bonjour 发现 \(XDProtocol.bonjourType)", mine.map { "\($0.name) \($0.txt)" } ?? "发现 \(services.count) 个服务但没有匹配的 Mac")

    // 2. 错误配对码被拒绝，且不影响随后的正确配对
    let wrong = url.code == "000000" ? "000001" : "000000"
    if case .rejected(let c) = try await pair(url, host: host, code: wrong) { report(c == "bad_proof", "错误配对码被拒绝", c) }
    else { report(false, "错误配对码被拒绝") }

    // 3. 正确配对
    guard case .ok(let s) = try await pair(url, host: host, code: url.code, kind: .phone) else {
        report(false, "使用二维码中的配对码配对"); print("\n配对失败，无法继续"); exit(1)
    }
    report(true, "配对成功，且 Mac 的确认码校验通过（双向认证）")

    // 4. 配对码只能用一次
    if case .rejected(let c) = try await pair(url, host: host, code: url.code) { report(c == "not_pairing", "配对码一次有效", c) }
    else if case .failed(let m) = try await pair(url, host: host, code: url.code) { report(true, "配对码一次有效", m) }
    else { report(false, "配对码一次有效：旧配对码竟然还能用") }

    // 5. 加密会话与快照
    guard let st = try await s.state() else { report(false, "hello 后收到状态快照"); exit(1) }
    report(st.mac.id == url.macID && !st.displays.isEmpty, "hello 后收到状态快照", "\(st.displays.count) 台显示器，场景 \(st.scenes.map(\.name))")
    let originalAutomation = st.prox.automation

    // 6. 命令与状态推送（防休眠：无破坏性）
    let ack1 = try await s.command(.awakeSet(on: true, mode: "forever"))
    report(ack1?.ok == true, "命令 awake.set(on) 得到 ack")
    let push = await s.read { $0.t == "state" && $0.s?.awake.on == true }
    report(push != nil, "状态变化实时推送给设备")
    let ack2 = try await s.command(.awakeSet(on: false, mode: nil))
    report(ack2?.ok == true, "命令 awake.set(off) 得到 ack")
    report(try await s.command(.displaySet(id: "no-such-display", on: false))?.code == "not_found", "不存在的显示器返回 not_found")
    report(try await s.command(.proximity(ProximityPatch(threshold: 0)))?.code == "bad_request", "非法参数返回 bad_request")

    // 7. 近场上报与离座判定（先暂停自动化，避免真的断开你的显示器）
    _ = try await s.command(.proximity(ProximityPatch(automation: false)))
    for _ in 0..<3 { try await s.send(.prox(sensor: .phone, rssi: -50)); try await Task.sleep(for: .seconds(1)) }
    var snap = try await s.state()
    report(snap?.prox.sensors.first { $0.kind == "phone" }?.connected == true, "近场上报：Mac 识别到手机在座")
    let onlineBefore = snap?.displays.filter(\.online).count ?? -1
    print("      （停止上报，等待心跳超时 \(6) 秒…）")
    try await Task.sleep(for: .seconds(8))
    snap = try await s.state()
    report(snap?.prox.sensors.first { $0.kind == "phone" }?.connected == false, "停止上报后判定链路丢失")
    report(snap?.prox.phase == "away", "自动化暂停时进入 away 状态但不执行联动", snap?.prox.phase ?? "")
    report(snap?.displays.filter(\.online).count == onlineBefore, "显示器未被改动", "在线 \(onlineBefore) 台")
    for _ in 0..<4 { try await s.send(.prox(sensor: .phone, rssi: -45)); try await Task.sleep(for: .seconds(1)) }
    snap = try await s.state()
    report(snap?.prox.phase == "near", "RSSI 连续达标后回到在座状态", snap?.prox.phase ?? "")
    _ = try await s.command(.proximity(ProximityPatch(automation: originalAutomation)))

    // 8. 重放 / 篡改 / 冒充
    _ = try await s.command(.awakeSet(on: false, mode: nil))
    let captured = try s.envelope(.cmd(id: "replay", .awakeSet(on: true, mode: "forever")))
    try await s.socket.send(Wire.encode(captured))
    _ = await s.read { $0.t == "ack" && $0.id == "replay" }
    _ = try await s.command(.awakeSet(on: false, mode: nil))
    s.socket.drain()
    try await s.socket.send(Wire.encode(captured))   // 原样重放
    let replayed = await s.read(timeout: 1.5) { $0.t == "ack" && $0.id == "replay" }
    snap = try await s.state()
    report(replayed == nil && snap?.awake.on == false, "重放的命令被丢弃")

    var tampered = try s.envelope(.cmd(id: "tamper", .awakeSet(on: true, mode: nil)))
    var c = Data(b64: tampered.c)!; c[0] ^= 1; tampered.c = c.b64()
    try await s.socket.send(Wire.encode(tampered))
    report(await s.read(timeout: 1.5, { $0.id == "tamper" }) == nil, "被篡改的消息被丢弃")

    let stranger = SessionKeys(secret: Data(repeating: 7, count: 32))
    let forged = try stranger.seal(Wire.encode(WireMessage.cmd(id: "forge", .awakeSet(on: true, mode: nil))), device: s.info.id, direction: .deviceToMac)
    try await s.socket.send(Wire.encode(forged))
    report(await s.read(timeout: 1.5, { $0.id == "forge" }) == nil, "不知道密钥的人无法冒充已配对设备")

    let old = try s.envelope(.ping, now: Date().addingTimeInterval(-3600))
    try await s.socket.send(Wire.encode(old))
    let skew = await s.socket.next(timeout: 1.5).flatMap { String(data: $0, encoding: .utf8) }
    report(skew?.contains("clock_skew") == true, "过期时间戳被拒绝并返回 Mac 时间")

    // 9. 清理：解除配对
    report(try await s.command(.unpairSelf)?.ok == true, "设备主动解除配对")
    // Mac 在解除配对时会断开该设备的连接：发送失败或没有响应都说明访问权限已被收回。
    let afterUnpair: Bool
    do { try await s.send(.ping); afterUnpair = await s.read(timeout: 1.5) == nil } catch { afterUnpair = true }
    report(afterUnpair, "解除后连接被关闭且不再被响应")
    s.socket.close()

    print("\n\(failures == 0 ? "全部通过" : "有 \(failures) 项失败")")
    exit(failures == 0 ? 0 : 1)
}

// MARK: - 入口

let args = CommandLine.arguments
switch args.dropFirst().first {
case "discover":
    let r = await discover()
    if r.isEmpty { print("未发现 \(XDProtocol.bonjourType) 服务") }
    for s in r { print("\(s.name)  \(s.txt)") }
case "live-test":
    guard args.count > 2 else { print("用法：live-test '<xdisplay://pair?...>'"); exit(2) }
    try await liveTest(urlString: args[2])
default:
    print("用法：\n  xdisplay-testclient discover\n  xdisplay-testclient live-test '<配对链接>'")
}
