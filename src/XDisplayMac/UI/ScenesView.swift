import SwiftUI
import XDisplayCore

struct ScenesView: View {
    @Environment(XDisplayController.self) private var controller
    @State private var recorder = ShortcutRecorder()
    @State private var showNewScene = false
    @State private var editing: SceneDefinition?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("场景与快捷键").pageTitle().padding(.bottom, 4)
            Text("原子动作组合为场景宏 · 全局快捷键在任意 App 内均可触发（可直接按键盘组合测试）")
                .pageDesc().padding(.bottom, 16)

            SetGroup {
                SetRow(title: "全局快捷键总开关", subtitle: "关闭后所有已录制快捷键暂停响应", last: true) {
                    XSwitch(isOn: Binding(
                        get: { controller.settings.shortcutsOn },
                        set: { v in controller.updateSettings { $0.shortcutsOn = v } }
                    ))
                }
            }

            SectionTitle("场景列表（\(controller.scenes.count)）") {
                if !controller.missingDefaultScenes.isEmpty {
                    Button("恢复默认场景") { controller.restoreDefaultScenes() }
                        .buttonStyle(.xSmall).disabled(controller.sceneRun != nil)
                        .help("找回已删除的：" + controller.missingDefaultScenes.map(\.name).joined(separator: "、"))
                }
                Button { showNewScene = true } label: { Label("新建场景", systemImage: "plus") }
                    .buttonStyle(.xPrimarySmall)
            }

            if controller.scenes.isEmpty {
                Card { Text("还没有场景，点击右上角新建，或「恢复默认场景」").font(.system(size: 12)).foregroundStyle(Theme.txt2).frame(maxWidth: .infinity) }
            }
            VStack(spacing: 8) {
                ForEach(controller.scenes) { sc in
                    SceneCard(scene: sc, recorder: recorder, onEdit: { editing = sc })
                }
            }
            NoticeBar(icon: "info.circle", text: "支持键盘直触：按 \(KeyCombo.awayDefault.display) 触发「AI 离座挂机」，按 \(KeyCombo.backDefault.display) 触发「办公恢复模式」。")
        }
        .sheet(isPresented: $showNewScene) { NewSceneSheet() }
        .sheet(item: $editing) { NewSceneSheet(editing: $0) }
        .onDisappear { recorder.stop() }
    }
}

private struct SceneCard: View {
    @Environment(XDisplayController.self) private var controller
    let scene: SceneDefinition
    let recorder: ShortcutRecorder
    let onEdit: () -> Void
    @State private var confirmDelete = false

