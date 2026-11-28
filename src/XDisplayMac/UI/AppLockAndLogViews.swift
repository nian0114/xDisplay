import SwiftUI
import XDisplayCore

/// 应用锁全屏遮罩内容。解除只能通过应急键或蓝牙回座，界面上不提供点击解除，避免防窥形同虚设。
struct AppLockView: View {
    @Environment(XDisplayController.self) private var controller

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield").font(.system(size: 11))
                Text("xDisplay 应用锁 · 防窥保护中").font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Color(hex: 0xA1A1A6))
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.5))
            .padding(.bottom, 10)

            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(ctx.date, format: .dateTime.hour().minute())
                    .font(.system(size: 56, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(hex: 0xE5E5EA))
            }

            HStack(spacing: 12) {
                Label(controller.awake.on ? "防休眠保持中" : "标准电源策略", systemImage: "cup.and.saucer")
                    .foregroundStyle(Color(hex: 0x32D74B))
                Text("·")
                Text("外接物理屏 \(controller.externalOnlineCount)/\(controller.externals.count) 在线")
            }
            .font(.system(size: 11.5)).foregroundStyle(Color(hex: 0x8E8E93)).padding(.top, 8)

            Text(controller.appLockRemain.map { "双保险倒计时：\($0)s 后自动升级为 macOS 系统锁" } ?? "已关闭超时自动升级系统锁")
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color(hex: 0xFFB340)).padding(.top, 4)

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.open").font(.system(size: 12))
                    Text("应急解除键")
                    Text(controller.settings.appUnlockKey.display)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
                .overlayButtonStyle()
                Button { controller.escalateToSystemLock() } label: {
                    Label("立即升级为系统锁", systemImage: "lock").font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain).overlayButtonStyle(interactive: true)
            }
            .padding(.top, 26)

            Text("蓝牙靠近自动免密撤除遮罩 · 后台算力与网络持续运行")
                .font(.system(size: 11)).foregroundStyle(Color(hex: 0x636366)).padding(.top, 8)
        }
        .foregroundStyle(Color(hex: 0xF5F5F7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x08090C))
    }
}

private extension View {
    func overlayButtonStyle(interactive: Bool = false) -> some View {
        self.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Color.white.opacity(interactive ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.18), lineWidth: 0.5))
            .foregroundStyle(Color(hex: 0xF5F5F7))
    }
}

struct LogView: View {
    @Environment(XDisplayController.self) private var controller

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("事件日志（\(controller.logs.count)）", systemImage: "terminal").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("清空") { controller.clearLogs() }.buttonStyle(.xSmall)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(controller.logs) { e in
                            HStack(alignment: .top, spacing: 8) {
                                Text(e.date, format: .dateTime.hour().minute().second())
                                    .foregroundStyle(Theme.txt3)
                                Text(label(e.source)).fontWeight(.semibold).foregroundStyle(color(e.source)).frame(width: 48, alignment: .leading)
                                Text(e.text).foregroundStyle(Theme.txt).textSelection(.enabled)
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(.vertical, 4)
                            .id(e.id)
                            Divider().opacity(0.5)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
                .onChange(of: controller.logs.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 360)
    }

    private func label(_ s: EventSource) -> String {
        switch s {
        case .mac: return "MAC"
        case .scene: return "SCENE"
        case .sys: return "SYS"
        case .ble: return "BLE"
        case .watch: return "WATCH"
        case .phone: return "PHONE"
        }
    }

    private func color(_ s: EventSource) -> Color {
        switch s {
        case .mac: return Color(hex: 0x0A84FF)
        case .scene: return Color(hex: 0xBF5AF2)
        case .sys: return Color(hex: 0x98989D)
        case .ble: return Color(hex: 0xFF9F0A)
        case .watch: return Color(hex: 0x5E5CE6)
        case .phone: return Color(hex: 0x30D158)
        }
    }
}
