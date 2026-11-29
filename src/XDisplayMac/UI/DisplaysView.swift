import SwiftUI
import XDisplayCore

struct DisplaysView: View {
    @Environment(XDisplayController.self) private var controller
    @State private var showNewVirtual = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("显示器总览").pageTitle().padding(.bottom, 4)
            Text("物理屏信号控制与虚拟屏管理 · 断开后显示器进入无信号待机，恢复时还原分辨率与排列")
                .pageDesc().padding(.bottom, 8)

            SectionTitle("物理显示器（\(controller.externalOnlineCount)/\(controller.externals.count) 外接在线）") {
                Button("全部断开") { controller.setAllExternal(false) }
                    .buttonStyle(.xSmall).disabled(controller.externalOnlineCount == 0)
                Button("全部恢复") { controller.setAllExternal(true) }
                    .buttonStyle(.xPrimarySmall).disabled(controller.externalOnlineCount == controller.externals.count)
            }

            VStack(spacing: 8) {
                ForEach(controller.displays) { PhysicalDisplayRow(display: $0) }
            }
            NoticeBar(icon: "checkmark.shield",
                      text: "合盖保护：断开全部外接屏时将校验防休眠策略，防止系统直接进入深度睡眠（可在「系统偏好」配置自动联动）。")

            SectionTitle("虚拟显示器（\(controller.enabledVirtualCount) 启用 / \(controller.virtuals.count) 配置）") {
                Button { showNewVirtual = true } label: { Label("新建虚拟屏", systemImage: "plus") }
                    .buttonStyle(.xPrimarySmall)
            }
            if controller.virtuals.isEmpty {
                Card { Text("暂无虚拟屏，点击右上角新建").font(.system(size: 12)).foregroundStyle(Theme.txt2).frame(maxWidth: .infinity) }
            }
            VStack(spacing: 8) {
                ForEach(controller.virtuals) { VirtualDisplayRow(config: $0) }
            }
        }
        .sheet(isPresented: $showNewVirtual) { NewVirtualDisplaySheet() }
    }
}

private struct PhysicalDisplayRow: View {
    @Environment(XDisplayController.self) private var controller
    let display: PhysicalDisplay

    var body: some View {
        Card {
            HStack(spacing: 11) {
                DisplayGlyph(style: display.isBuiltin ? .builtin : .physical, online: display.online)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(display.name).font(.system(size: 13, weight: .semibold))
                        if display.isBuiltin { Tag(text: "主屏 · 内置", tone: .purple) }
                    }
                    Text("\(display.connection) · \(display.resolutionText)")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                }
                Spacer(minLength: 0)
                Tag(text: display.online ? "信号输出中" : "已断开", tone: display.online ? .on : .off)
                XSwitch(isOn: Binding(
                    get: { display.online },
                    set: { controller.setDisplay(id: display.id, on: $0) }
                ))
                // 内建屏不能在这里手动断开（受合盖保护策略管理，只能在场景里设置）；但断开之后必须能在这里连接回来。
                .disabled(display.isBuiltin && display.online)
                .help(display.isBuiltin
                      ? (display.online ? "内置屏受合盖保护策略管理，断开请在场景里设置" : "连接内建屏幕")
                      : (display.online ? "断开信号" : "恢复信号"))
            }
        }
    }
}

private struct VirtualDisplayRow: View {
    @Environment(XDisplayController.self) private var controller
    let config: VirtualDisplayConfig

    var body: some View {
        Card {
            HStack(spacing: 11) {
                DisplayGlyph(style: .virtual, online: config.enabled)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.name).font(.system(size: 13, weight: .semibold))
                    Text("\(config.resolutionText) · \(config.hz)Hz\(config.hidpi ? " · HiDPI 缩放" : "")")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                }
                Spacer(minLength: 0)
                Tag(text: config.enabled ? "已挂载" : "已禁用", tone: config.enabled ? .blue : .off)
                XSwitch(isOn: Binding(
                    get: { config.enabled },
                    set: { _ in controller.toggleVirtual(id: config.id) }
                ), tint: Theme.accent)
                .help("启用/禁用（保留配置）")
                Button("删除") { controller.removeVirtual(id: config.id) }.buttonStyle(.xDangerSmall)
            }
        }
    }
}

struct NewVirtualDisplaySheet: View {
    @Environment(XDisplayController.self) private var controller
    @Environment(\.dismiss) private var dismiss

    private struct Preset: Hashable { let title: String; let w: Int; let h: Int }
    private static let presets = [
        Preset(title: "1920 × 1080（1080p）", w: 1920, h: 1080),
        Preset(title: "2560 × 1440（2K）", w: 2560, h: 1440),
        Preset(title: "3840 × 2160（4K）", w: 3840, h: 2160),
        Preset(title: "自定义", w: 0, h: 0),
    ]

    @State private var name = "虚拟屏 \(Int.random(in: 10...99))"
    @State private var preset = presets[2]
    @State private var width = 3440
    @State private var height = 1440
    @State private var hz = 60
    @State private var hidpi = true

    private var resolved: (w: Int, h: Int) { preset.w == 0 ? (width, height) : (preset.w, preset.h) }
    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (640...7680).contains(resolved.w) && (480...4320).contains(resolved.h)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("新建虚拟显示器").font(.system(size: 15, weight: .bold)).padding(.bottom, 14)
            field("名称") { TextField("", text: $name).textFieldStyle(.roundedBorder) }
            field("分辨率") {
                Picker("", selection: $preset) {
                    ForEach(Self.presets, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden()
            }
            if preset.w == 0 {
                HStack(spacing: 10) {
                    field("宽（px）") { TextField("", value: $width, format: .number.grouping(.never)).textFieldStyle(.roundedBorder) }
                    field("高（px）") { TextField("", value: $height, format: .number.grouping(.never)).textFieldStyle(.roundedBorder) }
                }
            }
            HStack(spacing: 10) {
                field("刷新率") {
                    Picker("", selection: $hz) { Text("60").tag(60); Text("120").tag(120) }.labelsHidden()
                }
                field("HiDPI 缩放") {
                    Picker("", selection: $hidpi) { Text("开启（Retina）").tag(true); Text("关闭").tag(false) }.labelsHidden()
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.x).keyboardShortcut(.cancelAction)
                Button("创建并挂载") {
                    let r = resolved
                    let cfg = VirtualDisplayConfig(name: name.trimmingCharacters(in: .whitespaces), width: r.w, height: r.h, hidpi: hidpi, hz: hz)
                    if controller.addVirtual(cfg) { dismiss() }
                }
                .buttonStyle(.xPrimary).keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(width: 390)
        .background(Theme.windowBG)
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.txt2)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 12)
    }
}
