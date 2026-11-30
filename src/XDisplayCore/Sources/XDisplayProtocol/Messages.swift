import Foundation

// MARK: - 身份

public struct MacInfo: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct DeviceInfo: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: DeviceKind
    public var platform: Platform
    public init(id: String, name: String, kind: DeviceKind, platform: Platform) {
        self.id = id; self.name = name; self.kind = kind; self.platform = platform
    }
}

// MARK: - 配对（明文，尚未建立密钥）

public struct PairChallenge: Codable, Equatable, Sendable {
    public var t = "pair.challenge"
    public var v = XDProtocol.version
    public var mac: MacInfo
    /// Mac 临时 X25519 公钥（Base64）。
    public var pk: String
    public init(mac: MacInfo, pk: String) { self.mac = mac; self.pk = pk }
}

public struct PairRequest: Codable, Equatable, Sendable {
    public var t = "pair.req"
    public var dev: DeviceInfo
    public var pk: String
    public var proof: String
    public init(dev: DeviceInfo, pk: String, proof: String) { self.dev = dev; self.pk = pk; self.proof = proof }
}

public struct PairOK: Codable, Equatable, Sendable {
    public var t = "pair.ok"
    public var mac: MacInfo
    public var confirm: String
    public init(mac: MacInfo, confirm: String) { self.mac = mac; self.confirm = confirm }
}

public struct PairError: Codable, Equatable, Sendable, Error {
    public var t = "pair.err"
    /// not_pairing / bad_proof / expired / locked / bad_request
    public var code: String
    public var msg: String
    public init(code: String, msg: String) { self.code = code; self.msg = msg }
}

// MARK: - 命令

public struct ProximityPatch: Codable, Equatable, Sendable {
    public var automation: Bool?
    public var autoLock: Bool?
    public var watchProximity: Bool?
    /// watch / phone / any
    public var priority: String?
    public var threshold: Int?
    public var debounce: Int?
    /// 电脑活跃防误锁总开关
    public var guardActive: Bool?
    /// 键鼠操作检测
    public var guardInput: Bool?
    /// 视频播放检测
    public var guardVideo: Bool?
    /// 键鼠无操作判定时长（秒，5…300）
    public var idleTimeout: Int?
    /// 离开时执行：`"default"` 或 `"scene:<id>"`
    public var awayAction: String?
    /// 回座时执行：`"default"`、`"none"` 或 `"scene:<id>"`
    public var returnAction: String?
    public init(automation: Bool? = nil, autoLock: Bool? = nil, watchProximity: Bool? = nil,
                priority: String? = nil, threshold: Int? = nil, debounce: Int? = nil,
                guardActive: Bool? = nil, guardInput: Bool? = nil, guardVideo: Bool? = nil,
                idleTimeout: Int? = nil, awayAction: String? = nil, returnAction: String? = nil) {
        self.automation = automation; self.autoLock = autoLock; self.watchProximity = watchProximity
        self.priority = priority; self.threshold = threshold; self.debounce = debounce
        self.guardActive = guardActive; self.guardInput = guardInput; self.guardVideo = guardVideo
        self.idleTimeout = idleTimeout; self.awayAction = awayAction; self.returnAction = returnAction
    }
}

public struct Payload: Codable, Equatable, Sendable {
    public var id: String?
    public var on: Bool?
    public var mode: String?
    public var prox: ProximityPatch?
    // virtual.add：名称可省略，w / h 为像素
    public var name: String?
    public var w: Int?
    public var h: Int?
    public var hidpi: Bool?
    public var hz: Int?
    public init(id: String? = nil, on: Bool? = nil, mode: String? = nil, prox: ProximityPatch? = nil,
                name: String? = nil, w: Int? = nil, h: Int? = nil, hidpi: Bool? = nil, hz: Int? = nil) {
        self.id = id; self.on = on; self.mode = mode; self.prox = prox
        self.name = name; self.w = w; self.h = h; self.hidpi = hidpi; self.hz = hz
    }
}

public enum Command: Equatable, Sendable {
    case stateGet
    case displaySet(id: String, on: Bool)
    case displayAll(on: Bool)
    /// mode: forever / 2h / 4h
    case awakeSet(on: Bool, mode: String?)
    /// mode: app / system / nil（跟随偏好）
    case lock(mode: String?)
    case unlock
    case sceneRun(id: String)
    case virtualToggle(id: String)
    /// 新建并挂载虚拟屏。`name` 缺省时自动命名。
    case virtualAdd(name: String?, width: Int, height: Int, hidpi: Bool?, hz: Int?)
    case proximity(ProximityPatch)
    /// 设备主动解除自己与这台 Mac 的配对（"忘记这台 Mac"）。
    case unpairSelf

