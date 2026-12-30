import AppKit
import AVFoundation
import AVKit
import Foundation
import MediaPlayer
import Observation

enum PlaybackMode: Equatable {
    case watch
    case short
}

enum PlaybackPhase: Equatable {
    case idle
    case loading
    case ready
    case failed(String)
}

struct SponsorSkipToast: Identifiable, Equatable {
    enum Kind: Equatable { case skipped, ask }
    let id = UUID()
    var kind: Kind
    var segment: SponsorSegment
    var message: String
}

/// Serves a trimmed/re-written HLS master playlist from memory so AVPlayer
/// can be steered to a specific dynamic range (HDR/SDR) or quality pool while
/// keeping the original audio/subtitle renditions. The variant and rendition
/// URLs inside the playlist remain absolute HTTPS URLs.
private final class HLSPlaylistLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let data: Data
    private let scheme: String

    init(data: Data, scheme: String) {
        self.data = data
        self.scheme = scheme
    }

    func makeAssetURL() -> URL {
        URL(string: "\(scheme)://playlist/\(UUID().uuidString).m3u8")!
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard loadingRequest.request.url?.scheme == scheme else { return false }
        if let content = loadingRequest.contentInformationRequest {
            content.contentType = "application/vnd.apple.mpegurl"
            content.contentLength = Int64(data.count)
            content.isByteRangeAccessSupported = true
        }
        if let request = loadingRequest.dataRequest {
            let total = Int64(data.count)
            let rawOffset = request.requestedOffset
            let clampedOffset: Int64 = rawOffset > 0 ? (rawOffset < total ? rawOffset : total) : 0
            let offset = Int(clampedOffset)
            if offset < data.count {
                let remaining = total - clampedOffset
                let length: Int
                if request.requestsAllDataToEndOfResource {
                    length = Int(remaining)
                } else {
                    let requested: Int64 = request.requestedLength > 0 ? Int64(request.requestedLength) : 0
                    let clamped: Int64 = requested < remaining ? requested : remaining
                    length = Int(clamped)
                }
                if length > 0 {
                    request.respond(with: data.subdata(in: offset..<(offset + length)))
                }
            }
        }
        loadingRequest.finishLoading()
        return true
    }
}

/// Owns the single AVPlayer used by the watch page and Shorts. Handles HLS
/// playback, quality/speed/volume, captions, SponsorBlock skipping, resume
/// positions, history persistence, Picture in Picture and Now Playing.
enum PlaybackSpeed {
    static let options: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5]

    static func nearest(to value: Double) -> Double {
        options.min { abs($0 - value) < abs($1 - value) } ?? 1
    }

    static func label(_ value: Double) -> String {
        if value == value.rounded() { return "\(Int(value))×" }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return "\(text)×"
    }
}

@MainActor
@Observable
final class PlayerController {
    let settings: AppSettings
    let library: LibraryStore

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var playlistLoader: HLSPlaylistLoader?
    @ObservationIgnored private var scrubPreviewExtractor: ScrubPreviewExtractor?
    @ObservationIgnored private var scrubPreviewStoryboardLevel: StoryboardLevel?
    @ObservationIgnored private var hdrEligibilityObserver: NSObjectProtocol?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var infoTask: Task<Void, Never>?
    @ObservationIgnored private var recommendationsTask: Task<Void, Never>?
    @ObservationIgnored private var resolveTask: Task<Void, Never>?
    @ObservationIgnored private var servicesTask: Task<Void, Never>?
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var skipToastTask: Task<Void, Never>?
    @ObservationIgnored private var stallWatchTask: Task<Void, Never>?
    @ObservationIgnored private let displaySleepPrevention = DisplaySleepPrevention()
    @ObservationIgnored private var stallDetector = StreamStallDetector()
    @ObservationIgnored private var recoveryPhase: StreamRecoveryPhase = .idle
    @ObservationIgnored private var recoveryAttempts = 0
    @ObservationIgnored private var recoveryShouldPlay = false
    @ObservationIgnored private var recoverySeekTarget: Double?
    @ObservationIgnored private var recoveryItemDeadline: Date?
    @ObservationIgnored private var wakeStallWindowEnd = Date.distantPast
    @ObservationIgnored private var activeItemWasReady = false
    @ObservationIgnored private var playbackIntent = false {
        didSet { displaySleepPrevention.setPreventing(playbackIntent) }
    }
    @ObservationIgnored private var workspaceWakeObserver: NSObjectProtocol?
    @ObservationIgnored private var pipController: AVPictureInPictureController?
    @ObservationIgnored private var activePiPController: AVPictureInPictureController?
    @ObservationIgnored private var pipDelegate: PiPDelegate?
    @ObservationIgnored private var isPiPStartPending = false
    @ObservationIgnored private var pipStartRequestedAt: Date?
    /// Controllers that already received `stopPictureInPicture()` and whose
    /// `didStop` has not arrived yet; AVKit ignores repeated stop requests.
    @ObservationIgnored private var piPStopsRequested: Set<ObjectIdentifier> = []
    /// Off-screen window that hosts the player layer while playback is detached
    /// in PiP: AVKit stops PiP only when its source layer belongs to a window.
    @ObservationIgnored private var pipAnchorWindow: NSWindow?
    @ObservationIgnored private weak var anchoredLayer: AVPlayerLayer?
    /// Called after the off-screen PiP anchor releases a player layer so the
    /// persistent player surface can put its sublayer back in place.
    @ObservationIgnored var onPiPAnchorLayerReleased: ((AVPlayerLayer) -> Void)?
    @ObservationIgnored private let watchReporter = WatchHistoryReporter()
    /// True while playback runs only in PiP after the user navigated away from
    /// the player page: there is no inline player on screen to dock back into.
    @ObservationIgnored private var isPlayerUIDetached = false
    /// True when the current PiP session was started by auto-PiP rather than
    /// the PiP button/shortcut, so docking only closes what it opened.
    @ObservationIgnored private var pipStartedAutomatically = false
    @ObservationIgnored var onRequestRestorePlayerUI: (() -> Bool)?
    @ObservationIgnored private var autoPiPTask: Task<Void, Never>?
    @ObservationIgnored private var spacePiPTask: Task<Void, Never>?
    @ObservationIgnored private var dockPiPTask: Task<Void, Never>?
    @ObservationIgnored private weak var trackedWindow: NSWindow?
    @ObservationIgnored weak var hostWindow: NSWindow?
    @ObservationIgnored private static weak var activePlayer: PlayerController?
    @ObservationIgnored private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var autoPiPObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspacePiPObserver: NSObjectProtocol?
    @ObservationIgnored private var loadToken = 0
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var pendingAutoplayAfterSeek = false
    @ObservationIgnored private var isApplyingPendingSeek = false
    @ObservationIgnored private var readySeekGeneration = 0
    @ObservationIgnored private var isUsingDefaultQuality = false
    @ObservationIgnored private var lastPersistAt = Date.distantPast
    @ObservationIgnored private var lastNowPlayingUpdate = Date.distantPast
    @ObservationIgnored private var skipHandledIDs: Set<String> = []
    @ObservationIgnored private var skipIgnoredIDs: Set<String> = []
    @ObservationIgnored private var askShownIDs: Set<String> = []
    @ObservationIgnored private var captionCursor = 0
    @ObservationIgnored var onAutoplayEnd: (() -> Void)?
    @ObservationIgnored var onRemoteNext: (() -> Void)?
    @ObservationIgnored var onRemotePrevious: (() -> Void)?
    @ObservationIgnored var onToast: ((String) -> Void)?

    // Published playback state
    var videoID: String?
    /// Bumped when the scrub-preview extractor is rebuilt (stream install,
    /// quality rebuild, reset) so a failed or stale still is retried.
    private(set) var scrubPreviewSourceVersion = 0
    var playlistID: String?
    var mode: PlaybackMode = .watch
    var watchInfo: WatchInfo?
    /// Bumped after a manual Up Next refresh swaps in freshly fetched related
    /// videos, so the watch page can reset its pagination state.
    var recommendationsRefreshID = 0
    var streamInfo: StreamInfo?
    var phase: PlaybackPhase = .idle
    var errorMessage: String?
    var isPlaying = false
    var isBuffering = false
    var currentTime: Double = 0
    var duration: Double = 0
    var loadedTime: Double = 0
    var speed: Double = 1.0
    var volume: Double = 0.8
    var isMuted = false
    var isLooping = false
    var endCounter = 0
    var isPiPActive = false
    /// True while PiP is active or still starting. Used to avoid reparenting
    /// the shared player layer mid-PiP transition.
    var isPiPPresentationActive: Bool { isPiPActive || isPiPStartPending }
    var selectedVariantID: String?
    /// True while the active item is using an HDR variant (HDR10/HLG/Dolby
    /// Vision), including Auto mode on an HDR-capable display.
    var isHDRPlaybackActive = false
    var sponsorSegments: [SponsorSegment] = []
    var activeSkipToast: SponsorSkipToast?
    var rydVotes: RYDVotes?
    var deArrowTitle: String?
    var deArrowThumbnailTime: Double?
    var captionTracks: [CaptionTrack] = []
    var selectedCaptionID: String?
    var captionsEnabled = false
    var captionCues: [CaptionCue] = []
    var currentCaption = ""
    var captionLoading = false
    var isCaptionOverlayVisible: Bool { captionsEnabled && !currentCaption.isEmpty }

    init(settings: AppSettings, library: LibraryStore) {
        self.settings = settings
        self.library = library
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
        speed = min(2.5, max(0.25, settings.data.defaultSpeed))
        volume = min(1, max(0, settings.data.volume))
        player.volume = Float(volume)
        captionsEnabled = settings.data.captionsEnabled
        setupObservers()
        setupRemoteCommands()
        setupAutoPiP()
        if Self.activePlayer == nil { Self.activePlayer = self }
    }

    /// Marks this window's player as the target for media keys, Now Playing
    /// and automatic Picture in Picture when the window becomes key.
    func activate() {
        Self.activePlayer = self
        updateNowPlaying()
    }

    // MARK: - Derived state

    var displayTitle: String {
        if settings.data.dearrowTitles, let title = deArrowTitle, !title.isEmpty { return title }
        return watchInfo?.title ?? streamInfo?.title ?? ""
    }

    var originalTitle: String {
        watchInfo?.title ?? streamInfo?.title ?? ""
    }

    var displayThumbnail: String? {
        if settings.data.dearrowThumbnails, let time = deArrowThumbnailTime, let id = videoID {
            return DeArrowService.thumbnailURL(videoID: id, time: time)
        }
        return nil
    }

