import AppKit
import SwiftUI
import XDisplayCore

enum Route: String, CaseIterable, Identifiable {
    case displays, scenes, connection, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .displays: return "显示器总览"
        case .scenes: return "场景与快捷键"
        case .connection: return "联动与连接"
        case .settings: return "系统偏好"
        }
    }

    var symbol: String {
        switch self {
        case .displays: return "display"
        case .scenes: return "bolt"
        case .connection: return "iphone"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class Navigation {
    var route: Route = .displays
}

struct MainWindowView: View {
    @Environment(XDisplayController.self) private var controller
    private var nav = AppEnvironment.shared.navigation
    private var route: Route {
        get { nav.route }
        nonmutating set { nav.route = newValue }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 186)
            Rectangle().fill(Theme.hairlineStrong).frame(width: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch route {
                    case .displays: DisplaysView()
                    case .scenes: ScenesView()
                    case .connection: ConnectionView()
                    case .settings: SettingsView()
                    }
                }
                .padding(.horizontal, 22).padding(.top, 34).padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.windowBG)
        }
        .ignoresSafeArea()
        .frame(minWidth: 800, minHeight: 518)
        .overlay(alignment: .topTrailing) { ToastStack().padding(14) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("显示与联动")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.txt3)
                .padding(.horizontal, 19).padding(.top, 44).padding(.bottom, 6)
            VStack(spacing: 2) {
                ForEach(Route.allCases) { r in
                    SidebarItem(route: r, selected: route == r) { route = r }
                }
            }
            .padding(.horizontal, 10)
            Spacer(minLength: 0)
            sidebarFooter
        }
        .background(SidebarMaterial())
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(Theme.green).frame(width: 6, height: 6)
                Text("本机控制已就绪").font(.system(size: 11, weight: .medium))
            }
            Text(controller.menuBarState.title).font(.system(size: 11)).foregroundStyle(Theme.txt3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 19).padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}

struct ToastStack: View {
    @Environment(XDisplayController.self) private var controller

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(controller.toasts) { t in
                HStack(spacing: 8) {
                    Image(systemName: t.kind == .info ? "checkmark.circle" : "exclamationmark.triangle")
                    Text(t.text).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(color(t.kind))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .frame(maxWidth: 340, alignment: .leading)
                .background(Color(hex: 0x1C1C22, alpha: 0.92), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(border(t.kind), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: controller.toasts)
        .allowsHitTesting(false)
    }

    private func color(_ k: Toast.Kind) -> Color {
        switch k {
        case .info: return Color(hex: 0xF5F5F7)
        case .warn: return Color(hex: 0xFFB340)
        case .error: return Color(hex: 0xFF6961)
        }
    }

    private func border(_ k: Toast.Kind) -> Color {
        switch k {
        case .info: return Color.white.opacity(0.14)
        case .warn: return Theme.orange.opacity(0.45)
        case .error: return Theme.red.opacity(0.45)
        }
    }
}

private struct SidebarItem: View {
    let route: Route
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: route.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? Color.white : Theme.accent)
                    .frame(width: 16)
                Text(route.title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .foregroundStyle(selected ? Color.white : Theme.txt)
            .background(selected ? Theme.accent : (hover ? Color.primary.opacity(0.06) : .clear),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 侧边栏毛玻璃背景。
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
