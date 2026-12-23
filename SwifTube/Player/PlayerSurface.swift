import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - AVPlayerLayer host

final class PlayerSurfaceNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var isActiveLayer = true
    var onPiPControllerReady: ((AVPictureInPictureController) -> Void)?
    private var pipController: AVPictureInPictureController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let root = CALayer()
        // Keep the backing root transparent so only the player layer paints
        // black/video; stacking black layers under the video creates a dark
        // antialias fringe along rounded SwiftUI clip corners.
        layer = root
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        root.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isActiveLayer, playerLayer.player != nil { registerPiPController() }
    }

    /// Creates the layer's PiP controller once and hands it to the player. Calling
    /// this again re-registers this layer as the active PiP source (for example
    /// after the fullscreen overlay closes).
    func registerPiPController() {
        guard isActiveLayer, playerLayer.player != nil, window != nil,
              AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if pipController == nil {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        }
        if let pipController { onPiPControllerReady?(pipController) }
    }
}

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    var isActiveLayer = true
    let onPiPControllerReady: (AVPictureInPictureController) -> Void

    func makeNSView(context: Context) -> PlayerSurfaceNSView {
        let view = PlayerSurfaceNSView()
        view.isActiveLayer = isActiveLayer
        view.playerLayer.player = isActiveLayer ? player : nil
        view.onPiPControllerReady = onPiPControllerReady
        return view
    }

    func updateNSView(_ nsView: PlayerSurfaceNSView, context: Context) {
        nsView.isActiveLayer = isActiveLayer
        let activePlayer: AVPlayer? = isActiveLayer ? player : nil
        if nsView.playerLayer.player !== activePlayer {
            nsView.playerLayer.player = activePlayer
        }
        nsView.onPiPControllerReady = onPiPControllerReady
        if isActiveLayer { nsView.registerPiPController() }
    }
}

// MARK: - Scrub bar

private struct ScrubTooltipWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct PlayerScrubBar: View {
    let duration: Double
    let currentTime: Double
    let loadedTime: Double
    let chapters: [Chapter]
    let segments: [SponsorSegment]
    let onSeek: (Double) -> Void

    @State private var dragFraction: Double?
    @State private var hoverFraction: Double?
    @State private var tooltipWidth: CGFloat = 0
    @State private var hovering = false

    static func chapter(at time: Double, in chapters: [Chapter]) -> Chapter? {
        chapters
            .filter { $0.start <= time }
            .max { $0.start < $1.start }
    }

    private var hoveredChapter: Chapter? {
        guard let hoverFraction, duration > 0 else { return nil }
        return Self.chapter(at: hoverFraction * duration, in: chapters)
    }

    private var playedFraction: Double {
        if let dragFraction { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    private var bufferedFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, loadedTime / duration))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width)
            let barHeight: CGFloat = hovering || dragFraction != nil ? 6 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.24)).frame(height: barHeight)
                Capsule().fill(Color.white.opacity(0.38)).frame(width: width * bufferedFraction, height: barHeight)
                ForEach(chapters.dropFirst()) { chapter in
                    if duration > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.55))
                            .frame(width: 1.5, height: barHeight + 3)
                            .offset(x: min(width - 1, max(0, width * chapter.start / duration)))
                    }
                }
                ForEach(segments) { segment in
                    if duration > 0 {
                        let startX = width * min(1, max(0, segment.start / duration))
                        let endX = width * min(1, max(0, segment.end / duration))
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Color(hex: segment.colorHex))
                            .frame(width: max(2, endX - startX), height: barHeight)
                            .offset(x: startX)
                    }
                }
                Capsule().fill(Color.white).frame(width: width * playedFraction, height: barHeight)
                Circle()
                    .fill(Color.white)
                    .frame(width: dragFraction != nil ? 14 : 11, height: dragFraction != nil ? 14 : 11)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: min(width, width * playedFraction) - (dragFraction != nil ? 7 : 5.5))
                    .opacity(hovering || dragFraction != nil || duration > 0 ? 1 : 0)
            }
            .frame(width: width, height: 20)
            .overlay(alignment: .topLeading) {
                if let chapter = hoveredChapter, let hoverFraction, width > 0 {
                    let trimmed = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = trimmed.isEmpty ? chapter.startText : trimmed
                    let measured = tooltipWidth > 0 ? tooltipWidth : 120
                    let clampedWidth = min(measured, max(60, width - 8))
                    let half = clampedWidth / 2
                    let minX = min(width / 2, half + 4)
                    let maxX = max(minX, width - half - 4)
                    let x = min(max(width * hoverFraction, minX), maxX)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.82))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .frame(maxWidth: 260)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: ScrubTooltipWidthKey.self, value: proxy.size.width)
                            }
                        )
                        .onPreferenceChange(ScrubTooltipWidthKey.self) { tooltipWidth = $0 }
                        .position(x: x, y: -8)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if !inside { hoverFraction = nil }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverFraction = width > 0 ? min(1, max(0, location.x / width)) : nil
                case .ended:
                    hoverFraction = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, width > 0 else { return }
                        dragFraction = min(1, max(0, value.location.x / width))
                    }
                    .onEnded { value in
                        guard duration > 0, width > 0 else { return }
                        let fraction = min(1, max(0, value.location.x / width))
                        dragFraction = nil
                        onSeek(fraction * duration)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(height: 20)
        .opacity(duration > 0 ? 1 : 0.45)
    }
}

