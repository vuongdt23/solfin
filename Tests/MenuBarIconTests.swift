import XCTest
import AppKit
@testable import PlaybackEngine

final class MenuBarIconTests: XCTestCase {
    private func make(_ active: Bool, _ state: PlaybackController.State, launching: Bool = false,
                      _ pos: Double, _ dur: Double) -> MenuBarIconAppearance {
        MenuBarIconAppearance.make(isActive: active, state: state, isLaunching: launching, position: pos, duration: dur)
    }

    func testIdleShowsFullHaloNoArc() {
        let a = make(false, .idle, 0, 0)
        XCTAssertEqual(a.phase, .idle)
        XCTAssertNil(a.progress)
        XCTAssertEqual(a.trackOpacity, 0.9, accuracy: 0.001)
        XCTAssertFalse(a.showsPauseBars)
    }

    func testStoppedIsIdle() {
        XCTAssertEqual(make(false, .stopped, 10, 100).phase, .idle)
    }

    func testPlayingFillsArcProportionally() {
        let a = make(true, .playing, 1260, 3000)
        XCTAssertEqual(a.phase, .playing)
        XCTAssertEqual(a.progress!, 0.42, accuracy: 0.001)
        XCTAssertEqual(a.trackOpacity, 0.28, accuracy: 0.001)
        XCTAssertEqual(a.arcOpacity, 1.0, accuracy: 0.001)
        XCTAssertFalse(a.showsPauseBars)
    }

    func testPausedDimsArcAndShowsBars() {
        let a = make(true, .paused, 100, 1000)
        XCTAssertEqual(a.phase, .paused)
        XCTAssertEqual(a.arcOpacity, 0.6, accuracy: 0.001)
        XCTAssertTrue(a.showsPauseBars)
    }

    func testUnknownDurationHasNoArc() {
        XCTAssertNil(make(true, .playing, 50, 0).progress)
        XCTAssertNil(make(true, .playing, 50, .nan).progress)
    }

    func testProgressClampsToUnitRange() {
        XCTAssertEqual(make(true, .playing, 5000, 3000).progress!, 1.0, accuracy: 0.001)
        XCTAssertEqual(make(true, .playing, -5, 3000).progress!, 0.0, accuracy: 0.001)
    }

    func testRedrawKeyChangesOnlyPerPercent() {
        let a = make(true, .playing, 1000, 3000)
        let b = make(true, .playing, 1005, 3000)
        let c = make(true, .playing, 1040, 3000)
        XCTAssertEqual(a.redrawKey, b.redrawKey)
        XCTAssertNotEqual(a.redrawKey, c.redrawKey)
        XCTAssertNotEqual(make(true, .paused, 1000, 3000).redrawKey, a.redrawKey)
    }

    func testStartingWhileLaunchingIsStartingPhase() {
        let a = make(false, .starting, launching: true, 0, 3000)
        XCTAssertEqual(a.phase, .starting)
        XCTAssertNil(a.progress)
    }

    func testRendererProducesTemplate18pt() {
        let img = MenuBarIconRenderer.image(make(true, .playing, 1, 2), swim: 0.3)
        XCTAssertTrue(img.isTemplate)
        XCTAssertEqual(img.size, NSSize(width: 18, height: 18))
        XCTAssertNotNil(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
}
