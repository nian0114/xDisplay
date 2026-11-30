import CoreImage.CIFilterBuiltins
import SwiftUI
import XDisplayCore
import XDisplayProtocol

struct ConnectionView: View {
    @Environment(XDisplayController.self) private var controller
    private let env = AppEnvironment.shared

    private var hub: RemoteHub { env.hub }
    private var engine: ProximityEngine { env.engine }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("联动与连接").pageTitle().padding(.bottom, 4)
            Text("局域网 WebSocket + BLE GATT 蓝牙直连 · 配对后手机与手表可遥控本机，并用蓝牙近场自动离座联动")
                .pageDesc().padding(.bottom, 16)

            SetGroup {
                SetRow(title: "允许手机 / 手表连接", subtitle: "关闭后不监听局域网端口，也不广播蓝牙，已连接设备会被断开", last: true) {
                    XSwitch(isOn: Binding(
                        get: { controller.settings.remoteEnabled },
                        set: { v in controller.updateSettings { $0.remoteEnabled = v } }
                    ))
                }
            }

            SectionTitle("传输通道")
            SetGroup {
                ChannelRow(title: "局域网控制服务（主通道）", idleText: "Bonjour 广播 _xdisplay._tcp · WebSocket · 毫秒级状态同步",
                           status: hub.status(of: .lan), enabled: controller.settings.remoteEnabled)
                ChannelRow(title: "BLE GATT 蓝牙控制服务（近场 / 弱网直连）", idleText: "加密短帧控制 · iPhone 与 Apple Watch 无网直控",
                           status: hub.status(of: .ble), enabled: controller.settings.remoteEnabled)
                SetRow(title: "双向指令鉴权", subtitle: "每台设备独立密钥 · AES-256-GCM 加密 · 时间戳与随机数防重放", last: true) {
                    Tag(text: "已启用", tone: .blue)
                }
            }

            SectionTitle("配对新设备（iPhone / Android / Apple Watch）")
            PairingCard()

            SectionTitle("已配对设备（\(controller.devices.count)）")
            if controller.devices.isEmpty {
                Card { Text("还没有配对设备").font(.system(size: 12)).foregroundStyle(Theme.txt2).frame(maxWidth: .infinity) }
            }
            VStack(spacing: 8) {
                ForEach(controller.devices) { DeviceRow(device: $0) }
            }

            SectionTitle("近场自动化")
            ProximitySection()

            SectionTitle("电脑活跃防误锁") {
                Tag(text: "默认开启", tone: .blue)
            }
            ActivityGuardSection()

            SectionTitle("Server / 中继节点") {
                Tag(text: "Phase 3 预留", tone: .orange)
            }
            NoticeBar(icon: "info.circle", text: "通信层已抽象为统一指令协议，局域网、BLE GATT 与 Server 中继可无缝切换。中继节点将在后续阶段提供。")
        }
    }
}

// MARK: - 通道状态

private struct ChannelRow: View {
    let title: String
    let idleText: String
    let status: ChannelStatus
    let enabled: Bool

    var body: some View {
        SetRow(title: title, subtitle: subtitle) { Tag(text: tagText, tone: tone) }
    }

    private var subtitle: String {
        guard enabled else { return idleText }
        switch status {
        case .ready(let d): return "\(idleText)\n\(d)"
        case .unavailable(let m): return m
        default: return idleText
        }
    }

    private var tagText: String {
        guard enabled else { return "已关闭" }
        switch status {
        case .ready: return "运行中"
        case .starting: return "启动中"
        case .stopped: return "已停止"
        case .unavailable: return "不可用"
        }
    }

    private var tone: Tag.Tone {
        guard enabled else { return .off }
        switch status {
        case .ready: return .on
        case .starting, .stopped: return .off
        case .unavailable: return .red
        }
    }
}

// MARK: - 配对

private struct PairingCard: View {
    private let env = AppEnvironment.shared
    private var pairing: PairingManager { env.pairing }
    @Environment(XDisplayController.self) private var controller

