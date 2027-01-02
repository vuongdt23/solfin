import XCTest
import JellyfinKit

final class MenuBarPanelModelTests: XCTestCase {
    private func item(_ id: String, type: String = "Episode") throws -> BaseItem {
        try JSONDecoder().decode(BaseItem.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"N\(id)\",\"Type\":\"\(type)\"}".utf8))
    }

    // MARK: Layout

    func testSignedOutShowsOnlySignIn() {
        let l = MenuBarPanelLayout.make(isSignedIn: false, isPlaying: true, playingIsEpisode: true)
        XCTAssertTrue(l.showsSignIn)
        XCTAssertFalse(l.showsNowPlaying)
        XCTAssertEqual(l.tabs, [])
    }

    func testIdleTabs() {
        let l = MenuBarPanelLayout.make(isSignedIn: true, isPlaying: false, playingIsEpisode: false)
        XCTAssertFalse(l.showsNowPlaying)
        XCTAssertEqual(l.tabs, [.upNext, .continueWatching])
    }

    func testEpisodeTabs() {
        let l = MenuBarPanelLayout.make(isSignedIn: true, isPlaying: true, playingIsEpisode: true)
        XCTAssertTrue(l.showsNowPlaying)
        XCTAssertEqual(l.tabs, [.upNext, .episodes, .continueWatching])
    }

    func testMovieTabs() {
        let l = MenuBarPanelLayout.make(isSignedIn: true, isPlaying: true, playingIsEpisode: false)
        XCTAssertEqual(l.tabs, [.upNext, .continueWatching])
    }

    func testResolvedTabFallsBackWhenHidden() {
        let l = MenuBarPanelLayout.make(isSignedIn: true, isPlaying: false, playingIsEpisode: false)
        XCTAssertEqual(l.resolvedTab(.episodes), .upNext)
        XCTAssertEqual(l.resolvedTab(.continueWatching), .continueWatching)
    }

    // MARK: Up Next

    func testUpNextUsesQueueRemainderThenTopsUp() throws {
        let q = try ["a", "b", "c"].map { try item($0) }
        let following = try ["d", "e", "f", "g"].map { try item($0) }
        let ids = UpNextComposer.items(queue: q, queueIndex: 0, followingEpisodes: following, minimum: 4).map(\.id)
        XCTAssertEqual(ids, ["b", "c", "d", "e"])
    }

    func testUpNextDeduplicates() throws {
        let q = try ["a", "b", "c"].map { try item($0) }
        let following = try ["c", "d", "a"].map { try item($0) }
        let ids = UpNextComposer.items(queue: q, queueIndex: 0, followingEpisodes: following, minimum: 5).map(\.id)
        XCTAssertEqual(ids, ["b", "c", "d"])
    }

    func testUpNextLongQueueNotTruncated() throws {
        let q = try (0..<9).map { try item("q\($0)") }
        XCTAssertEqual(UpNextComposer.items(queue: q, queueIndex: 1, followingEpisodes: [], minimum: 5).count, 7)
    }

    // MARK: Search navigation

    func testStaleResultsIgnored() throws {
        var nav = SearchNavigation()
        let g1 = nav.setTerm("sev")
        let g2 = nav.setTerm("seve")
        nav.acceptResults([try item("x")], generation: g1)
        XCTAssertEqual(nav.results, [])
        nav.acceptResults([try item("y")], generation: g2)
        XCTAssertEqual(nav.results.map(\.id), ["y"])
    }

    func testSetTermClearsSelectionAndDrilldown() throws {
        var nav = SearchNavigation()
        let g = nav.setTerm("a")
        nav.acceptResults([try item("1")], generation: g)
        nav.moveSelection(by: 1)
        nav.beginDrilldown(try item("s", type: "Series"))
        _ = nav.setTerm("ab")
        XCTAssertNil(nav.selection)
        XCTAssertNil(nav.drilldownSeriesID)
    }

    func testSelectionClamps() throws {
        var nav = SearchNavigation()
        let g = nav.setTerm("a")
        nav.acceptResults(try ["1", "2", "3"].map { try item($0) }, generation: g)
        nav.moveSelection(by: 1)
        XCTAssertEqual(nav.selection, 0)
        nav.moveSelection(by: 10)
        XCTAssertEqual(nav.selection, 2)
        nav.moveSelection(by: -10)
        XCTAssertEqual(nav.selection, 0)
        XCTAssertEqual(nav.selectedItem?.id, "1")
    }

    func testSelectionWithNoResultsStaysNil() {
        var nav = SearchNavigation()
        nav.moveSelection(by: 1)
        XCTAssertNil(nav.selection)
    }

    func testEscapeStepsBack() throws {
        var nav = SearchNavigation()
        _ = nav.setTerm("sev")
        nav.beginDrilldown(try item("series1", type: "Series"))
        XCTAssertEqual(nav.escape(), .leftDrilldown)
        XCTAssertNil(nav.drilldownSeriesID)
        XCTAssertEqual(nav.escape(), .clearedSearch)
        XCTAssertEqual(nav.term, "")
        XCTAssertEqual(nav.results, [])
        XCTAssertEqual(nav.escape(), .closePanel)
    }

    // MARK: Drilldown + activation (final review fixes)

    func testChangingTermDropsDrilldownContent() throws {
        var nav = SearchNavigation()
        let g = nav.setTerm("sev")
        nav.acceptResults([try item("s", type: "Series")], generation: g)
        nav.beginDrilldown(try item("s", type: "Series"))
        nav.acceptDrilldownEpisodes([try item("e1")], seriesID: "s")
        let g2 = nav.setTerm("seve")
        XCTAssertNil(nav.drilldownSeries)
        XCTAssertEqual(nav.drilldownEpisodes, [])
        nav.acceptResults([try item("m", type: "Movie")], generation: g2)
        XCTAssertEqual(nav.activationTarget(), .play(try item("m", type: "Movie")))
    }

    func testLateDrilldownEpisodesForOtherSeriesIgnored() throws {
        var nav = SearchNavigation()
        _ = nav.setTerm("a")
        nav.beginDrilldown(try item("s1", type: "Series"))
        nav.leaveDrilldown()
        nav.beginDrilldown(try item("s2", type: "Series"))
        nav.acceptDrilldownEpisodes([try item("old")], seriesID: "s1")
        XCTAssertEqual(nav.drilldownEpisodes, [])
        XCTAssertTrue(nav.isDrilldownLoading)
    }

    func testActivationWaitsForPendingSearch() throws {
        var nav = SearchNavigation()
        let g1 = nav.setTerm("sev")
        nav.acceptResults([try item("old", type: "Movie")], generation: g1)
        _ = nav.setTerm("severance")
        XCTAssertEqual(nav.activationTarget(), .wait)
    }

    func testActivationOpensSeriesOrPlays() throws {
        var nav = SearchNavigation()
        let g = nav.setTerm("x")
        nav.acceptResults([try item("s", type: "Series"), try item("m", type: "Movie")], generation: g)
        XCTAssertEqual(nav.activationTarget(), .openSeries(try item("s", type: "Series")))
        nav.moveSelection(by: 1); nav.moveSelection(by: 1)
        XCTAssertEqual(nav.activationTarget(), .play(try item("m", type: "Movie")))
    }

    func testDrilldownActivation() throws {
        var nav = SearchNavigation()
        _ = nav.setTerm("x")
        nav.beginDrilldown(try item("s", type: "Series"))
        XCTAssertEqual(nav.activationTarget(), .wait)
        nav.acceptDrilldownEpisodes([], seriesID: "s")
        XCTAssertFalse(nav.isDrilldownLoading)
        XCTAssertEqual(nav.activationTarget(), .unavailable("No playable episodes are available for this series."))
        nav.beginDrilldown(try item("s", type: "Series"))
        nav.acceptDrilldownEpisodes([try item("e1")], seriesID: "s")
        XCTAssertEqual(nav.activationTarget(), .play(try item("e1")))
    }

    func testDrilldownFailureStopsLoading() throws {
        var nav = SearchNavigation()
        _ = nav.setTerm("x")
        nav.beginDrilldown(try item("s", type: "Series"))
        nav.failDrilldown(seriesID: "s")
        XCTAssertFalse(nav.isDrilldownLoading)
    }
}
