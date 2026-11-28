import Foundation
import Network
import XDisplayProtocol

/// 局域网通道：Network.framework WebSocket 服务器 + Bonjour 广播（`_xdisplay._tcp`）。
///
/// 安全边界：
/// - 仅接受来自本机、私有网段或链路本地地址的连接（拒绝公网来源）。
/// - 同时连接数与单条消息大小有上限；长时间无任何数据的连接会被回收。
/// - 业务层鉴权由 `RemoteHub` 的加密信封完成，本层不信任任何内容。
@MainActor
public final class LANServer: Transport {
    public let channel: ChannelKind = .lan
    public weak var delegate: TransportDelegate?
    /// 实际监听的端口（启动成功后可用）。
    public private(set) var port: UInt16?

    public static let maxConnections = 16
    public static let idleTimeout: TimeInterval = 90

    private let preferredPort: UInt16?
    private let serviceName: String
    private let txt: [String: String]
    private let advertise: Bool

    private var listener: NWListener?
    private var connections: [UInt64: NWConnection] = [:]
    private var lastActivity: [UInt64: Date] = [:]
    private var opened: Set<UInt64> = []
    private var nextID: UInt64 = 1
    private var triedFallback = false
    private var reaper: Timer?

    /// - Parameters:
    ///   - preferredPort: 首选端口，被占用时自动改用系统分配的端口；nil 表示直接由系统分配。
    ///   - advertise: 是否通过 Bonjour 广播。
    public init(preferredPort: UInt16? = XDProtocol.defaultPort, serviceName: String, txt: [String: String], advertise: Bool = true) {
        self.preferredPort = preferredPort
        self.serviceName = serviceName
        self.txt = txt
        self.advertise = advertise
    }

    // MARK: - Transport

    public func start() {
        guard listener == nil else { return }
        delegate?.transport(self, didChange: .starting)
        launch(port: preferredPort)
        reaper = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reapIdle() }
        }
    }

    public func stop() {
        reaper?.invalidate(); reaper = nil
        listener?.cancel(); listener = nil
        for (id, c) in connections { c.cancel(); closed(id) }
        connections.removeAll()
        port = nil
        delegate?.transport(self, didChange: .stopped)
    }

    public func send(_ data: Data, to id: ConnectionID) {
        guard let c = connections[id.raw] else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "xd", metadata: [meta])
        c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    public func close(_ id: ConnectionID) {
        connections[id.raw]?.cancel()
    }

    // MARK: - 监听

    private func launch(port requested: UInt16?) {
        do {
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            ws.maximumMessageSize = XDProtocol.maxMessageBytes
            let params = NWParameters.tcp
            params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            params.includePeerToPeer = false

            let nwPort: NWEndpoint.Port = requested.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
            let l = try NWListener(using: params, on: nwPort)
            if advertise {
                l.service = NWListener.Service(name: serviceName, type: XDProtocol.bonjourType, txtRecord: NWTXTRecord(txt))
            }
            l.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerState(state, requested: requested) }
            }
            l.newConnectionHandler = { [weak self] conn in
                MainActor.assumeIsolated { self?.accept(conn) }
            }
            listener = l
            l.start(queue: .main)
        } catch {
            delegate?.transport(self, didChange: .unavailable(error.localizedDescription))
        }
    }

    private func listenerState(_ state: NWListener.State, requested: UInt16?) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            let p = port.map(String.init) ?? "?"
            delegate?.transport(self, didChange: .ready("端口 \(p)\(advertise ? " · Bonjour" : "")"))
        case .failed(let error):
            listener?.cancel(); listener = nil
            if !triedFallback, requested != nil {
                triedFallback = true   // 首选端口被占用：改用系统分配的端口
                launch(port: nil)
            } else {
                delegate?.transport(self, didChange: .unavailable(error.localizedDescription))
            }
        case .waiting(let error):
            delegate?.transport(self, didChange: .unavailable(error.localizedDescription))
        default:
            break
        }
    }

    // MARK: - 连接

    private func accept(_ conn: NWConnection) {
        guard connections.count < Self.maxConnections, Self.isLocal(conn.endpoint) else {
            conn.cancel()
            return
        }
        let raw = nextID; nextID += 1
        connections[raw] = conn
        lastActivity[raw] = Date()
        conn.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.opened.insert(raw)
                    self.delegate?.transport(self, didOpen: ConnectionID(channel: .lan, raw: raw))
                    self.receive(raw)
                case .failed, .cancelled:
                    self.connections[raw] = nil
                    self.closed(raw)
                default: break
                }
            }
        }
        conn.start(queue: .main)
    }

    private func receive(_ raw: UInt64) {
        guard let conn = connections[raw] else { return }
        conn.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, self.connections[raw] != nil else { return }
                if error != nil { conn.cancel(); return }
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if meta?.opcode == .close { conn.cancel(); return }
                self.lastActivity[raw] = Date()
                if let data, !data.isEmpty, meta?.opcode == .text || meta?.opcode == .binary {
                    self.delegate?.transport(self, didReceive: data, from: ConnectionID(channel: .lan, raw: raw))
                }
                self.receive(raw)
            }
        }
    }

    private func closed(_ raw: UInt64) {
        lastActivity[raw] = nil
        guard opened.remove(raw) != nil else { return }
        delegate?.transport(self, didClose: ConnectionID(channel: .lan, raw: raw))
    }

    private func reapIdle() {
        let now = Date()
        for (raw, last) in lastActivity where now.timeIntervalSince(last) > Self.idleTimeout {
            connections[raw]?.cancel()
        }
    }

    // MARK: - 来源校验

    /// 只放行本机、私有网段与链路本地地址。
    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a):
            let b = [UInt8](a.rawValue)
            if b[0] == 127 || b[0] == 10 { return true }
            if b[0] == 192 && b[1] == 168 { return true }
            if b[0] == 172 && (16...31).contains(b[1]) { return true }
            if b[0] == 169 && b[1] == 254 { return true }
            return false
        case .ipv6(let a):
            if a.isLoopback || a.isLinkLocal { return true }
            let b = [UInt8](a.rawValue)
            if b[0] & 0xFE == 0xFC { return true }   // fc00::/7 唯一本地地址
            // IPv4 映射地址 ::ffff:a.b.c.d
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF,
               let v4 = IPv4Address(Data(b[12..<16])) {
                return isLocal(.hostPort(host: .ipv4(v4), port: 0))
            }
            return false
        case .name:
            return false
        @unknown default:
            return false
        }
    }
}
