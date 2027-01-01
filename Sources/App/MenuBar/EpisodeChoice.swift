import JellyfinKit

/// Which episode of a series to start when the user asks to "play the show".
enum EpisodeChoice {
    static func available(_ episodes: [BaseItem]) -> [BaseItem] {
        episodes.filter { !$0.isOffline }
    }

    /// First in-progress episode, else first unplayed, else the first available one.
    static func startEpisode(in episodes: [BaseItem]) -> BaseItem? {
        let list = available(episodes)
        return list.first(where: { HomePresentation.progress($0) != nil && $0.userData?.played != true })
            ?? list.first(where: { $0.userData?.played != true })
            ?? list.first
    }
}
