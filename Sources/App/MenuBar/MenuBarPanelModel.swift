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

/// Search field state for the panel: results tagged by generation so late responses are dropped.
struct SearchNavigation: Equatable {
    private(set) var term = ""
    private(set) var generation = 0
    private(set) var results: [BaseItem] = []
    private(set) var selection: Int?
    var drilldownSeriesID: String?

    var isSearching: Bool { !term.trimmingCharacters(in: .whitespaces).isEmpty }
    var selectedItem: BaseItem? { selection.flatMap { results.indices.contains($0) ? results[$0] : nil } }

    @discardableResult
    mutating func setTerm(_ newTerm: String) -> Int {
        term = newTerm
        generation += 1
        selection = nil
        drilldownSeriesID = nil
        if !isSearching { results = [] }
        return generation
    }

    mutating func acceptResults(_ items: [BaseItem], generation: Int) {
        guard generation == self.generation else { return }
        results = items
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

    mutating func escape() -> SearchEscapeOutcome {
        if drilldownSeriesID != nil {
            drilldownSeriesID = nil
            return .leftDrilldown
        }
        if !term.isEmpty {
            setTerm("")
            return .clearedSearch
        }
        return .closePanel
    }
}
