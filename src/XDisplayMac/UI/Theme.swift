import AppKit
import SwiftUI
import XDisplayCore

// 设计 token 与基础组件，数值来自 prototype/DESIGN_SPEC.md。

extension Color {
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

enum Theme {
    static let accent = Color(hex: 0x007AFF)
    static let green = Color(hex: 0x34C759)
    static let orange = Color(hex: 0xFF9500)
    static let red = Color(hex: 0xFF3B30)
    static let purple = Color(hex: 0x5856D6)

    static let txt = Color(light: Color(hex: 0x1D1D1F), dark: Color(hex: 0xF5F5F7))
    static let txt2 = Color(light: Color(hex: 0x6E6E73), dark: Color(hex: 0xAEAEB2))
    static let txt3 = Color(light: Color(hex: 0x76767B), dark: Color(hex: 0x8E8E93))

    static let windowBG = Color(light: Color(hex: 0xF5F5F7), dark: Color(hex: 0x1E1E20))
    static let card = Color(light: .white, dark: Color(hex: 0x2A2A2D))
    static let fill = Color(light: Color(hex: 0xF2F2F7), dark: Color(hex: 0x3A3A3C))
    static let hairline = Color(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.10))
    static let hairlineStrong = Color(light: Color.black.opacity(0.14), dark: Color.white.opacity(0.16))
    static let accentSoft = accent.opacity(0.12)

    static let radius: CGFloat = 10
    static let radiusSM: CGFloat = 6
    static let radiusLG: CGFloat = 12
}

// MARK: - 文本

extension View {
    func pageTitle() -> some View { font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.txt) }
    func pageDesc() -> some View { font(.system(size: 12)).foregroundStyle(Theme.txt2).lineSpacing(2) }
}

// MARK: - 按钮

struct XButtonStyle: ButtonStyle {
    enum Kind { case normal, primary, danger }
    var kind: Kind = .normal
    var small = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 11.5 : 12, weight: .medium))
            .padding(.horizontal, small ? 9 : 11)
            .frame(height: small ? 22 : 26)
            .foregroundStyle(foreground)
            .background(background(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: Theme.radiusSM))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM).stroke(kind == .primary ? Theme.accent : Theme.hairlineStrong, lineWidth: 0.5))
            .shadow(color: kind == .primary ? Theme.accent.opacity(0.25) : .black.opacity(0.06), radius: 0.8, y: 0.5)
            .opacity(enabled ? 1 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusSM))
    }

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .danger: return Theme.red
        case .normal: return Theme.txt
        }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary: return pressed ? Color(hex: 0x0062CC) : Theme.accent
        default: return pressed ? Theme.fill : Theme.card
        }
    }
}

extension ButtonStyle where Self == XButtonStyle {
    static var x: XButtonStyle { XButtonStyle() }
    static var xSmall: XButtonStyle { XButtonStyle(small: true) }
    static var xPrimary: XButtonStyle { XButtonStyle(kind: .primary) }
    static var xPrimarySmall: XButtonStyle { XButtonStyle(kind: .primary, small: true) }
    static var xDangerSmall: XButtonStyle { XButtonStyle(kind: .danger, small: true) }
}

// MARK: - 标签 / 开关

struct Tag: View {
    enum Tone { case on, off, blue, orange, purple, red }
    let text: String
    var tone: Tone = .off

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .foregroundStyle(colors.fg)
            .background(colors.bg, in: RoundedRectangle(cornerRadius: 5))
    }

    private var colors: (fg: Color, bg: Color) {
        switch tone {
        case .on: return (Color(hex: 0x1E8E3E), Theme.green.opacity(0.14))
        case .off: return (Color(hex: 0x8E8E93), Theme.fill)
        case .blue: return (Color(hex: 0x0066CC), Theme.accent.opacity(0.12))
        case .orange: return (Color(hex: 0xB26200), Theme.orange.opacity(0.14))
        case .purple: return (Color(hex: 0x4644B8), Theme.purple.opacity(0.12))
        case .red: return (Color(hex: 0xC92A22), Theme.red.opacity(0.12))
        }
    }
}

struct XSwitch: View {
    @Binding var isOn: Bool
    var tint: Color = Theme.green
    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(tint)
    }
}

// MARK: - 容器

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairlineStrong, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
    }
}

/// 分组标题，右侧可放操作按钮。
struct SectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.txt2)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.top, 18).padding(.bottom, 8)
    }
}

extension SectionTitle {
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String) { self.title = title; self.trailing = EmptyView() }
}

/// 设置分组：白底圆角容器，行之间 0.5pt 分隔线。
struct SetGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairlineStrong, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .padding(.bottom, 12)
    }
}

struct SetRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var last = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.txt)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.txt2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
        }
    }
}

struct NoticeBar: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Theme.accent)
            Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.accent.opacity(0.16), lineWidth: 0.5))
        .padding(.top, 6)
    }
}

/// 显示器缩略图标：44×30。
struct DisplayGlyph: View {
    enum Style { case physical, builtin, virtual }
    var style: Style
    var online: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(fill)
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(border, style: StrokeStyle(lineWidth: 1.5, dash: style == .virtual && online ? [3, 2] : []))
            Image(systemName: icon).font(.system(size: 13, weight: .regular))
                .foregroundStyle(online ? Color.white.opacity(0.9) : Color(hex: 0x636366))
        }
        .frame(width: 44, height: 30)
    }

    private var icon: String {
        if !online { return "display.trianglebadge.exclamationmark" }
        switch style {
        case .builtin: return "laptopcomputer"
        case .virtual: return "rectangle.dashed"
        case .physical: return "display"
        }
    }

    private var fill: AnyShapeStyle {
        guard online else { return AnyShapeStyle(style == .virtual ? Color(hex: 0x2C2C2E) : Color(hex: 0x1C1C1E)) }
        switch style {
        case .physical: return AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x2563EB), Color(hex: 0x7C3AED)], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .builtin: return AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x1E293B), Color(hex: 0x475569)], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .virtual: return AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x0A84FF), Color(hex: 0x38BDF8)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private var border: Color {
        if style == .virtual { return online ? Theme.accent.opacity(0.65) : Color(hex: 0x8E8E93) }
        return Color(hex: 0xD1D1D6)
    }
}

extension SceneIcon {
    var image: Image { Image(systemName: symbol) }
}

extension Duration {
    static func seconds(_ s: Int) -> Duration { .seconds(Int64(s)) }
}

func formatRemain(_ s: Int) -> String {
    String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
}
