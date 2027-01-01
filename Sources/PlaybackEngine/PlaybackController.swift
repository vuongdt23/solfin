import Foundation
import JellyfinKit

/// Orchestrates one playback: resolve direct-play plan → launch external mpv →
/// drive JSON IPC → keep Jellyfin's playback state in sync. Guarantees exactly one
/// `Sessions/Playing/Stopped` report on any terminal path.
public final class PlaybackController {

    public enum State: String, Sendable { case idle, starting, playing, paused, stopped }

    private struct SubtitleLanguageCandidate {
        let index: Int
        let language: String?
    }

    public struct Config {
        public var mpvBinaryPath: String?
        public var configDir: String?
        public var progressInterval: TimeInterval
        public var additionalConfigPath: String?
        /// ISO 639-1/639-2 primary and fallback language preferences for Jellyfin streams.
        public var preferredAudioLanguage: String?
        public var preferredAudioFallbackLanguage: String?
        public var preferredSubtitleLanguage: String?
        public var preferredSubtitleFallbackLanguage: String?
        public init(mpvBinaryPath: String? = nil, configDir: String? = nil,
                    progressInterval: TimeInterval = 10, additionalConfigPath: String? = nil,
                    preferredAudioLanguage: String? = nil,
                    preferredAudioFallbackLanguage: String? = nil,
                    preferredSubtitleLanguage: String? = nil,
                    preferredSubtitleFallbackLanguage: String? = nil) {
            self.mpvBinaryPath = mpvBinaryPath
            self.configDir = configDir
            self.progressInterval = progressInterval
            self.additionalConfigPath = additionalConfigPath
            self.preferredAudioLanguage = preferredAudioLanguage
            self.preferredAudioFallbackLanguage = preferredAudioFallbackLanguage
            self.preferredSubtitleLanguage = preferredSubtitleLanguage
            self.preferredSubtitleFallbackLanguage = preferredSubtitleFallbackLanguage
        }
    }

    private let api: APIClient
    private var item: BaseItem
    private let config: Config
    private let startOverride: Double?
    private let queuedItems: [BaseItem]
    private var queueIndex: Int
    private let autoplayQueuedItems: Bool

    private let mpv = MPVProcess()
    private var ipc: MPVIPC?
    private var plan: DirectPlayPlan?

    /// UI selections use Jellyfin's source-wide MediaStream.Index. mpv assigns
    /// per-type IDs, and separately loaded subtitle files get new IDs at runtime.
    private var audioTrackIDs: [Int: Int] = [:]
    private var videoTrackIDs: [Int: Int] = [:]
    private var embeddedSubtitleTrackIDs: [Int: Int] = [:]
    private var externalSubtitleTrackIDs: [Int: Int] = [:]
    private var requestedAudioStreamIndex: Int?
    private var requestedVideoStreamIndex: Int?
    private var requestedSubtitleStreamIndex: Int?
    private var didRequestAudioSelection = false
    private var didRequestVideoSelection = false
    private var didRequestSubtitleSelection = false
    private var needsApplyAudioSelection = false
    private var needsApplyVideoSelection = false
    private var needsApplySubtitleSelection = false
    private var pendingExternalSubtitleURLs: [Int: String] = [:]
    private var loadingExternalSubtitleIndexes: Set<Int> = []
    private var externalSubtitleRequests: [Int: Int] = [:]
    private var isFileLoaded = false
    // A late initial IPC connection can miss file-loaded. A non-nil time-pos
    // snapshot also proves the initial file is loaded, even when paused.
    private var canRecoverInitialFileLoaded = true

    let queue = DispatchQueue(label: "dev.solfin.playback.controller")
    private var positionSeconds: Double = 0
    private var durationSeconds: Double = 0
    private var isPaused = false
    private var isSeekable = false
    private var didReportStopped = false
    private var naturalEnd = false
    private var suppressReplacementEndFile = false
    private var state: State = .idle
    private var hasStartedPlayback = false
    private var progressTimer: DispatchSourceTimer?
    private let lifecycleLock = NSLock()
    private var stopRequested = false

    private let timePosId = 1
    private let pauseId = 2
    private let durationId = 3
    private let seekableId = 4
    private let trackListId = 5

