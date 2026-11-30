import AppKit
import SwiftUI
import XDisplayCore

extension MenuBarState {
    var symbol: String {
        switch self {
        case .systemLocked: return "lock.fill"
        case .appLocked: return "checkmark.shield.fill"
        case .awakeAndOff: return "moon.fill"
        case .signalOff: return "display.trianglebadge.exclamationmark"
        case .awake: return "cup.and.saucer.fill"
        case .normal: return "display"
        }
    }

    var badge: Color {
        switch self {
        case .systemLocked: return Theme.red
        case .appLocked: return Theme.accent
        case .awakeAndOff: return Theme.orange
        case .signalOff: return Color(hex: 0x8E8E93)
        case .awake, .normal: return Theme.green
        }
    }
}

struct MenuBarLabel: View {
    @Environment(XDisplayController.self) private var controller
    var body: some View {
        Image(systemName: controller.menuBarState.symbol)
            .help(controller.menuBarState.title)
    }
}

/// 状态栏弹出面板（NSPopover 风格）。
struct MenuPanelView: View {
    @Environment(XDisplayController.self) private var controller
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let state = controller.menuBarState
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: state.symbol).foregroundStyle(Theme.accent)
                Text("xDisplay").font(.system(size: 13, weight: .semibold))
                Spacer()
                Tag(text: state.title, tone: controller.externalOnlineCount > 0 ? .on : .off)
            }
            .padding(.horizontal, 6).padding(.top, 2).padding(.bottom, 8)
            if AppEnvironment.shared.engine.phase == .deferred {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 1)
                    Text("传感设备已断开 · \(AppEnvironment.shared.engine.deferReason ?? "本机活跃中")，已暂缓自动锁屏")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: 0x0066CC))
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 7))
                .padding(.bottom, 6)
            }
            divider

            sectionLabel("物理屏信号")
            ForEach(controller.externals) { d in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(d.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text("\(d.connection) · \(d.resolutionText)").font(.system(size: 10.5)).foregroundStyle(Theme.txt2)
                    }
                    Spacer(minLength: 0)
                    XSwitch(isOn: Binding(get: { d.online }, set: { controller.setDisplay(id: d.id, on: $0) }))
                        .controlSize(.small)
                }
                .padding(.horizontal, 6).padding(.vertical, 5)
            }
            if controller.externals.isEmpty {
                Text("未检测到外接显示器").font(.system(size: 11)).foregroundStyle(Theme.txt2).padding(.horizontal, 6).padding(.vertical, 4)
            }
            // 内建屏被场景断开后，在这里也能直接连接回来
            ForEach(controller.displays.filter { $0.isBuiltin && !$0.online }) { d in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(d.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text("内建屏幕已断开").font(.system(size: 10.5)).foregroundStyle(Theme.orange)
                    }
                    Spacer(minLength: 0)
                    Button("连接") { controller.setDisplay(id: d.id, on: true) }.buttonStyle(.xPrimarySmall)
                }
                .padding(.horizontal, 6).padding(.vertical, 5)
            }
            HStack(spacing: 5) {
                chip("全部断开") { controller.setAllExternal(false) }
                chip("全部恢复") { controller.setAllExternal(true) }
            }
            .padding(.horizontal, 6).padding(.top, 4)
            divider

            awakeRow
            lockRow
            divider

            sectionLabel("快捷场景")
            ForEach(controller.scenes) { sc in
                PanelButton(action: { Task { await controller.runScene(id: sc.id) } }) {
                    sc.icon.image.frame(width: 16)
                    Text(sc.name).frame(maxWidth: .infinity, alignment: .leading)
                    Text(sc.shortcut?.display ?? "").font(.system(size: 10.5)).opacity(0.7)
                }
                .disabled(controller.sceneRun != nil)
            }
            sectionLabel("快速新建虚拟屏")
            HStack(spacing: 5) {
                chip("1080p") { quickVirtual(1920, 1080) }
                chip("2K") { quickVirtual(2560, 1440) }
                chip("4K") { quickVirtual(3840, 2160) }
            }
            .padding(.horizontal, 6)
            divider

            PanelButton(action: openMain) {
                Image(systemName: "macwindow").frame(width: 16)
                Text("打开主界面…").frame(maxWidth: .infinity, alignment: .leading)
            }
            PanelButton(action: { openWindow(id: "log"); NSApp.activate(ignoringOtherApps: true) }) {
                Image(systemName: "terminal").frame(width: 16)
                Text("事件日志…").frame(maxWidth: .infinity, alignment: .leading)
            }
            PanelButton(action: { NSApp.terminate(nil) }) {
                Image(systemName: "power").frame(width: 16)
                Text("退出 xDisplay").frame(maxWidth: .infinity, alignment: .leading)
                Text("⌘Q").font(.system(size: 10.5)).opacity(0.7)
            }
        }
        .padding(10)
        .frame(width: 296)
    }

    private var awakeRow: some View {
        let a = controller.awake
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Label("防休眠保持", systemImage: "cup.and.saucer").font(.system(size: 12, weight: .medium))
                Text(a.on ? (a.remain.map { "定时剩余 \(formatRemain($0))" } ?? "持续保持") : "未激活")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.txt2)
            }
            Spacer(minLength: 0)
            Picker("", selection: Binding(get: { a.mode }, set: { controller.setAwakeMode($0) })) {
                ForEach(AwakeMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().controlSize(.small).frame(width: 78)
            XSwitch(isOn: Binding(get: { a.on }, set: { controller.setAwake($0, mode: nil) })).controlSize(.small)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
    }

    private var lockRow: some View {
        let st = controller.lockState
        let mode = controller.settings.lockMode
        let title = st == .app ? "应用锁已激活" : st == .system ? "系统锁已锁定" : (mode == .app ? "锁定屏幕（应用锁）" : "锁定屏幕（系统锁）")
        let sub = st == .app ? "蓝牙靠近或按 \(controller.settings.appUnlockKey.display) 免密解除"
            : mode == .app ? "蓝牙靠近自动免密解除 · 后台继续运行" : "原生会话锁屏 · 需 Touch ID / 密码解锁"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Label(title, systemImage: mode == .app ? "checkmark.shield" : "lock").font(.system(size: 12, weight: .medium))
                Text(sub).font(.system(size: 10.5)).foregroundStyle(Theme.txt2).lineLimit(2)
            }
            Spacer(minLength: 0)
            if st == .app {
                Button("解除") { controller.unlockAppLock() }.buttonStyle(.xPrimarySmall)
            } else {
                Button(st == .system ? "已锁定" : "锁定") { controller.lock() }
                    .buttonStyle(.xSmall).disabled(st == .system)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
    }

    private var divider: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.vertical, 6) }

    private func sectionLabel(_ t: String) -> some View {
        Text(t).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.txt2).padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 4)
    }

    private func chip(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(t, action: action).buttonStyle(.xSmall)
    }

    private func quickVirtual(_ w: Int, _ h: Int) {
        let name = "虚拟屏 \(w)×\(h)"
        controller.addVirtual(VirtualDisplayConfig(name: name, width: w, height: h))
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct PanelButton<Content: View>: View {
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { content }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 5.5)
                .frame(maxWidth: .infinity)
                .foregroundStyle(hover && enabled ? Color.white : Theme.txt)
                .background(hover && enabled ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hover = $0 }
    }
}
