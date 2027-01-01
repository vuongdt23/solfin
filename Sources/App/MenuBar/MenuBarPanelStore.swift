import Foundation
import JellyfinKit

/// Data and actions behind the menu bar control-center panel.
@MainActor
final class MenuBarPanelStore: ObservableObject {
    @Published var tab: MenuBarTab = .upNext
    @Published private(set) var upNext: [BaseItem] = []
    @Published private(set) var seasonEpisodes: [BaseItem] = []
    @Published private(set) var continueWatching: [BaseItem] = []
    @Published private(set) var search = SearchNavigation()
    @Published private(set) var drilldownSeries: BaseItem?
    @Published private(set) var drilldownSeasons: [BaseItem] = []
    @Published private(set) var drilldownSeasonID: String?
    @Published private(set) var drilldownEpisodes: [BaseItem] = []
    @Published private(set) var isSearchLoading = false
    @Published var errorMessage: String?
    /// Bumped every time the panel opens, so the view can re-focus the search field.
    @Published private(set) var openCount = 0

    /// Called after playback was started from the panel (closes it so the video is unobstructed).
    var onPlayed: () -> Void = {}

    let appState: AppState
    let nowPlaying: NowPlaying
    private var searchTask: Task<Void, Never>?

    init(appState: AppState, nowPlaying: NowPlaying) {
        self.appState = appState
        self.nowPlaying = nowPlaying
    }

    var api: APIClient { appState.api }

    var layout: MenuBarPanelLayout {
        MenuBarPanelLayout.make(isSignedIn: appState.isSignedIn, isPlaying: nowPlaying.isActive,
                                playingIsEpisode: nowPlaying.currentItem?.type == "Episode")
    }

    func panelOpened() {
        openCount += 1
        Task { await refresh() }
    }

    func refresh() async {
        guard appState.isSignedIn else { return }
        let api = self.api
        async let resume = try? api.resumeItems(limit: 12)
        async let nextUpItems = try? api.nextUp(limit: 12)

        var season: [BaseItem] = []
        if nowPlaying.isActive, let current = nowPlaying.currentItem, current.type == "Episode",
           let seriesId = current.seriesId {
            season = (try? await api.episodes(seriesId: seriesId, seasonId: current.seasonId)) ?? []
        }
        let resumeList = await resume
        let nextList = await nextUpItems
        if resumeList == nil && nextList == nil {
            errorMessage = "Can't reach your Jellyfin server right now."
        } else if errorMessage == "Can't reach your Jellyfin server right now." {
            errorMessage = nil
        }
        continueWatching = resumeList ?? continueWatching
        seasonEpisodes = EpisodeChoice.available(season)

        if nowPlaying.isActive {
            let currentIndex = seasonEpisodes.firstIndex(where: { $0.id == nowPlaying.currentItemID })
            let following = currentIndex.map { Array(seasonEpisodes[($0 + 1)...]) } ?? []
            upNext = UpNextComposer.items(queue: nowPlaying.queue, queueIndex: nowPlaying.queueIndex,
                                          followingEpisodes: following)
        } else {
            upNext = nextList ?? upNext
        }
    }

    // MARK: Search

    func updateSearch(_ term: String) {
        let generation = search.setTerm(term)
        searchTask?.cancel()
        guard search.isSearching else { isSearchLoading = false; return }
        isSearchLoading = true
        let api = self.api
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            do {
                let response = try await api.searchItems(term: term.trimmingCharacters(in: .whitespaces),
                                                         includeItemTypes: "Movie,Series,Episode", limit: 20)
                guard !Task.isCancelled else { return }
                self?.search.acceptResults(response.items, generation: generation)
            } catch {
                guard !Task.isCancelled else { return }
                self?.errorMessage = error.localizedDescription
            }
            if self?.search.generation == generation { self?.isSearchLoading = false }
        }
    }

    func moveSelection(by delta: Int) { search.moveSelection(by: delta) }
    func select(_ index: Int) { search.select(index) }

    /// Esc: step back one level. Returns true when the panel should close.
    func escape() -> Bool {
        let wasDrilldown = search.drilldownSeriesID != nil
        let outcome = search.escape()
        if wasDrilldown { clearDrilldown() }
        if outcome == .clearedSearch { searchTask?.cancel(); isSearchLoading = false }
        return outcome == .closePanel
    }

    /// Return: play the selected (or first) result, or open a series' episodes.
    func activateSelection() async {
        if drilldownSeries != nil {
            if let episode = EpisodeChoice.startEpisode(in: drilldownEpisodes) { await play(episode) }
            return
        }
        guard let item = search.selectedItem ?? search.results.first else { return }
        await activate(item)
    }

    func activate(_ item: BaseItem) async {
        if item.type == "Series" { await openSeries(item) } else { await play(item) }
    }

    func openSeries(_ series: BaseItem) async {
        search.drilldownSeriesID = series.id
        drilldownSeries = series
        drilldownEpisodes = []
        do {
            let seasons = try await api.seasons(seriesId: series.id)
            guard search.drilldownSeriesID == series.id else { return }
            drilldownSeasons = seasons
            // Start on the season holding the episode we'd play next.
            let all = try await api.episodes(seriesId: series.id)
            let target = EpisodeChoice.startEpisode(in: all)
            let seasonID = target?.seasonId ?? seasons.first?.id
            await selectSeason(seasonID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectSeason(_ seasonID: String?) async {
        guard let series = drilldownSeries else { return }
        drilldownSeasonID = seasonID
        do {
            let episodes = try await api.episodes(seriesId: series.id, seasonId: seasonID)
            guard drilldownSeries?.id == series.id, drilldownSeasonID == seasonID else { return }
            drilldownEpisodes = EpisodeChoice.available(episodes)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clearDrilldown() {
        drilldownSeries = nil
        drilldownSeasons = []
        drilldownSeasonID = nil
        drilldownEpisodes = []
    }

    // MARK: Actions

    func play(_ item: BaseItem) async {
        errorMessage = nil
        var failed = false
        await PlaybackLauncher(appState: appState, nowPlaying: nowPlaying).play(item) { [weak self] message in
            failed = true
            self?.errorMessage = message
        }
        if !failed { onPlayed() }
    }

    func setPlayed(_ item: BaseItem, _ played: Bool) async {
        do {
            try await api.setPlayed(itemId: item.id, played: played)
            await refresh()
            if drilldownSeries != nil { await selectSeason(drilldownSeasonID) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