    /// Delivered on the main queue: (state, positionSeconds).
    public var onStateChange: ((State, Double) -> Void)?
    /// Delivered on the main queue as mpv reports duration and seek capability.
    public var onMediaInfoChange: ((_ durationSeconds: Double, _ isSeekable: Bool) -> Void)?
    /// The selected PlaybackInfo source; unlike browse metadata this includes
    /// device-specific subtitle DeliveryUrl values.
    public var onPlaybackStreams: ((_ streams: [MediaStream],
                                    _ defaultAudioStreamIndex: Int?,
                                    _ defaultSubtitleStreamIndex: Int?) -> Void)?
    public var onError: ((Error) -> Void)?
    /// Delivered on the main queue whenever the controller starts a different queued item.
    public var onItemChange: ((_ item: BaseItem, _ queueIndex: Int, _ queueCount: Int) -> Void)?
    /// Delivered on the main queue after the final playback report for an item completes.
    public var onItemStateReported: ((_ itemId: String) -> Void)?
    /// Delivered on the main queue when playback ends. `naturalEnd` is true only when
    /// mpv reported an "eof" end-file reason (the file played to completion) — the
    /// signal the app uses to decide whether to autoplay the next episode.
    public var onFinished: ((_ naturalEnd: Bool) -> Void)?

    /// `startOverride` forces a start position in seconds (e.g. 0 to "start over"),
    /// ignoring the item's saved resume point.
    public init(api: APIClient, item: BaseItem, config: Config, startOverride: Double? = nil,
                queue: [BaseItem] = [], queueIndex: Int? = nil,
                autoplayQueuedItems: Bool = true) {
        self.api = api
        self.item = item
        self.config = config
        self.startOverride = startOverride
        if queue.isEmpty {
            self.queuedItems = [item]
            self.queueIndex = 0
        } else {
            self.queuedItems = queue
            if let queueIndex, queue.indices.contains(queueIndex) {
                self.queueIndex = queueIndex
                self.item = queue[queueIndex]
            } else if let found = queue.firstIndex(where: { $0.id == item.id }) {
                self.queueIndex = found
                self.item = queue[found]
            } else {
                self.queueIndex = 0
            }
        }
        self.autoplayQueuedItems = autoplayQueuedItems
    }

    /// Internal initializer for deterministic IPC lifecycle tests, without launching mpv.
    convenience init(api: APIClient, item: BaseItem, plan: DirectPlayPlan, ipc: MPVIPC,
                     config: Config = Config()) {
        self.init(api: api, item: item, config: config)
        self.plan = plan
        prepareTrackMaps(for: plan)
        self.ipc = ipc
    }

    // MARK: - Lifecycle

    public func start() {
        guard let binary = MPVProcess.locateBinary(override: config.mpvBinaryPath) else {
            emitError(MPVProcess.LaunchError(message: "mpv not found. Install it (brew install mpv) or set its path in Settings."))
            return
        }
        setState(.starting)

        let launchItem = item
        SolfinLog.info("Playback requested for item=\(launchItem.id) title=\(Self.displayTitle(for: launchItem))", category: .playback)

        Task {
            do {
                let prepared = try await self.preparePlanAndArtwork(for: launchItem, startOverride: startOverride)
                let plan = prepared.plan
                let title = prepared.title
                let mpvLogPath = SolfinLog.makeMPVLogPath(title: title)
                let launchStarted = Date()
                let launched = try launchIfNotStopped {
                    try mpv.launch(binaryPath: binary, configDir: config.configDir,
                                   additionalConfigPath: config.additionalConfigPath,
                                   initialURL: plan.streamURL.absoluteString,
                                   startSeconds: plan.resumeSeconds,
                                   mediaTitle: title,
                                   logoOverlay: prepared.logoOverlay,
                                   mpvLogPath: mpvLogPath,
                                   mpvMessageLevel: SolfinLog.currentLevel.mpvMessageLevel)
                }
                guard launched else { return }
                SolfinLog.info("mpv Process.run returned in \(Int(Date().timeIntervalSince(launchStarted) * 1000))ms log=\(mpvLogPath ?? "off")", category: .mpv)
                mpv.onExit = { [weak self] _ in self?.finalize() }

                self.queue.async {
                    self.positionSeconds = plan.resumeSeconds
                    self.isPaused = false
                    // Keep the UI in `.starting` until mpv tells us the file is really
                    // loaded / playback properties arrive. Process.run only means the
                    // mpv process was spawned, not that the window is visible or media is ready.
                    self.startProgressTimer()
                }
                connectIPC(resumeSeconds: plan.resumeSeconds)
                try? await api.reportPlaybackStart(plan)
                self.sendQueueStateToOSC()
            } catch {
                SolfinLog.error("Playback startup failed: \(error.localizedDescription)", category: .playback)
                emitError(error)
                finalize()
            }
        }
    }

