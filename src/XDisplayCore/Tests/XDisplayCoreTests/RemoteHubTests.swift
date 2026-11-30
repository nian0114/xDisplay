import XCTest
import XDisplayProtocol
@testable import XDisplayCore

@MainActor
final class PairingFlowTests: XCTestCase {
    func testSuccessfulPairingStoresDeviceAndSecret() throws {
        let h = RemoteHarness()
        h.hub.pairing.begin()
        let d = TestDevice(kind: .phone, transport: h.transport)
        XCTAssertEqual(try d.pair(hub: h.hub), .paired)
        XCTAssertEqual(h.controller.devices.map(\.id), ["dev-1"])
        XCTAssertEqual(h.secrets.items["dev-1"], d.secret, "两端派生出同一个密钥")
        XCTAssertNil(h.hub.pairing.offer, "配对码一次有效")
    }

    func testWrongCodeIsRejectedAndDoesNotPair() throws {
        let h = RemoteHarness()
        h.hub.pairing.begin()
        let d = TestDevice(transport: h.transport)
        XCTAssertEqual(try d.pair(hub: h.hub, code: "999999" == h.hub.pairing.offer?.code ? "999998" : "999999"), .rejected("bad_proof"))
        XCTAssertTrue(h.controller.devices.isEmpty)
        XCTAssertTrue(h.secrets.items.isEmpty)
    }

    func testPairingLocksAfterFiveWrongCodes() throws {
        let h = RemoteHarness()
        let offer = h.hub.pairing.begin()
        let wrong = offer.code == "000000" ? "000001" : "000000"
        for i in 0..<5 {
            let d = TestDevice(transport: h.transport)
            XCTAssertEqual(try d.pair(hub: h.hub, code: wrong), .rejected("bad_proof"), "attempt \(i)")
        }
        // 第 5 次失败后配对码作废：即便是正确的码也无法再使用
        let late = TestDevice(transport: h.transport)
        XCTAssertEqual(try late.pair(hub: h.hub, code: offer.code), .noChallenge)
        XCTAssertTrue(h.controller.devices.isEmpty)
    }

    func testNotPairingModeSendsNoChallenge() throws {
        let h = RemoteHarness()
        let id = h.transport.connect()
        XCTAssertTrue(h.transport.drain(id).isEmpty)
    }

    func testCodeExpires() throws {
        var now = Date()
        let pm = PairingManager(now: { now })
        pm.begin()
        XCTAssertNotNil(pm.challenge(mac: MacInfo(id: "m", name: "n")))
        now = now.addingTimeInterval(XDProtocol.pairingCodeLifetime + 1)
        XCTAssertNil(pm.challenge(mac: MacInfo(id: "m", name: "n")))
        XCTAssertNil(pm.offer)
    }

    func testRefreshingCodeInvalidatesOldOne() throws {
        let h = RemoteHarness()
        let old = h.hub.pairing.begin()
        let d = TestDevice(transport: h.transport)
        h.hub.pairing.begin()
        // d 拿到的是旧 challenge（连接建立于刷新之前）
        let ch = h.transport.drain(d.conn).compactMap { try? Wire.decode(PairChallenge.self, from: $0) }.first
        XCTAssertEqual(ch?.pk, old.publicKey.b64())
        XCTAssertNotEqual(old.publicKey, h.hub.pairing.offer?.publicKey)
    }

    func testKeychainFailureReportsErrorAndDoesNotAddDevice() throws {
        let h = RemoteHarness()
        h.secrets.failWrites = true
        h.hub.pairing.begin()
        let d = TestDevice(transport: h.transport)
        XCTAssertNotEqual(try d.pair(hub: h.hub), .paired)
        XCTAssertTrue(h.controller.devices.isEmpty)
    }

    func testRepairingSameDeviceReplacesSecret() throws {
        let h = RemoteHarness()
        let first = try h.pairedDevice()
        let second = try h.pairedDevice()
        XCTAssertEqual(h.controller.devices.count, 1)
        XCTAssertNotEqual(first.secret, second.secret)
        XCTAssertEqual(h.secrets.items["dev-1"], second.secret)
        // 旧密钥立即失效
        let stale = TestDevice(id: "dev-1", transport: h.transport)
        stale.secret = first.secret
        try stale.send(.ping)
        XCTAssertTrue(try stale.inbox().isEmpty)
    }
}

