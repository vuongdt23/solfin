import XCTest
import JellyfinKit

final class EpisodeChoiceTests: XCTestCase {
    private func ep(_ id: String, played: Bool = false, positionTicks: Int64 = 0, offline: Bool = false) throws -> BaseItem {
        let location = offline ? ",\"LocationType\":\"Offline\"" : ""
        let json = """
        {"Id":"\(id)","Name":"Ep \(id)","Type":"Episode","RunTimeTicks":36000000000\(location),
         "UserData":{"Played":\(played),"PlaybackPositionTicks":\(positionTicks)}}
        """
        return try JSONDecoder().decode(BaseItem.self, from: Data(json.utf8))
    }

    func testPrefersInProgress() throws {
        let eps = [try ep("1", played: true), try ep("2"), try ep("3", positionTicks: 6_000_000_000)]
        XCTAssertEqual(EpisodeChoice.startEpisode(in: eps)?.id, "3")
    }

    func testFallsBackToFirstUnplayed() throws {
        let eps = [try ep("1", played: true), try ep("2"), try ep("3")]
        XCTAssertEqual(EpisodeChoice.startEpisode(in: eps)?.id, "2")
    }

    func testAllWatchedPicksFirst() throws {
        let eps = [try ep("1", played: true), try ep("2", played: true)]
        XCTAssertEqual(EpisodeChoice.startEpisode(in: eps)?.id, "1")
    }

    func testSkipsOffline() throws {
        let eps = [try ep("1", offline: true), try ep("2", played: true)]
        XCTAssertEqual(EpisodeChoice.startEpisode(in: eps)?.id, "2")
        XCTAssertEqual(EpisodeChoice.available(eps).map(\.id), ["2"])
    }

    func testEmptyReturnsNil() throws {
        XCTAssertNil(EpisodeChoice.startEpisode(in: []))
        XCTAssertNil(EpisodeChoice.startEpisode(in: [try ep("1", offline: true)]))
    }
}
