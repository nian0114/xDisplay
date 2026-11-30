import Foundation
import Observation
import XDisplayProtocol

/// 汇聚所有传输通道（局域网、BLE）：配对握手、鉴权解密、命令执行、状态广播。
@MainActor
@Observable
public final class RemoteHub: TransportDelegate {
    public private(set) var channelStatus: [ChannelKind: ChannelStatus] = [.lan: .stopped, .ble: .stopped]
    /// 当前已通过鉴权、仍在线的设备 ID。
    public private(set) var onlineDeviceIDs: Set<String> = []

    public let pairing: PairingManager
    public let engine: ProximityEngine

    @ObservationIgnored private let controller: XDisplayController
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let scheduler: Scheduler
    @ObservationIgnored private var transports: [ChannelKind: Transport] = [:]
    @ObservationIgnored private var connections: [ConnectionID: Connection] = [:]
    @ObservationIgnored private var keyCache: [String: SessionKeys] = [:]
    @ObservationIgnored private let replay = ReplayGuard()
    @ObservationIgnored private var rev = 0
    @ObservationIgnored private var lastSent: StateSnapshot?
    @ObservationIgnored private var publishPending = false
    @ObservationIgnored private var tracking = false

    private struct Connection {
        var deviceID: String?
        var failures = 0
        var challenged = false
    }

    public init(controller: XDisplayController, engine: ProximityEngine, pairing: PairingManager,
                secrets: SecretStore, scheduler: Scheduler = TimerScheduler()) {
        self.controller = controller
        self.engine = engine
        self.pairing = pairing
        self.secrets = secrets
        self.scheduler = scheduler
    }

    // MARK: - 通道

    public func attach(_ transport: Transport) {
        transports[transport.channel] = transport
        transport.delegate = self
    }

    /// 启动近场引擎与状态观察。通道是否监听由 `setTransportsEnabled` 单独控制。
    public func start() {
        engine.start()
        trackState()
    }

    public func stop() {
        engine.stop()
        setTransportsEnabled(false)
    }

    /// 开启 / 关闭全部通道。关闭后不监听端口、不广播蓝牙，已有连接被断开。
    public func setTransportsEnabled(_ on: Bool) {
        transports.values.forEach { on ? $0.start() : $0.stop() }
    }

    public func status(of channel: ChannelKind) -> ChannelStatus { channelStatus[channel] ?? .stopped }

    // MARK: - 设备管理

    /// 解除配对：删除密钥并断开该设备的所有连接。
    public func unpair(deviceID: String) {
        secrets.deleteSecret(for: deviceID)
        keyCache[deviceID] = nil
        controller.removeDevice(id: deviceID)
        for (id, c) in connections where c.deviceID == deviceID {
            transports[id.channel]?.close(id)
            connections[id] = nil
        }
        refreshOnline()
    }

    // MARK: - TransportDelegate

    public func transport(_ t: Transport, didOpen id: ConnectionID) {
        connections[id] = Connection()
        sendChallengeIfPairing(to: id)
    }

    public func transport(_ t: Transport, didClose id: ConnectionID) {
        guard let c = connections.removeValue(forKey: id) else { return }
        refreshOnline()
        if id.channel == .ble, let dev = c.deviceID, let d = controller.devices.first(where: { $0.id == dev }) {
            // BLE 链路断开是最直接的离座信号。
            engine.linkLost(sensor: d.kind)
        }
    }

    public func transport(_ t: Transport, didChange status: ChannelStatus) {
        channelStatus[t.channel] = status
        controller.log(.sys, "\(t.channel == .lan ? "局域网" : "蓝牙")通道：\(describe(status))")
    }

    public func transport(_ t: Transport, didReceive data: Data, from id: ConnectionID) {
        guard data.count <= XDProtocol.maxMessageBytes else { return fail(id, "oversize") }
        if connections[id] == nil { connections[id] = Connection() }
        if let type = Wire.peekType(data) {
            handleClear(type: type, data: data, from: id)
        } else {
            handleEncrypted(data, from: id)
        }
    }

