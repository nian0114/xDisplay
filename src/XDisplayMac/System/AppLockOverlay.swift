import AppKit
import SwiftUI
import XDisplayCore

/// 应用锁：为每块屏幕覆盖一个全屏遮罩窗口（防窥），后台任务继续运行。
@MainActor
final class AppLockOverlay: AppLockPresenter {
    private var windows: [NSWindow] = []
    private var screenObserver: NSObjectProtocol?
    private weak var controller: XDisplayController?
    var onVisibilityChanged: ((Bool) -> Void)?

    func attach(_ controller: XDisplayController) { self.controller = controller }

    func show() {
        guard windows.isEmpty, let controller else { return }
        rebuild(controller)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let c = self.controller, !self.windows.isEmpty else { return }
                self.rebuild(c)
            }
        }
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit]
        onVisibilityChanged?(true)
    }

    func hide() {
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }
        windows = []
        NSApp.presentationOptions = []
        onVisibilityChanged?(false)
    }

    private func rebuild(_ controller: XDisplayController) {
        windows.forEach { $0.orderOut(nil); $0.contentView = nil }
        windows = NSScreen.screens.map { screen in
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.hasShadow = false
            w.contentView = NSHostingView(rootView: AppLockView().environment(controller))
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            return w
        }
        windows.first?.makeKey()
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