// MARK: - Control bar

struct PlayerIconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 15
    var active = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.94))
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering ? Color.white.opacity(0.16) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct PlayerControlsBar: View {
    let player: PlayerController
    var showTheaterButton = true
    var isTheater = false
    var onToggleTheater: (() -> Void)?
    var showFullscreenButton = true
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)?
    var onMiniPlayer: (() -> Void)?

    private let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        VStack(spacing: 7) {
            PlayerScrubBarHost(player: player)

            ViewThatFits(in: .horizontal) {
                controlsRow(
                    showVolumeSlider: true, showQuality: true, showSpeed: true,
                    showPiP: true, showMiniPlayer: true, showTheater: true,
                    showFullscreen: true, showCaptions: true
                )
                controlsRow(
                    showVolumeSlider: false, showQuality: true, showSpeed: true,
                    showPiP: false, showMiniPlayer: false, showTheater: true,
                    showFullscreen: true, showCaptions: true
                )
                controlsRow(
                    showVolumeSlider: false, showQuality: false, showSpeed: false,
                    showPiP: false, showMiniPlayer: false, showTheater: false,
                    showFullscreen: true, showCaptions: true
                )
            }
        }
    }

    private func controlsRow(
        showVolumeSlider: Bool,
        showQuality: Bool,
        showSpeed: Bool,
        showPiP: Bool,
        showMiniPlayer: Bool,
        showTheater: Bool,
        showFullscreen: Bool,
        showCaptions: Bool
    ) -> some View {
        HStack(spacing: 4) {
            PlayerIconButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", help: "Play/Pause (Space)", size: 17) {
                player.togglePlayPause()
            }
            PlayerIconButton(symbol: "gobackward.10", help: "Back 10 seconds (J)") {
                player.skip(by: -10)
            }
            PlayerIconButton(symbol: "goforward.10", help: "Forward 10 seconds (L)") {
                player.skip(by: 10)
            }

            PlayerIconButton(symbol: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", help: "Mute (M)") {
                player.toggleMute()
            }
            if showVolumeSlider {
                Slider(
                    value: Binding(get: { player.volume }, set: { player.setVolume($0) }),
                    in: 0...1,
                    onEditingChanged: { editing in if !editing { player.setVolume(player.volume, persist: true) } }
                )
                .controlSize(.mini)
                .frame(width: 72)
                .tint(.white)
            }

            PlayerTimeLabel(player: player)
                .padding(.leading, 8)

            Spacer(minLength: 8)

            if showCaptions, !player.captionTracks.isEmpty {
                Menu {
                    captionMenuContent
                } label: {
                    menuLabel(player.captionsEnabled ? "CC" : "CC", symbol: player.captionsEnabled ? "captions.bubble.fill" : "captions.bubble", dimmed: !player.captionsEnabled)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Captions")
            }

            if showQuality, !player.variants.isEmpty {
                Menu {
                    Button {
                        player.setQuality(nil)
                    } label: {
                        menuChoice("Auto", selected: player.selectedVariantID == nil)
                    }
                    Divider()
                    ForEach(player.variants) { variant in
                        Button {
                            player.setQuality(variant)
                        } label: {
                            menuChoice("\(variant.label)  ·  \(bitrateLabel(variant.bandwidth))", selected: player.selectedVariantID == variant.url)
                        }
                    }
                } label: {
                    menuLabel(player.selectedVariant?.label ?? "Auto", symbol: "slider.horizontal.3", dimmed: false)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Quality")
            }

            if showSpeed {
                Menu {
                    ForEach(speeds, id: \.self) { value in
                        Button {
                            player.setSpeed(value)
                        } label: {
                            menuChoice(speedLabel(value), selected: abs(player.speed - value) < 0.001)
                        }
                    }
                } label: {
                    menuLabel(speedLabel(player.speed), symbol: nil, dimmed: false)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Playback speed")
            }

            if showPiP {
                PlayerIconButton(symbol: player.isPiPActive ? "pip.exit" : "pip.enter", help: "Picture in Picture (P)", active: player.isPiPActive) {
                    player.togglePictureInPicture()
                }
            }

            if showMiniPlayer, let onMiniPlayer {
                PlayerIconButton(symbol: "rectangle.bottomthird.inset.filled", help: "Miniplayer (I)") {
                    onMiniPlayer()
                }
            }

            if showTheaterButton, showTheater, !isFullscreen {
                PlayerIconButton(symbol: "rectangle.inset.filled", help: "Theater Mode (T)", active: isTheater) {
                    onToggleTheater?()
                }
            }
            if showFullscreenButton, showFullscreen {
                PlayerIconButton(
                    symbol: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: isFullscreen ? "Exit Fullscreen (Esc)" : "Fullscreen (F)"
                ) {
                    onToggleFullscreen?()
                }
            }

            PlayerMoreMenu(player: player)
        }
    }

    private func menuLabel(_ text: String, symbol: String?, dimmed: Bool) -> some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold))
            }
            Text(text).font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(dimmed ? Color.white.opacity(0.6) : Color.white.opacity(0.95))
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Color.white.opacity(0.001), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func menuChoice(_ text: String, selected: Bool) -> some View {
        if selected {
            Label(text, systemImage: "checkmark")
        } else {
            Text(text)
        }
    }

    @ViewBuilder
    private var captionMenuContent: some View {
        Button {
            player.disableCaptions()
        } label: {
            menuChoice("Off", selected: !player.captionsEnabled)
        }
        Divider()
        ForEach(player.captionTracks) { track in
            Button {
                player.selectCaptionTrack(track)
            } label: {
                menuChoice("\(track.name.isEmpty ? track.lang : track.name)\(track.auto ? " (auto)" : "")", selected: player.captionsEnabled && player.selectedCaptionID == track.id)
            }
        }
    }

    private func speedLabel(_ value: Double) -> String {
        if value == value.rounded() { return "\(Int(value))×" }
        return String(format: "%.2g×", value).replacingOccurrences(of: ".×", with: "×")
    }

    private func bitrateLabel(_ bandwidth: Int) -> String {
        if bandwidth <= 0 { return "" }
        if bandwidth >= 1_000_000 { return String(format: "%.1f Mbps", Double(bandwidth) / 1_000_000) }
        return "\(bandwidth / 1000) kbps"
    }
}

