import Foundation
import JellyfinKit

/// One place that turns "play this item" into a NowPlaying session, shared by Home and the menu bar panel.
@MainActor
struct PlaybackLauncher {
    let appState: AppState
    let nowPlaying: NowPlaying

    /// - Parameters:
    ///   - queueSeason: for an episode, queue the rest of its season so previous/next work.
    ///   - onError: where errors go; defaults to `appState.playbackError`.
    func play(_ item: BaseItem, queueSeason: Bool = true, onError: ((String) -> Void)? = nil) async {
        let report: (String) -> Void = onError ?? { [appState] in appState.playbackError = $0 }
        if onError == nil { appState.playbackError = nil }
        let api = appState.api
        do {
            switch item.type {
            case "Series":
                let episodes = EpisodeChoice.available(try await api.episodes(seriesId: item.id))
                guard let episode = EpisodeChoice.startEpisode(in: episodes) else {
                    report("No playable episodes are available for this series.")
                    return
                }
                start(episode, queue: episodes, report: report)
            case "Episode" where queueSeason:
                var queue: [BaseItem] = []
                if let seriesId = item.seriesId {
                    queue = (try? await api.episodes(seriesId: seriesId, seasonId: item.seasonId))
                        .map(EpisodeChoice.available) ?? []
                }
                start(item, queue: queue.contains(where: { $0.id == item.id }) ? queue : [], report: report)
            default:
                start(item, queue: [], report: report)
            }
        } catch {
            report(error.localizedDescription)
        }
    }

    private func start(_ item: BaseItem, queue: [BaseItem], report: @escaping (String) -> Void) {
        nowPlaying.play(item: item, api: appState.api, config: appState.makePlaybackConfig(),
                        queue: queue, queueIndex: queue.firstIndex(where: { $0.id == item.id }),
                        onError: report)
    }
}
