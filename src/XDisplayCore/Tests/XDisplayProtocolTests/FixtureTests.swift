import XCTest
@testable import XDisplayProtocol

/// 生成并校验与其他平台共享的报文夹具（docs/fixtures/wire-messages.json）。
/// Kotlin 测试读取同一份文件，保证两端 JSON 格式一致。
/// 更新夹具：`XD_UPDATE_FIXTURES=1 swift test --filter FixtureTests`
final class FixtureTests: XCTestCase {
    private var fixtureURL: URL {
        var u = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { u.deleteLastPathComponent() }
        return u.appendingPathComponent("docs/fixtures/wire-messages.json")
    }

    private func samples() throws -> [String: Any] {
        let mac = MacInfo(id: "53f2cf28", name: "Nian的MacBook")
        let dev = DeviceInfo(id: "dev-1", name: "Pixel", kind: .phone, platform: .android)
        let snapshot = StateSnapshot(
            rev: 7, mac: mac,
            displays: [
                .init(id: "builtin", name: "内建显示器", conn: "内置", res: "3024 × 1964 · 120Hz", builtin: true, online: true),
                .init(id: "uuid-1", name: "DELL U2518D", conn: "外接", res: "2560 × 1440 · 60Hz", builtin: false, online: false),
            ],
            virtuals: [.init(id: "v1", name: "挂机虚拟屏", res: "3840 × 2160", hz: 60, hidpi: true, enabled: true)],
            awake: .init(on: true, mode: "2h", remain: 7100),
            lock: "app", lockMode: "app",
            scenes: [
                .init(id: "away", name: "AI 离座挂机", icon: "moon", shortcut: "⌥⇧A", custom: false),
                .init(id: "custom_1", name: "会议", icon: "shield", shortcut: nil, custom: true),
            ],
            sceneRun: .init(id: "away", index: 2),
            prox: .init(automation: true, autoLock: false, watchProximity: true, priority: "watch", threshold: -60, debounce: 5,
                        guardActive: true, guardInput: true, guardVideo: true, idleTimeout: 30,
                        awayAction: "scene:away", returnAction: "scene:back",
                        phase: "leaving", countdown: 3, deferReason: nil,
                        sensors: [.init(kind: "watch", connected: true, rssi: -46), .init(kind: "phone", connected: false, rssi: nil)])
        )
        let bare = StateSnapshot(
            rev: 0, mac: mac, displays: [], virtuals: [],
            awake: .init(on: false, mode: "forever", remain: nil), lock: "none", lockMode: "system", scenes: [], sceneRun: nil,
            prox: .init(automation: false, autoLock: true, watchProximity: false, priority: "any", threshold: -85, debounce: 60,
                        guardActive: false, guardInput: false, guardVideo: false, idleTimeout: 60,
                        awayAction: "default", returnAction: "none",
                        phase: "deferred", countdown: 0, deferReason: "正在播放视频（Google Chrome）", sensors: [])
        )
        var ack = WireMessage.ack(id: "r1", ok: false, code: "blocked", err: "不能断开最后一块屏")
        ack.ok = false
        let encodables: [(String, Data)] = [
            ("pair.challenge", try Wire.encode(PairChallenge(mac: mac, pk: "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw="))),
            ("pair.req", try Wire.encode(PairRequest(dev: dev, pk: "WGmv9FBUlzLLqu1eXfmzCm2jHLDldCutWtShp2jxpns=", proof: "viKdrgWJoadYUo0WAIOoE+UpJtAo/72odE5bI9aW44o="))),
            ("pair.ok", try Wire.encode(PairOK(mac: mac, confirm: "Xg9tXI7kvmQFUQSyhgyWWhJ0xcIxri7mfMTBGdWOmsU="))),
            ("pair.err", try Wire.encode(PairError(code: "bad_proof", msg: "配对码不正确"))),
            ("hello", try Wire.encode(WireMessage.hello(app: "1.0", channel: .ble))),
            ("ping", try Wire.encode(WireMessage.ping)),
            ("prox", try Wire.encode(WireMessage.prox(sensor: .watch, rssi: -52))),
            ("ack", try Wire.encode(ack)),
            ("ack.ok", try Wire.encode(WireMessage.ack(id: "r2", ok: true))),
            ("state", try Wire.encode(WireMessage.state(snapshot))),
            ("state.bare", try Wire.encode(WireMessage.state(bare))),
            ("cmd.state.get", try Wire.encode(WireMessage.cmd(id: "a", .stateGet))),
            ("cmd.display.set", try Wire.encode(WireMessage.cmd(id: "b", .displaySet(id: "uuid-1", on: false)))),
            ("cmd.display.all", try Wire.encode(WireMessage.cmd(id: "c", .displayAll(on: true)))),
            ("cmd.awake.set", try Wire.encode(WireMessage.cmd(id: "d", .awakeSet(on: true, mode: "4h")))),
            ("cmd.lock", try Wire.encode(WireMessage.cmd(id: "e", .lock(mode: "system")))),
            ("cmd.unlock", try Wire.encode(WireMessage.cmd(id: "f", .unlock))),
            ("cmd.scene.run", try Wire.encode(WireMessage.cmd(id: "g", .sceneRun(id: "away")))),
            ("cmd.virtual.toggle", try Wire.encode(WireMessage.cmd(id: "h", .virtualToggle(id: "v1")))),
            ("cmd.virtual.add", try Wire.encode(WireMessage.cmd(id: "i", .virtualAdd(name: "测试", width: 1920, height: 1080, hidpi: false, hz: 120)))),
            ("cmd.virtual.add.min", try Wire.encode(WireMessage.cmd(id: "j", .virtualAdd(name: nil, width: 3840, height: 2160, hidpi: nil, hz: nil)))),
            ("cmd.prox.settings", try Wire.encode(WireMessage.cmd(id: "k", .proximity(ProximityPatch(automation: false, autoLock: true, watchProximity: false, priority: "phone", threshold: -70, debounce: 10, guardActive: true, guardInput: true, guardVideo: false, idleTimeout: 45, awayAction: "scene:away", returnAction: "none"))))),
            ("cmd.device.unpair", try Wire.encode(WireMessage.cmd(id: "l", .unpairSelf))),
        ]
        var out: [String: Any] = [:]
        for (name, data) in encodables { out[name] = try JSONSerialization.jsonObject(with: data) }
        return out
    }