    var body: some View {
        Card {
            if let offer = pairing.offer, let url = env.pairingURL() {
                HStack(spacing: 16) {
                    QRCodeView(text: url.string)
                        .frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("手机端扫码，或输入 6 位配对码（Apple Watch 随已配对的 iPhone 一同配对）")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                        Text("\(offer.code.prefix(3)) \(offer.code.suffix(3))")
                            .font(.system(size: 24, weight: .bold).monospacedDigit()).tracking(5)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let remain = max(0, Int(offer.expiresAt.timeIntervalSince(ctx.date)))
                            Text(remain > 0 ? String(format: "有效期 %02d:%02d · 仅可使用一次", remain / 60, remain % 60) : "配对码已过期，请重新生成")
                                .font(.system(size: 11).monospacedDigit()).foregroundStyle(remain > 0 ? Theme.txt3 : Theme.red)
                        }
                        HStack(spacing: 8) {
                            Button("刷新配对码") { pairing.begin() }.buttonStyle(.xSmall)
                            Button("结束配对") { pairing.cancel() }.buttonStyle(.xSmall)
                        }
                        .padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配对码仅在配对期间有效").font(.system(size: 12.5, weight: .medium))
                        Text(disabledReason ?? "点击开始后会显示二维码与 6 位配对码，5 分钟内有效，错误 5 次自动作废")
                            .font(.system(size: 11)).foregroundStyle(Theme.txt2)
                    }
                    Spacer()
                    Button("开始配对") { pairing.begin() }
                        .buttonStyle(.xPrimarySmall)
                        .disabled(disabledReason != nil)
                }
            }
        }
    }

    private var disabledReason: String? {
        if !controller.settings.remoteEnabled { return "请先打开上方的「允许手机 / 手表连接」" }
        if !env.hub.status(of: .lan).isReady { return "局域网服务尚未就绪，暂时无法配对" }
        return nil
    }
}

private struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image).interpolation(.none).resizable()
                .padding(6).background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairlineStrong, lineWidth: 0.5))
        }
    }

    static func render(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - 设备

private struct DeviceRow: View {
    @Environment(XDisplayController.self) private var controller
    let device: PairedDevice
    @State private var confirmUnpair = false
    private let env = AppEnvironment.shared

    private var online: Bool { env.hub.onlineDeviceIDs.contains(device.id) }
    private var sensor: ProximityEngine.Sensor? { env.engine.sensors[device.kind] }

    var body: some View {
        Card {
            HStack(spacing: 11) {
                Image(systemName: device.kind == .watch ? "applewatch" : "iphone")
                    .font(.system(size: 16)).foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                }
                Spacer(minLength: 0)
                Tag(text: online ? "已连接" : "离线", tone: online ? .on : .off)
                if let s = sensor, s.connected {
                    Tag(text: "近场 \(s.rssi.map { "\($0) dBm" } ?? "在座")", tone: .blue)
                }
                Button("解除配对") { confirmUnpair = true }.buttonStyle(.xDangerSmall)
            }
        }
        .confirmationDialog("解除与「\(device.name)」的配对？", isPresented: $confirmUnpair) {
            Button("解除配对", role: .destructive) { env.hub.unpair(deviceID: device.id) }
        } message: {
            Text("该设备将立即失去控制权限，需重新扫码配对。")
        }
    }

    private var detail: String {
        let p: String
        switch device.platform {
        case .ios: p = "iOS"
        case .android: p = "Android"
        case .watchos: p = "watchOS"
        }
        let seen = device.lastSeen.map { " · 最近 " + $0.formatted(date: .omitted, time: .standard) } ?? ""
        return "\(p) · 配对于 \(device.pairedAt.formatted(date: .abbreviated, time: .omitted))\(seen)"
    }
}

// MARK: - 近场设置

private struct ProximitySection: View {
    @Environment(XDisplayController.self) private var controller
    private let engine = AppEnvironment.shared.engine

    private var p: ProximitySettings { controller.proximity }