    // MARK: - 配对

    private func sendChallengeIfPairing(to id: ConnectionID) {
        guard let ch = pairing.challenge(mac: controller.macInfo), let data = try? Wire.encode(ch) else { return }
        connections[id]?.challenged = true
        transports[id.channel]?.send(data, to: id)
    }

    private func handleClear(type: String, data: Data, from id: ConnectionID) {
        guard type == "pair.req", let req = try? Wire.decode(PairRequest.self, from: data) else { return }
        let reply: Data?
        switch pairing.handle(req, mac: controller.macInfo) {
        case .success(let ok):
            do {
                try secrets.setSecret(ok.secret, for: ok.device.id)
                keyCache[ok.device.id] = nil
                controller.addDevice(PairedDevice(id: ok.device.id, name: ok.device.name, kind: ok.device.kind, platform: ok.device.platform))
                controller.toast("已配对：\(ok.device.name)")
                reply = try? Wire.encode(ok.reply)
            } catch {
                controller.log(.sys, "保存配对密钥失败：\(error.localizedDescription)")
                reply = try? Wire.encode(PairError(code: "bad_request", msg: "Mac 无法保存配对密钥"))
            }
        case .failure(let err):
            controller.log(.sys, "配对失败：\(err.code)")
            reply = try? Wire.encode(err)
        }
        if let reply { transports[id.channel]?.send(reply, to: id) }
    }

    // MARK: - 加密消息

    private func keys(for deviceID: String) -> SessionKeys? {
        if let k = keyCache[deviceID] { return k }
        guard controller.devices.contains(where: { $0.id == deviceID }),
              let secret = secrets.secret(for: deviceID) else { return nil }
        let k = SessionKeys(secret: secret)
        keyCache[deviceID] = k
        return k
    }

    private func handleEncrypted(_ data: Data, from id: ConnectionID) {
        guard let env = try? Wire.decode(Envelope.self, from: data) else { return fail(id, "malformed") }
        guard let k = keys(for: env.dev) else { return fail(id, "unknown_device") }
        let plain: Data
        do {
            plain = try k.open(env, direction: .deviceToMac, replay: replay)
        } catch ProtocolError.clockSkew(let serverTime) {
            // 明文告知 Mac 的时间，便于设备校正；不暴露任何其他信息。
            let body = "{\"t\":\"err\",\"code\":\"clock_skew\",\"serverTime\":\(serverTime)}"
            transports[id.channel]?.send(Data(body.utf8), to: id)
            return
        } catch {
            return fail(id, "auth")
        }
        guard let msg = try? Wire.decode(WireMessage.self, from: plain),
              let device = controller.devices.first(where: { $0.id == env.dev }) else { return fail(id, "malformed") }

        connections[id]?.deviceID = device.id
        connections[id]?.failures = 0
        controller.touchDevice(id: device.id)
        refreshOnline()
        route(msg, from: device, on: id)
    }

    private func route(_ msg: WireMessage, from device: PairedDevice, on id: ConnectionID) {
        switch msg.t {
        case "hello":
            sendState(to: id, device: device, force: true)
        case "ping":
            send(.pong, to: id, device: device)
        case "prox":
            guard let rssi = msg.rssi, (-120...0).contains(rssi) else { return }
            // 以设备自身类型为准，防止手机冒充手表。
            engine.report(sensor: device.kind, rssi: rssi)
        case "cmd":
            guard let action = msg.a, let cmd = Command(action: action, payload: msg.p) else {
                return send(.ack(id: msg.id, ok: false, code: "bad_request", err: "不支持的命令"), to: id, device: device)
            }
            let result = execute(cmd, from: device)
            send(.ack(id: msg.id, ok: result.ok, code: result.code, err: result.message), to: id, device: device)
            if cmd == .stateGet { sendState(to: id, device: device, force: true) }
            // ack 必须在密钥删除之前发出，因此解除配对放在最后。
            if cmd == .unpairSelf { unpair(deviceID: device.id) }
        default:
            send(.ack(id: msg.id, ok: false, code: "bad_request", err: "未知消息类型"), to: id, device: device)
        }
    }