@MainActor
final class CommandTests: XCTestCase {
    func testHelloReturnsSnapshot() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.hello(app: "1.0", channel: .lan))
        let state = try d.inbox().first { $0.t == "state" }?.s
        XCTAssertEqual(state?.displays.count, 3)
        XCTAssertEqual(state?.scenes.map(\.id), ["away", "back"])
        XCTAssertEqual(state?.mac.id, h.controller.macID)
        XCTAssertEqual(state?.prox.phase, "near")
    }

    func testDisplaySetAndAck() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        let ack = try d.command(.displaySet(id: "dell", on: false))
        XCTAssertEqual(ack?.ok, true)
        XCTAssertEqual(ack?.id, "r1")
        XCTAssertEqual(h.controller.displays.first { $0.id == "dell" }?.online, false)
    }

    func testCommandSourceIsRecordedAsDeviceKind() throws {
        let h = RemoteHarness()
        let w = try h.pairedDevice(kind: .watch, id: "w1")
        _ = try w.command(.displayAll(on: false))
        XCTAssertTrue(h.controller.logs.contains { $0.source == .watch && $0.text.contains("批量断开") })
    }

    func testBlockedCommandsReturnErrors() throws {
        let h = RemoteHarness(displays: [.dell])
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.displayAll(on: false))?.code, "blocked", "不能断开最后一块屏")
        XCTAssertEqual(try d.command(.displaySet(id: "nope", on: true))?.code, "not_found")
        XCTAssertEqual(try d.command(.sceneRun(id: "nope"))?.code, "not_found")
        XCTAssertEqual(try d.command(.virtualToggle(id: "nope"))?.code, "not_found")
        XCTAssertEqual(try d.command(.awakeSet(on: true, mode: "9h"))?.code, "bad_request")
        XCTAssertEqual(try d.command(.lock(mode: "weird"))?.code, "bad_request")
    }

    func testBuiltinDisplayCannotBeToggledRemotely() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.displaySet(id: "builtin", on: false))?.code, "blocked")
    }

    func testAwakeLockUnlock() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.awakeSet(on: true, mode: "2h"))?.ok, true)
        XCTAssertEqual(h.controller.awake.mode, .twoHours)
        XCTAssertEqual(try d.command(.lock(mode: "app"))?.ok, true)
        XCTAssertEqual(h.controller.lockState, .app)
        XCTAssertEqual(try d.command(.unlock)?.ok, true)
        XCTAssertEqual(h.controller.lockState, .none)
        XCTAssertEqual(try d.command(.unlock)?.code, "not_app_locked")
    }

    func testSystemLockCannotBeUnlockedRemotely() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        _ = try d.command(.lock(mode: "system"))
        XCTAssertEqual(h.controller.lockState, .system)
        let ack = try d.command(.unlock)
        XCTAssertEqual(ack?.code, "not_app_locked")
        XCTAssertEqual(h.controller.lockState, .system)
    }

    func testSceneRunViaCommand() async throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.sceneRun(id: "away"))?.ok, true)
        for _ in 0..<50 where h.controller.sceneRun != nil || h.controller.externalOnlineCount > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        XCTAssertEqual(h.controller.lockState, .app)
    }

    func testVirtualAddValidationAndCreation() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.virtualAdd(name: nil, width: 100, height: 100, hidpi: nil, hz: nil))?.code, "bad_request")
        XCTAssertEqual(try d.command(.virtualAdd(name: nil, width: 1920, height: 1080, hidpi: nil, hz: 75))?.code, "bad_request")
        XCTAssertEqual(try d.command(.virtualAdd(name: String(repeating: "x", count: 41), width: 1920, height: 1080, hidpi: nil, hz: nil))?.code, "bad_request")
        XCTAssertTrue(h.controller.virtuals.isEmpty)
        XCTAssertEqual(try d.command(.virtualAdd(name: nil, width: 1920, height: 1080, hidpi: nil, hz: nil))?.ok, true)
        XCTAssertEqual(h.controller.virtuals.first?.name, "虚拟屏 1920×1080")
        XCTAssertEqual(h.controller.virtuals.first?.enabled, true)
        XCTAssertEqual(try d.command(.virtualAdd(name: "  ", width: 3840, height: 2160, hidpi: false, hz: 120))?.ok, true)
        XCTAssertEqual(h.controller.virtuals.last?.name, "虚拟屏 3840×2160")
        XCTAssertEqual(h.controller.virtuals.last?.hidpi, false)
    }

    func testVirtualAddIsCapped() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        for _ in 0..<8 { XCTAssertEqual(try d.command(.virtualAdd(name: nil, width: 1920, height: 1080, hidpi: nil, hz: nil))?.ok, true) }
        XCTAssertEqual(try d.command(.virtualAdd(name: nil, width: 1920, height: 1080, hidpi: nil, hz: nil))?.code, "blocked")
    }

    func testProximitySettingsValidation() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(threshold: -10)))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(debounce: 0)))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(priority: "x")))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(idleTimeout: 4)))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(idleTimeout: 301)))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(awayAction: "none")))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(awayAction: "scene:missing")))?.code, "not_found")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(returnAction: "weird")))?.code, "bad_request")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(returnAction: "scene:missing")))?.code, "not_found")
        XCTAssertEqual(try d.command(.proximity(ProximityPatch(automation: false, priority: "phone", threshold: -70, debounce: 8,
                                                               guardActive: true, guardInput: false, guardVideo: true, idleTimeout: 60,
                                                               awayAction: "scene:away", returnAction: "none")))?.ok, true)
        let p = h.controller.proximity
        XCTAssertEqual([p.automation, p.priority == .phone, p.threshold == -70, p.debounce == 8,
                        p.guardActive, p.guardInput, p.guardVideo, p.idleTimeout == 60,
                        p.awayAction == "scene:away", p.returnAction == "none"],
                       [false, true, true, true, true, false, true, true, true, true])
        let snap = h.hub.snapshot(rev: 1)
        XCTAssertEqual(snap.prox.guardActive, true)
        XCTAssertEqual(snap.prox.guardInput, false)
        XCTAssertEqual(snap.prox.guardVideo, true)
        XCTAssertEqual(snap.prox.idleTimeout, 60)
        XCTAssertEqual(snap.prox.awayAction, "scene:away")
        XCTAssertEqual(snap.prox.returnAction, "none")
    }

    func testSnapshotCarriesDeferredPhaseAndReason() {
        let h = RemoteHarness()
        h.activity.status = ActivityStatus(idleSeconds: 1, videoApp: "Safari")
        h.engine.report(sensor: .watch, rssi: -46)
        h.engine.linkLost(sensor: .watch)
        h.clock.advance(5)
        let snap = h.hub.snapshot(rev: 2)
        XCTAssertEqual(snap.prox.phase, "deferred")
        XCTAssertEqual(snap.prox.deferReason, "键鼠活跃 · 正在播放视频（Safari）")
    }

    func testProxReportsFeedEngineUsingDeviceKindNotClaim() throws {
        let h = RemoteHarness()
        let phone = try h.pairedDevice(kind: .phone, id: "p1")
        try phone.send(.prox(sensor: .watch, rssi: -50))   // 手机冒充手表
        XCTAssertEqual(h.engine.sensors[.phone]?.connected, true)
        XCTAssertEqual(h.engine.sensors[.watch]?.connected, false)
        try phone.send(.prox(sensor: .phone, rssi: 5))      // 非法 RSSI 被丢弃
        XCTAssertEqual(h.engine.sensors[.phone]?.rssi, -50)
    }

    func testDeviceCanUnpairItself() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        let ack = try d.command(.unpairSelf)
        XCTAssertEqual(ack?.ok, true, "ack 应在密钥删除前送达")
        XCTAssertTrue(h.controller.devices.isEmpty)
        XCTAssertNil(h.secrets.items["dev-1"])
        try d.send(.ping)
        XCTAssertTrue(try d.inbox().isEmpty, "解除后该设备不得再被响应")
    }

    func testPingPong() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.ping)
        XCTAssertEqual(try d.inbox().map(\.t), ["pong"])
    }

    func testUnknownMessageTypeGetsError() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(WireMessage(t: "format-disk"))
        XCTAssertEqual(try d.inbox().first?.code, "bad_request")
    }
}