    private var run: SceneRun? { controller.sceneRun?.id == scene.id ? controller.sceneRun : nil }
    private var recording: Bool { recorder.target == scene.id }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    scene.icon.image
                        .font(.system(size: 15))
                        .foregroundStyle(scene.icon == .sun ? Theme.orange : Theme.accent)
                        .frame(width: 32, height: 32)
                        .background((scene.icon == .sun ? Theme.orange : Theme.accent).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(scene.name).font(.system(size: 13, weight: .semibold))
                            Tag(text: scene.custom ? "自定义" : "内置", tone: scene.custom ? .blue : .off)
                            if controller.proximity.awayAction == ProximitySettings.sceneAction(scene.id) {
                                Tag(text: "近场离座", tone: .orange)
                            }
                            if controller.proximity.returnAction == ProximitySettings.sceneAction(scene.id) {
                                Tag(text: "近场回座", tone: .on)
                            }
                        }
                        Text("\(scene.actions.count) 个原子动作 · 顺序执行")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Task { await controller.runScene(id: scene.id) }
                    } label: {
                        if run != nil { Text("执行中…") } else { Label("执行", systemImage: "play.fill").labelStyle(.titleAndIcon) }
                    }
                    .buttonStyle(.xPrimarySmall).disabled(controller.sceneRun != nil)
                    Button("编辑", action: onEdit).buttonStyle(.xSmall).disabled(controller.sceneRun != nil)
                    Button("删除") { confirmDelete = true }.buttonStyle(.xDangerSmall).disabled(controller.sceneRun != nil)
                }

                FlowSteps(labels: scene.actions.map { controller.label(for: $0) }, run: run)

                HStack(spacing: 8) {
                    Text("全局快捷键").font(.system(size: 11.5)).foregroundStyle(Theme.txt2)
                    KeyCap(text: recording ? "按下组合键…" : (scene.shortcut?.display ?? "未设置"), recording: recording)
                    if !recording, scene.shortcut != nil, controller.settings.shortcutsOn,
                       AppEnvironment.shared.shortcuts.failedSceneIDs.contains(scene.id) {
                        Tag(text: "未生效", tone: .red)
                            .help("这个组合键已被系统或其他应用占用，请换一个，或关闭占用它的应用")
                    }
                    Button(recording ? "取消" : "录制") { toggleRecording() }.buttonStyle(.xSmall)
                    if scene.shortcut != nil {
                        Button("清除") { controller.setShortcut(sceneID: scene.id, nil) }.buttonStyle(.xDangerSmall)
                    }
                    Spacer(minLength: 0)
                    if scene.actions.contains(.lockDefault) {
                        Text("锁屏方式").font(.system(size: 11)).foregroundStyle(Theme.txt2)
                        Picker("", selection: Binding(
                            get: { scene.lockOverride },
                            set: { controller.setLockOverride(sceneID: scene.id, $0) }
                        )) {
                            Text("跟随偏好（\(controller.settings.lockMode == .app ? "应用锁" : "系统锁")）").tag(LockMode?.none)
                            Text("xDisplay 应用锁").tag(LockMode?.some(.app))
                            Text("macOS 系统锁").tag(LockMode?.some(.system))
                        }
                        .labelsHidden().frame(width: 190)
                    } else {
                        Text("录制时自动检测快捷键冲突").font(.system(size: 11)).foregroundStyle(Theme.txt3)
                    }
                }
            }
        }
        .confirmationDialog("删除场景「\(scene.name)」？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { controller.deleteScene(id: scene.id) }
        } message: {
            Text(scene.custom ? "此操作无法撤销。" : "这是默认场景，删除后可以在场景列表右上角点「恢复默认场景」找回。")
        }
    }

    private func toggleRecording() {
        if recording { recorder.stop(); return }
        recorder.start(target: scene.id) { combo in
            guard combo.isValidGlobalShortcut else {
                controller.toast("快捷键需包含 ⌃、⌥ 或 ⌘ 之一", .warn)
                return false
            }
            if let other = controller.sceneUsing(shortcut: combo, excluding: scene.id) {
                controller.toast("\(combo.display) 已被「\(other.name)」使用", .warn)
                return false
            }
            controller.setShortcut(sceneID: scene.id, combo)
            if AppEnvironment.shared.shortcuts.failedSceneIDs.contains(scene.id) {
                controller.toast("\(combo.display) 已被系统或其他应用占用，快捷键不会生效", .warn)
            } else if combo.mayBeBlockedBySystem {
                controller.toast("提示：部分 macOS 版本不会响应仅用 ⌥ 或 ⌥⇧ 的全局快捷键。按下没反应的话，请改用带 ⌃ 或 ⌘ 的组合", .warn)
            }
            return true
        }
    }
}

/// 步骤链：已完成 / 执行中高亮。
struct FlowSteps: View {
    let labels: [String]
    var run: SceneRun?

    var body: some View {
        FlowLayout(spacing: 5) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                HStack(spacing: 5) {
                    Text("\(i + 1). \(label)")
                        .font(.system(size: 11, weight: state(i) == .idle ? .medium : .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(color(state(i)).fg)
                        .background(color(state(i)).bg, in: RoundedRectangle(cornerRadius: 5))
                    if i < labels.count - 1 {
                        Text("→").font(.system(size: 10)).foregroundStyle(Color(hex: 0xC7C7CC))
                    }
                }
            }
        }
    }

    private enum StepState { case idle, running, done }

    private func state(_ i: Int) -> StepState {
        guard let run else { return .idle }
        return i < run.index ? .done : (i == run.index ? .running : .idle)
    }

    private func color(_ s: StepState) -> (fg: Color, bg: Color) {
        switch s {
        case .idle: return (Theme.txt2, Theme.fill)
        case .running: return (Color(hex: 0xB26200), Theme.orange.opacity(0.16))
        case .done: return (Color(hex: 0x1E8E3E), Theme.green.opacity(0.16))
        }
    }
}