    // MARK: - 命令执行

    struct CommandResult {
        var ok: Bool
        var code: String?
        var message: String?
        static let success = CommandResult(ok: true)
        static func fail(_ code: String, _ msg: String) -> CommandResult { .init(ok: false, code: code, message: msg) }
    }

    func execute(_ cmd: Command, from device: PairedDevice) -> CommandResult {
        let src: EventSource = device.kind == .watch ? .watch : .phone
        switch cmd {
        case .stateGet:
            return .success

        case .displaySet(let id, let on):
            guard let d = controller.displays.first(where: { $0.id == id }) else { return .fail("not_found", "显示器不存在") }
            if d.isBuiltin && !on { return .fail("blocked", "内置显示器受合盖保护策略管理，无法远程断开") }
            controller.setDisplay(id: id, on: on, source: src)
            return controller.displays.first { $0.id == id }?.online == on ? .success : .fail("blocked", "操作未生效，详见 Mac 日志")

        case .displayAll(let on):
            controller.setAllExternal(on, source: src)
            let expected = on ? controller.externals.count : 0
            return controller.externalOnlineCount == expected ? .success : .fail("blocked", "操作未完全生效，详见 Mac 日志")

        case .awakeSet(let on, let mode):
            var m: AwakeMode?
            if let mode {
                guard let parsed = Self.awakeMode(mode) else { return .fail("bad_request", "无效的防休眠模式") }
                m = parsed
            }
            controller.setAwake(on, mode: m, source: src)
            return controller.awake.on == on ? .success : .fail("failed", "防休眠设置失败")

        case .lock(let mode):
            var override: LockMode?
            if let mode {
                guard let m = LockMode(rawValue: mode) else { return .fail("bad_request", "无效的锁屏方式") }
                override = m
            }
            controller.lock(source: src, override: override)
            return controller.lockState != .none ? .success : .fail("failed", "锁屏失败")

        case .unlock:
            guard controller.lockState == .app else {
                return .fail("not_app_locked", controller.lockState == .system ? "系统锁屏需在 Mac 上用 Touch ID / 密码解锁" : "当前未锁定")
            }
            controller.unlockAppLock(source: src)
            return .success

        case .sceneRun(let id):
            guard controller.scene(id: id) != nil else { return .fail("not_found", "场景不存在") }
            guard controller.sceneRun == nil else { return .fail("busy", "已有场景正在执行") }
            let c = controller
            Task { await c.runScene(id: id, source: src) }
            return .success

        case .virtualToggle(let id):
            guard controller.virtuals.contains(where: { $0.id == id }) else { return .fail("not_found", "虚拟屏不存在") }
            let before = controller.virtuals.first { $0.id == id }?.enabled
            controller.toggleVirtual(id: id, source: src)
            return controller.virtuals.first { $0.id == id }?.enabled != before ? .success : .fail("blocked", "操作未生效，详见 Mac 日志")

        case .unpairSelf:
            return .success   // 实际的解除动作在 ack 发出之后执行

        case .virtualAdd(let name, let w, let h, let hidpi, let hz):
            guard (640...7680).contains(w), (480...4320).contains(h) else { return .fail("bad_request", "分辨率超出范围") }
            if let hz, ![60, 120].contains(hz) { return .fail("bad_request", "刷新率仅支持 60 或 120") }
            if let name, name.count > 40 { return .fail("bad_request", "名称过长") }
            guard controller.virtuals.count < 8 else { return .fail("blocked", "虚拟屏数量已达上限（8）") }
            let cfg = VirtualDisplayConfig(name: name?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? "虚拟屏 \(w)×\(h)",
                                           width: w, height: h, hidpi: hidpi ?? true, hz: hz ?? 60)
            return controller.addVirtual(cfg, source: src) ? .success : .fail("failed", "创建虚拟屏失败，详见 Mac 日志")

        case .proximity(let p):
            if let pr = p.priority, ProximityPriority(rawValue: pr) == nil { return .fail("bad_request", "无效的触发优先级") }
            if let t = p.threshold, !(-100...(-30)).contains(t) { return .fail("bad_request", "阈值需在 -100 到 -30 dBm 之间") }
            if let d = p.debounce, !(1...60).contains(d) { return .fail("bad_request", "防抖需在 1 到 60 秒之间") }
            if let idle = p.idleTimeout, !(5...300).contains(idle) { return .fail("bad_request", "无操作判定时长需在 5 到 300 秒之间") }
            if let away = p.awayAction {
                if away != ProximitySettings.defaultAction {
                    guard let sid = ProximitySettings.sceneID(from: away) else { return .fail("bad_request", "无效的离座动作") }
                    guard controller.scene(id: sid) != nil else { return .fail("not_found", "指定的离座场景不存在") }
                }
            }
            if let ret = p.returnAction {
                if ret != ProximitySettings.defaultAction && ret != ProximitySettings.noneAction {
                    guard let sid = ProximitySettings.sceneID(from: ret) else { return .fail("bad_request", "无效的回座动作") }
                    guard controller.scene(id: sid) != nil else { return .fail("not_found", "指定的回座场景不存在") }
                }
            }
            controller.updateProximity { s in
                if let v = p.automation { s.automation = v }
                if let v = p.autoLock { s.autoLock = v }
                if let v = p.watchProximity { s.watchProximity = v }
                if let v = p.priority, let pr = ProximityPriority(rawValue: v) { s.priority = pr }
                if let v = p.threshold { s.threshold = v }
                if let v = p.debounce { s.debounce = v }
                if let v = p.guardActive { s.guardActive = v }
                if let v = p.guardInput { s.guardInput = v }
                if let v = p.guardVideo { s.guardVideo = v }
                if let v = p.idleTimeout { s.idleTimeout = v }
                if let v = p.awayAction { s.awayAction = v }
                if let v = p.returnAction { s.returnAction = v }
            }
            return .success
        }
    }