    func testFixtureMatchesSwiftEncoding() throws {
        let current = try samples()
        if ProcessInfo.processInfo.environment["XD_UPDATE_FIXTURES"] != nil {
            try FileManager.default.createDirectory(at: fixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: current, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: fixtureURL)
            return
        }
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any]
        XCTAssertEqual(NSDictionary(dictionary: stored ?? [:]), NSDictionary(dictionary: current),
                       "报文格式已变化：确认这是有意的改动后，用 XD_UPDATE_FIXTURES=1 更新夹具，并同步 Kotlin / 文档")
    }

    /// 夹具里的每条消息都必须能被 Swift 自己解码（防止夹具被手工改坏）。
    func testFixtureDecodes() throws {
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
        for (name, obj) in stored where name.hasPrefix("cmd.") || ["hello", "ping", "prox", "ack", "ack.ok", "state", "state.bare"].contains(name) {
            let data = try JSONSerialization.data(withJSONObject: obj)
            XCTAssertNoThrow(try Wire.decode(WireMessage.self, from: data), name)
        }
    }

    func testLegacyProximitySnapshotDecodesWithGuardDefaults() throws {
        let legacy = """
        {"automation":true,"autoLock":true,"watchProximity":true,"priority":"watch","threshold":-60,"debounce":5,"phase":"near","countdown":0,"sensors":[]}
        """
        let prox = try Wire.decode(StateSnapshot.Proximity.self, from: Data(legacy.utf8))
        XCTAssertTrue(prox.guardActive)
        XCTAssertTrue(prox.guardInput)
        XCTAssertTrue(prox.guardVideo)
        XCTAssertEqual(prox.idleTimeout, 30)
        XCTAssertEqual(prox.awayAction, "default")
        XCTAssertEqual(prox.returnAction, "default")
        XCTAssertNil(prox.deferReason)
    }
}
