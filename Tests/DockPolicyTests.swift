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

    func testReopenWithoutWindowsIsHandledBySolfinOnly() {
        // Solfin reopens the window itself; letting the system continue makes SwiftUI open a second one.
        XCTAssertFalse(DockPolicy.letSystemHandleReopen(hasVisibleWindows: false))
        XCTAssertTrue(DockPolicy.letSystemHandleReopen(hasVisibleWindows: true))
    }

    func testOnlyVisibleOrMinimizedWindowsAreReused() {
        XCTAssertTrue(DockPolicy.canReuseMainWindow(isVisible: true, isMiniaturized: false))
        XCTAssertTrue(DockPolicy.canReuseMainWindow(isVisible: false, isMiniaturized: true))
        XCTAssertFalse(DockPolicy.canReuseMainWindow(isVisible: false, isMiniaturized: false))
    }
}