    static func awakeMode(_ s: String) -> AwakeMode? {
        switch s {
        case "forever": return .forever
        case "2h": return .twoHours
        case "4h": return .fourHours
        default: return nil
        }
    }

    // MARK: - 发送与广播

    private func send(_ msg: WireMessage, to id: ConnectionID, device: PairedDevice) {
        guard let k = keys(for: device.id), let plain = try? Wire.encode(msg),
              let env = try? k.seal(plain, device: device.id, direction: .macToDevice),
              let data = try? Wire.encode(env) else { return }
        transports[id.channel]?.send(data, to: id)
    }

    private func sendState(to id: ConnectionID, device: PairedDevice, force: Bool) {
        send(.state(snapshot(rev: rev)), to: id, device: device)
    }

    private func broadcast() {
        let snap = snapshot(rev: rev + 1)
        if let last = lastSent, !Self.isMaterialChange(from: last, to: snap) { return }
        rev += 1
        var s = snap
        s.rev = rev
        lastSent = s
        for (id, c) in connections {
            guard let did = c.deviceID, let d = controller.devices.first(where: { $0.id == did }) else { continue }
            send(.state(s), to: id, device: d)
        }
    }

    /// 防休眠倒计时与 RSSI 数值每秒都在变（设备自己知道自己的 RSSI），只有离散状态变化才值得广播。
    static func isMaterialChange(from a: StateSnapshot, to b: StateSnapshot) -> Bool {
        func normalized(_ s: StateSnapshot) -> StateSnapshot {
            var n = s
            n.rev = 0
            n.awake.remain = n.awake.remain == nil ? nil : 0
            n.prox.sensors = n.prox.sensors.map { Sensor in
                var x = Sensor
                x.rssi = nil
                return x
            }
            return n
        }
        return normalized(a) != normalized(b)
    }

