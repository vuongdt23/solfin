import JellyfinKit

enum MenuBarTab: String, CaseIterable, Identifiable {
    case upNext, episodes, continueWatching
    var id: String { rawValue }
    var title: String {
        switch self {
        case .upNext: return "Up Next"
        case .episodes: return "Episodes"
        case .continueWatching: return "Continue"
        }
    }
}

/// Which parts of the menu bar panel are shown for the current app state.
struct MenuBarPanelLayout: Equatable {
    var showsNowPlaying: Bool
    var tabs: [MenuBarTab]
    var showsSignIn: Bool

    static func make(isSignedIn: Bool, isPlaying: Bool, playingIsEpisode: Bool) -> MenuBarPanelLayout {
        guard isSignedIn else {
            return MenuBarPanelLayout(showsNowPlaying: false, tabs: [], showsSignIn: true)
        }
        let tabs: [MenuBarTab] = isPlaying && playingIsEpisode
            ? [.upNext, .episodes, .continueWatching]
            : [.upNext, .continueWatching]
        return MenuBarPanelLayout(showsNowPlaying: isPlaying, tabs: tabs, showsSignIn: false)
    }

    /// The tab to display: the requested one if visible, else the first available.
    func resolvedTab(_ requested: MenuBarTab) -> MenuBarTab {
        tabs.contains(requested) ? requested : (tabs.first ?? .upNext)
    }
}

enum UpNextComposer {
    /// Rest of the playback queue, topped up with following episodes to at least `minimum`, without duplicates.
    static func items(queue: [BaseItem], queueIndex: Int, followingEpisodes: [BaseItem], minimum: Int = 5) -> [BaseItem] {
        var seen: Set<String> = []
        if queue.indices.contains(queueIndex) { seen.insert(queue[queueIndex].id) }
        var result: [BaseItem] = []
        let start = min(max(queueIndex + 1, 0), queue.count)
        for item in queue[start...] where seen.insert(item.id).inserted { result.append(item) }
        for item in followingEpisodes where result.count < minimum {
            if seen.insert(item.id).inserted { result.append(item) }
        }
        return result
    }
}

enum SearchEscapeOutcome: Equatable {
    case leftDrilldown, clearedSearch, closePanel
}

/// What pressing Return in the panel should do right now.
enum SearchActivation: Equatable {
    case play(BaseItem)
    case openSeries(BaseItem)
    /// Results or episodes for the current input are still loading; act once they arrive.
    case wait
    /// Nothing playable; the message (if any) should be shown to the user.
    case unavailable(String?)
}

/// Search field state for the panel: results tagged by generation so late responses are dropped,
/// plus the in-panel series drilldown. This is the single source of truth for both.
struct SearchNavigation: Equatable {
    private(set) var term = ""
    private(set) var generation = 0
    private(set) var results: [BaseItem] = []
    /// Generation the displayed results belong to.
    private(set) var resultsGeneration = 0
    private(set) var selection: Int?
    private(set) var drilldownSeries: BaseItem?
    private(set) var drilldownEpisodes: [BaseItem] = []
    private(set) var isDrilldownLoading = false

    var drilldownSeriesID: String? { drilldownSeries?.id }
    var isSearching: Bool { !term.trimmingCharacters(in: .whitespaces).isEmpty }
    var resultsAreCurrent: Bool { resultsGeneration == generation }
    var selectedItem: BaseItem? { selection.flatMap { results.indices.contains($0) ? results[$0] : nil } }

    @discardableResult
    mutating func setTerm(_ newTerm: String) -> Int {
        term = newTerm
        generation += 1
        selection = nil
        leaveDrilldown()
        if !isSearching { results = []; resultsGeneration = generation }
        return generation
    }

    mutating func acceptResults(_ items: [BaseItem], generation: Int) {
        guard generation == self.generation else { return }
        results = items
        resultsGeneration = generation
        selection = nil
    }

    mutating func moveSelection(by delta: Int) {
        guard !results.isEmpty else { selection = nil; return }
        let next = selection.map { $0 + delta } ?? (delta > 0 ? 0 : results.count - 1)
        selection = min(max(next, 0), results.count - 1)
    }

    mutating func select(_ index: Int) {
        selection = results.indices.contains(index) ? index : nil
    }

    // MARK: Drilldown

    mutating func beginDrilldown(_ series: BaseItem) {
        drilldownSeries = series
        drilldownEpisodes = []
        isDrilldownLoading = true
    }

    mutating func acceptDrilldownEpisodes(_ episodes: [BaseItem], seriesID: String) {
        guard drilldownSeriesID == seriesID else { return }
        drilldownEpisodes = EpisodeChoice.available(episodes)
        isDrilldownLoading = false
    }

    mutating func failDrilldown(seriesID: String) {
        guard drilldownSeriesID == seriesID else { return }
        isDrilldownLoading = false
    }

    /// Reload state when switching seasons inside the drilldown.
    mutating func reloadDrilldown(seriesID: String) {
        guard drilldownSeriesID == seriesID else { return }
        drilldownEpisodes = []
        isDrilldownLoading = true
    }

    mutating func leaveDrilldown() {
        drilldownSeries = nil
        drilldownEpisodes = []
        isDrilldownLoading = false
    }

    mutating func escape() -> SearchEscapeOutcome {
        if drilldownSeries != nil {
            leaveDrilldown()
            return .leftDrilldown
        }
        if !term.isEmpty {
            setTerm("")
            return .clearedSearch
        }
        return .closePanel
    }

    func activationTarget() -> SearchActivation {
        if drilldownSeries != nil {
            if isDrilldownLoading { return .wait }
            guard let episode = EpisodeChoice.startEpisode(in: drilldownEpisodes) else {
                return .unavailable("No playable episodes are available for this series.")
            }
            return .play(episode)
        }
        guard resultsAreCurrent else { return .wait }
        guard let item = selectedItem ?? results.first else { return .unavailable(nil) }
        return item.type == "Series" ? .openSeries(item) : .play(item)
    }
}