    var channelName: String {
        let name = watchInfo?.channel.name ?? ""
        return name.isEmpty ? (streamInfo?.author ?? "") : name
    }

    var variants: [VideoVariant] {
        (streamInfo?.variants ?? []).filter { StreamResolver.isVariantPlayable($0) }
    }
    var selectedVariant: VideoVariant? { variants.first { $0.url == selectedVariantID } }
    /// What Auto would choose right now (independent of a manual quality pick),
    /// used to label the Auto row correctly while another quality is selected.
    var autoSelectionIsHDR: Bool {
        guard let info = streamInfo else { return false }
        return StreamResolver.selectPlaybackVariants(
            info.variants, manual: nil,
            preferHDR: settings.data.preferHDR,
            hdrDisplayEligible: AVPlayer.eligibleForHDRPlayback,
            respectDefaultQuality: false
        )?.isHDR ?? false
    }
    var chapters: [Chapter] { watchInfo?.chapters ?? [] }
    var heatmap: [HeatMarker] { watchInfo?.heatmap ?? [] }
    var isLive: Bool { watchInfo?.isLive ?? streamInfo?.isLive ?? false }
    var isReady: Bool { phase == .ready }

    /// Whether leaving the watch page should keep this video loaded in the
    /// floating mini player (paused where the user left it, or continuing to
    /// play like YouTube's miniplayer).
    var canContinueInMiniPlayer: Bool {
        guard mode == .watch, phase == .ready, !isPiPPresentationActive else { return false }
        // An ended video should not pop back up as a paused mini player.
        if isPlaybackAtEnd { return false }
        return true
    }

    /// Whether playback has reached the video's end; the final half second
    /// counts as ended so an almost-finished video behaves like a finished
    /// one. An ended video only shows its final frame, so engaging the mini
    /// player closes the video instead of docking it.
    var isPlaybackAtEnd: Bool {
        Self.reachesPlaybackEnd(duration: duration, currentTime: currentTime)
    }

    /// Pure end-of-playback boundary check shared by mini-player eligibility
    /// and the ended-video mini-player close. Durations of one second or
    /// less (live/unknown) never report an end.
    static func reachesPlaybackEnd(duration: Double, currentTime: Double) -> Bool {
        duration > 1 && currentTime >= duration - 0.5
    }

    /// Segments the player may skip automatically or offer to skip.
    var skipSegments: [SponsorSegment] {
        sponsorSegments.filter { segment in
            let action = settings.data.sponsorBlockActions[segment.category] ?? "off"
            return action == "skip" || action == "ask"
        }
    }

    /// Every enabled SponsorBlock segment, including "mark on seek bar" ones.
    var markerSegments: [SponsorSegment] { sponsorSegments }

    // MARK: - Setup

