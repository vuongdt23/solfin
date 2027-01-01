import XCTest
@testable import PlaybackEngine

final class LanguagePreferenceResolverTests: XCTestCase {
    private struct Track {
        let id: Int
        let language: String?
    }

    func testPrimaryLanguageWinsWhenBothMatch() {
        let tracks = [
            Track(id: 2, language: "fra"),
            Track(id: 1, language: "eng")
        ]

        let selected = LanguagePreferenceResolver.firstMatchingTrack(
            primary: "eng", fallback: "fra", in: tracks, language: { (track: Track) in track.language }
        )

        XCTAssertEqual(selected?.id, 1)
    }

    func testFallbackLanguageIsUsedWhenPrimaryDoesNotMatch() {
        let tracks = [Track(id: 7, language: "vie")]

        let selected = LanguagePreferenceResolver.firstMatchingTrack(
            primary: "eng", fallback: "vie", in: tracks, language: { (track: Track) in track.language }
        )

        XCTAssertEqual(selected?.id, 7)
    }

    func testLocaleSuffixMatchesBaseLanguage() {
        let tracks = [Track(id: 4, language: "en-US")]

        let selected = LanguagePreferenceResolver.firstMatchingTrack(
            primary: "en", fallback: nil, in: tracks, language: { (track: Track) in track.language }
        )

        XCTAssertEqual(selected?.id, 4)
    }

    func testNoMatchingPreferenceReturnsNil() {
        let tracks = [Track(id: 3, language: "eng")]

        let selected = LanguagePreferenceResolver.firstMatchingTrack(
            primary: nil, fallback: "fra", in: tracks, language: { (track: Track) in track.language }
        )

        XCTAssertNil(selected)
    }
}
