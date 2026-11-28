import AppKit
import ServiceManagement
import XDisplayCore
import XDisplayProtocol

/// 组装真实系统适配器与核心控制器的应用级单例。
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let controller: XDisplayController
    let shortcuts: ShortcutManager
    let navigation = Navigation()
    let engine: ProximityEngine
    let pairing = PairingManager()
    let hub: RemoteHub

    private let overlay = AppLockOverlay()
    private let displayBackend = CGDisplayBackend()
    private let virtualBackend = CGVirtualDisplayBackend()
    private var lan: LANServer?
    private var ble: BLEPeripheralTransport?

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
        controller.macName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        shortcuts = ShortcutManager(controller: controller)
        engine = ProximityEngine(controller: controller)
        hub = RemoteHub(controller: controller, engine: engine, pairing: pairing, secrets: KeychainSecretStore())
        overlay.attach(controller)
        displayBackend.excludedDisplayIDs = { [virtualBackend] in virtualBackend.activeDisplayIDs }
    }

    func start() {
        controller.onScenesChanged = { [weak self] in self?.shortcuts.reloadSceneShortcuts() }
        controller.onSettingsChanged = { [weak self] s in
            self?.shortcuts.reloadSceneShortcuts()
            self?.applyActivationPolicy(s)
            self?.applyAutostart(s)
            self?.hub.setTransportsEnabled(s.remoteEnabled)
        }
        overlay.onVisibilityChanged = { [weak self] visible in
            self?.shortcuts.setEmergencyKeyActive(visible)
        }
        controller.start()
        shortcuts.reloadSceneShortcuts()
        applyActivationPolicy(controller.settings)
        observeSystem()
        startRemote()
    }

    func shutdown() {
        hub.stop()
        controller.shutdown()
    }

    // MARK: - 远程通道

    private func startRemote() {
        // macID 在 controller.start() 后才可用，因此通道在此创建。
        let lan = LANServer(
            serviceName: "xDisplay-\(controller.macID.prefix(4))",
            txt: ["v": String(XDProtocol.version), "mac": controller.macID, "name": controller.macName]
        )
        let ble = BLEPeripheralTransport(macID: controller.macID)
        self.lan = lan
        self.ble = ble
        hub.attach(lan)
        hub.attach(ble)
        hub.start()
        hub.setTransportsEnabled(controller.settings.remoteEnabled)
    }

    /// 当前二维码内容；未处于配对状态返回 nil。
    func pairingURL() -> PairingURL? {
        guard let offer = pairing.activeOffer, let port = lan?.port else { return nil }
        let host = LocalNetwork.primaryIPv4() ?? ProcessInfo.processInfo.hostName
        return PairingURL(macID: controller.macID, macName: controller.macName, host: host, port: port,
                          publicKey: offer.publicKey, code: offer.code)
    }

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
            if CommandLine.arguments.contains("--print-pairing") {
                // 开发辅助：开始配对并把二维码内容打印到标准输出，供 xdisplay-testclient 使用。
                Task { @MainActor in
                    for _ in 0..<50 where AppEnvironment.shared.pairingURL() == nil {
                        if AppEnvironment.shared.pairing.offer == nil { AppEnvironment.shared.pairing.begin() }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    print("PAIRING_URL=\(AppEnvironment.shared.pairingURL()?.string ?? "unavailable")")
                    fflush(stdout)
                }
            }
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