    public var action: String {
        switch self {
        case .stateGet: return "state.get"
        case .displaySet: return "display.set"
        case .displayAll: return "display.all"
        case .awakeSet: return "awake.set"
        case .lock: return "lock"
        case .unlock: return "unlock"
        case .sceneRun: return "scene.run"
        case .virtualToggle: return "virtual.toggle"
        case .virtualAdd: return "virtual.add"
        case .proximity: return "prox.settings"
        case .unpairSelf: return "device.unpair"
        }
    }

    public var payload: Payload? {
        switch self {
        case .stateGet, .unlock, .unpairSelf: return nil
        case .displaySet(let id, let on): return Payload(id: id, on: on)
        case .displayAll(let on): return Payload(on: on)
        case .awakeSet(let on, let mode): return Payload(on: on, mode: mode)
        case .lock(let mode): return Payload(mode: mode)
        case .sceneRun(let id), .virtualToggle(let id): return Payload(id: id)
        case .proximity(let p): return Payload(prox: p)
        case .virtualAdd(let name, let w, let h, let hidpi, let hz): return Payload(name: name, w: w, h: h, hidpi: hidpi, hz: hz)
        }
    }

    public init?(action: String, payload p: Payload?) {
        switch action {
        case "state.get": self = .stateGet
        case "display.set":
            guard let id = p?.id, let on = p?.on else { return nil }
            self = .displaySet(id: id, on: on)
        case "display.all":
            guard let on = p?.on else { return nil }
            self = .displayAll(on: on)
        case "awake.set":
            guard let on = p?.on else { return nil }
            self = .awakeSet(on: on, mode: p?.mode)
        case "lock": self = .lock(mode: p?.mode)
        case "unlock": self = .unlock
        case "device.unpair": self = .unpairSelf
        case "scene.run":
            guard let id = p?.id else { return nil }
            self = .sceneRun(id: id)
        case "virtual.toggle":
            guard let id = p?.id else { return nil }
            self = .virtualToggle(id: id)
        case "virtual.add":
            guard let w = p?.w, let h = p?.h else { return nil }
            self = .virtualAdd(name: p?.name, width: w, height: h, hidpi: p?.hidpi, hz: p?.hz)
        case "prox.settings":
            guard let prox = p?.prox else { return nil }
            self = .proximity(prox)
        default: return nil
        }
    }
}

// MARK: - 状态快照

public struct StateSnapshot: Codable, Equatable, Sendable {
    public struct Display: Codable, Equatable, Sendable {
        public var id: String, name: String, conn: String, res: String
        public var builtin: Bool, online: Bool
        public init(id: String, name: String, conn: String, res: String, builtin: Bool, online: Bool) {
            self.id = id; self.name = name; self.conn = conn; self.res = res; self.builtin = builtin; self.online = online
        }
    }
    public struct Virtual: Codable, Equatable, Sendable {
        public var id: String, name: String, res: String
        public var hz: Int
        public var hidpi: Bool, enabled: Bool
        public init(id: String, name: String, res: String, hz: Int, hidpi: Bool, enabled: Bool) {
            self.id = id; self.name = name; self.res = res; self.hz = hz; self.hidpi = hidpi; self.enabled = enabled
        }
    }
    public struct Awake: Codable, Equatable, Sendable {
        public var on: Bool
        public var mode: String
        public var remain: Int?
        public init(on: Bool, mode: String, remain: Int?) { self.on = on; self.mode = mode; self.remain = remain }
    }
    public struct Scene: Codable, Equatable, Sendable {
        public var id: String, name: String, icon: String
        public var shortcut: String?
        public var custom: Bool
        public init(id: String, name: String, icon: String, shortcut: String?, custom: Bool) {
            self.id = id; self.name = name; self.icon = icon; self.shortcut = shortcut; self.custom = custom
        }
    }
    public struct SceneRun: Codable, Equatable, Sendable {
        public var id: String
        public var index: Int
        public init(id: String, index: Int) { self.id = id; self.index = index }
    }
    public struct Sensor: Codable, Equatable, Sendable {
        /// watch / phone
        public var kind: String
        public var connected: Bool
        public var rssi: Int?
        public init(kind: String, connected: Bool, rssi: Int?) { self.kind = kind; self.connected = connected; self.rssi = rssi }
    }
    public struct Proximity: Codable, Equatable, Sendable {
        public var automation: Bool, autoLock: Bool, watchProximity: Bool
        public var priority: String
        public var threshold: Int, debounce: Int
        public var guardActive: Bool, guardInput: Bool, guardVideo: Bool
        public var idleTimeout: Int
        /// 离开时执行：`"default"` 或 `"scene:<id>"`
        public var awayAction: String
        /// 回座时执行：`"default"`、`"none"` 或 `"scene:<id>"`
        public var returnAction: String
        /// near / leaving / deferred / away / returning
        public var phase: String
        public var countdown: Int
        /// 处于 deferred 状态时的暂缓原因
        public var deferReason: String?
        public var sensors: [Sensor]
        public init(automation: Bool, autoLock: Bool, watchProximity: Bool, priority: String, threshold: Int,
                    debounce: Int, guardActive: Bool = true, guardInput: Bool = true, guardVideo: Bool = true,
                    idleTimeout: Int = 30, awayAction: String = "default", returnAction: String = "default",
                    phase: String, countdown: Int, deferReason: String? = nil,
                    sensors: [Sensor]) {
            self.automation = automation; self.autoLock = autoLock; self.watchProximity = watchProximity
            self.priority = priority; self.threshold = threshold; self.debounce = debounce
            self.guardActive = guardActive; self.guardInput = guardInput; self.guardVideo = guardVideo
            self.idleTimeout = idleTimeout; self.awayAction = awayAction; self.returnAction = returnAction
            self.phase = phase; self.countdown = countdown; self.deferReason = deferReason; self.sensors = sensors
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            automation = try c.decode(Bool.self, forKey: .automation)
            autoLock = try c.decode(Bool.self, forKey: .autoLock)
            watchProximity = try c.decode(Bool.self, forKey: .watchProximity)
            priority = try c.decode(String.self, forKey: .priority)
            threshold = try c.decode(Int.self, forKey: .threshold)
            debounce = try c.decode(Int.self, forKey: .debounce)
            guardActive = try c.decodeIfPresent(Bool.self, forKey: .guardActive) ?? true
            guardInput = try c.decodeIfPresent(Bool.self, forKey: .guardInput) ?? true
            guardVideo = try c.decodeIfPresent(Bool.self, forKey: .guardVideo) ?? true
            idleTimeout = try c.decodeIfPresent(Int.self, forKey: .idleTimeout) ?? 30
            awayAction = try c.decodeIfPresent(String.self, forKey: .awayAction) ?? "default"
            returnAction = try c.decodeIfPresent(String.self, forKey: .returnAction) ?? "default"
            phase = try c.decode(String.self, forKey: .phase)
            countdown = try c.decode(Int.self, forKey: .countdown)
            deferReason = try c.decodeIfPresent(String.self, forKey: .deferReason)
            sensors = try c.decode([Sensor].self, forKey: .sensors)
        }
    }