    /// 观察控制器与近场引擎的状态，变化后合并 100ms 再广播。
    private func trackState() {
        guard !tracking else { return }
        tracking = true
        arm()
    }

    private func arm() {
        withObservationTracking {
            _ = self.snapshot(rev: 0)
        } onChange: { [weak self] in
            Task { @MainActor in self?.stateChanged() }
        }
    }

    private func stateChanged() {
        guard !publishPending else { return }
        publishPending = true
        scheduler.after(0.1) { [weak self] in
            guard let self else { return }
            self.publishPending = false
            self.broadcast()
            self.arm()
        }
    }

    // MARK: - 快照

    public func snapshot(rev: Int) -> StateSnapshot {
        let c = controller
        let p = c.proximity
        return StateSnapshot(
            rev: rev,
            mac: c.macInfo,
            displays: c.displays.map {
                .init(id: $0.id, name: $0.name, conn: $0.connection, res: $0.resolutionText, builtin: $0.isBuiltin, online: $0.online)
            },
            virtuals: c.virtuals.map {
                .init(id: $0.id, name: $0.name, res: $0.resolutionText, hz: $0.hz, hidpi: $0.hidpi, enabled: $0.enabled)
            },
            awake: .init(on: c.awake.on, mode: Self.awakeModeString(c.awake.mode), remain: c.awake.remain),
            lock: c.lockState.rawValue,
            lockMode: c.settings.lockMode.rawValue,
            scenes: c.scenes.map {
                .init(id: $0.id, name: $0.name, icon: $0.icon.rawValue, shortcut: $0.shortcut?.display, custom: $0.custom)
            },
            sceneRun: c.sceneRun.map { .init(id: $0.id, index: $0.index) },
            prox: .init(
                automation: p.automation, autoLock: p.autoLock, watchProximity: p.watchProximity,
                priority: p.priority.rawValue, threshold: p.threshold, debounce: p.debounce,
                guardActive: p.guardActive, guardInput: p.guardInput, guardVideo: p.guardVideo,
                idleTimeout: p.idleTimeout, awayAction: p.awayAction, returnAction: p.returnAction,
                phase: engine.phase.rawValue, countdown: engine.countdown, deferReason: engine.deferReason,
                sensors: [DeviceKind.watch, .phone].map {
                    .init(kind: $0.rawValue, connected: engine.sensors[$0]?.connected ?? false, rssi: engine.sensors[$0]?.rssi)
                }
            )
        )
    }

    static func awakeModeString(_ m: AwakeMode) -> String {
        switch m {
        case .forever: return "forever"
        case .twoHours: return "2h"
        case .fourHours: return "4h"
        }
    }

    // MARK: - 辅助

    private func fail(_ id: ConnectionID, _ reason: String) {
        guard var c = connections[id] else { return }
        c.failures += 1
        connections[id] = c
        controller.log(.sys, "拒绝一条无效消息（\(reason)）")
        if c.failures >= 5 {
            controller.log(.sys, "连接累计 5 次无效消息，已断开")
            transports[id.channel]?.close(id)
            connections[id] = nil
        }
    }

    private func refreshOnline() {
        let ids = Set(connections.values.compactMap(\.deviceID))
        if ids != onlineDeviceIDs { onlineDeviceIDs = ids }
    }

    private func describe(_ s: ChannelStatus) -> String {
        switch s {
        case .stopped: return "已停止"
        case .starting: return "启动中"
        case .ready(let d): return "已就绪（\(d)）"
        case .unavailable(let r): return "不可用：\(r)"
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