struct KeyCap: View {
    let text: String
    var recording = false

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            .frame(minWidth: 54)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .foregroundStyle(recording ? Color(hex: 0xB26200) : Theme.txt)
            .background(recording ? Theme.orange.opacity(0.14) : Theme.fill, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(recording ? Theme.orange : Color(hex: 0xC7C7CC), lineWidth: 0.5))
            .opacity(recording ? 0.85 : 1)
    }
}

/// 简单的自动换行布局。
struct FlowLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(in: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(in: bounds.width, subviews: subviews)
        for (i, p) in result.points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func layout(in width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        var points: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            points.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxW = max(maxW, x - spacing)
        }
        return (CGSize(width: maxW, height: y + rowH), points)
    }
}

struct NewSceneSheet: View {
    @Environment(XDisplayController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = ShortcutRecorder()

    private let editingID: String?
    @State private var name: String
    @State private var icon: SceneIcon
    @State private var order: [SceneActionKey]
    @State private var selected: Set<SceneActionKey>
    /// 「自定义屏幕」动作各自勾选的目标屏幕。
    @State private var targets: [SceneActionKey: Set<String>]
    @State private var shortcut: KeyCombo?

    private var isEditing: Bool { editingID != nil }

    /// 新建场景。`preselect` 是默认勾选的动作，也用于界面快照。
    init(preselect: [SceneActionKey] = [.awakeOn, .extOff, .lockApp]) {
        editingID = nil
        _name = State(initialValue: "")
        _icon = State(initialValue: .sliders)
        _selected = State(initialValue: Set(preselect))
        _order = State(initialValue: preselect + SceneActionKey.userSelectable.filter { !preselect.contains($0) })
        _targets = State(initialValue: [:])
        _shortcut = State(initialValue: nil)
    }

    /// 编辑已有场景（默认场景与自定义场景相同）：已有步骤按原顺序排在最前，其余动作排在后面供追加。
    init(editing scene: SceneDefinition) {
        editingID = scene.id
        let keys = scene.actions.map(\.key)
        _name = State(initialValue: scene.name)
        _icon = State(initialValue: scene.icon)
        _selected = State(initialValue: Set(keys))
        _order = State(initialValue: keys + SceneActionKey.userSelectable.filter { !keys.contains($0) })
        _targets = State(initialValue: Dictionary(scene.actions.filter { $0.key.needsTargets }.map { ($0.key, Set($0.targets)) },
                                                  uniquingKeysWith: { a, _ in a }))
        _shortcut = State(initialValue: scene.shortcut)
    }

    /// 按当前顺序组装的步骤；目标按「屏幕列表」的顺序排列，保证结果稳定。
    private var chosen: [SceneAction] {
        let screens = controller.screenChoices.map(\.id)
        return order.filter(selected.contains).map { key in
            guard key.needsTargets else { return SceneAction(key) }
            let picked = targets[key] ?? []
            return SceneAction(key, targets: screens.filter(picked.contains))
        }
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !chosen.isEmpty
            && chosen.allSatisfy { !$0.key.needsTargets || !$0.targets.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isEditing ? "编辑场景" : "新建自定义场景").font(.system(size: 15, weight: .bold)).padding(.bottom, 14)
            HStack(alignment: .top, spacing: 10) {
                label("场景名称") { TextField("例如：纯推理挂机、会议防窥", text: $name).textFieldStyle(.roundedBorder) }
                    .frame(maxWidth: .infinity)
                label("图标") {
                    Picker("", selection: $icon) { ForEach(SceneIcon.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                }.frame(width: 130)
            }
            label("勾选并排序原子动作（按自上而下顺序执行）") {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(Array(order.enumerated()), id: \.element) { idx, key in
                            actionRow(idx: idx, key: key)
                        }
                    }
                    .padding(6)
                }
                // 动作较多，固定高度并允许滚动（与原型的 max-height + overflow 一致）
                .frame(height: 250)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairlineStrong, lineWidth: 0.5))
                NoticeBar(icon: "info.circle", text: chosen.isEmpty ? "尚未选择原子动作"
                          : chosen.enumerated().map { "\($0 + 1). \(controller.label(for: $1))" }.joined(separator: "  →  "))
            }
            label(isEditing ? "快捷键" : "初始快捷键（可选，创建后也可在列表中随时录制）") {
                HStack(spacing: 8) {
                    KeyCap(text: recorder.target != nil ? "按下组合键…" : (shortcut?.display ?? "未设置"), recording: recorder.target != nil)
                    Button(recorder.target != nil ? "取消" : "录制组合键") { toggleRecord() }.buttonStyle(.xSmall)
                    if shortcut != nil { Button("清除") { shortcut = nil }.buttonStyle(.xDangerSmall) }
                }
            }
            HStack {
                Spacer()
                Button("取消") { recorder.stop(); dismiss() }.buttonStyle(.x).keyboardShortcut(.cancelAction)
                Button(isEditing ? "保存" : "创建场景") {
                    recorder.stop()
                    if let id = editingID {
                        if controller.updateScene(id: id, name: name, icon: icon, actions: chosen, shortcut: shortcut) { dismiss() }
                        else { controller.toast("无法保存：场景正在执行，或快捷键已被其他场景使用", .warn) }
                    } else if controller.createCustomScene(name: name, icon: icon, actions: chosen, shortcut: shortcut) != nil {
                        dismiss()
                    }
                }
                .buttonStyle(.xPrimary).keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(width: 430)
        .background(Theme.windowBG)
        .onDisappear { recorder.stop() }
    }

