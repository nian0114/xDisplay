import CoreBluetooth
import Foundation
import XDisplayCore
import XDisplayProtocol

/// BLE 通道：Mac 作为外设（GATT 服务器）广播 xDisplay 服务，手机 / 手表作为中心连接。
///
/// 为什么 Mac 是外设：手机与手表都能作为中心设备主动连接并自行读取 RSSI，再通过写入特征值上报给 Mac；
/// CoreBluetooth 的外设管理器无法读取已连接中心的 RSSI，反向则做不到。
///
/// 特征值：
/// - command（写）：设备 → Mac，加密信封经 `BLEChunker` 分片。
/// - notify（通知）：Mac → 设备，同样分片。
/// - info（读）：明文 `{"v":1,"mac":"<id>"}`，让设备在广播中识别「我的 Mac」。
///
/// 链路层不要求系统配对（避免弹出配对提示），安全性完全由应用层的 AES-GCM 信封保证。
@MainActor
final class BLEPeripheralTransport: NSObject, Transport, @preconcurrency CBPeripheralManagerDelegate {
    let channel: ChannelKind = .ble
    weak var delegate: TransportDelegate?

    private struct Peer {
        let id: UInt64
        let central: CBCentral
        let reassembler = BLEReassembler()
        var nextMsgID: UInt8 = 0
        var queue: [Data] = []
        var opened = false
    }

    private let macID: String
    private var manager: CBPeripheralManager?
    private var notifyCharacteristic: CBMutableCharacteristic?
    private var peers: [UUID: Peer] = [:]
    private var nextID: UInt64 = 1
    private var serviceAdded = false

    private let serviceUUID = CBUUID(string: XDProtocol.bleService)
    private let discoveryUUID = CBUUID(string: XDProtocol.bleDiscoveryService)
    private let commandUUID = CBUUID(string: XDProtocol.bleCommandCharacteristic)
    private let notifyUUID = CBUUID(string: XDProtocol.bleNotifyCharacteristic)
    private let infoUUID = CBUUID(string: XDProtocol.bleInfoCharacteristic)

    init(macID: String) { self.macID = macID }

    // MARK: - Transport

    func start() {
        guard manager == nil else { return }
        delegate?.transport(self, didChange: .starting)
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        manager?.stopAdvertising()
        if serviceAdded { manager?.removeAllServices() }
        manager = nil
        serviceAdded = false
        for (_, p) in peers where p.opened { delegate?.transport(self, didClose: ConnectionID(channel: .ble, raw: p.id)) }
        peers.removeAll()
        delegate?.transport(self, didChange: .stopped)
    }

    func send(_ data: Data, to id: ConnectionID) {
        guard let key = peers.first(where: { $0.value.id == id.raw })?.key, var peer = peers[key] else { return }
        let mtu = max(20, peer.central.maximumUpdateValueLength)
        let msgID = peer.nextMsgID
        peer.nextMsgID &+= 1
        guard let chunks = BLEChunker.split(data, msgID: msgID, maxPacket: mtu) else { return }
        peer.queue.append(contentsOf: chunks)
        peers[key] = peer
        flush(key)
    }

    func close(_ id: ConnectionID) {
        // CoreBluetooth 外设端无法主动断开中心；丢弃其会话状态，之后的数据仍需通过应用层鉴权。
        guard let key = peers.first(where: { $0.value.id == id.raw })?.key else { return }
        peers[key]?.queue.removeAll()
    }

    // MARK: - 发送队列

    private func flush(_ key: UUID) {
        guard let manager, let ch = notifyCharacteristic, var peer = peers[key] else { return }
        while let chunk = peer.queue.first {
            guard manager.updateValue(chunk, for: ch, onSubscribedCentrals: [peer.central]) else { break }
            peer.queue.removeFirst()
        }
        peers[key] = peer
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            if !serviceAdded {
                installService(on: peripheral)
            } else if !peripheral.isAdvertising {
                startAdvertising(on: peripheral)
            }
        case .resetting:
            serviceAdded = false
            delegate?.transport(self, didChange: .starting)
        case .poweredOff:
            serviceAdded = false
            delegate?.transport(self, didChange: .unavailable("蓝牙已关闭"))
        case .unauthorized:
            serviceAdded = false
            delegate?.transport(self, didChange: .unavailable("未授权蓝牙，请在系统设置 › 隐私与安全性 › 蓝牙 中允许 xDisplay"))
        case .unsupported:
            serviceAdded = false
            delegate?.transport(self, didChange: .unavailable("此 Mac 不支持蓝牙低功耗外设模式"))
        default:
            break
        }
    }

    private func installService(on p: CBPeripheralManager) {
        guard !serviceAdded else { return }
        let command = CBMutableCharacteristic(type: commandUUID, properties: [.write], value: nil, permissions: [.writeable])
        let notify = CBMutableCharacteristic(type: notifyUUID, properties: [.notify], value: nil, permissions: [.readable])
        let info = CBMutableCharacteristic(type: infoUUID, properties: [.read],
                                           value: Data("{\"v\":\(XDProtocol.version),\"mac\":\"\(macID)\"}".utf8),
                                           permissions: [.readable])
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [command, notify, info]
        notifyCharacteristic = notify
        serviceAdded = true
        p.add(service)
    }

    private func startAdvertising(on peripheral: CBPeripheralManager) {
        // 16-bit discoveryUUID（2 字节）放在前位，防止同机其他 128-bit 广播 App 把 xDisplay 挤进 Apple 私有 Overflow Area。
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [discoveryUUID, serviceUUID],
            CBAdvertisementDataLocalNameKey: "xDisplay-\(macID.prefix(4))",
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            serviceAdded = false
            delegate?.transport(self, didChange: .unavailable("注册 GATT 服务失败：\(error.localizedDescription)"))
            return
        }
        startAdvertising(on: peripheral)
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            delegate?.transport(self, didChange: .unavailable("蓝牙广播失败：\(error.localizedDescription)"))
        } else {
            delegate?.transport(self, didChange: .ready("广播中 · xDisplay-\(macID.prefix(4))"))
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        _ = peer(for: central)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if let p = peers.removeValue(forKey: central.identifier), p.opened {
            delegate?.transport(self, didClose: ConnectionID(channel: .ble, raw: p.id))
        }
        if peripheral.state == .poweredOn, !peripheral.isAdvertising {
            startAdvertising(on: peripheral)
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        for key in peers.keys { flush(key) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for req in requests where req.characteristic.uuid == commandUUID {
            guard let value = req.value else { continue }
            let key = peer(for: req.central)
            if let message = peers[key]?.reassembler.feed(value), let id = peers[key]?.id {
                delegate?.transport(self, didReceive: message, from: ConnectionID(channel: .ble, raw: id))
            }
        }
        if let first = requests.first { peripheral.respond(to: first, withResult: .success) }
    }

    /// 取得（必要时创建）中心设备的会话，并在首次出现时通知上层。
    @discardableResult
    private func peer(for central: CBCentral) -> UUID {
        let key = central.identifier
        if peers[key] == nil {
            peers[key] = Peer(id: nextID, central: central)
            nextID += 1
        }
        if peers[key]?.opened == false, let id = peers[key]?.id {
            peers[key]?.opened = true
            delegate?.transport(self, didOpen: ConnectionID(channel: .ble, raw: id))
        }
        return key
    }
}