    /// Ask mpv to quit; finalize() runs from the process exit / socket close.
    public func stop() {
        lifecycleLock.lock()
        stopRequested = true
        mpv.terminate()
        lifecycleLock.unlock()
        ipc?.quit()
    }

    /// Serialize process startup with stop so an in-flight media preflight cannot
    /// launch a new mpv window after the app has begun shutting down.
    private func launchIfNotStopped(_ launch: () throws -> Void) throws -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard !stopRequested else { return false }
        try launch()
        return true
    }

    public func setPaused(_ paused: Bool) {
        queue.async { self.setPausedLocked(paused) }
    }

    public func togglePause() {
        queue.async { self.setPausedLocked(!self.isPaused) }
    }

    /// Must be called on `queue`. Update optimistically; mpv's observed `pause`
    /// property remains authoritative and will reconcile the state.
    private func setPausedLocked(_ paused: Bool) {
        guard !didReportStopped else { return }
        isPaused = paused
        ipc?.setProperty("pause", paused)
        setState(paused ? .paused : .playing)
        reportProgressNow()
    }

    public func seek(relativeSeconds: Double) {
        ipc?.command(["seek", relativeSeconds, "relative+exact"])
    }

    public func seek(to seconds: Double) {
        ipc?.command(["seek", max(0, seconds), "absolute+exact"])
    }

    public var hasPreviousItem: Bool { queueIndex > 0 }
    public var hasNextItem: Bool { queueIndex + 1 < queuedItems.count }

    public func playPrevious() {
        queue.async {
            if self.positionSeconds > 5 || !self.hasPreviousItem {
                self.positionSeconds = 0
                self.ipc?.command(["seek", 0, "absolute+exact"])
            } else {
                self.switchToQueueIndex(self.queueIndex - 1, startOverride: 0)
            }
        }
    }

    public func playNext() {
        queue.async {
            guard self.hasNextItem else { return }
            self.switchToQueueIndex(self.queueIndex + 1, startOverride: 0)
        }
    }

    /// Track selectors take Jellyfin's `MediaStream.Index`, not mpv's unrelated ID.
    public func selectAudioTrack(id: Int) {
        queue.async {
            self.didRequestAudioSelection = true
            self.requestedAudioStreamIndex = id
            self.needsApplyAudioSelection = true
            self.applyRequestedAudioSelection()
        }
    }

    public func selectVideoTrack(id: Int) {
        queue.async {
            self.didRequestVideoSelection = true
            self.requestedVideoStreamIndex = id
            self.needsApplyVideoSelection = true
            self.applyRequestedVideoSelection()
        }
    }

    public func selectSubtitleTrack(id: Int?) {
        queue.async {
            self.didRequestSubtitleSelection = true
            self.requestedSubtitleStreamIndex = id
            self.needsApplySubtitleSelection = true
            self.applyRequestedSubtitleSelection()
        }
    }

    /// Edit subtitle rendering while the file continues playing.
    public func setSubtitleDelay(_ seconds: Double) { queue.async { self.ipc?.setSubtitleDelay(seconds) } }
    public func setSubtitlePosition(_ percent: Int) { queue.async { self.ipc?.setSubtitlePosition(percent) } }
    public func setSubtitleScale(_ scale: Double) { queue.async { self.ipc?.setSubtitleScale(scale) } }

    // MARK: - Queue / item preparation

    private func preparePlanAndArtwork(for item: BaseItem, startOverride: Double?) async throws -> (plan: DirectPlayPlan, title: String, logoOverlay: MPVProcess.OverlayImage?) {
        let directPlanStarted = Date()
        var plan = try await api.directPlayPlan(for: item)
        SolfinLog.info("directPlayPlan resolved in \(Int(Date().timeIntervalSince(directPlanStarted) * 1000))ms stream=\(SolfinLog.redactedURL(plan.streamURL))", category: .playback)
        if let startOverride { plan.resumeSeconds = startOverride }
        self.plan = plan
        self.prepareTrackMaps(for: plan)
        DispatchQueue.main.async {
            self.onItemChange?(item, self.queueIndex, self.queuedItems.count)
            self.onPlaybackStreams?(plan.mediaStreams,
                                    plan.defaultAudioStreamIndex,
                                    plan.defaultSubtitleStreamIndex)
        }

        // Prefer the prewarmed on-disk logo. On the first cold route we allow a
        // blocking download so the OSC still gets the logo; subsequent plays are
        // cache hits and do not slow launch.
        let logoStarted = Date()
        let logoOverlay = await LogoOverlayCache.shared.overlay(for: item, api: api,
                                                                downloadIfNeeded: true)
        SolfinLog.info("logo overlay \(logoOverlay == nil ? "unavailable" : "ready") in \(Int(Date().timeIntervalSince(logoStarted) * 1000))ms", category: .cache)
        return (plan, Self.displayTitle(for: item), logoOverlay)
    }

    /// Must be called on `queue`.
    private func switchToQueueIndex(_ index: Int, startOverride: Double?, suppressCurrentEndFile: Bool = true) {
        guard queuedItems.indices.contains(index), !didReportStopped else { return }
        let previousPlan = plan
        let previousPosition = positionSeconds
        if let previousPlan {
            reportStopped(previousPlan, positionSeconds: previousPosition, completed: naturalEnd)
        }

        queueIndex = index
        item = queuedItems[index]
        positionSeconds = 0
        durationSeconds = 0
        isSeekable = false
        isPaused = false
        naturalEnd = false
        hasStartedPlayback = false
        isFileLoaded = false
        canRecoverInitialFileLoaded = false
        suppressReplacementEndFile = suppressCurrentEndFile
        setState(.starting)
        emitMediaInfo()

        let nextItem = item
        Task {
            do {
                let prepared = try await self.preparePlanAndArtwork(for: nextItem, startOverride: startOverride)
                self.queue.async {
                    guard !self.didReportStopped, self.item.id == nextItem.id else { return }
                    self.positionSeconds = prepared.plan.resumeSeconds
                    self.isPaused = false
                    self.ipc?.loadFile(prepared.plan.streamURL.absoluteString,
                                       startSeconds: prepared.plan.resumeSeconds,
                                       mediaTitle: prepared.title)
                    // `file-loaded` will configure the new plan's source-wide
                    // tracks and sidecars. Doing it before that event is too early:
                    // mpv can discard a sub-add when loadFile replaces the file.
                    self.sendLogoToOSC(prepared.logoOverlay)
                    self.sendQueueStateToOSC()
                }
                try? await api.reportPlaybackStart(prepared.plan)
            } catch {
                SolfinLog.error("Queued playback failed: \(error.localizedDescription)", category: .playback)
                emitError(error)
                self.queue.async {
                    if self.hasNextItem {
                        self.switchToQueueIndex(self.queueIndex + 1, startOverride: 0)
                    } else {
                        self.finalizeLocked()
                    }
                }
            }
        }
    }

    private func sendQueueStateToOSC() {
        queue.async {
            self.ipc?.scriptMessage(["solfin-queue", String(self.queueIndex), String(self.queuedItems.count)])
        }
    }

    /// Must be called on `queue`.
    private func sendLogoToOSC(_ logoOverlay: MPVProcess.OverlayImage?) {
        if let logoOverlay {
            ipc?.scriptMessage(["set-logo", logoOverlay.path,
                                String(logoOverlay.width), String(logoOverlay.height)])
        } else {
            ipc?.scriptMessage(["set-logo", "", "0", "0"])
        }
    }

    // MARK: - IPC

    private func connectIPC(resumeSeconds: Double) {
        let ipc = MPVIPC(socketPath: mpv.socketPath)
        ipc.onMessage = { [weak self] msg in self?.handle(msg) }
        ipc.onClose = { [weak self] in self?.finalize() }
        let connectStarted = Date()
        guard ipc.connect(timeout: 6) else {
            SolfinLog.error("Could not connect to mpv IPC socket after 6s", category: .mpv)
            emitError(MPVProcess.LaunchError(message: "Could not connect to mpv IPC socket."))
            return
        }
        SolfinLog.info("mpv IPC connected in \(Int(Date().timeIntervalSince(connectStarted) * 1000))ms", category: .mpv)
        queue.async {
            self.ipc = ipc
            // Install IPC before subscribing: snapshots/events can arrive immediately.
            self.configureInitialTrackSelectionsLocked()
            ipc.observeProperty("time-pos", id: self.timePosId)
            ipc.observeProperty("pause", id: self.pauseId)
            ipc.observeProperty("duration", id: self.durationId)
            ipc.observeProperty("seekable", id: self.seekableId)
            ipc.observeProperty("track-list", id: self.trackListId)
        }
    }

    func handle(_ msg: [String: Any]) {
        queue.async {
            guard !self.didReportStopped else { return }
            if let requestID = Self.intValue(msg["request_id"]),
               let streamIndex = self.externalSubtitleRequests.removeValue(forKey: requestID) {
                if let error = msg["error"] as? String, error != "success" {
                    self.loadingExternalSubtitleIndexes.remove(streamIndex)
                    SolfinLog.error("mpv sub-add failed item=\(self.plan?.itemId ?? "unknown") stream=\(streamIndex) request=\(requestID) error=\(error)", category: .mpv)
                }
                return
            }
            guard let event = msg["event"] as? String else { return }
            switch event {
            case "property-change":
                guard let id = Self.intValue(msg["id"]) else { return }
                switch id {
                case self.timePosId:
                    if let pos = Self.doubleValue(msg["data"]) {
                        if self.canRecoverInitialFileLoaded, !self.isFileLoaded {
                            self.markFileLoadedLocked()
                        }
                        self.positionSeconds = pos
                        // time-pos can arrive before the first frame is displayed. Keep
                        // the UI in the launch state until mpv's playback-restart event,
                        // which is emitted after the post-seek playback pipeline resumes.
                        if self.hasStartedPlayback {
                            self.setState(self.isPaused ? .paused : .playing)
                        }
                    }
                case self.pauseId:
                    if let paused = Self.boolValue(msg["data"]) {
                        let changed = self.isPaused != paused
                        self.isPaused = paused
                        if self.hasStartedPlayback {
                            self.setState(paused ? .paused : .playing)
                        }
                        if changed { self.reportProgressNow() }
                    }
                case self.durationId:
                    if let duration = Self.doubleValue(msg["data"]) {
                        self.durationSeconds = duration
                        self.emitMediaInfo()
                    }
                case self.seekableId:
                    if let seekable = Self.boolValue(msg["data"]) {
                        self.isSeekable = seekable
                        self.emitMediaInfo()
                    }
                case self.trackListId:
                    self.updateExternalSubtitleTracks(from: msg["data"])
                default:
                    break
                }
            case "file-loaded":
                SolfinLog.debug("mpv file-loaded; waiting for playback-restart/first frame", category: .mpv)
                // This runs for both the initial file and files introduced by
                // queue transitions. Reapply the resolved plan because queued
                // items have different stream indexes and sidecar URLs.
                self.markFileLoadedLocked()
            case "playback-restart":
                if !self.hasStartedPlayback {
                    SolfinLog.info("mpv playback became ready via playback-restart", category: .mpv)
                }
                self.hasStartedPlayback = true
                self.setState(self.isPaused ? .paused : .playing)
            case "end-file":
                // reason: "eof" (completed) | "stop" | "quit" | "error" | "redirect"
                let reason = msg["reason"] as? String
                if self.suppressReplacementEndFile, reason != "eof" {
                    self.suppressReplacementEndFile = false
                    return
                }
                if reason == "eof" {
                    self.naturalEnd = true
                    if self.autoplayQueuedItems, self.hasNextItem {
                        self.switchToQueueIndex(self.queueIndex + 1, startOverride: 0, suppressCurrentEndFile: false)
                        return
                    }
                }
                self.finalizeLocked()
            case "client-message":
                guard let args = msg["args"] as? [Any],
                      let name = args.first as? String else { return }
                switch name {
                case "solfin-next": self.playNext()
                case "solfin-prev": self.playPrevious()
                default: break
                }
            case "shutdown":
                self.finalizeLocked()
            default:
                break
            }
        }
    }

    // MARK: - Track mapping

    /// Select the first stream matching the primary language, then its fallback.
    private func preferredStreamIndex(type: String) -> Int? {
        guard let plan else { return nil }
        let primary = type == "Audio" ? config.preferredAudioLanguage : config.preferredSubtitleLanguage
        let fallback = type == "Audio" ? config.preferredAudioFallbackLanguage : config.preferredSubtitleFallbackLanguage

        if type == "Subtitle" {
            var candidates = plan.mediaStreams.compactMap { stream -> SubtitleLanguageCandidate? in
                guard stream.type == "Subtitle", let index = stream.index else { return nil }
                return SubtitleLanguageCandidate(index: index, language: stream.language)
            }
            candidates.append(contentsOf: plan.externalSubtitles.map {
                SubtitleLanguageCandidate(index: $0.streamIndex, language: $0.language)
            })
            return LanguagePreferenceResolver.firstMatchingTrack(
                primary: primary, fallback: fallback, in: candidates, language: { $0.language }
            )?.index
        }

        let candidates = plan.mediaStreams.filter { $0.type == type && $0.index != nil }
        return LanguagePreferenceResolver.firstMatchingTrack(
            primary: primary, fallback: fallback, in: candidates, language: { $0.language }
        )?.index
    }

    private func markFileLoadedLocked() {
        isFileLoaded = true
        canRecoverInitialFileLoaded = false
        configureInitialTrackSelectionsLocked()
    }

    /// Must be called on `queue`.
    private func configureInitialTrackSelectionsLocked() {
        if !didRequestAudioSelection {
            requestedAudioStreamIndex = preferredStreamIndex(type: "Audio") ?? plan?.defaultAudioStreamIndex
            needsApplyAudioSelection = requestedAudioStreamIndex != nil
        }
        if !didRequestVideoSelection {
            needsApplyVideoSelection = requestedVideoStreamIndex != nil
        }
        if !didRequestSubtitleSelection {
            requestedSubtitleStreamIndex = preferredStreamIndex(type: "Subtitle") ?? plan?.defaultSubtitleStreamIndex
            // Apply once even when the server default is nil so mpv does not
            // auto-select a subtitle behind the app's back.
            needsApplySubtitleSelection = true
        }
        applyRequestedAudioSelection()
        applyRequestedVideoSelection()
        applyRequestedSubtitleSelection()

        // Sidecars are separate HTTP resources, so explicitly add every one to
        // mpv. "auto" keeps the current/default subtitle selection unchanged.
        for subtitle in plan?.externalSubtitles ?? [] {
            loadExternalSubtitle(streamIndex: subtitle.streamIndex)
        }
    }

    /// Jellyfin indexes every stream in one source-wide sequence. mpv IDs are
    /// 1-based within each media type and omit sidecars from the main file.
    private func prepareTrackMaps(for plan: DirectPlayPlan) {
        audioTrackIDs.removeAll()
        videoTrackIDs.removeAll()
        embeddedSubtitleTrackIDs.removeAll()
        externalSubtitleTrackIDs.removeAll()
        pendingExternalSubtitleURLs.removeAll()
        loadingExternalSubtitleIndexes.removeAll()
        externalSubtitleRequests.removeAll()
        isFileLoaded = false
        hasStartedPlayback = false
        requestedAudioStreamIndex = nil
        requestedVideoStreamIndex = nil
        requestedSubtitleStreamIndex = nil
        didRequestAudioSelection = false
        didRequestVideoSelection = false
        didRequestSubtitleSelection = false
        needsApplyAudioSelection = false
        needsApplyVideoSelection = false
        needsApplySubtitleSelection = false

        var audioID = 1
        var videoID = 1
        var subtitleID = 1
        for stream in plan.mediaStreams {
            guard let index = stream.index else { continue }
            switch stream.type {
            case "Audio" where stream.isExternal != true:
                audioTrackIDs[index] = audioID
                audioID += 1
            case "Video" where stream.isExternal != true:
                videoTrackIDs[index] = videoID
                videoID += 1
            case "Subtitle" where stream.isExternal != true:
                embeddedSubtitleTrackIDs[index] = subtitleID
                subtitleID += 1
            default:
                break
            }
        }
        for subtitle in plan.externalSubtitles {
            pendingExternalSubtitleURLs[subtitle.streamIndex] = subtitle.url.absoluteString
        }
    }

    private func applyRequestedAudioSelection() {
        guard isFileLoaded, needsApplyAudioSelection,
              let ipc,
              let requestedAudioStreamIndex,
              let mpvID = audioTrackIDs[requestedAudioStreamIndex] else { return }
        ipc.setProperty("aid", mpvID)
        needsApplyAudioSelection = false
    }

    private func applyRequestedVideoSelection() {
        guard isFileLoaded, needsApplyVideoSelection,
              let ipc,
              let requestedVideoStreamIndex,
              let mpvID = videoTrackIDs[requestedVideoStreamIndex] else { return }
        ipc.setProperty("vid", mpvID)
        needsApplyVideoSelection = false
    }

    private func applyRequestedSubtitleSelection() {
        guard isFileLoaded, needsApplySubtitleSelection, let ipc else { return }
        guard let id = requestedSubtitleStreamIndex else {
            ipc.setProperty("sid", "no")
            needsApplySubtitleSelection = false
            return
        }
        if let mpvID = embeddedSubtitleTrackIDs[id]
            ?? externalSubtitleTrackIDs[id] {
            ipc.setProperty("sid", mpvID)
            needsApplySubtitleSelection = false
            return
        }
        loadExternalSubtitle(streamIndex: id)
    }

    /// Load one external subtitle on demand. `sub-add auto` does not disturb the
    /// current selection; the track-list observer discovers mpv's new ID.
    private func loadExternalSubtitle(streamIndex: Int) {
        guard isFileLoaded, let ipc,
              externalSubtitleTrackIDs[streamIndex] == nil,
              !loadingExternalSubtitleIndexes.contains(streamIndex),
              let subtitle = plan?.externalSubtitles.first(where: {
                  $0.streamIndex == streamIndex
              }) else { return }
        loadingExternalSubtitleIndexes.insert(streamIndex)
        let requestID = ipc.addSubtitle(url: subtitle.url.absoluteString,
                                        title: subtitle.title, language: subtitle.language)
        externalSubtitleRequests[requestID] = streamIndex
        SolfinLog.debug("mpv sub-add item=\(plan?.itemId ?? "unknown") stream=\(streamIndex) request=\(requestID) url=\(SolfinLog.redactedURL(subtitle.url))", category: .mpv)
    }

    private func updateExternalSubtitleTracks(from value: Any?) {
        guard let tracks = value as? [[String: Any]] else { return }
        for track in tracks where track["type"] as? String == "sub" {
            guard Self.boolValue(track["external"]) == true,
                  let filename = track["external-filename"] as? String,
                  let mpvID = Self.intValue(track["id"]),
                  let streamIndex = pendingExternalSubtitleURLs.first(where: {
                      Self.externalSubtitleURLMatches($0.value, filename)
                  })?.key else { continue }
            externalSubtitleTrackIDs[streamIndex] = mpvID
            loadingExternalSubtitleIndexes.remove(streamIndex)
            SolfinLog.debug("mpv external subtitle mapped stream=\(streamIndex) sid=\(mpvID)", category: .mpv)
        }
        if needsApplySubtitleSelection {
            applyRequestedSubtitleSelection()
        }
    }

    /// mpv does not always echo a sub-add URL byte-for-byte. In particular,
    /// percent escaping and the query string can differ between mpv versions.
    /// Match the URL first, then its path, so queued items still get their
    /// Jellyfin sidecars associated with the source-wide stream index.
    private static func externalSubtitleURLMatches(_ expected: String, _ actual: String) -> Bool {
        if expected == actual { return true }
        guard let expectedURL = URL(string: expected),
              let actualURL = URL(string: actual) else { return false }
        let expectedPath = expectedURL.path.removingPercentEncoding ?? expectedURL.path
        let actualPath = actualURL.path.removingPercentEncoding ?? actualURL.path
        return expectedPath == actualPath
            && (expectedURL.host == nil || actualURL.host == nil
                || expectedURL.host?.caseInsensitiveCompare(actualURL.host ?? "") == .orderedSame)
    }

    // MARK: - Progress reporting

    private func startProgressTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + config.progressInterval, repeating: config.progressInterval)
        timer.setEventHandler { [weak self] in self?.reportProgressNow() }
        timer.resume()
        progressTimer = timer
    }

    /// Must be called on `queue`.
    private func reportProgressNow() {
        guard let plan, !didReportStopped else { return }
        let pos = positionSeconds
        let paused = isPaused
        Task { try? await api.reportPlaybackProgress(plan, positionSeconds: pos, isPaused: paused) }
    }

    // MARK: - Termination (exactly once)

    private func finalize() {
        queue.async { self.finalizeLocked() }
    }

    /// Must be called on `queue`.
    private func finalizeLocked() {
        guard !didReportStopped else { return }
        didReportStopped = true

        progressTimer?.cancel()
        progressTimer = nil

        let pos = positionSeconds
        let completed = naturalEnd
        if let plan {
            reportStopped(plan, positionSeconds: pos, completed: completed)
        }
        ipc?.disconnect()
        mpv.cleanupSocket()
        setState(.stopped)

        let natural = naturalEnd
        DispatchQueue.main.async { self.onFinished?(natural) }
    }

    /// Persist the final position before notifying the UI. A natural EOF is also
    /// explicitly marked played so watched state does not depend on server thresholds.
    private func reportStopped(_ plan: DirectPlayPlan, positionSeconds: Double, completed: Bool) {
        let api = self.api
        let onReported = self.onItemStateReported
        Task {
            do {
                try await api.reportPlaybackStopped(plan, positionSeconds: positionSeconds)
            } catch {
                SolfinLog.error("Playback stop report failed for item=\(plan.itemId): \(error)", category: .playback)
            }
            if completed {
                do {
                    try await api.setPlayed(itemId: plan.itemId, played: true)
                } catch {
                    SolfinLog.error("Could not mark completed item watched item=\(plan.itemId): \(error)", category: .playback)
                }
            }
            DispatchQueue.main.async { onReported?(plan.itemId) }
        }
    }

    // MARK: - State plumbing

    private func setState(_ s: State) {
        state = s
        let pos = positionSeconds
        DispatchQueue.main.async { self.onStateChange?(s, pos) }
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private func emitMediaInfo() {
        let duration = durationSeconds
        let seekable = isSeekable
        DispatchQueue.main.async { self.onMediaInfoChange?(duration, seekable) }
    }

    private func emitError(_ error: Error) {
        DispatchQueue.main.async { self.onError?(error) }
    }

    /// The human title shown in the mpv OSC. Episodes read as
    /// "Series · S01E02 · Episode Name"; everything else uses the item name.
    static func displayTitle(for item: BaseItem) -> String {
        if item.type == "Episode" {
            var parts: [String] = []
            if let series = item.seriesName { parts.append(series) }
            let se = episodeCode(for: item)
            if !se.isEmpty { parts.append(se) }
            parts.append(item.name)
            return parts.joined(separator: " · ")
        }
        return item.name
    }

    private static func episodeCode(for item: BaseItem) -> String {
        let s = item.parentIndexNumber.map { String(format: "S%02d", $0) } ?? ""
        let e = item.indexNumber.map { String(format: "E%02d", $0) } ?? ""
        return s + e
    }
}