    private func setupObservers() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            MainActor.assumeIsolated {
                self?.handleTick(seconds)
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let observedItem = player.currentItem
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                let status = self.player.timeControlStatus
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate || self.recoveryPhase != .idle
                if status == .playing {
                    self.playbackIntent = true
                } else if status == .paused,
                          PlaybackIntentPolicy.shouldClearExternalPause(
                              recoveryIdle: self.recoveryPhase == .idle,
                              pendingAutoplayAfterSeek: self.pendingAutoplayAfterSeek,
                              isApplyingPendingSeek: self.isApplyingPendingSeek,
                              hasPendingSeek: self.pendingSeek != nil,
                              itemReady: self.player.currentItem?.status == .readyToPlay
                          ) {
                    self.playbackIntent = false
                    self.isBuffering = false
                    self.stallDetector.reset()
                }
                self.updateNowPlaying()
                if status == .paused { self.persistProgress(force: true) }
                if status == .playing || status == .paused, self.settings.data.historyEnabled, let id = self.videoID {
                    self.watchReporter.progress(videoID: id, position: self.currentTime, playing: status == .playing, force: true)
                }
            }
        }

        hdrEligibilityObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.eligibleForHDRPlaybackDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshHDRPlaybackMode()
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
            let item = notification.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item, item === self.player.currentItem else { return }
                self.handlePlaybackEnded()
            }
        }

        workspaceWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleSystemWake() }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        func add(_ command: MPRemoteCommand, _ handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            remoteCommandTargets.append((command, command.addTarget(handler: handler)))
        }

        add(center.playCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.play()
            }
            return .success
        }
        add(center.pauseCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.pause()
            }
            return .success
        }
        add(center.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.togglePlayPause()
            }
            return .success
        }
        add(center.nextTrackCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.onRemoteNext?()
            }
            return .success
        }
        add(center.previousTrackCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.onRemotePrevious?()
            }
            return .success
        }
        add(center.changePlaybackPositionCommand) { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in
                guard let self, Self.activePlayer === self else { return }
                self.seek(to: position)
            }
            return .success
        }
    }

    // MARK: - Loading

    func load(videoID: String, playlistID: String?, mode: PlaybackMode = .watch,
              startAt: Double? = nil, forceStreamRefresh: Bool = false) {
        if self.videoID == videoID, mode == self.mode, phase == .ready, startAt == nil {
            // Re-opening the same video keeps it playing inline; if it was floating
            // in Picture in Picture, dock it again without restarting playback.
            isPlayerUIDetached = false
            refreshPiPState()
            if isPiPRunning { stopPiP() }
            return
        }

        // Save where the previous video stopped before resetting the player state.
        if let previousID = self.videoID, previousID != videoID {
            persistProgress(force: true)
            if settings.data.historyEnabled {
                watchReporter.stop(videoID: previousID, position: currentTime)
            } else {
                watchReporter.cancel()
            }
        }
        loadToken += 1
        let token = loadToken
        infoTask?.cancel()
        recommendationsTask?.cancel()
        resolveTask?.cancel()
        servicesTask?.cancel()
        captionTask?.cancel()
        skipToastTask?.cancel()
        stallWatchTask?.cancel()
        stallWatchTask = nil
        autoPiPTask?.cancel()
        autoPiPTask = nil
        spacePiPTask?.cancel()
        spacePiPTask = nil
        dockPiPTask?.cancel()
        dockPiPTask = nil
        stallDetector.reset()
        recoveryPhase = .idle
        recoveryAttempts = 0
        recoveryShouldPlay = false
        recoverySeekTarget = nil
        recoveryItemDeadline = nil
        wakeStallWindowEnd = .distantPast
        activeItemWasReady = false
        playbackIntent = false

        player.pause()
        player.replaceCurrentItem(with: nil)
        itemStatusObservation = nil
        resetScrubPreview()
        isPlayerUIDetached = false
        refreshPiPState()
        stopPiP()
        if !isPiPRunning { releasePiPAnchorWindow() }

        self.videoID = videoID
        self.playlistID = playlistID
        self.mode = mode
        watchInfo = nil
        streamInfo = nil
        phase = .loading
        errorMessage = nil
        isPlaying = false
        isBuffering = true
        currentTime = 0
        duration = 0
        loadedTime = 0
        speed = min(2.5, max(0.25, settings.data.defaultSpeed))
        volume = min(1, max(0, settings.data.volume))
        player.volume = Float(volume)
        player.isMuted = isMuted
        isLooping = mode == .short
        selectedVariantID = nil
        isHDRPlaybackActive = false
        isUsingDefaultQuality = false
        playlistLoader = nil
        sponsorSegments = []
        activeSkipToast = nil
        rydVotes = nil
        deArrowTitle = nil
        deArrowThumbnailTime = nil
        captionTracks = []
        selectedCaptionID = nil
        captionCues = []
        currentCaption = ""
        captionLoading = false
        captionCursor = 0
        captionsEnabled = mode == .watch && settings.data.captionsEnabled
        skipHandledIDs = []
        skipIgnoredIDs = []
        askShownIDs = []
        lastPersistAt = .distantPast

        var resumeTarget = startAt
        if resumeTarget == nil, mode == .watch, settings.data.resumePlayback,
           let entry = library.historyEntry(for: videoID), entry.progress > 5,
           entry.duration <= 0 || entry.progress < entry.duration - 10 {
            resumeTarget = entry.progress
        }
        pendingSeek = resumeTarget
        pendingAutoplayAfterSeek = false
        isApplyingPendingSeek = false
        readySeekGeneration &+= 1

        infoTask = Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await self.fetchWatchInfo(videoID: videoID, playlistID: playlistID, mode: mode)
                guard !Task.isCancelled, self.loadToken == token else { return }
                self.watchInfo = info
                self.updateNowPlaying()
                // Look up DeArrow branding whenever either enhancement is on;
                // both fields are kept so toggling a setting applies instantly.
                if self.settings.data.dearrowTitles || self.settings.data.dearrowThumbnails,
                   let branding = await DeArrowService.shared.branding(videoID: videoID),
                   !Task.isCancelled, self.loadToken == token {
                    self.applyDeArrow(branding)
                }
            } catch {
                // Metadata failure alone should not stop playback; the stream error is shown instead.
            }
        }

        resolveTask = Task { [weak self] in
            guard let self else { return }
            do {
                let auth = await AccountManager.shared.playbackAuth()
                let ytDlp = YtDlpLocator.locate(custom: settings.data.ytDlpPath)
                let info = try await StreamResolver.shared.resolve(
                    videoID: videoID, auth: auth, ytDlpPath: ytDlp,
                    preferHDR: settings.data.preferHDR, forceRefresh: forceStreamRefresh
                )
                guard !Task.isCancelled, self.loadToken == token else { return }
                self.installStream(info, token: token)
            } catch {
                guard !Task.isCancelled, self.loadToken == token else { return }
                self.phase = .failed(error.localizedDescription)
                self.errorMessage = error.localizedDescription
                self.isBuffering = false
                self.onToast?("Could not play this video")
            }
        }
    }

    private func fetchWatchInfo(videoID: String, playlistID: String?, mode: PlaybackMode) async throws -> WatchInfo {
        try await InnerTubeClient.shared.watchNext(videoID: videoID, playlistID: playlistID, includeChannelFallback: mode == .watch)
    }

    /// Re-fetches the watch page's related videos without interrupting
    /// playback or touching the active stream.
    func refreshRecommendations() {
        guard mode == .watch, let videoID, watchInfo != nil else { return }
        let token = loadToken
        let playlistID = self.playlistID
        recommendationsTask?.cancel()
        recommendationsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await self.fetchWatchInfo(videoID: videoID, playlistID: playlistID, mode: .watch)
                guard !Task.isCancelled, self.loadToken == token, self.videoID == videoID else { return }
                guard var updated = self.watchInfo else { return }
                updated.related = info.related
                updated.relatedContinuation = info.relatedContinuation
                self.watchInfo = updated
                self.recommendationsRefreshID += 1
            } catch {
                guard !Task.isCancelled, self.loadToken == token, self.videoID == videoID else { return }
                self.onToast?("Could not reload recommendations")
            }
        }
    }

    private struct PreparedItem {
        let item: AVPlayerItem
        let loader: HLSPlaylistLoader?
        let selectedVariantID: String?
        let isHDR: Bool
        let previewStoryboards: [StoryboardLevel]
    }

    /// Builds an AVPlayerItem for the current display/settings. HLS sources
    /// are served through an in-memory master playlist containing only the
    /// desired dynamic-range pool (and preferred quality ceiling), while direct
    /// progressive sources keep their single URL.
    private func prepareItem(for info: StreamInfo, manual: VideoVariant?,
                             respectDefaultQuality: Bool) -> PreparedItem? {
        guard let selection = StreamResolver.selectPlaybackVariants(
            info.variants,
            manual: manual,
            preferHDR: settings.data.preferHDR,
            hdrDisplayEligible: AVPlayer.eligibleForHDRPlayback,
            defaultQualityHeight: settings.data.defaultQualityHeight,
            respectDefaultQuality: respectDefaultQuality
        ) else { return nil }
        let pool = selection.variants
        // A source with variants but an empty playable pool must not fall
        // back to the raw URL containing only unsupported codecs; the resolver
        // rejects such manifests so another source can be tried.
        if !info.variants.isEmpty, pool.isEmpty {
            return nil
        }
        let usesDefaultCap = manual == nil && respectDefaultQuality
            && settings.data.defaultQualityHeight > 0 && selection.selectedVariantID != nil
        let limitVariant: VideoVariant? = (manual != nil || usesDefaultCap) ? pool.first : nil
        let item: AVPlayerItem
        var loader: HLSPlaylistLoader?
        if !pool.isEmpty, let master = info.masterPlaylist,
           let filtered = StreamResolver.filteredMasterPlaylist(master, variants: pool),
           let data = filtered.data(using: .utf8) {
            let scheme = "swiftube-hls"
            let playlistLoader = HLSPlaylistLoader(data: data, scheme: scheme)
            let asset = AVURLAsset(url: playlistLoader.makeAssetURL())
            asset.resourceLoader.setDelegate(playlistLoader, queue: .main)
            loader = playlistLoader
            item = AVPlayerItem(asset: asset)
        } else if let url = URL(string: info.hlsURL) {
            item = AVPlayerItem(url: url)
        } else {
            return nil
        }
        item.preferredForwardBufferDuration = 12
        Self.applyQualityLimits(to: item, variant: limitVariant)
        return PreparedItem(item: item, loader: loader,
                            selectedVariantID: selection.selectedVariantID,
                            isHDR: selection.isHDR,
                            previewStoryboards: info.storyboards)
    }

    private static func applyQualityLimits(to item: AVPlayerItem, variant: VideoVariant?) {
        if let variant {
            item.preferredMaximumResolution = CGSize(width: variant.width, height: variant.height)
            item.preferredPeakBitRate = Double(variant.bandwidth) * 1.2
        } else {
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        }
    }

    private func observeStatus(of item: AVPlayerItem, token: Int) -> NSKeyValueObservation {
        item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            Task { @MainActor [weak self] in
                guard let self, self.loadToken == token, item === self.player.currentItem else { return }
                switch status {
                case .readyToPlay:
                    self.activeItemWasReady = true
                    self.phase = .ready
                    self.updateDurationFromItem()
                    if self.captionsEnabled, self.selectedCaptionID == nil,
                       let track = self.preferredCaptionTrack() {
                        self.selectCaptionTrack(track)
                    }
                    self.resumePlaybackIfNeeded(for: item)
                case .failed:
                    self.handleItemFailure(error)
                default:
                    break
                }
            }
        }
    }

    /// Applies a quality/display-change rebuild only once the replacement
    /// item is `readyToPlay`, so the resume seek and autoplay are not dropped
    /// while the item status is still unknown.
    private func resumePlaybackIfNeeded(for item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        if let target = pendingSeek {
            pendingSeek = nil
            let safeTarget = target.isFinite ? target : 0
            let clamped = duration > 0 ? min(max(0, safeTarget), duration) : max(0, safeTarget)
            currentTime = clamped
            readySeekGeneration &+= 1
            let generation = readySeekGeneration
            let token = loadToken
            isApplyingPendingSeek = true
            player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.loadToken == token,
                          self.readySeekGeneration == generation,
                          item === self.player.currentItem else { return }
                    self.isApplyingPendingSeek = false
                    self.refreshCaption(at: clamped)
                    let shouldPlay = self.pendingAutoplayAfterSeek
                    self.pendingAutoplayAfterSeek = false
                    if shouldPlay {
                        self.playImmediately()
                    } else {
                        self.isPlaying = false
                        self.finishRecoveryAfterItemReady(playing: false)
                    }
                }
            }
        } else {
            isApplyingPendingSeek = false
            let shouldPlay = pendingAutoplayAfterSeek
            pendingAutoplayAfterSeek = false
            if shouldPlay {
                playImmediately()
            } else {
                isPlaying = false
                finishRecoveryAfterItemReady(playing: false)
            }
        }
    }

    private func replaceItem(with prepared: PreparedItem, token: Int) {
        readySeekGeneration &+= 1
        isApplyingPendingSeek = false
        activeItemWasReady = false
        stallDetector.reset()
        playlistLoader = prepared.loader
        itemStatusObservation?.invalidate()
        itemStatusObservation = observeStatus(of: prepared.item, token: token)
        selectedVariantID = prepared.selectedVariantID
        isHDRPlaybackActive = prepared.isHDR
        configureScrubPreview(levels: prepared.previewStoryboards)
        player.replaceCurrentItem(with: prepared.item)
    }

    private func configureScrubPreview(levels: [StoryboardLevel]) {
        let chosen = StoryboardLevel.preferred(from: levels)
        guard chosen != scrubPreviewStoryboardLevel else { return }
        let previous = scrubPreviewExtractor
        scrubPreviewStoryboardLevel = chosen
        scrubPreviewExtractor = chosen.map { ScrubPreviewExtractor(level: $0) }
        scrubPreviewSourceVersion &+= 1
        previous?.shutdown()
    }

    private func resetScrubPreview() {
        let previous = scrubPreviewExtractor
        scrubPreviewExtractor = nil
        scrubPreviewStoryboardLevel = nil
        scrubPreviewSourceVersion &+= 1
        previous?.shutdown()
    }

    /// Identity for scrub-bar preview stills. A new item never reuses the
    /// previous item's still; a quality rebuild of the same video may.
    var scrubPreviewIdentity: String { videoID ?? "" }

    /// Scrub preview still at a timeline second. Nil falls back to the
    /// text-only tooltip.
    func scrubPreviewImage(at seconds: Double, maxWidth: Int = 320) async -> CGImage? {
        guard phase == .ready, duration > 0, seconds.isFinite,
              let extractor = scrubPreviewExtractor else { return nil }
        let identity = scrubPreviewIdentity
        let image = await extractor.image(at: seconds, maxWidth: maxWidth)
        guard !Task.isCancelled, identity == scrubPreviewIdentity,
              scrubPreviewExtractor === extractor else { return nil }
        return image
    }

    /// Storyboard previews use static sprite sheets; cached sheets and frames
    /// stay for the next hover and there is no decoder to release.
    func endScrubPreview() {
        scrubPreviewExtractor?.release()
    }

    private func installStream(_ info: StreamInfo, token: Int) {
        guard loadToken == token, URL(string: info.hlsURL) != nil else {
            if loadToken == token { fail("The stream address was not valid.") }
            return
        }
        streamInfo = info
        captionTracks = info.captions
        guard let prepared = prepareItem(for: info, manual: nil, respectDefaultQuality: true) else {
            fail("No playable video stream for this Mac.")
            return
        }
        let item = prepared.item
        isUsingDefaultQuality = settings.data.defaultQualityHeight > 0 && prepared.selectedVariantID != nil
        if let target = pendingSeek {
            currentTime = max(0, target)
        }
        pendingAutoplayAfterSeek = true
        playbackIntent = true
        player.pause()
        replaceItem(with: prepared, token: token)

        phase = .ready
        let itemLength = item.duration.seconds
        duration = (itemLength.isFinite && itemLength > 0) ? itemLength : Double(info.lengthSeconds)
        if settings.data.historyEnabled {
            watchReporter.start(videoID: info.videoID, at: currentTime)
        }
        updateNowPlaying()
        startAuxiliaryRequests(videoID: info.videoID, token: token)
        startStallWatch(token: token)
    }

    private func startAuxiliaryRequests(videoID: String, token: Int) {
        let snapshot = settings.data
        servicesTask = Task { [weak self] in
            guard let self else { return }
            if snapshot.sponsorBlockEnabled {
                let actions = snapshot.sponsorBlockActions
                let categories = SponsorCategory.all.map(\.id).filter { (actions[$0] ?? "off") != "off" }
                if let fetched = try? await SponsorBlockService.segments(videoID: videoID, server: snapshot.sponsorBlockServer, categories: categories),
                   !Task.isCancelled, self.loadToken == token {
                    self.sponsorSegments = fetched.filter { segment in
                        let action = actions[segment.category] ?? "off"
                        return action != "off" && segment.duration >= snapshot.sponsorBlockMinDuration
                    }
                }
            }
            if Task.isCancelled || self.loadToken != token { return }
            if snapshot.rydEnabled, let votes = try? await RYDService.votes(videoID: videoID),
               !Task.isCancelled, self.loadToken == token {
                self.rydVotes = votes
            }
            if Task.isCancelled || self.loadToken != token { return }
            if (snapshot.dearrowTitles || snapshot.dearrowThumbnails), self.deArrowTitle == nil || self.deArrowThumbnailTime == nil,
               let branding = await DeArrowService.shared.branding(videoID: videoID),
               !Task.isCancelled, self.loadToken == token {
                self.applyDeArrow(branding)
            }
        }
    }

    /// Stores whatever DeArrow knows about the video. The settings decide at
    /// display time whether the title/frame replace YouTube's, so switching a
    /// toggle on later applies immediately without re-fetching.
    private func applyDeArrow(_ branding: DeArrowBranding) {
        if let title = branding.title, !title.isEmpty {
            deArrowTitle = title
            updateNowPlaying()
        }
        if let time = branding.thumbnailTime {
            deArrowThumbnailTime = time
        }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        errorMessage = message
        isBuffering = false
        isPlaying = false
        playbackIntent = false
        pendingSeek = nil
        pendingAutoplayAfterSeek = false
        isApplyingPendingSeek = false
        readySeekGeneration &+= 1
        stallWatchTask?.cancel()
        stallWatchTask = nil
        stallDetector.reset()
        recoveryPhase = .idle
        recoveryShouldPlay = false
        recoverySeekTarget = nil
        recoveryItemDeadline = nil
    }

    func retry() {
        guard let videoID else { return }
        let resume = currentTime > 1 ? currentTime : nil
        load(videoID: videoID, playlistID: playlistID, mode: mode, startAt: resume,
             forceStreamRefresh: true)
    }

    // MARK: - Playback controls

    func play() {
        guard player.currentItem != nil else { return }
        if recoveryPhase != .idle {
            playbackIntent = true
            recoveryShouldPlay = true
            if recoveryPhase == .awaitingItem {
                pendingAutoplayAfterSeek = true
                if let item = player.currentItem, item.status == .readyToPlay,
                   pendingSeek == nil, !isApplyingPendingSeek {
                    playImmediately()
                    return
                }
            }
            isBuffering = true
            updateNowPlaying()
            return
        }
        if player.currentItem?.status != .readyToPlay || pendingSeek != nil || isApplyingPendingSeek {
            pendingAutoplayAfterSeek = true
            playbackIntent = true
            isPlaying = true
            updateNowPlaying()
            return
        }
        if duration > 1, currentTime >= duration - 0.25 {
            seek(to: 0, playAfter: true)
            return
        }
        playImmediately()
    }

    private func playImmediately() {
        playbackIntent = true
        player.playImmediately(atRate: Float(speed))
        isPlaying = true
        finishRecoveryAfterItemReady(playing: true)
        updateNowPlaying()
    }

    func pause() {
        playbackIntent = false
        recoveryShouldPlay = false
        pendingAutoplayAfterSeek = false
        recoveryItemDeadline = nil
        if recoveryPhase == .resolving {
            resolveTask?.cancel()
            recoveryPhase = .idle
            recoverySeekTarget = nil
            stallDetector.reset()
        } else if recoveryPhase == .awaitingItem {
            recoveryPhase = .idle
            recoverySeekTarget = nil
            stallDetector.reset()
        }
        player.pause()
        isPlaying = false
        isBuffering = false
        persistProgress(force: true)
        updateNowPlaying()
    }

    func togglePlayPause() {
        if playbackIntent || isPlaying || pendingAutoplayAfterSeek
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            pause()
        } else {
            play()
        }
    }

    func seek(to target: Double, playAfter: Bool? = nil) {
        guard let item = player.currentItem else { return }
        let safeTarget = target.isFinite ? target : 0
        let clamped = duration > 0 ? min(max(0, safeTarget), duration) : max(0, safeTarget)
        activeSkipToast = nil
        let shouldPlay = playAfter
            ?? (playbackIntent || isPlaying
                || player.timeControlStatus == .waitingToPlayAtSpecifiedRate || pendingAutoplayAfterSeek)
        playbackIntent = shouldPlay
        stallDetector.reset()

        if recoveryPhase == .resolving {
            recoverySeekTarget = clamped
            recoveryShouldPlay = shouldPlay
            currentTime = clamped
            updateNowPlaying()
            return
        }
        if recoveryPhase == .awaitingItem {
            recoveryShouldPlay = shouldPlay
        }

        // Before the replacement item is ready, remember the target instead of
        // issuing a seek AVPlayer may drop (or that would run before ready).
        if item.status != .readyToPlay || pendingSeek != nil {
            pendingSeek = clamped
            pendingAutoplayAfterSeek = shouldPlay
            currentTime = clamped
            updateNowPlaying()
            return
        }

        // A ready item can still have the resume seek in flight; invalidate it
        // and apply this explicit user seek instead.
        readySeekGeneration &+= 1
        let generation = readySeekGeneration
        let token = loadToken
        isApplyingPendingSeek = true
        pendingSeek = nil
        pendingAutoplayAfterSeek = shouldPlay
        currentTime = clamped
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadToken == token,
                      self.readySeekGeneration == generation,
                      self.player.currentItem != nil else { return }
                self.isApplyingPendingSeek = false
                self.refreshCaption(at: clamped)
                let playAfter = self.pendingAutoplayAfterSeek
                self.pendingAutoplayAfterSeek = false
                if playAfter {
                    self.playImmediately()
                } else {
                    self.isPlaying = false
                    self.finishRecoveryAfterItemReady(playing: false)
                }
            }
        }
        updateNowPlaying()
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func setVolume(_ value: Double, persist: Bool = false) {
        let clamped = min(1, max(0, value))
        volume = clamped
        player.volume = Float(clamped)
        if clamped > 0 {
            player.isMuted = false
            isMuted = false
        }
        if persist { settings.data.volume = clamped }
    }

    func toggleMute() {
        player.isMuted.toggle()
        isMuted = player.isMuted
    }

    func setSpeed(_ value: Double) {
        speed = min(2.5, max(0.25, value))
        if player.timeControlStatus == .playing || player.rate != 0 {
            player.rate = Float(speed)
        }
        updateNowPlaying()
        let rounded = (speed * 4).rounded() / 4
        let text = speed == rounded ? (speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%.2f×", speed)) : String(format: "%.2f×", speed)
        onToast?("Speed \(text)")
    }

    func toggleLoop() {
        isLooping.toggle()
        onToast?(isLooping ? "Loop on" : "Loop off")
    }

    func setQuality(_ variant: VideoVariant?) {
        guard recoveryPhase == .idle else {
            onToast?("Refreshing stream…")
            return
        }
        guard let info = streamInfo else {
            onToast?("Quality unavailable")
            return
        }
        if let variant, !StreamResolver.isVariantPlayable(variant) {
            onToast?("Quality unavailable on this Mac")
            return
        }
        // Direct progressive sources have a single URL; adjust their item
        // limits in place instead of reloading the file.
        if info.masterPlaylist == nil, let item = player.currentItem {
            let playable = info.variants.filter { StreamResolver.isVariantPlayable($0) }
            if playable.count <= 1 {
                if let variant, let only = playable.first, variant.url != only.url {
                    onToast?("Quality unavailable")
                    return
                }
                selectedVariantID = variant?.url
                isUsingDefaultQuality = false
                Self.applyQualityLimits(to: item, variant: variant)
                onToast?(variant.map { "Quality: \($0.label)" } ?? "Quality: Auto")
                return
            }
        }
        guard let prepared = prepareItem(for: info, manual: variant, respectDefaultQuality: false) else {
            onToast?("Quality unavailable")
            return
        }
        if selectedVariantID == prepared.selectedVariantID,
           isHDRPlaybackActive == prepared.isHDR,
           !isUsingDefaultQuality {
            onToast?(variant.map { "Quality: \($0.label)" } ?? "Quality: Auto")
            return
        }
        let resume = pendingSeek ?? currentTime
        let shouldPlay = playbackIntent || isPlaying
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            || pendingAutoplayAfterSeek
        let token = loadToken
        isUsingDefaultQuality = false
        pendingSeek = resume
        pendingAutoplayAfterSeek = shouldPlay
        playbackIntent = shouldPlay
        player.pause()
        if !shouldPlay { isPlaying = false }
        replaceItem(with: prepared, token: token)
        phase = .ready
        onToast?(variant.map { "Quality: \($0.label)" } ?? "Quality: Auto")
    }

    /// Re-evaluates Auto HDR/SDR selection after an HDR display changes or
    /// the user toggles HDR playback in Settings. Explicit quality picks stay
    /// put until the user changes them.
    func refreshHDRPlaybackMode() {
        guard recoveryPhase == .idle, phase == .ready, let info = streamInfo else { return }
        if selectedVariantID != nil, !isUsingDefaultQuality { return }
        guard let prepared = prepareItem(for: info, manual: nil,
                                         respectDefaultQuality: isUsingDefaultQuality) else { return }
        if prepared.selectedVariantID == selectedVariantID, prepared.isHDR == isHDRPlaybackActive { return }
        let resume = pendingSeek ?? currentTime
        let shouldPlay = playbackIntent || isPlaying
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            || pendingAutoplayAfterSeek
        let token = loadToken
        pendingSeek = resume
        pendingAutoplayAfterSeek = shouldPlay
        playbackIntent = shouldPlay
        player.pause()
        if !shouldPlay { isPlaying = false }
        replaceItem(with: prepared, token: token)
        phase = .ready
    }

    // MARK: - Captions

    func toggleCaptions() {
        if captionsEnabled {
            disableCaptions()
        } else if let track = preferredCaptionTrack() {
            selectCaptionTrack(track)
        } else {
            onToast?("No captions available for this video")
        }
    }

    func disableCaptions() {
        captionsEnabled = false
        selectedCaptionID = nil
        captionCues = []
        captionCursor = 0
        currentCaption = ""
        captionTask?.cancel()
        captionLoading = false
    }

    func preferredCaptionTrack() -> CaptionTrack? {
        if let selectedCaptionID, let selected = captionTracks.first(where: { $0.id == selectedCaptionID }) { return selected }
        let preferred = settings.data.captionLanguage.lowercased()
        if let match = captionTracks.first(where: { !$0.auto && $0.lang.lowercased().hasPrefix(preferred) }) { return match }
        if let english = captionTracks.first(where: { !$0.auto && $0.lang.lowercased().hasPrefix("en") }) { return english }
        return captionTracks.first(where: { !$0.auto }) ?? captionTracks.first
    }

    func selectCaptionTrack(_ track: CaptionTrack) {
        captionsEnabled = true
        selectedCaptionID = track.id
        currentCaption = ""
        captionCues = []
        captionCursor = 0
        captionLoading = true
        captionTask?.cancel()
        let token = loadToken
        captionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let vtt = try await InnerTubeClient.shared.getText(track.url)
                let cues = CaptionParser.parseVTT(vtt)
                guard !Task.isCancelled, self.loadToken == token, self.selectedCaptionID == track.id else { return }
                self.captionCues = cues
                self.captionCursor = 0
                self.captionLoading = false
                self.refreshCaption(at: self.currentTime)
                if cues.isEmpty { self.onToast?("This caption track is empty") }
            } catch {
                guard !Task.isCancelled, self.loadToken == token, self.selectedCaptionID == track.id else { return }
                self.captionLoading = false
                self.currentCaption = ""
                self.onToast?("Captions could not be loaded")
            }
        }
    }

    // MARK: - SponsorBlock

    func skipSegment(_ segment: SponsorSegment, report: Bool = true) {
        skipHandledIDs.insert(segment.id)
        skipIgnoredIDs.remove(segment.id)
        let shouldPlay = playbackIntent || isPlaying
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if report, settings.data.sponsorBlockNotify {
            SponsorBlockService.reportViewed(server: settings.data.sponsorBlockServer, uuid: segment.uuid)
            showSkipToast(SponsorSkipToast(kind: .skipped, segment: segment, message: "Skipped \(segment.categoryName.lowercased())"))
        }
        seek(to: segment.end, playAfter: shouldPlay)
    }

    func skipActiveSegment() {
        guard let toast = activeSkipToast else { return }
        skipSegment(toast.segment)
    }

    func undoLastSkip() {
        guard let toast = activeSkipToast, toast.kind == .skipped else { return }
        let segment = toast.segment
        skipIgnoredIDs.insert(segment.id)
        skipHandledIDs.remove(segment.id)
        activeSkipToast = nil
        let shouldPlay = playbackIntent || isPlaying
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        seek(to: segment.start + 0.1, playAfter: shouldPlay)
    }

    func dismissSkipToast() {
        activeSkipToast = nil
        skipToastTask?.cancel()
    }

    private func showSkipToast(_ toast: SponsorSkipToast) {
        activeSkipToast = toast
        skipToastTask?.cancel()
        skipToastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.activeSkipToast?.id == toast.id else { return }
                self.activeSkipToast = nil
            }
        }
    }

    private func evaluateSponsorBlock(at time: Double) {
        guard settings.data.sponsorBlockEnabled else { return }
        for segment in sponsorSegments where time >= segment.start && time < segment.end - 0.3 {
            let action = settings.data.sponsorBlockActions[segment.category] ?? "off"
            guard action == "skip" || action == "ask" else { continue }
            guard segment.action == "skip" else { continue }
            if skipIgnoredIDs.contains(segment.id) || skipHandledIDs.contains(segment.id) { continue }
            if action == "skip" {
                skipSegment(segment)
                return
            }
            if action == "ask", askShownIDs.insert(segment.id).inserted {
                showSkipToast(SponsorSkipToast(kind: .ask, segment: segment, message: "Skip \(segment.categoryName.lowercased())?"))
                return
            }
        }
    }

    // MARK: - Time updates

    private func handleTick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        // During a quality/HDR rebuild the replacement item's clock sits at 0
        // until its pending seek lands; never overwrite the saved playhead or
        // persist/history zeros from those transient ticks.
        if pendingSeek != nil || pendingAutoplayAfterSeek || isApplyingPendingSeek
            || player.currentItem?.status != .readyToPlay {
            return
        }
        if isPiPActive || isPiPStartPending || activePiPController != nil || pipController?.isPictureInPictureActive == true {
            refreshPiPState()
        }
        let time = max(0, seconds)
        if abs(time - currentTime) > 0.0001 { currentTime = time }
        updateDurationFromItem()
        if let item = player.currentItem {
            var bestEnd: Double?
            for value in item.loadedTimeRanges {
                let range = value.timeRangeValue
                let start = range.start.seconds
                let end = CMTimeRangeGetEnd(range).seconds
                guard start.isFinite, end.isFinite else { continue }
                if start <= time + 0.5 && end >= time - 0.5 {
                    bestEnd = bestEnd.map { max($0, end) } ?? end
                }
            }
            if bestEnd == nil, let lastRange = item.loadedTimeRanges.last?.timeRangeValue {
                let end = CMTimeRangeGetEnd(lastRange).seconds
                if end.isFinite { bestEnd = end }
            }
            if let bestEnd {
                let loaded = max(0, bestEnd)
                if abs(loaded - loadedTime) > 0.01 { loadedTime = loaded }
            }
        }
        refreshCaption(at: seconds)
        if isPlaying {
            evaluateSponsorBlock(at: seconds)
            persistProgress(force: false)
            if Date().timeIntervalSince(lastNowPlayingUpdate) >= 1 {
                updateNowPlaying()
            }
            if settings.data.historyEnabled, let id = videoID {
                watchReporter.progress(videoID: id, position: seconds, playing: true, force: false)
            }
        }
    }

    private func refreshCaption(at seconds: Double) {
        if captionsEnabled, !captionCues.isEmpty {
            let caption = captionText(at: seconds + 0.05)
            if caption != currentCaption { currentCaption = caption }
        } else if !currentCaption.isEmpty {
            currentCaption = ""
        }
    }

    private func captionText(at time: Double) -> String {
        let cues = captionCues
        guard !cues.isEmpty else { return "" }
        if captionCursor >= cues.count { captionCursor = cues.count - 1 }
        if captionCursor < 0 { captionCursor = 0 }
        if cues[captionCursor].start > time {
            var low = 0
            var high = cues.count - 1
            var found = -1
            while low <= high {
                let mid = (low + high) / 2
                if cues[mid].start <= time {
                    found = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            captionCursor = max(0, min(found, cues.count - 1))
        } else {
            while captionCursor + 1 < cues.count, cues[captionCursor + 1].start <= time {
                captionCursor += 1
            }
        }
        let cue = cues[captionCursor]
        if cue.contains(time) { return cue.text }
        // Handle overlapping cues where an earlier cue extends past a shorter later cue.
        var back = captionCursor - 1
        let lowerBound = max(0, captionCursor - 16)
        while back >= lowerBound {
            if cues[back].contains(time) { return cues[back].text }
            back -= 1
        }
        return ""
    }

    private func updateDurationFromItem() {
        guard let item = player.currentItem else { return }
        let itemDuration = item.duration.seconds
        if itemDuration.isFinite, itemDuration > 0 {
            if abs(itemDuration - duration) > 0.01 { duration = itemDuration }
        } else if duration == 0 {
            let fallback = Double(streamInfo?.lengthSeconds ?? 0)
            if abs(fallback - duration) > 0.01 { duration = fallback }
        }
    }

    private func handlePlaybackEnded() {
        isPlaying = false
        playbackIntent = false
        currentTime = duration
        persistProgress(force: true)
        if isLooping {
            seek(to: 0, playAfter: true)
        } else {
            endCounter += 1
            updateNowPlaying()
            onAutoplayEnd?()
        }
    }

    // MARK: - Stale stream recovery

    /// Polls playback independently of AVPlayer's time observer, which can
    /// stop firing while a waiting item never makes progress.
    private func startStallWatch(token: Int) {
        stallWatchTask?.cancel()
        stallDetector.reset()
        stallWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.loadToken == token else { return }
                self.evaluateStallWatchdog()
            }
        }
    }

    /// A Mac waking from sleep often finds an expired HLS URL stranded in
    /// `waitingToPlayAtSpecifiedRate`. Restart the watch with a short timeout
    /// so a stale stream is refreshed in seconds rather than buffering forever.
    private func handleSystemWake() {
        guard phase == .ready, videoID != nil, player.currentItem != nil else { return }
        let status = player.timeControlStatus
        isPlaying = status == .playing
        if recoveryPhase == .idle {
            isBuffering = status == .waitingToPlayAtSpecifiedRate
        }
        wakeStallWindowEnd = Date().addingTimeInterval(StreamRecoveryPolicy.wakeWindow)
        stallDetector.reset()
        if let item = player.currentItem, item.status == .failed {
            handleItemFailure(item.error)
            return
        }
        guard recoveryPhase == .idle, playbackIntent else { return }
        startStallWatch(token: loadToken)
    }

    private func evaluateStallWatchdog(now: Date = Date()) {
        if recoveryPhase == .awaitingItem {
            if let deadline = recoveryItemDeadline, now >= deadline {
                player.pause()
                fail("The refreshed video stream timed out. Try again.")
            }
            return
        }
        guard phase == .ready, recoveryPhase == .idle, let item = player.currentItem,
              streamInfo != nil, videoID != nil else { return }
        if item.status == .failed {
            handleItemFailure(item.error)
            return
        }
        guard item.status == .readyToPlay, pendingSeek == nil,
              !isApplyingPendingSeek, !pendingAutoplayAfterSeek, !isLive else {
            stallDetector.reset()
            return
        }
        // Treat active buffering with healthy forward buffer as non-stalled.
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
           item.isPlaybackLikelyToKeepUp {
            stallDetector.reset()
            return
        }
        let rawTime = player.currentTime().seconds
        let playbackTime = rawTime.isFinite ? max(0, rawTime) : currentTime
        let timeout = StreamRecoveryPolicy.timeout(now: now, wakeWindowEndsAt: wakeStallWindowEnd)
        let update = stallDetector.update(playbackTime: playbackTime, wantsPlayback: playbackIntent,
                                          now: now, timeout: timeout)
        switch update {
        case .progressing(let healthyDuration):
            if recoveryAttempts > 0,
               healthyDuration >= StreamRecoveryPolicy.healthyPlaybackDuration {
                recoveryAttempts = 0
            }
        case .timedOut:
            recoverFromStaleStream()
        case .idle, .stalled:
            break
        }
    }

    private func handleItemFailure(_ error: Error?) {
        let message = error?.localizedDescription ?? "Playback failed."
        switch recoveryPhase {
        case .resolving:
            return
        case .awaitingItem:
            fail(message)
        case .idle:
            guard activeItemWasReady, streamInfo != nil else {
                fail(message)
                return
            }
            guard StreamRecoveryPolicy.canStartRefreshCycle(completedCycles: recoveryAttempts) else {
                fail("The video stream expired and could not be refreshed. Try again.")
                return
            }
            recoverFromStaleStream()
        }
    }

    /// Re-resolves the video through the network (bypassing the stream cache),
    /// rebuilds the player item at the saved position, and resumes in the same
    /// play/pause state and quality selection.
    private func recoverFromStaleStream() {
        guard phase == .ready, recoveryPhase == .idle, let videoID,
              let oldInfo = streamInfo else { return }
        guard StreamRecoveryPolicy.canStartRefreshCycle(completedCycles: recoveryAttempts) else {
            fail("The video stream expired and could not be refreshed. Try again.")
            return
        }
        recoveryAttempts += 1
        let oldVariant = selectedVariantID.flatMap { id in
            oldInfo.variants.first { $0.url == id }
        }
        let token = loadToken
        let shouldPlay = playbackIntent
        recoveryShouldPlay = shouldPlay
        recoverySeekTarget = nil
        recoveryItemDeadline = nil
        recoveryPhase = .resolving
        stallDetector.reset()
        playbackIntent = shouldPlay
        isBuffering = true
        player.pause()
        isPlaying = false
        updateNowPlaying()

        resolveTask?.cancel()
        resolveTask = Task { [weak self] in
            guard let self else { return }
            var lastError: Error?
            for attempt in 0..<StreamRecoveryPolicy.maxResolutionAttempts {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(StreamRecoveryPolicy.resolutionRetryDelay))
                    guard !Task.isCancelled, self.loadToken == token,
                          self.recoveryPhase == .resolving else { return }
                }
                do {
                    let auth = await AccountManager.shared.playbackAuth()
                    let ytDlp = YtDlpLocator.locate(custom: self.settings.data.ytDlpPath)
                    let info = try await StreamResolver.shared.resolve(
                        videoID: videoID, auth: auth, ytDlpPath: ytDlp,
                        preferHDR: self.settings.data.preferHDR, forceRefresh: true
                    )
                    guard !Task.isCancelled, self.loadToken == token,
                          self.recoveryPhase == .resolving else { return }
                    self.installRecoveredStream(info, previousManualVariant: oldVariant, token: token)
                    return
                } catch {
                    lastError = error
                    guard !Task.isCancelled, self.loadToken == token,
                          self.recoveryPhase == .resolving else { return }
                }
            }
            guard !Task.isCancelled, self.loadToken == token,
                  self.recoveryPhase == .resolving else { return }
            let detail = lastError?.localizedDescription
            let message = detail.map { "The video stream expired and could not be refreshed. \($0)" }
                ?? "The video stream expired and could not be refreshed. Check your connection and try again."
            self.fail(message)
        }
    }

    private func installRecoveredStream(_ info: StreamInfo,
                                        previousManualVariant: VideoVariant?,
                                        token: Int) {
        guard loadToken == token, recoveryPhase == .resolving,
              videoID == info.videoID else {
            if loadToken == token, recoveryPhase == .resolving {
                fail("The refreshed video stream did not match this video. Try again.")
            }
            return
        }
        let resume = max(0, recoverySeekTarget ?? pendingSeek ?? currentTime)
        let shouldPlay = recoveryShouldPlay
        let usesDefaultQuality = isUsingDefaultQuality
        let manual = usesDefaultQuality
            ? nil
            : StreamResolver.matchingVariant(for: previousManualVariant, in: info.variants)
        let prepared = prepareItem(for: info, manual: manual,
                                   respectDefaultQuality: usesDefaultQuality && manual == nil)
            ?? prepareItem(for: info, manual: nil, respectDefaultQuality: false)
        guard let prepared else {
            fail("The refreshed video stream could not be played. Try again.")
            return
        }
        streamInfo = info
        captionTracks = info.captions
        isUsingDefaultQuality = usesDefaultQuality && manual == nil
            && prepared.selectedVariantID != nil
        pendingSeek = resume
        pendingAutoplayAfterSeek = shouldPlay
        playbackIntent = shouldPlay
        currentTime = resume
        loadedTime = 0
        errorMessage = nil
        recoveryPhase = .awaitingItem
        recoverySeekTarget = nil
        recoveryShouldPlay = shouldPlay
        recoveryItemDeadline = Date().addingTimeInterval(StreamRecoveryPolicy.itemReadyTimeout)
        if !shouldPlay { isPlaying = false }
        isBuffering = shouldPlay
        replaceItem(with: prepared, token: token)
        phase = .ready
        updateNowPlaying()
        startStallWatch(token: token)
    }

    private func finishRecoveryAfterItemReady(playing: Bool) {
        guard recoveryPhase == .awaitingItem else { return }
        recoveryPhase = .idle
        recoverySeekTarget = nil
        recoveryShouldPlay = false
        recoveryItemDeadline = nil
        if !playing { isPlaying = false }
        isBuffering = playing && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        stallDetector.reset()
    }

    // MARK: - History & Now Playing

    private func persistProgress(force: Bool) {
        guard settings.data.historyEnabled, let videoID else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastPersistAt) >= 10 else { return }
        guard duration > 1, currentTime >= 0.5 else { return }
        lastPersistAt = now
        let original = watchInfo
        let title = original.flatMap { $0.title.isEmpty ? nil : $0.title } ?? streamInfo?.title ?? ""
        let channel = original.flatMap { $0.channel.name.isEmpty ? nil : $0.channel.name } ?? streamInfo?.author ?? ""
        let channelID = original.flatMap { $0.channel.id.isEmpty ? nil : $0.channel.id } ?? streamInfo?.channelID
        let video = VideoItem(
            id: videoID,
            title: title,
            channelName: channel,
            channelID: channelID,
            channelAvatar: original?.channel.avatar,
            thumbnail: InnerTubeParser.defaultThumbnail(videoID),
            durationText: TimeFormat.duration(Int(duration)),
            durationSeconds: Int(duration),
            viewsText: original?.viewsText,
            isLive: isLive,
            isShort: mode == .short
        )
        library.recordHistory(video: video, progress: currentTime, duration: duration)
    }

    private func updateNowPlaying() {
        guard Self.activePlayer === self || Self.activePlayer == nil else { return }
        lastNowPlayingUpdate = Date()
        var inactive = videoID == nil
        if case .idle = phase { inactive = true }
        if case .failed = phase { inactive = true }
        guard !inactive else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let title = displayTitle
        guard !title.isEmpty else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: channelName,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: isLive,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Picture in Picture

    /// SwiftUI may recreate the player surface (and with it the layer and its
    /// `AVPictureInPictureController`) at any time, for example when changing
    /// layouts. Every controller shares one retained delegate so a PiP session
    /// that was started by a previous controller still reports its end, and
    /// the controller that actually owns the floating window stays tracked.
    private func makePiPDelegate() -> PiPDelegate {
        let delegate = PiPDelegate()
        delegate.onStart = { [weak self] controller in
            guard let self else { return }
            let id = ObjectIdentifier(controller)
            // A start that finishes after the player was torn down or another
            // video loaded (the user navigated away / switched videos while
            // PiP was still starting) must not leave a blank floating window
            // or resurrect state on the wrong video.
            if self.videoID == nil || self.phase == .idle || self.piPStopsRequested.contains(id) {
                self.isPiPStartPending = false
                self.pipStartRequestedAt = nil
                if controller.isPictureInPictureActive {
                    self.piPStopsRequested.insert(id)
                    controller.stopPictureInPicture()
                } else {
                    // Nothing to stop: don't leave a stale stop marker behind.
                    self.piPStopsRequested.remove(id)
                    self.releasePiPAnchorWindow()
                }
                return
            }
            self.piPStopsRequested.remove(id)
            self.isPiPStartPending = false
            self.pipStartRequestedAt = nil
            self.activePiPController = controller
            self.isPiPActive = true
        }
        delegate.onStop = { [weak self] controller in
            guard let self else { return }
            self.piPStopsRequested.remove(ObjectIdentifier(controller))
            let isActive = self.activePiPController === controller
            let isCurrent = self.pipController === controller
            // Ignore a late stop from a superseded controller while another
            // one is still running; otherwise clear the floating state.
            guard isActive || isCurrent || self.activePiPController == nil else { return }
            if isActive { self.activePiPController = nil }
            if self.activePiPController == nil {
                self.isPiPActive = false
                self.isPiPStartPending = false
                self.pipStartRequestedAt = nil
                self.pipStartedAutomatically = false
                // PiP was the only place this video was playing: once it ends
                // there is no UI to fall back to, so stop playback instead of
                // leaving audio running on an unrelated page.
                if AutoPiPDecision.shouldStopPlaybackWhenPiPStops(isDetached: self.isPlayerUIDetached,
                                                                  isPiPRunning: self.isPiPRunning) {
                    self.stop()
                } else {
                    self.releasePiPAnchorWindow()
                }
            }
        }
        delegate.onRestoreUserInterface = { [weak self] in
            guard let self else { return false }
            self.isPlayerUIDetached = false
            let restored = self.onRequestRestorePlayerUI?() ?? true
            if !restored {
                self.isPlayerUIDetached = true
            }
            return restored
        }
        return delegate
    }

    func attachPiPController(_ controller: AVPictureInPictureController) {
        guard pipController !== controller else { return }
        if let previous = pipController, previous.isPictureInPictureActive,
           piPStopsRequested.insert(ObjectIdentifier(previous)).inserted {
            // The surface that hosted the previous controller is going away;
            // dock its floating video. Its shared delegate still reports the stop.
            previous.stopPictureInPicture()
        }
        pipController = controller
        if pipDelegate == nil { pipDelegate = makePiPDelegate() }
        controller.delegate = pipDelegate
    }

    func cancelWatchHistoryReporting() {
        watchReporter.cancel()
    }

    func togglePictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let pipController else {
            onToast?("Picture in Picture is not available right now")
            return
        }
        refreshPiPState()
        if isPiPRunning {
            stopPiP()
        } else {
            guard phase == .ready, player.currentItem != nil, pipController.isPictureInPicturePossible else {
                onToast?("Picture in Picture is not available right now")
                return
            }
            isPiPStartPending = true
            pipStartRequestedAt = Date()
            pipStartedAutomatically = false
            pipController.startPictureInPicture()
        }
    }

    // MARK: - Automatic Picture in Picture

    /// Watches app activation and desktop Space changes so playback can float
    /// into PiP on its own when a Space switch or a focus loss would otherwise
    /// strand it, and dock back when the player window is on screen again.
    private func setupAutoPiP() {
        let center = NotificationCenter.default
        autoPiPObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleAppDidResignActive() }
        })
        autoPiPObservers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleAppDidBecomeActive() }
        })
        // Keep a direct reference to the player window: NSApp.mainWindow/keyWindow
        // are nil while the app is inactive, which hides the real Space state.
        autoPiPObservers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            let isNormalLevel = MainActor.assumeIsolated {
                !(window is NSPanel) && window.level == .normal
            }
            guard isNormalLevel else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let host = self.hostWindow, window !== host { return }
                self.trackedWindow = window
                if self.isPiPRunning { self.scheduleDockCheck(after: .milliseconds(150)) }
            }
        })
        // Space switches are reported here. This is the only reliable signal
        // when SwifTube was not the active app at the moment of the switch:
        // the app never activates or resigns, yet its window leaves or returns
        // to the active Space.
        workspacePiPObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleActiveSpaceDidChange() }
        }
    }

    /// The window that hosts the player. When the app is inactive, AppKit's
    /// `mainWindow`/`keyWindow` are nil, so prefer the window we saw become key.
    private var playerWindow: NSWindow? {
        if let hostWindow { return hostWindow }
        if let trackedWindow { return trackedWindow }
        return NSApp.windows.first { !($0 is NSPanel) && $0.level == .normal && $0.canBecomeMain }
    }

    /// True from the moment PiP is requested until it stops, derived from the
    /// controller's live state so a lost callback can never wedge it on.
    private var isPiPRunning: Bool {
        if isPiPStartPending { return true }
        if activePiPController?.isPictureInPictureActive == true { return true }
        return pipController?.isPictureInPictureActive ?? false
    }

    /// Reconciles the published PiP flag with what the controllers actually
    /// report, recovering if a stop callback was missed (for example when the
    /// surface and its controller were replaced around the same moment).
    private func refreshPiPState() {
        let active = [activePiPController, pipController].compactMap { $0 }.first { $0.isPictureInPictureActive }
        if let active {
            if !isPiPActive { isPiPActive = true }
            if activePiPController !== active { activePiPController = active }
            isPiPStartPending = false
            pipStartRequestedAt = nil
            return
        }
        if isPiPStartPending, let requestedAt = pipStartRequestedAt, Date().timeIntervalSince(requestedAt) < 5 {
            return
        }
        if isPiPActive || isPiPStartPending {
            isPiPActive = false
            isPiPStartPending = false
            pipStartRequestedAt = nil
            pipStartedAutomatically = false
            activePiPController = nil
            // A PiP session ended without a stop callback while the video
            // only existed in the floating window: finish what onStop would
            // have done instead of leaving audio playing with no UI.
            if isPlayerUIDetached {
                stop()
            } else {
                // A missed stop (for example after switching videos) must not
                // leave the anchor window and old layer behind.
                releasePiPAnchorWindow()
            }
        }
    }

    private func isPlaybackEligibleForPiP() -> Bool {
        AVPictureInPictureController.isPictureInPictureSupported() && pipController != nil
            && phase == .ready && videoID != nil && (isPlaying || isBuffering)
    }

    /// The app lost focus — a Space switch, Cmd-Tab, or a minimize. The first
    /// look happens after the Space-switch animation settles; if that was too
    /// early (the Space flag can lag the notification), keep re-checking for a
    /// few seconds so a lagging `isOnActiveSpace` still triggers the
    /// space-switch case.
    private func handleAppDidResignActive() {
        guard Self.activePlayer === self else { return }
        autoPiPTask?.cancel()
        autoPiPTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            for attempt in 0..<16 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                }
                if self.evaluateAutoPiPOnFocusLoss() { return }
                // Nothing to wait for once focus returns, PiP runs, or playback ends.
                if NSApp.isActive || self.videoID == nil || self.isPiPRunning { return }
            }
        }
    }

    /// The app regained focus. If the user came back to the main window, dock a
    /// floating PiP video back inline.
    private func handleAppDidBecomeActive() {
        autoPiPTask?.cancel()
        scheduleDockCheck(after: .milliseconds(250))
    }

    /// Reacts to a desktop Space change by re-checking the window's Space
    /// state for a few seconds: flags and occlusion can lag the animation.
    private func handleActiveSpaceDidChange() {
        spacePiPTask?.cancel()
        spacePiPTask = Task { [weak self] in
            for attempt in 0..<10 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 350 : 300))
                guard !Task.isCancelled, let self else { return }
                if self.reconcileAfterSpaceChange() { return }
            }
        }
    }

    /// One post-Space-change check. Returns true when nothing more needs waiting for.
    private func reconcileAfterSpaceChange() -> Bool {
        guard let window = playerWindow else { return true }
        refreshPiPState()
        // With no inline player on screen there is nothing to dock into; the
        // floating window simply follows the user across Spaces.
        if isPlayerUIDetached { return true }
        let visibleOnActiveSpace = window.isOnActiveSpace && window.occlusionState.contains(.visible) && !window.isMiniaturized
        if isPiPRunning {
            // Floating: dock back as soon as the player window's desktop is
            // active and visible again — SwifTube does not need to be focused.
            guard AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: settings.data.autoPiP, isPiPActive: true,
                                                               autoStarted: pipStartedAutomatically,
                                                               windowVisibleOnActiveSpace: visibleOnActiveSpace) else { return false }
            dockPiPTask?.cancel()
            stopPiP()
            return true
        }
        let eligible = isPlaybackEligibleForPiP()
        guard eligible else { return true }
        guard Self.activePlayer === self,
              AutoPiPDecision.shouldEnterPiP(mode: settings.data.autoPiP, appIsActive: NSApp.isActive,
                                             windowOnActiveSpace: window.isOnActiveSpace,
                                             playbackEligible: eligible, isPiPActive: false),
              let pipController else { return false }
        autoPiPTask?.cancel()
        requestAutoPiP(pipController)
        return true
    }

    /// Re-checks whether a floating PiP video should dock back. Retries briefly
    /// so a lagging Space/key-window flag still settles correctly.
    private func scheduleDockCheck(after delay: Duration) {
        dockPiPTask?.cancel()
        dockPiPTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            for attempt in 0..<8 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                if self.dockPictureInPictureIfPossible() { return }
                if !self.isPiPRunning { return }
            }
        }
    }

    private func dockPictureInPictureIfPossible() -> Bool {
        guard settings.data.autoPiP.isEnabled, !isPlayerUIDetached, let window = playerWindow else { return false }
        refreshPiPState()
        guard isPiPRunning else { return false }
        let onActiveSpace = window.isOnActiveSpace
        let visibleOnActiveSpace = onActiveSpace && window.occlusionState.contains(.visible) && !window.isMiniaturized
        let keyAndActive = NSApp.isActive && window.isKeyWindow && onActiveSpace
        let focusReturn = AutoPiPDecision.shouldDockPiPBack(mode: settings.data.autoPiP, appIsActive: NSApp.isActive,
                                                            mainWindowFocused: keyAndActive, isPiPActive: isPiPRunning,
                                                            autoStarted: pipStartedAutomatically)
        let desktopReturn = AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: settings.data.autoPiP, isPiPActive: isPiPRunning,
                                                                         autoStarted: pipStartedAutomatically,
                                                                         windowVisibleOnActiveSpace: visibleOnActiveSpace)
        guard focusReturn || desktopReturn else { return false }
        stopPiP()
        return true
    }

    private func evaluateAutoPiPOnFocusLoss() -> Bool {
        guard Self.activePlayer === self else { return true }
        refreshPiPState()
        let pipRunning = isPiPRunning
        if pipRunning { return true }
        let playbackEligible = isPlaybackEligibleForPiP()
        // A window left behind on another Space reports false here; the grace
        // delay above covers the Space-switch animation.
        let window = playerWindow
        let windowOnActiveSpace = window?.isOnActiveSpace ?? true
        guard AutoPiPDecision.shouldEnterPiP(mode: settings.data.autoPiP, appIsActive: NSApp.isActive,
                                             windowOnActiveSpace: windowOnActiveSpace,
                                             playbackEligible: playbackEligible, isPiPActive: pipRunning),
              let pipController else { return false }
        requestAutoPiP(pipController)
        return true
    }

    private func requestAutoPiP(_ controller: AVPictureInPictureController) {
        guard !isPiPRunning else { return }
        isPiPStartPending = true
        pipStartRequestedAt = Date()
        pipStartedAutomatically = true
        controller.startPictureInPicture()
    }

    /// Stops whichever controller actually owns the floating window (which may
    /// be a superseded one after the player surface was rebuilt).
    private func stopPiP() {
        var seen = Set<ObjectIdentifier>()
        let running = [activePiPController, pipController].compactMap { $0 }.filter {
            $0.isPictureInPictureActive && seen.insert(ObjectIdentifier($0)).inserted
        }
        let wasPending = isPiPStartPending
        isPiPStartPending = false
        pipStartRequestedAt = nil
        if !running.isEmpty {
            for controller in running where piPStopsRequested.insert(ObjectIdentifier(controller)).inserted {
                controller.stopPictureInPicture()
            }
        } else {
            if wasPending, let current = pipController, piPStopsRequested.insert(ObjectIdentifier(current)).inserted {
                current.stopPictureInPicture()
            }
            activePiPController = nil
            isPiPActive = false
        }
    }

    /// While detached, the PiP window is the only place the video plays. The
    /// layer's SwiftUI view is gone with the player page, though, and AVKit
    /// quietly ignores `stopPictureInPicture()` for a layer that no longer
    /// belongs to a window. Park the layer in a tiny off-screen window so
    /// docking and closing still work normally.
    private func anchorDetachedPlayerLayer() {
        guard pipAnchorWindow == nil, let layer = (activePiPController ?? pipController)?.playerLayer else { return }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        host.wantsLayer = true
        layer.removeFromSuperlayer()
        layer.frame = host.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        host.layer?.addSublayer(layer)
        anchoredLayer = layer
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = host
        window.orderFrontRegardless()
        pipAnchorWindow = window
    }

    private func releasePiPAnchorWindow() {
        guard let window = pipAnchorWindow else { return }
        pipAnchorWindow = nil
        if let layer = anchoredLayer {
            anchoredLayer = nil
            // Let go of the old surface's layer: detach it from the player and
            // the superseded controller so nothing keeps it alive.
            if let current = pipController, current.playerLayer === layer { pipController = nil }
            if let active = activePiPController, active.playerLayer === layer { activePiPController = nil }
            layer.player = nil
            layer.removeFromSuperlayer()
            onPiPAnchorLayerReleased?(layer)
        }
        window.orderOut(nil)
        window.close()
    }

    // MARK: - Lifecycle

    /// Stops playback and releases every global observer owned by this player
    /// when a secondary window closes. The primary player lives for the app.
    func tearDown() {
        autoPiPTask?.cancel()
        autoPiPTask = nil
        spacePiPTask?.cancel()
        spacePiPTask = nil
        dockPiPTask?.cancel()
        dockPiPTask = nil
        stallWatchTask?.cancel()
        stallWatchTask = nil
        stop()
        releasePiPAnchorWindow()
        displaySleepPrevention.setPreventing(false)
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let hdrEligibilityObserver {
            NotificationCenter.default.removeObserver(hdrEligibilityObserver)
            self.hdrEligibilityObserver = nil
        }
        if let workspaceWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceWakeObserver)
            self.workspaceWakeObserver = nil
        }
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
        remoteCommandTargets.removeAll()
        for observer in autoPiPObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        autoPiPObservers.removeAll()
        if let workspacePiPObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspacePiPObserver)
            self.workspacePiPObserver = nil
        }
        hostWindow = nil
        trackedWindow = nil
        if Self.activePlayer === self { Self.activePlayer = nil }
    }

    /// Stops playback when leaving the player page. If `keepPictureInPicture`
    /// is true, playback continues in the floating PiP window.
    func stop(keepPictureInPicture: Bool = false) {
        refreshPiPState()
        if keepPictureInPicture, isPiPRunning {
            // Playback continues in the floating PiP window while the user is
            // on another page. Nothing on screen can dock the video back into.
            isPlayerUIDetached = true
            anchorDetachedPlayerLayer()
            return
        }
        persistProgress(force: true)
        if let id = videoID {
            if settings.data.historyEnabled {
                watchReporter.stop(videoID: id, position: currentTime)
            } else {
                watchReporter.cancel()
            }
        }
        loadToken += 1
        infoTask?.cancel()
        recommendationsTask?.cancel()
        resolveTask?.cancel()
        servicesTask?.cancel()
        captionTask?.cancel()
        skipToastTask?.cancel()
        stallWatchTask?.cancel()
        stallWatchTask = nil
        autoPiPTask?.cancel()
        spacePiPTask?.cancel()
        dockPiPTask?.cancel()
        stopPiP()
        // If a PiP stop is still animating, keep the anchor window until
        // didStop arrives (it is released there).
        if !isPiPRunning { releasePiPAnchorWindow() }
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemStatusObservation = nil
        playlistLoader = nil
        resetScrubPreview()
        pendingAutoplayAfterSeek = false
        pendingSeek = nil
        isApplyingPendingSeek = false
        readySeekGeneration &+= 1
        playbackIntent = false
        stallDetector.reset()
        recoveryPhase = .idle
        recoveryAttempts = 0
        recoveryShouldPlay = false
        recoverySeekTarget = nil
        recoveryItemDeadline = nil
        wakeStallWindowEnd = .distantPast
        activeItemWasReady = false
        videoID = nil
        playlistID = nil
        watchInfo = nil
        streamInfo = nil
        phase = .idle
        errorMessage = nil
        isPlaying = false
        isBuffering = false
        currentTime = 0
        duration = 0
        loadedTime = 0
        sponsorSegments = []
        activeSkipToast = nil
        rydVotes = nil
        deArrowTitle = nil
        deArrowThumbnailTime = nil
        captionTracks = []
        selectedCaptionID = nil
        captionCues = []
        currentCaption = ""
        captionCursor = 0
        captionsEnabled = false
        captionLoading = false
        selectedVariantID = nil
        isHDRPlaybackActive = false
        isUsingDefaultQuality = false
        let pipStillStopping = isPiPRunning
        isPiPActive = false
        skipHandledIDs.removeAll()
        skipIgnoredIDs.removeAll()
        askShownIDs.removeAll()
        if !pipStillStopping {
            activePiPController = nil
            piPStopsRequested.removeAll()
        }
        pipStartRequestedAt = nil
        isPlayerUIDetached = false
        pipStartedAutomatically = false
        if Self.activePlayer === self {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

}

private enum StreamRecoveryPhase {
    case idle
    case resolving
    case awaitingItem
}

/// Decides when a `.paused` AVPlayer status came from outside the controller
/// (for example the Picture in Picture window's play/pause button) rather than
/// one of our intentional transient pauses during item replacement/recovery.
enum PlaybackIntentPolicy {
    static func shouldClearExternalPause(recoveryIdle: Bool,
                                         pendingAutoplayAfterSeek: Bool,
                                         isApplyingPendingSeek: Bool,
                                         hasPendingSeek: Bool,
                                         itemReady: Bool) -> Bool {
        recoveryIdle && !pendingAutoplayAfterSeek && !isApplyingPendingSeek
            && !hasPendingSeek && itemReady
    }
}

/// Holds a single `ProcessInfo` activity while playback is active so macOS
/// does not put the display to sleep during a video (including in PiP).
@MainActor
final class DisplaySleepPrevention {
    typealias BeginActivity = (String) -> NSObjectProtocol
    typealias EndActivity = (NSObjectProtocol) -> Void

    static let reason = "SwifTube video playback"
    static let options: ProcessInfo.ActivityOptions = [.userInitiated, .idleDisplaySleepDisabled]

    private let beginActivity: BeginActivity
    private let endActivity: EndActivity
    private var activity: NSObjectProtocol?

    var isPreventingSleep: Bool { activity != nil }

    init(
        beginActivity: @escaping BeginActivity = { reason in
            ProcessInfo.processInfo.beginActivity(options: DisplaySleepPrevention.options, reason: reason)
        },
        endActivity: @escaping EndActivity = { activity in
            ProcessInfo.processInfo.endActivity(activity)
        }
    ) {
        self.beginActivity = beginActivity
        self.endActivity = endActivity
    }

    func setPreventing(_ shouldPrevent: Bool) {
        if shouldPrevent {
            guard activity == nil else { return }
            activity = beginActivity(Self.reason)
        } else if let activity {
            endActivity(activity)
            self.activity = nil
        }
    }
}

/// Tunable policy for detecting and recovering an expired/stalled stream.
enum StreamRecoveryPolicy {
    /// Continuous lack of playback progress before refreshing during normal use.
    static let stallTimeout: TimeInterval = 8
    /// Shorter timeout right after system wake, when cached HLS URLs are most
    /// likely to have expired while the Mac slept.
    static let wakeStallTimeout: TimeInterval = 3
    /// How long after waking the shorter stall timeout applies.
    static let wakeWindow: TimeInterval = 20
    /// Maximum refresh cycles before surfacing the failure screen. A cycle
    /// includes resolving and rebuilding the player item.
    static let maxRefreshCycles = 2
    /// Resolution attempts per refresh cycle (for a network that is still
    /// coming back after wake).
    static let maxResolutionAttempts = 2
    static let resolutionRetryDelay: TimeInterval = 2
    /// How long a freshly resolved item may remain neither ready nor failed
    /// before the recovery is surfaced as a timeout instead of spinning forever.
    static let itemReadyTimeout: TimeInterval = 20
    /// Playback must make continuous progress this long before another stale
    /// cycle is allowed later, preventing refresh loops on broken streams.
    static let healthyPlaybackDuration: TimeInterval = 12

    static func canStartRefreshCycle(completedCycles: Int) -> Bool {
        completedCycles < maxRefreshCycles
    }

    static func timeout(now: Date, wakeWindowEndsAt: Date) -> TimeInterval {
        now < wakeWindowEndsAt ? wakeStallTimeout : stallTimeout
    }
}

enum StreamStallStatus: Equatable {
    case idle
    case progressing(healthyDuration: TimeInterval)
    case stalled(elapsed: TimeInterval)
    case timedOut
}

/// Independent stall detector fed by the player watchdog. Playback time must
/// advance by more than `progressEpsilon` to count as progress; otherwise the
/// item is considered stalled once `timeout` elapses.
struct StreamStallDetector {
    static let progressEpsilon: Double = 0.05

    private var lastPlaybackTime: Double?
    private var stalledSince: Date?
    private var healthySince: Date?

    init() {}

    mutating func reset() {
        lastPlaybackTime = nil
        stalledSince = nil
        healthySince = nil
    }

    mutating func update(playbackTime: Double, wantsPlayback: Bool, now: Date,
                         timeout: TimeInterval) -> StreamStallStatus {
        guard wantsPlayback else {
            reset()
            return .idle
        }
        guard let last = lastPlaybackTime else {
            lastPlaybackTime = playbackTime
            stalledSince = now
            healthySince = nil
            return .stalled(elapsed: 0)
        }
        lastPlaybackTime = playbackTime
        if playbackTime > last + Self.progressEpsilon {
            stalledSince = nil
            if healthySince == nil { healthySince = now }
            let duration = max(0, now.timeIntervalSince(healthySince ?? now))
            return .progressing(healthyDuration: duration)
        }
        healthySince = nil
        if stalledSince == nil { stalledSince = now }
        let elapsed = max(0, now.timeIntervalSince(stalledSince ?? now))
        return elapsed >= timeout ? .timedOut : .stalled(elapsed: elapsed)
    }
}

/// Pure decision logic behind automatic Picture in Picture, kept separate from
/// the AppKit notification plumbing so it can be unit-tested.
enum AutoPiPDecision {
    /// `appIsActive == false` means the app just lost focus. `windowOnActiveSpace`
    /// distinguishes a Space switch (the window was left behind) from a focus
    /// loss on the current Space.
    static func shouldEnterPiP(mode: AutoPiPMode, appIsActive: Bool, windowOnActiveSpace: Bool,
                               playbackEligible: Bool, isPiPActive: Bool) -> Bool {
        guard mode.isEnabled, !appIsActive, !isPiPActive, playbackEligible else { return false }
        return windowOnActiveSpace ? mode.handlesFocusLoss : mode.handlesSpaceSwitch
    }

    /// Docks a floating PiP video back inline when the user returns to the app
    /// and its main window is key again on its own Space. Only PiP sessions
    /// that auto-PiP started itself are docked; a manual PiP stays put.
    static func shouldDockPiPBack(mode: AutoPiPMode, appIsActive: Bool, mainWindowFocused: Bool,
                                  isPiPActive: Bool, autoStarted: Bool) -> Bool {
        guard mode.isEnabled, appIsActive, isPiPActive, mainWindowFocused, autoStarted else { return false }
        return true
    }

    /// Docks a floating PiP video back inline when the player window is visible
    /// on the active desktop again — the user came back to its Space. Unlike
    /// `shouldDockPiPBack`, this does not require SwifTube to be the active app:
    /// when SwifTube was not selected while switching Spaces, returning to its
    /// desktop never activates it, so the window's own state is the signal.
    static func shouldDockPiPOnDesktopReturn(mode: AutoPiPMode, isPiPActive: Bool,
                                             autoStarted: Bool,
                                             windowVisibleOnActiveSpace: Bool) -> Bool {
        guard mode.isEnabled, isPiPActive, autoStarted, windowVisibleOnActiveSpace else { return false }
        return true
    }

    /// When the user navigated away from the player page, the floating window
    /// is the only place the video plays. If PiP then ends for any reason
    /// (closed by the user, replaced surface, failed restore), playback must
    /// stop rather than continue invisibly on an unrelated page.
    static func shouldStopPlaybackWhenPiPStops(isDetached: Bool, isPiPRunning: Bool) -> Bool {
        isDetached && !isPiPRunning
    }
}

@MainActor
private final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    var onStart: ((AVPictureInPictureController) -> Void)?
    var onStop: ((AVPictureInPictureController) -> Void)?
    var onRestoreUserInterface: (() -> Bool)?

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        nonisolated(unsafe) let controller = pictureInPictureController
        MainActor.assumeIsolated {
            self.onStart?(controller)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        nonisolated(unsafe) let controller = pictureInPictureController
        MainActor.assumeIsolated {
            self.onStop?(controller)
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        nonisolated(unsafe) let controller = pictureInPictureController
        MainActor.assumeIsolated {
            self.onStop?(controller)
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        let restored = MainActor.assumeIsolated {
            self.onRestoreUserInterface?() ?? false
        }
        completionHandler(restored)
    }
}
