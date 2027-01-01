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
    @Published private(set) var drilldownSeasons: [BaseItem] = []
    @Published private(set) var drilldownSeasonID: String?
    @Published private(set) var isSearchLoading = false
    @Published var errorMessage: String?
    /// Bumped every time the panel opens, so the view can re-focus the search field.
    @Published private(set) var openCount = 0

    /// Called after playback was started from the panel (closes it so the video is unobstructed).
    var onPlayed: () -> Void = {}
    /// Called when a playback error arrives (possibly after the panel closed), so it can be shown.
    var onPlaybackError: () -> Void = {}

    var drilldownSeries: BaseItem? { search.drilldownSeries }
    var drilldownEpisodes: [BaseItem] { search.drilldownEpisodes }

    /// Return was pressed while results/episodes were still loading; act when they land.
    private var pendingActivation = false

    let appState: AppState
    let nowPlaying: NowPlaying
    private var searchTask: Task<Void, Never>?
    private var errorIsFromSearch = false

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
        drilldownSeasons = []
        drilldownSeasonID = nil
        pendingActivation = false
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
                guard !Task.isCancelled, let self else { return }
                self.search.acceptResults(response.items, generation: generation)
                if self.errorIsFromSearch { self.errorMessage = nil; self.errorIsFromSearch = false }
                await self.resolvePendingActivation()
            } catch {
                guard !Task.isCancelled else { return }
                self?.errorMessage = error.localizedDescription
                self?.errorIsFromSearch = true
                self?.pendingActivation = false
            }
            if self?.search.generation == generation { self?.isSearchLoading = false }
        }
    }

    func moveSelection(by delta: Int) { search.moveSelection(by: delta) }
    func select(_ index: Int) { search.select(index) }

    /// Esc: step back one level. Returns true when the panel should close.
    func escape() -> Bool {
        let outcome = search.escape()
        pendingActivation = false
        if outcome == .leftDrilldown { drilldownSeasons = []; drilldownSeasonID = nil }
        if outcome == .clearedSearch { searchTask?.cancel(); isSearchLoading = false }
        return outcome == .closePanel
    }

    func leaveDrilldown() {
        search.leaveDrilldown()
        drilldownSeasons = []
        drilldownSeasonID = nil
        pendingActivation = false
    }

    /// Return: play the selected (or first) result, open a series, or wait for loading results.
    func activateSelection() async {
        switch search.activationTarget() {
        case .play(let item):
            pendingActivation = false
            await play(item)
        case .openSeries(let series):
            pendingActivation = false
            await openSeries(series)
        case .wait:
            pendingActivation = true
        case .unavailable(let message):
            pendingActivation = false
            if let message { errorMessage = message }
        }
    }

    private func resolvePendingActivation() async {
        guard pendingActivation else { return }
        pendingActivation = false
        await activateSelection()
    }

    func activate(_ item: BaseItem) async {
        if item.type == "Series" { await openSeries(item) } else { await play(item) }
    }

    func openSeries(_ series: BaseItem) async {
        search.beginDrilldown(series)
        drilldownSeasons = []
        drilldownSeasonID = nil
        do {
            let seasons = try await api.seasons(seriesId: series.id)
            guard search.drilldownSeriesID == series.id else { return }
            drilldownSeasons = seasons
            // Start on the season holding the episode we'd play next.
            let all = try await api.episodes(seriesId: series.id)
            guard search.drilldownSeriesID == series.id else { return }
            let seasonID = EpisodeChoice.startEpisode(in: all)?.seasonId ?? seasons.first?.id
            await selectSeason(seasonID)
        } catch {
            guard search.drilldownSeriesID == series.id else { return }
            search.failDrilldown(seriesID: series.id)
            errorMessage = error.localizedDescription
        }
    }

    func selectSeason(_ seasonID: String?) async {
        guard let series = search.drilldownSeries else { return }
        drilldownSeasonID = seasonID
        search.reloadDrilldown(seriesID: series.id)
        do {
            let episodes = try await api.episodes(seriesId: series.id, seasonId: seasonID)
            guard search.drilldownSeriesID == series.id, drilldownSeasonID == seasonID else { return }
            search.acceptDrilldownEpisodes(episodes, seriesID: series.id)
            await resolvePendingActivation()
        } catch {
            guard search.drilldownSeriesID == series.id else { return }
            search.failDrilldown(seriesID: series.id)
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Actions

    func play(_ item: BaseItem) async {
        errorMessage = nil
        var failed = false
        await PlaybackLauncher(appState: appState, nowPlaying: nowPlaying).play(item) { [weak self] message in
            failed = true
            guard let self else { return }
            // Errors can arrive after the panel closed (mpv/stream failures): surface them in the
            // panel and in the main window, and let the controller bring the panel back.
            self.errorMessage = message
            self.errorIsFromSearch = false
            self.appState.playbackError = message
            self.onPlaybackError()
        }
        if !failed { onPlayed() }
    }

    func setPlayed(_ item: BaseItem, _ played: Bool) async {
        do {
            try await api.setPlayed(itemId: item.id, played: played)
            await refresh()
            if search.drilldownSeries != nil { await selectSeason(drilldownSeasonID) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
