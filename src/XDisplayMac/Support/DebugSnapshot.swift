#if DEBUG
import AppKit
import SwiftUI
import XDisplayCore

/// 开发辅助：`xDisplay --snapshot <目录>` 把主窗口各页面渲染为 PNG 后退出。不需要屏幕录制权限。
@MainActor
enum DebugSnapshot {
    static func run(into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(1.5))
            guard let window = NSApp.windows.first(where: { $0.title == "xDisplay" && $0.contentView != nil }) else {
                print("snapshot: no main window")
                NSApp.terminate(nil)
                return
            }
            window.setContentSize(NSSize(width: 860, height: 560))
            AppEnvironment.shared.pairing.begin()
            for r in Route.allCases {
                AppEnvironment.shared.navigation.route = r
                let height: CGFloat = switch r {
                case .connection: 1660
                case .settings: 960
                default: 560
                }
                window.setContentSize(NSSize(width: 860, height: height))
                try? await Task.sleep(for: .seconds(0.6))
                if let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(r.rawValue).png"))
                    print("snapshot: \(r.rawValue)")
                }
            }
            snapshotSheets(into: dir)
            NSApp.terminate(nil)
        }
    }

    /// 弹窗（sheet）是独立窗口，主窗口快照拍不到，这里单独离屏渲染。
    private static func snapshotSheets(into dir: String) {
        let controller = AppEnvironment.shared.controller
        func render(_ name: String, _ view: some View) {
            let host = NSHostingView(rootView: view.environment(controller))
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            print("snapshot: \(name) \(Int(host.bounds.width))x\(Int(host.bounds.height))")
        }
        render("sheet-new-scene", NewSceneSheet())
        render("sheet-new-scene-screens", NewSceneSheet(preselect: [.builtinOff, .customOff, .customOn]))
        if let away = controller.scene(id: SceneDefinition.awayID) { render("sheet-edit-default-scene", NewSceneSheet(editing: away)) }
        render("sheet-new-virtual", NewVirtualDisplaySheet())
    }
}
#endif
