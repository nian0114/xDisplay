import XCTest
import XDisplayCore
@testable import xDisplay

final class SmokeTests: XCTestCase {
    func testKeyComboCarbonModifiers() {
        let c = KeyCombo(keyCode: 0, modifiers: [.option, .shift])
        XCTAssertNotEqual(c.carbonModifiers, 0)
    }
}