    var body: some View {
        SetGroup {
            SetRow(title: "当前状态", subtitle: phaseDetail) { Tag(text: phaseText, tone: phaseTone) }
            SetRow(title: "近场自动化总开关", subtitle: "离开断屏锁屏 · 靠近亮屏并免密撤除应用锁") {
                XSwitch(isOn: bind(\.automation))
            }
            SetRow(title: "触发设备优先级", subtitle: "同时有手机和手表时，以谁的离开 / 回来为准") {
                Picker("", selection: bind(\.priority)) {
                    ForEach(ProximityPriority.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 190)
            }
            SetRow(title: "离开时执行", subtitle: awayActionSubtitle) {
                Picker("", selection: bind(\.awayAction)) {
                    Text("默认（断外接屏 + 锁屏）").tag(ProximitySettings.defaultAction)
                    ForEach(controller.scenes) { sc in
                        Text("场景：\(sc.name)").tag(ProximitySettings.sceneAction(sc.id))
                    }
                }.labelsHidden().frame(width: 210)
            }
            if p.awayAction == ProximitySettings.defaultAction {
                SetRow(title: "离开时自动锁屏", subtitle: "按「系统偏好」中的默认锁屏方式执行") {
                    XSwitch(isOn: bind(\.autoLock))
                }
            }
            SetRow(title: "回座时执行", subtitle: returnActionSubtitle) {
                Picker("", selection: bind(\.returnAction)) {
                    Text("默认（恢复外接屏 + 解应用锁）").tag(ProximitySettings.defaultAction)
                    ForEach(controller.scenes) { sc in
                        Text("场景：\(sc.name)").tag(ProximitySettings.sceneAction(sc.id))
                    }
                    Text("不执行动作（仅更新状态）").tag(ProximitySettings.noneAction)
                }.labelsHidden().frame(width: 210)
            }
            SetRow(title: "Apple Watch 独立贴身近场", subtitle: "不依赖手机，手表自己通过蓝牙感知离开与靠近") {
                XSwitch(isOn: bind(\.watchProximity))
            }
            SetRow(title: "靠近阈值：\(p.threshold) dBm（\(strength)）",
                   subtitle: "高于 \(p.threshold) dBm（连续 3 次）判定回座；低于 \(p.threshold - ProximityEngine.leaveHysteresis) dBm 或蓝牙断开判定离开") {
                Slider(value: Binding(get: { Double(p.threshold) }, set: { v in controller.updateProximity { $0.threshold = Int(v) } }),
                       in: -85...(-40), step: 5)
                    .frame(width: 160)
            }
            SetRow(title: "离开防抖", subtitle: "断开后在该时间内重新连接则不触发联动，避免短暂信号抖动误锁屏", last: true) {
                Picker("", selection: bind(\.debounce)) {
                    ForEach([3, 5, 10, 20, 30], id: \.self) { Text("\($0) 秒").tag($0) }
                }.labelsHidden().frame(width: 90)
            }
        }
    }

    private func bind<V>(_ kp: WritableKeyPath<ProximitySettings, V>) -> Binding<V> {
        Binding(get: { controller.proximity[keyPath: kp] },
                set: { v in controller.updateProximity { $0[keyPath: kp] = v } })
    }

    private var awayActionSubtitle: String {
        if let sid = ProximitySettings.sceneID(from: p.awayAction), let sc = controller.scene(id: sid) {
            return "已绑定场景「\(sc.name)」，是否锁屏与断屏由该场景编排决定"
        }
        return "默认断开全部外接屏并按下方开关决定是否锁屏，也可直接选择任意内置或自定义场景"
    }

    private var returnActionSubtitle: String {
        if p.returnAction == ProximitySettings.noneAction {
            return "回到工位后仅更新状态，不自动亮屏或执行场景"
        }
        if let sid = ProximitySettings.sceneID(from: p.returnAction), let sc = controller.scene(id: sid) {
            return "已绑定场景「\(sc.name)」，RSSI 连续 3 次达标后自动执行"
        }
        return "默认恢复全部外接屏并免密解除应用锁，也可绑定恢复场景或设为不执行"
    }

    private var strength: String {
        switch p.threshold {
        case ..<(-70): return "远"
        case ..<(-55): return "中"
        default: return "近"
        }
    }

    private var anySensorConnected: Bool {
        engine.sensors.values.contains { $0.connected }
    }

    private var phaseText: String {
        switch engine.phase {
        case .near: return anySensorConnected ? "在座" : "等待蓝牙连接"
        case .leaving: return "防抖 \(engine.countdown)s"
        case .deferred: return "活跃暂缓"
        case .away: return "已离座"
        case .returning: return "回座校验中"
        }
    }

    private var phaseTone: Tag.Tone {
        switch engine.phase {
        case .near: return anySensorConnected ? .on : .off
        case .leaving, .returning: return .orange
        case .deferred: return .blue
        case .away: return .red
        }
    }

    private var phaseDetail: String {
        if engine.phase == .deferred {
            return "设备已离座 · \(engine.deferDetailText)"
        }
        func s(_ k: DeviceKind) -> String {
            let name = k == .watch ? "Apple Watch" : "手机"
            guard let x = engine.sensors[k], x.connected else { return "\(name)：未连接" }
            return "\(name)：\(x.rssi.map { "\($0) dBm" } ?? "已连接")"
        }
        return "\(s(.watch)) · \(s(.phone))"
    }
}

// MARK: - 电脑活跃防误锁

private struct ActivityGuardSection: View {
    @Environment(XDisplayController.self) private var controller
    private let engine = AppEnvironment.shared.engine