private struct PlayerScrubBarHost: View {
    let player: PlayerController

    var body: some View {
        PlayerScrubBar(
            duration: player.duration,
            currentTime: player.currentTime,
            loadedTime: player.loadedTime,
            chapters: player.chapters,
            segments: player.markerSegments
        ) { target in
            player.seek(to: target)
        }
    }
}

private struct PlayerTimeLabel: View {
    let player: PlayerController

    var body: some View {
        HStack(spacing: 6) {
            if player.isLive {
                HStack(spacing: 4) {
                    Circle().fill(Color(hex: 0xFF1744)).frame(width: 6, height: 6)
                    Text("LIVE").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(.white)
            }
            Text(player.duration > 0 ? "\(TimeFormat.duration(player.currentTime)) / \(TimeFormat.duration(player.duration))" : TimeFormat.duration(player.currentTime))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
        }
    }
}

private struct PlayerMoreMenu: View {
    @Environment(AppState.self) private var app
    let player: PlayerController

    var body: some View {
        Menu {
            Button {
                player.toggleLoop()
            } label: {
                Label(player.isLooping ? "Loop On" : "Loop Off", systemImage: "repeat")
            }
            if let videoID = player.videoID {
                let video = currentVideo(videoID)
                Button {
                    app.copyLink(video, at: player.currentTime)
                } label: {
                    Label("Copy Link at Current Time", systemImage: "link")
                }
                Button {
                    app.presentSaveSheet(video)
                } label: {
                    Label("Save to Playlist…", systemImage: "text.badge.plus")
                }
                Menu {
                    DownloadMenuItems(video: video)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Button {
                    app.openInYouTube(video)
                } label: {
                    Label("Open on YouTube", systemImage: "safari")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
                .frame(width: 32, height: 32)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }

    private func currentVideo(_ videoID: String) -> VideoItem {
        VideoItem(
            id: videoID,
            title: player.originalTitle,
            channelName: player.channelName,
            channelID: player.watchInfo?.channel.id,
            thumbnail: InnerTubeParser.defaultThumbnail(videoID),
            durationText: player.duration > 0 ? TimeFormat.duration(player.duration) : nil,
            durationSeconds: player.duration > 0 ? Int(player.duration) : nil
        )
    }
}

private final class ChromeActivityClock {
    private var lastTouch = ProcessInfo.processInfo.systemUptime
    var menuTrackingDepth = 0

    var isMenuTracking: Bool { menuTrackingDepth > 0 }

    func touch() {
        lastTouch = ProcessInfo.processInfo.systemUptime
    }

    var idleTime: TimeInterval {
        max(0, ProcessInfo.processInfo.systemUptime - lastTouch)
    }
}

// MARK: - Full player chrome (video + overlays + controls)

struct PlayerChrome: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let player: PlayerController
    var showTheaterButton = true
    var isTheater = false
    var onToggleTheater: (() -> Void)?
    var showFullscreenButton = true
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)?
    var onMiniPlayer: (() -> Void)?
    var showsTitleOverlay = true

    @State private var hovering = false
    @State private var interactionIdle = false
    @State private var cursorHidden = false
    @State private var isMenuTracking = false
    @State private var hideChromeTask: Task<Void, Never>?
    @State private var activityClock = ChromeActivityClock()

    private var playbackActive: Bool {
        player.isPlaying && !player.isBuffering && player.phase == .ready
    }

    private var controlsVisible: Bool {
        !playbackActive || isMenuTracking || (hovering && !interactionIdle)
    }

    var body: some View {
        ZStack {
            PlayerLayerView(player: player.player, isActiveLayer: isFullscreen || !app.isFullscreenPlayer) { controller in
                player.attachPiPController(controller)
            }

            switch player.phase {
            case .idle, .loading:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text(player.watchInfo?.title.isEmpty == false ? "Preparing \(player.watchInfo?.title ?? "")" : "Finding the best stream…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                        .padding(.horizontal, 30)
                }
            case .failed(let message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("This video could not be played")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .frame(maxWidth: 460)
                        .textSelection(.enabled)
                    Button("Try Again") { player.retry() }
                        .buttonStyle(AccentButtonStyle(theme: theme))
                        .padding(.top, 2)
                }
                .padding(24)
            case .ready:
                if player.isCaptionOverlayVisible {
                    CaptionOverlay(text: player.currentCaption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 40)
                        .padding(.bottom, controlsVisible ? 92 : 30)
                        .animation(.easeOut(duration: 0.15), value: controlsVisible)
                        .allowsHitTesting(false)
                }
                if player.isBuffering || !player.isPlaying {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            Circle().fill(Color.black.opacity(0.55)).frame(width: 66, height: 66)
                            if player.isBuffering {
                                ProgressView().controlSize(.regular).tint(.white)
                            } else {
                                Image(systemName: "play.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(.white).offset(x: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(player.isBuffering ? "Buffering…" : "Play (Space)")
                    .transition(.opacity)
                }
            }

            // Top gradient/title and bottom gradient/controls.
            VStack(spacing: 0) {
                if showsTitleOverlay, controlsVisible, player.phase == .ready {
                    HStack(spacing: 10) {
                        Text(player.displayTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.5), radius: 4)
                        Spacer()
                    }
                    .padding(.horizontal, isFullscreen ? 24 : 16)
                    .padding(.top, isFullscreen ? 38 : 12)
                    .padding(.bottom, 26)
                    .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
                if controlsVisible {
                    VStack(spacing: 8) {
                        if let toast = player.activeSkipToast {
                            SponsorSkipBanner(toast: toast, player: player, theme: theme)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        PlayerControlsBar(
                            player: player,
                            showTheaterButton: showTheaterButton,
                            isTheater: isTheater,
                            onToggleTheater: onToggleTheater,
                            showFullscreenButton: showFullscreenButton,
                            isFullscreen: isFullscreen,
                            onToggleFullscreen: onToggleFullscreen,
                            onMiniPlayer: onMiniPlayer
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .padding(.top, 26)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
                    .contentShape(Rectangle())
                    // Clicks in the padding around the controls belong to the
                    // controls, not to the click-to-play gesture underneath.
                    .onTapGesture {}
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: controlsVisible)
            .animation(.easeOut(duration: 0.18), value: player.activeSkipToast?.id)
        }
        .background(
            PointerActivityMonitor(
                onActivity: pointerActivity,
                onExit: pointerExited
            )
        )
        .clipped()
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                pointerActivity()
            } else {
                pointerExited()
            }
        }
        // Click anywhere on the video to play or pause, like YouTube.
        .onTapGesture {
            if player.phase == .ready { player.togglePlayPause() }
        }
        .onChange(of: playbackActive) { _, active in
            if active {
                if hovering { pointerActivity() } else { stopHidingChrome() }
            } else {
                stopHidingChrome()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopHidingChrome()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if hovering { pointerActivity() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuTrackingBegan()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuTrackingEnded()
        }
        .onDisappear {
            stopHidingChrome()
        }
        // The player is a dark surface in both app themes; without this the
        // borderless Menu labels (CC, quality, speed) inherit the light-mode
        // control text color and render black on the video.
        .environment(\.colorScheme, .dark)
    }

    /// Shows the controls and cursor, then hides both again when the pointer
    /// rests over the playing video.
    private func pointerActivity() {
        activityClock.touch()
        if !hovering { hovering = true }
        if interactionIdle { interactionIdle = false }
        showCursor()
        ensureHideChromeTask()
    }

    private func pointerExited() {
        if hovering { hovering = false }
        stopHidingChrome()
    }

    private func stopHidingChrome() {
        hideChromeTask?.cancel()
        hideChromeTask = nil
        if interactionIdle { interactionIdle = false }
        showCursor()
    }

    /// Keep the pointer and controls alive while any AppKit menu (including
    /// nested download/quality menus) is tracking. Menu tracking runs its own
    /// event loop, so the normal hover/activity monitor stops receiving the
    /// pointer events that would otherwise keep the chrome awake.
    private func menuTrackingBegan() {
        activityClock.menuTrackingDepth += 1
        isMenuTracking = true
        activityClock.touch()
        stopHidingChrome()
    }

    private func menuTrackingEnded() {
        activityClock.menuTrackingDepth = max(0, activityClock.menuTrackingDepth - 1)
        guard activityClock.menuTrackingDepth == 0 else { return }
        isMenuTracking = false
        activityClock.touch()
        pointerActivity()
    }

    /// Starts a single polling task that hides the controls once the pointer
    /// has been idle long enough. Pointer events only touch the clock; they do
    /// not cancel or recreate the task.
    private func ensureHideChromeTask() {
        guard hideChromeTask == nil else { return }
        guard playbackActive, hovering else { return }
        hideChromeTask = Task { @MainActor in
            defer {
                if !Task.isCancelled { hideChromeTask = nil }
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                if activityClock.isMenuTracking {
                    activityClock.touch()
                    continue
                }
                guard playbackActive, hovering else { return }
                // Keep the controls up while the user is dragging or holding a click.
                if NSEvent.pressedMouseButtons != 0 {
                    activityClock.touch()
                    continue
                }
                if activityClock.idleTime >= 2.5 {
                    if !interactionIdle { interactionIdle = true }
                    hideCursor()
                    return
                }
            }
        }
    }

    private func hideCursor() {
        guard !cursorHidden else { return }
        cursorHidden = true
        NSCursor.hide()
    }

    private func showCursor() {
        guard cursorHidden else { return }
        cursorHidden = false
        NSCursor.unhide()
    }
}

/// Watches for mouse movement anywhere in the player window and reports when
/// the pointer moves inside or leaves the player bounds. A local event monitor
/// is needed because SwiftUI hover updates can stop arriving while the cursor
/// is hidden, which would otherwise leave the cursor invisible after a move.
struct PointerActivityMonitor: NSViewRepresentable {
    let onActivity: () -> Void
    let onExit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
        nsView.restore()
    }

    final class MonitorView: NSView {
        private var previousAcceptsMouseMovedEvents: Bool?
        private weak var observedWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restore()
            if let window {
                previousAcceptsMouseMovedEvents = window.acceptsMouseMovedEvents
                observedWindow = window
                window.acceptsMouseMovedEvents = true
            }
        }

        func restore() {
            if let window = observedWindow, let previous = previousAcceptsMouseMovedEvents {
                window.acceptsMouseMovedEvents = previous
            }
            observedWindow = nil
            previousAcceptsMouseMovedEvents = nil
        }

        deinit {
            restore()
        }
    }

    final class Coordinator {
        var parent: PointerActivityMonitor
        private weak var view: MonitorView?
        private var monitor: Any?
        private var wasInside = false

        init(parent: PointerActivityMonitor) {
            self.parent = parent
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            guard let view, let window = view.window, event.window === window else { return }
            let point = view.convert(event.locationInWindow, from: nil)
            let inside = view.bounds.contains(point)
            if inside {
                wasInside = true
                parent.onActivity()
            } else if wasInside {
                wasInside = false
                parent.onExit()
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

struct SponsorSkipBanner: View {
    let toast: SponsorSkipToast
    let player: PlayerController
    let theme: Theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.kind == .skipped ? "forward.end.fill" : "shield.lefthalf.filled")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: toast.segment.colorHex))
            Text(toast.message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            if toast.kind == .skipped {
                Button("Undo") { player.undoLastSkip() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(theme.accent)
            } else {
                Button("Skip") { player.skipActiveSegment() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(theme.accent)
            }
            Button {
                player.dismissSkipToast()
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.82), in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CaptionOverlay: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Mini player

/// Floating mini player docked to the bottom-right of the window while the
/// user browses other pages — SwifTube's version of YouTube's miniplayer (I).
struct MiniPlayerView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    private var player: PlayerController { app.player }
    private var controlsVisible: Bool {
        hovering || !player.isPlaying || player.isBuffering || player.phase != .ready
    }

    var body: some View {
        ZStack {
            PlayerLayerView(player: player.player, isActiveLayer: true) { controller in
                player.attachPiPController(controller)
            }

            switch player.phase {
            case .idle, .loading:
                ProgressView().controlSize(.small).tint(.white)
            case .failed:
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("This video could not be played")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Button("Try Again") { player.retry() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(theme.accent)
                }
            case .ready:
                if !player.isPlaying, !player.isBuffering {
                    Circle().fill(Color.black.opacity(0.55))
                        .frame(width: 42, height: 42)
                        .overlay(Image(systemName: "play.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                        .allowsHitTesting(false)
                }
            }

            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Spacer()
                    if controlsVisible {
                        miniButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open in watch page") {
                            app.expandMiniPlayer()
                        }
                        miniButton(symbol: "xmark", help: "Close miniplayer") {
                            app.closeMiniPlayer()
                        }
                    }
                }
                .padding(7)
                .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))
                .opacity(controlsVisible ? 1 : 0)

                Spacer(minLength: 0)

                if controlsVisible {
                    HStack(spacing: 8) {
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                        Text(player.displayTitle.isEmpty ? "Now playing" : player.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        MiniPlayerTimeLabel(player: player)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 22)
                    .padding(.bottom, 9)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                    .contentShape(Rectangle())
                    // Clicks on the control strip don't toggle playback.
                    .onTapGesture {}
                    .transition(.opacity)
                }
            }

            MiniPlayerProgressBar(player: player)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(width: 360)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 22, y: 10)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { hovering = $0 }
        // Click the video to play or pause; buttons above keep their clicks.
        .onTapGesture {
            if player.phase == .ready { player.togglePlayPause() }
        }
        .animation(.easeOut(duration: 0.16), value: controlsVisible)
    }

    private func miniButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct MiniPlayerTimeLabel: View {
    let player: PlayerController

    var body: some View {
        Text(timeText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.82))
            .lineLimit(1)
    }

    private var timeText: String {
        if player.duration > 0 {
            return "\(TimeFormat.duration(player.currentTime)) / \(TimeFormat.duration(player.duration))"
        }
        return TimeFormat.duration(player.currentTime)
    }
}

private struct MiniPlayerProgressBar: View {
    @Environment(\.theme) private var theme
    let player: PlayerController

    var body: some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                let fraction: Double = {
                    guard player.duration > 0 else { return 0 }
                    return min(1, max(0, player.currentTime / player.duration))
                }()
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.22))
                    Rectangle().fill(theme.accent).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 3)
        }
        .allowsHitTesting(false)
    }
}