    public var rev: Int
    public var mac: MacInfo
    public var displays: [Display]
    public var virtuals: [Virtual]
    public var awake: Awake
    /// none / app / system
    public var lock: String
    public var lockMode: String
    public var scenes: [Scene]
    public var sceneRun: SceneRun?
    public var prox: Proximity

    public init(rev: Int, mac: MacInfo, displays: [Display], virtuals: [Virtual], awake: Awake, lock: String,
                lockMode: String, scenes: [Scene], sceneRun: SceneRun?, prox: Proximity) {
        self.rev = rev; self.mac = mac; self.displays = displays; self.virtuals = virtuals; self.awake = awake
        self.lock = lock; self.lockMode = lockMode; self.scenes = scenes; self.sceneRun = sceneRun; self.prox = prox
    }
}

// MARK: - 加密后的明文消息

/// 信封解密后的 JSON。`t`：
/// 设备→Mac：hello / cmd / prox / ping；Mac→设备：state / ack / pong。
public struct WireMessage: Codable, Equatable, Sendable {
    public var t: String
    /// 请求 ID，ack 原样带回。
    public var id: String?
    // hello
    public var app: String?
    public var channel: ChannelKind?
    // cmd
    public var a: String?
    public var p: Payload?
    // prox：传感器类型与 RSSI（dBm）
    public var sensor: DeviceKind?
    public var rssi: Int?
    // ack
    public var ok: Bool?
    public var err: String?
    public var code: String?
    // state
    public var s: StateSnapshot?

    public init(t: String) { self.t = t }

    public static func hello(app: String, channel: ChannelKind) -> WireMessage {
        var m = WireMessage(t: "hello"); m.app = app; m.channel = channel; return m
    }

    public static func cmd(id: String, _ c: Command) -> WireMessage {
        var m = WireMessage(t: "cmd"); m.id = id; m.a = c.action; m.p = c.payload; return m
    }

    public static func prox(sensor: DeviceKind, rssi: Int) -> WireMessage {
        var m = WireMessage(t: "prox"); m.sensor = sensor; m.rssi = rssi; return m
    }

    public static func ack(id: String?, ok: Bool, code: String? = nil, err: String? = nil) -> WireMessage {
        var m = WireMessage(t: "ack"); m.id = id; m.ok = ok; m.code = code; m.err = err; return m
    }

    public static func state(_ s: StateSnapshot) -> WireMessage {
        var m = WireMessage(t: "state"); m.s = s; return m
    }

    public static let ping = WireMessage(t: "ping")
    public static let pong = WireMessage(t: "pong")
}

public enum Wire {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder = JSONDecoder()

    public static func encode<T: Encodable>(_ v: T) throws -> Data { try encoder.encode(v) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try decoder.decode(type, from: data) }

    /// 读取顶层 `t` 字段，用于区分明文配对消息与加密信封（信封没有 `t`）。
    public static func peekType(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["t"] as? String
    }
}