    private var p: ProximitySettings { controller.proximity }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SetGroup {
                SetRow(title: "电脑活跃时暂缓离座联动",
                       subtitle: "手机没电或蓝牙意外断开时，若检测到正在操作电脑或看视频，则暂缓自动断屏与锁屏（不影响手动锁屏与场景）",
                       last: !p.guardActive) {
                    XSwitch(isOn: bind(\.guardActive))
                }
                if p.guardActive {
                    SetRow(title: "键鼠操作检测",
                           subtitle: "检测鼠标移动、点击、滚轮与键盘操作（仅读取系统 HID 空闲时长，不监听按键）") {
                        XSwitch(isOn: bind(\.guardInput))
                    }
                    if p.guardInput {
                        SetRow(title: "键鼠无操作判定时长",
                               subtitle: "设备离线状态下，连续无键鼠操作超过该时长（且未在看视频）后自动补发离座锁屏") {
                            Picker("", selection: bind(\.idleTimeout)) {
                                Text("5 秒").tag(5)
                                Text("10 秒").tag(10)
                                Text("15 秒").tag(15)
                                Text("30 秒（默认）").tag(30)
                                Text("60 秒").tag(60)
                                Text("2 分钟").tag(120)
                            }.labelsHidden().frame(width: 130)
                        }
                    }
                    SetRow(title: "视频播放检测",
                           subtitle: "检测浏览器网页视频、本地播放器及会议共享屏幕的防显示休眠断言，不误判后台纯音乐",
                           last: true) {
                        XSwitch(isOn: bind(\.guardVideo))
                    }
                }
            }
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let st = engine.currentActivityStatus()
                let idleText = st.idleSeconds.map { "键鼠空闲 \(Int($0.rounded(.down)))s" } ?? "键鼠状态不可用"
                let videoText: String = {
                    guard let app = st.videoApp else { return "未检测到视频播放" }
                    return app.isEmpty ? "正在播放视频" : "正在播放视频（\(app)）"
                }()
                NoticeBar(icon: "checkmark.shield", text: "当前本机检测：\(idleText) · \(videoText)")
            }
        }
    }

    private func bind<V>(_ kp: WritableKeyPath<ProximitySettings, V>) -> Binding<V> {
        Binding(get: { controller.proximity[keyPath: kp] },
                set: { v in controller.updateProximity { $0[keyPath: kp] = v } })
    }
}
