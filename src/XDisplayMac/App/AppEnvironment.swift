import AppKit
import ServiceManagement
import XDisplayCore

/// 组装真实系统适配器与核心控制器的应用级单例。
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let controller: XDisplayController
    let shortcuts: ShortcutManager
    let navigation = Navigation()
    private let overlay = AppLockOverlay()
    private let displayBackend = CGDisplayBackend()
    private let virtualBackend = CGVirtualDisplayBackend()

    private init() {
        let storeURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("xDisplay/state.json")
        controller = XDisplayController(
            displayBackend: displayBackend,
            virtualBackend: virtualBackend,
            power: IOKitPowerBackend(),
            systemLock: SystemLockBackendImpl(),
            appLockPresenter: overlay,
            store: JSONFileStore(url: storeURL)
        )
        shortcuts = ShortcutManager(controller: controller)
        overlay.attach(controller)
        displayBackend.excludedDisplayIDs = { [virtualBackend] in virtualBackend.activeDisplayIDs }
    }

    func start() {
        controller.onScenesChanged = { [weak self] in self?.shortcuts.reloadSceneShortcuts() }
        controller.onSettingsChanged = { [weak self] s in
            self?.shortcuts.reloadSceneShortcuts()
            self?.applyActivationPolicy(s)
            self?.applyAutostart(s)
        }
        overlay.onVisibilityChanged = { [weak self] visible in
            self?.shortcuts.setEmergencyKeyActive(visible)
        }
        controller.start()
        shortcuts.reloadSceneShortcuts()
        applyActivationPolicy(controller.settings)
        observeSystem()
    }

    func shutdown() { controller.shutdown() }

    // MARK: - 系统事件

    private func observeSystem() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.systemLockChanged(locked: true) }
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.systemLockChanged(locked: false) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.refreshDisplays() }
        }
    }

    // MARK: - 运行形态

    private func applyActivationPolicy(_ s: AppSettings) {
        NSApp.setActivationPolicy(s.menubarOnly ? .accessory : .regular)
    }

    /// 只在用户切换开关时同步登录项，启动时不改动，避免开发构建被意外注册。
    private func applyAutostart(_ s: AppSettings) {
        do {
            let svc = SMAppService.mainApp
            if s.autostart, svc.status != .enabled { try svc.register() }
            if !s.autostart, svc.status == .enabled { try svc.unregister() }
        } catch {
            controller.log(.sys, "设置开机自启动失败：\(error.localizedDescription)")
            controller.toast("设置开机自启动失败：\(error.localizedDescription)", .error)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironment.shared.start()
            #if DEBUG
            if CommandLine.arguments.contains("--selftest") { DebugSelfTest.run() }
            if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
                DebugSnapshot.run(into: CommandLine.arguments[i + 1])
            }
            #endif
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppEnvironment.shared.shutdown() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