    @ViewBuilder
    private func actionRow(idx: Int, key: SceneActionKey) -> some View {
        let on = selected.contains(key)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { on },
                    set: { if $0 { selected.insert(key) } else { selected.remove(key) } }
                )).labelsHidden().toggleStyle(.checkbox)
                Text(key.label).font(.system(size: 12, weight: .medium))
                Spacer()
                Button { order.swapAt(idx, idx - 1) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.xSmall).disabled(idx == 0).help("上移")
                Button { order.swapAt(idx, idx + 1) } label: { Image(systemName: "arrow.down") }
                    .buttonStyle(.xSmall).disabled(idx == order.count - 1).help("下移")
            }
            if on && key.needsTargets { screenPicker(for: key) }
            if on && key == .lockDefault {
                Text("按本场景的锁屏方式锁屏（可在场景卡片右侧设置），未指定时跟随「系统偏好」里的默认方式。")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.txt3).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
            if on && key == .awakeReleaseAuto {
                Text("按「系统偏好」里的延迟时间释放防休眠，一般放在恢复外接屏之后。")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.txt3).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
            if on && key == .builtinOff {
                Text("安全保护：至少会保留一块可用屏幕；若外接屏被拔出，内建屏会自动恢复。合盖状态下没有内建屏，此步骤会被跳过。")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.txt3).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(on ? Theme.accent.opacity(0.10) : Theme.fill, in: RoundedRectangle(cornerRadius: 6))
    }

    /// 「自定义屏幕」动作：勾选要断开 / 连接的具体屏幕（内建、外接、虚拟）。
    private func screenPicker(for key: SceneActionKey) -> some View {
        let choices = controller.screenChoices
        let picked = targets[key] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            if choices.isEmpty {
                Text("未检测到可选的屏幕").font(.system(size: 11)).foregroundStyle(Theme.txt2)
            }
            ForEach(choices) { c in
                HStack(spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { picked.contains(c.id) },
                        set: { v in
                            var set = targets[key] ?? []
                            if v { set.insert(c.id) } else { set.remove(c.id) }
                            targets[key] = set
                        }
                    )) {
                        Text(c.name).font(.system(size: 11.5))
                    }
                    .toggleStyle(.checkbox)
                    Tag(text: c.kindTitle, tone: c.kind == .virtual ? .blue : (c.kind == .builtin ? .purple : .off))
                }
            }
            if !choices.isEmpty && picked.isEmpty {
                Text("请至少勾选一块屏幕").font(.system(size: 10.5)).foregroundStyle(Theme.orange)
            }
        }
        .padding(.leading, 26).padding(.bottom, 2)
    }

    private func toggleRecord() {
        if recorder.target != nil { recorder.stop(); return }
        recorder.start(target: "newScene") { combo in
            guard combo.isValidGlobalShortcut else {
                controller.toast("快捷键需包含 ⌃、⌥ 或 ⌘ 之一", .warn); return false
            }
            if let other = controller.sceneUsing(shortcut: combo, excluding: editingID) {
                controller.toast("\(combo.display) 已被「\(other.name)」使用", .warn); return false
            }
            shortcut = combo
            return true
        }
    }

    private func label<C: View>(_ text: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.txt2)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 12)
    }
}
