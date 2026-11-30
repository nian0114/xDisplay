import IOKit.pwr_mgt
import XCTest
import XDisplayCore
@testable import xDisplay

final class SmokeTests: XCTestCase {
    func testKeyComboCarbonModifiers() {
        let c = KeyCombo(keyCode: 0, modifiers: [.option, .shift])
        XCTAssertNotEqual(c.carbonModifiers, 0)
    }

    func testHIDIdleTimeIsReadable() {
        let idle = SystemActivityDetector.hidIdleSeconds()
        XCTAssertNotNil(idle)
        XCTAssertGreaterThanOrEqual(idle ?? -1, 0)
    }

    func testVideoAssertionParserNormalizesHelpersAndIgnoresMusicOrSelf() {
        let displaySleep = kIOPMAssertionTypePreventUserIdleDisplaySleep as String
        let systemSleep = kIOPMAssertionTypePreventUserIdleSystemSleep as String

        // 仅音频播放（PreventUserIdleSystemSleep）与自身进程不应触发视频检测
        let nonVideo: [AnyHashable: Any] = [
            NSNumber(value: 100): [[kIOPMAssertionTypeKey as String: displaySleep, kIOPMAssertionLevelKey as String: 255]],
            NSNumber(value: 200): [[kIOPMAssertionTypeKey as String: systemSleep, kIOPMAssertionLevelKey as String: 255]],
            NSNumber(value: 300): [[kIOPMAssertionTypeKey as String: displaySleep, kIOPMAssertionLevelKey as String: 0]],
            NSNumber(value: 400): [[kIOPMAssertionTypeKey as String: displaySleep, kIOPMAssertionLevelKey as String: 255]],
        ]
        let none = SystemActivityDetector.parseVideoApp(from: nonVideo, excludingPID: 100) { pid, _ in
            pid == 400 ? "powerd" : "Music"
        }
        XCTAssertNil(none)

        // Chrome Helper 规整为 Google Chrome
        let chrome: [AnyHashable: Any] = [
            NSNumber(value: 500): [[kIOPMAssertionTypeKey as String: displaySleep, kIOPMAssertionLevelKey as String: 255]],
        ]
        XCTAssertEqual(
            SystemActivityDetector.parseVideoApp(from: chrome, excludingPID: 100) { _, _ in "Google Chrome Helper (Renderer)" },
            "Google Chrome"
        )

        // WebKit 规整为 Safari
        XCTAssertEqual(
            SystemActivityDetector.parseVideoApp(from: chrome, excludingPID: 100) { _, _ in "com.apple.WebKit.WebContent" },
            "Safari"
        )
    }

    func testSyntheticFallbackDisplayFilter() {
        XCTAssertTrue(CGDisplayBackend.isSyntheticFallbackDisplay(vendor: 0x756E_6B6E, model: 0x7669_7274))
        XCTAssertFalse(CGDisplayBackend.isSyntheticFallbackDisplay(vendor: 0x10AC, model: 0x413A))
        XCTAssertFalse(CGDisplayBackend.isSyntheticFallbackDisplay(vendor: 0x7878, model: 0x0001))
        XCTAssertTrue(CGDisplayBackend.isXDisplayVirtualDisplay(vendor: 0x7878, model: 0x0001))
        XCTAssertFalse(CGDisplayBackend.isXDisplayVirtualDisplay(vendor: 0x10AC, model: 0x413A))
    }
}
