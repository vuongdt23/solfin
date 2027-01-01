import XCTest
import AppKit

final class DockPolicyTests: XCTestCase {
    func testNoWindowsIsAccessory() {
        XCTAssertEqual(DockPolicy.activationPolicy(visibleMainWindows: 0, miniaturizedMainWindows: 0), .accessory)
    }

    func testVisibleWindowIsRegular() {
        XCTAssertEqual(DockPolicy.activationPolicy(visibleMainWindows: 1, miniaturizedMainWindows: 0), .regular)
    }

    func testMiniaturizedKeepsDockIcon() {
        XCTAssertEqual(DockPolicy.activationPolicy(visibleMainWindows: 0, miniaturizedMainWindows: 1), .regular)
    }

    func testMainWindowIdentifierMatching() {
        XCTAssertTrue(DockPolicy.isMainWindowIdentifier("main-AppWindow-1"))
        XCTAssertTrue(DockPolicy.isMainWindowIdentifier("main"))
        XCTAssertFalse(DockPolicy.isMainWindowIdentifier("com_apple_SwiftUI_Settings_window"))
        XCTAssertFalse(DockPolicy.isMainWindowIdentifier(nil))
    }
}
