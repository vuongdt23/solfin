import XCTest

final class PanelPlacementTests: XCTestCase {
    // AppKit screen coordinates: origin bottom-left, menu bar at the top of the visible frame.
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)   // visibleFrame below a 25pt menu bar on a 900pt screen
    let size = CGSize(width: 360, height: 500)

    func testCentredUnderIcon() {
        let icon = CGRect(x: 800, y: 876, width: 24, height: 24)
        let f = PanelPlacement.frame(iconRect: icon, panelSize: size, visibleFrame: screen)
        XCTAssertEqual(f.midX, icon.midX, accuracy: 0.5)
        XCTAssertEqual(f.maxY, icon.minY - 6, accuracy: 0.5)
        XCTAssertEqual(f.height, 500, accuracy: 0.5)
    }

    func testClampedAtRightEdge() {
        let icon = CGRect(x: 1410, y: 876, width: 24, height: 24)
        let f = PanelPlacement.frame(iconRect: icon, panelSize: size, visibleFrame: screen)
        XCTAssertLessThanOrEqual(f.maxX, screen.maxX - 8 + 0.01)
        XCTAssertEqual(f.width, 360, accuracy: 0.5)
    }

    func testClampedAtLeftEdge() {
        let icon = CGRect(x: 4, y: 876, width: 24, height: 24)
        let f = PanelPlacement.frame(iconRect: icon, panelSize: size, visibleFrame: screen)
        XCTAssertGreaterThanOrEqual(f.minX, screen.minX + 8 - 0.01)
    }

    func testSecondaryDisplayOffsetOrigin() {
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        let icon = CGRect(x: 3300, y: 1056, width: 24, height: 24)
        let f = PanelPlacement.frame(iconRect: icon, panelSize: size, visibleFrame: second)
        XCTAssertGreaterThanOrEqual(f.minX, second.minX + 8 - 0.01)
        XCTAssertLessThanOrEqual(f.maxX, second.maxX - 8 + 0.01)
        XCTAssertEqual(f.maxY, icon.minY - 6, accuracy: 0.5)
    }

    func testHeightCappedToVisibleFrame() {
        let small = CGRect(x: 0, y: 0, width: 1280, height: 375)
        let icon = CGRect(x: 600, y: 376, width: 24, height: 24)
        let f = PanelPlacement.frame(iconRect: icon, panelSize: size, visibleFrame: small)
        XCTAssertGreaterThanOrEqual(f.minY, small.minY + 8 - 0.01)
        XCTAssertLessThan(f.height, 500)
    }
}