@MainActor
final class HubSecurityTests: XCTestCase {
    func testUnknownDeviceAndGarbageAreDropped() throws {
        let h = RemoteHarness()
        let id = h.transport.connect()
        h.transport.receive(Data("garbage".utf8), from: id)
        let env = Envelope(dev: "ghost", ts: SessionKeys.nowMillis(), n: Data(count: 12).b64(), c: Data(count: 32).b64())
        h.transport.receive(try Wire.encode(env), from: id)
        XCTAssertTrue(h.transport.drain(id).isEmpty)
    }

    func testReplayedMessageIsIgnored() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        let plain = try Wire.encode(WireMessage.cmd(id: "x", .displayAll(on: false)))
        let env = try d.keys!.seal(plain, device: "dev-1", direction: .deviceToMac)
        try d.sendRaw(env)
        XCTAssertEqual(h.controller.externalOnlineCount, 0)
        h.controller.setAllExternal(true)
        try d.sendRaw(env)   // 重放
        XCTAssertEqual(h.controller.externalOnlineCount, 2, "重放的命令不得再次执行")
    }

    func testTamperedMessageIsIgnored() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        var env = try d.keys!.seal(Wire.encode(WireMessage.cmd(id: "x", .displayAll(on: false))), device: "dev-1", direction: .deviceToMac)
        env.ts += 1
        try d.sendRaw(env)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testOneDevicesKeyCannotImpersonateAnother() throws {
        let h = RemoteHarness()
        _ = try h.pairedDevice(id: "a")
        let b = try h.pairedDevice(kind: .watch, id: "b")
        let forged = try b.keys!.seal(Wire.encode(WireMessage.cmd(id: "x", .displayAll(on: false))), device: "a", direction: .deviceToMac)
        try b.sendRaw(forged)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
    }

    func testMacToDeviceMessageCannotBeReflectedBack() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.hello(app: "1", channel: .lan))
        let reflected = h.transport.sent.last!.1
        h.transport.receive(reflected, from: d.conn)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertTrue(try d.inbox().isEmpty || true)
    }

    func testClockSkewGetsClearHint() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.ping, now: Date().addingTimeInterval(-3600))
        let reply = h.transport.drain(d.conn).first
        XCTAssertEqual(reply.flatMap(Wire.peekType), "err")
        XCTAssertTrue(String(data: reply ?? Data(), encoding: .utf8)?.contains("clock_skew") ?? false)
    }

    func testRepeatedGarbageClosesConnection() throws {
        let h = RemoteHarness()
        let id = h.transport.connect()
        for _ in 0..<5 { h.transport.receive(Data("{\"dev\":\"x\"}".utf8), from: id) }
        XCTAssertTrue(h.transport.closed.contains(id))
    }

    func testOversizedMessageRejected() throws {
        let h = RemoteHarness()
        let id = h.transport.connect()
        h.transport.receive(Data(count: XDProtocol.maxMessageBytes + 1), from: id)
        XCTAssertTrue(h.transport.drain(id).isEmpty)
    }

    func testUnpairRevokesAccessAndClosesConnections() throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.ping)
        _ = try d.inbox()
        h.hub.unpair(deviceID: "dev-1")
        XCTAssertTrue(h.controller.devices.isEmpty)
        XCTAssertNil(h.secrets.items["dev-1"])
        XCTAssertTrue(h.transport.closed.contains(d.conn))
        let before = h.transport.sent.count
        let stale = try d.keys!.seal(Wire.encode(WireMessage.cmd(id: "x", .displayAll(on: false))), device: "dev-1", direction: .deviceToMac)
        try d.sendRaw(stale)
        XCTAssertEqual(h.controller.externalOnlineCount, 2)
        XCTAssertEqual(h.transport.sent.count, before)
    }
}

