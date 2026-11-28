import SwiftUI
import XDisplayCore

@main
struct XDisplayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let controller = AppEnvironment.shared.controller

    var body: some Scene {
        Window("xDisplay", id: "main") {
            MainWindowView().environment(controller)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 560)
        .windowResizability(.contentMinSize)

        Window("事件日志", id: "log") {
            LogView().environment(controller)
        }
        .defaultSize(width: 620, height: 420)

        MenuBarExtra {
            MenuPanelView().environment(controller)
        } label: {
            MenuBarLabel().environment(controller)
        }
        .menuBarExtraStyle(.window)
    }
}