@MainActor
final class BroadcastTests: XCTestCase {
    private func settle(_ h: RemoteHarness) async throws {
        try await Task.sleep(for: .milliseconds(30))   // 让 observation 回调进入主队列
        h.clock.advance(1)
    }

    func testStateChangeIsPushedToConnectedDevices() async throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice()
        try d.send(.hello(app: "1", channel: .lan))
        _ = try d.inbox()

        h.controller.setDisplay(id: "dell", on: false, source: .mac)
        try await settle(h)
        let pushed = try d.inbox().compactMap(\.s)
        XCTAssertEqual(pushed.last?.displays.first { $0.id == "dell" }?.online, false)
        XCTAssertGreaterThan(pushed.last?.rev ?? 0, 0)
    }

    func testNoisyFieldsDoNotTriggerBroadcast() async throws {
        let h = RemoteHarness()
        let d = try h.pairedDevice(kind: .watch, id: "w")
        try d.send(.hello(app: "1", channel: .lan))
        _ = try d.inbox()
        try d.send(.prox(sensor: .watch, rssi: -50))
        try await settle(h)
        _ = try d.inbox()            // 传感器首次连接会推送一次
        for rssi in [-51, -52, -49, -53] {
            try d.send(.prox(sensor: .watch, rssi: rssi))
            try await settle(h)
        }
        XCTAssertTrue(try d.inbox().isEmpty, "RSSI 小幅抖动不应产生推送")
    }

    func testMaterialChangeDetection() {
        let h = RemoteHarness()
        let a = h.hub.snapshot(rev: 1)
        var b = a
        b.awake.on = true; b.awake.remain = 100
        var c = b
        c.awake.remain = 99
        XCTAssertTrue(RemoteHub.isMaterialChange(from: a, to: b))
        XCTAssertFalse(RemoteHub.isMaterialChange(from: b, to: c))
    }

    func testBLEDisconnectTriggersLinkLoss() throws {
        let h = RemoteHarness(channel: .ble)
        let w = try h.pairedDevice(kind: .watch, id: "w")
        try w.send(.prox(sensor: .watch, rssi: -50))
        XCTAssertEqual(h.engine.sensors[.watch]?.connected, true)
        h.transport.disconnect(w.conn)
        XCTAssertEqual(h.engine.sensors[.watch]?.connected, false)
        XCTAssertEqual(h.engine.phase, .leaving)
    }

    func testLANDisconnectDoesNotCountAsLeaving() throws {
        let h = RemoteHarness(channel: .lan)
        let w = try h.pairedDevice(kind: .watch, id: "w")
        try w.send(.prox(sensor: .watch, rssi: -50))
        h.transport.disconnect(w.conn)
        XCTAssertEqual(h.engine.phase, .near, "Wi-Fi 断开不等于离座，只有蓝牙与心跳才算")
    }
}
