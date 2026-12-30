import AppKit
import SwiftUI

enum WatchSidebarLayout {
    static let compactThreshold: CGFloat = 1200
    static let narrowThreshold: CGFloat = 900
    static let compactWidth: CGFloat = 220
    static let regularWidth: CGFloat = 360
    static let theaterWidth: CGFloat = 370

    static func isCompact(contentWidth: CGFloat) -> Bool {
        contentWidth < compactThreshold
    }

    static func isNarrow(contentWidth: CGFloat) -> Bool {
        contentWidth < narrowThreshold
    }

    static func sidebarWidth(contentWidth: CGFloat, isTheater: Bool) -> CGFloat {
        if isCompact(contentWidth: contentWidth) { return compactWidth }
        return isTheater ? theaterWidth : regularWidth
    }

    /// Below the narrow threshold Up Next and Comments share one column via
    /// a toggle, so the player gets the full theater-style viewport.
    static func usesEdgeToEdgeVideo(contentWidth: CGFloat, isTheater: Bool) -> Bool {
        isTheater || isNarrow(contentWidth: contentWidth)
    }

    /// Extra top padding for the right-hand watch sidebar so the Up Next
    /// header and Autoplay toggle sit below the floating minimal title bar
    /// (and any search control in the tab strip) instead of intersecting it.
    static func sidebarTopPadding(
        isTheater: Bool,
        isFullScreenTheater: Bool,
        isNarrow: Bool
    ) -> CGFloat {
        guard !isNarrow else { return 0 }
        let existingTop: CGFloat
        if isTheater {
            existingTop = isFullScreenTheater ? 22 : 0
        } else {
            existingTop = 14
        }
        return max(0, TopBarView.minimalContentTopInset - existingTop)
    }
}

/// Aligns the Subscribe/bell control's leading edge with an action pill below
/// the channel row, skipping to the next pill when the account block is wide.
enum WatchSubscriptionAlignment {
    static let minimumGap: CGFloat = 12

    static func spacing(channelWidth: CGFloat,
                        controlWidth: CGFloat,
                        rowWidth: CGFloat,
                        actionPillLeadingEdges: [CGFloat],
                        minimumGap: CGFloat = minimumGap) -> CGFloat {
        guard channelWidth > 1 else { return minimumGap }
        let channelEnd = channelWidth + minimumGap
        let edges = actionPillLeadingEdges.sorted()
        guard let alignedEdge = edges.first(where: { edge in
            guard edge >= channelEnd else { return false }
            // Never pick a pill origin that leaves the Subscribe/bell control
            // hanging past the right edge of the details column.
            return rowWidth <= 1 || edge + controlWidth <= rowWidth + 0.5
        }) else {
            return minimumGap
        }
        return max(minimumGap, alignedEdge - channelWidth)
    }
}

private enum WatchNarrowSection: String, CaseIterable, Identifiable {
    case comments
    case upNext

    var id: String { rawValue }
    var title: String {
        switch self {
        case .upNext: return "Up Next"
        case .comments: return "Comments"
        }
    }
}

private struct WatchSectionPicker: View {
    @Binding var selection: WatchNarrowSection
    @Environment(\.theme) private var theme

    private let segmentWidth: CGFloat = 96
    private let segmentHeight: CGFloat = 30
    private let inset: CGFloat = 3
    private let segmentSpacing: CGFloat = 2

    var body: some View {
        glassContainer(spacing: segmentSpacing) {
            HStack(spacing: segmentSpacing) {
                ForEach(Array(WatchNarrowSection.allCases.enumerated()), id: \.element.id) { index, section in
                    let selected = selection == section
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { selection = section }
                    } label: {
                        Text(section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : theme.textPrimary)
                            .frame(width: segmentWidth, height: segmentHeight)
                            .background {
                                if selected {
                                    Capsule(style: .continuous)
                                        .fill(Color.clear)
                                        .glassSurface(
                                            in: Capsule(style: .continuous),
                                            tint: theme.accent,
                                            interactive: true,
                                            fallbackFill: theme.accent
                                        )
                                }
                            }
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityValue("\(index + 1) of \(WatchNarrowSection.allCases.count)")
                }
            }
            .padding(inset)
            .glassSurface(
                in: Capsule(style: .continuous),
                interactive: false,
                fallbackFill: theme.chip,
                fallbackStroke: theme.hairline,
                fallbackShadow: theme.shadow,
                fallbackShadowRadius: 10,
                fallbackShadowY: 4
            )
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show Up Next or Comments")
    }
}

/// Frame math for the wide Watch page. Keeping the shared player shell,
/// details column, and Up Next sidebar as stable layout children lets SwiftUI
/// slide details/Up Next/comments between the normal and theater positions.
struct WatchWideLayoutFrames: Equatable {
    let totalHeight: CGFloat
    let player: CGRect
    let details: CGRect
    let sidebar: CGRect
    let background: CGRect
}

enum WatchWideLayoutMath {
    static let normalHorizontalPadding: CGFloat = 14
    static let normalTopPadding: CGFloat = 14
    static let normalColumnSpacing: CGFloat = 24
    static let normalStackSpacing: CGFloat = 18
    static let theaterRowTopGap: CGFloat = 22
    static let theaterHorizontalPadding: CGFloat = 14
    static let theaterColumnSpacing: CGFloat = 26
    static let theaterFullScreenBottomPadding: CGFloat = 40

    static func frames(width rawWidth: CGFloat,
                       sidebarWidth rawSidebarWidth: CGFloat,
                       playerHeight rawPlayerHeight: CGFloat,
                       detailsHeight rawDetailsHeight: CGFloat,
                       sidebarHeight rawSidebarHeight: CGFloat,
                       isTheater: Bool,
                       isFullScreenTheater: Bool) -> WatchWideLayoutFrames {
        let width = max(0, rawWidth)
        let sidebarWidth = min(max(0, rawSidebarWidth), width)
        let playerHeight = max(0, rawPlayerHeight)
        let detailsHeight = max(0, rawDetailsHeight)
        let sidebarHeight = max(0, rawSidebarHeight)

        if isTheater {
            let rowTop = playerHeight + theaterRowTopGap
            let detailsWidth = max(0, width
                - theaterHorizontalPadding * 2
                - theaterColumnSpacing
                - sidebarWidth)
            let rowHeight = max(detailsHeight, sidebarHeight)
            let bottom = isFullScreenTheater ? theaterFullScreenBottomPadding : 0
            let totalHeight = rowTop + rowHeight + bottom
            return WatchWideLayoutFrames(
                totalHeight: totalHeight,
                player: CGRect(x: 0, y: 0, width: width, height: playerHeight),
                details: CGRect(
                    x: theaterHorizontalPadding,
                    y: rowTop,
                    width: detailsWidth,
                    height: detailsHeight
                ),
                sidebar: CGRect(
                    x: max(theaterHorizontalPadding, width - theaterHorizontalPadding - sidebarWidth),
                    y: rowTop,
                    width: sidebarWidth,
                    height: sidebarHeight
                ),
                // The full-screen theater row backing starts at the player's
                // bottom edge, covering the gap above the details/Up Next row
                // and the bottom inset just like the padded HStack did.
                background: CGRect(
                    x: 0,
                    y: playerHeight,
                    width: width,
                    height: max(0, totalHeight - playerHeight)
                )
            )
        }

        let contentWidth = max(0, width - normalHorizontalPadding * 2)
        let leftWidth = max(0, contentWidth - sidebarWidth - normalColumnSpacing)
        let leftHeight = playerHeight + normalStackSpacing + detailsHeight
        return WatchWideLayoutFrames(
            totalHeight: normalTopPadding + max(leftHeight, sidebarHeight),
            player: CGRect(
                x: normalHorizontalPadding,
                y: normalTopPadding,
                width: leftWidth,
                height: playerHeight
            ),
            details: CGRect(
                x: normalHorizontalPadding,
                y: normalTopPadding + playerHeight + normalStackSpacing,
                width: leftWidth,
                height: detailsHeight
            ),
            sidebar: CGRect(
                x: normalHorizontalPadding + contentWidth - sidebarWidth,
                y: normalTopPadding,
                width: sidebarWidth,
                height: sidebarHeight
            ),
            background: .zero
        )
    }
}

/// Stable wide Watch layout: player shell, details/comments, and Up Next
/// sidebar keep their identities so toggling theater mode animates their
/// frames (sliding down/up) while the player uses its own measured morph.
private struct WatchWideContentLayout: Layout {
    let isTheater: Bool
    let isFullScreenTheater: Bool
    let sidebarWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(0, proposal.width ?? 0)
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 4 else { return }
        let frames = frames(width: bounds.width, subviews: subviews)

        let background = (isTheater && isFullScreenTheater) ? frames.background : .zero
        subviews[0].place(
            at: CGPoint(x: bounds.minX + background.minX, y: bounds.minY + background.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: background.width, height: background.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + frames.player.minX, y: bounds.minY + frames.player.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: frames.player.width, height: frames.player.height)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX + frames.details.minX, y: bounds.minY + frames.details.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: frames.details.width, height: nil)
        )
        subviews[3].place(
            at: CGPoint(x: bounds.minX + frames.sidebar.minX, y: bounds.minY + frames.sidebar.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: frames.sidebar.width, height: nil)
        )
    }

    private func frames(width: CGFloat, subviews: Subviews) -> WatchWideLayoutFrames {
        let sidebar = min(max(0, sidebarWidth), width)
        let contentWidth = max(0, width - WatchWideLayoutMath.normalHorizontalPadding * 2)
        let playerWidth = isTheater
            ? width
            : max(0, contentWidth - sidebar - WatchWideLayoutMath.normalColumnSpacing)
        let measuredPlayer = measuredHeight(subviews: subviews, index: 1, width: playerWidth)
        let playerHeight = measuredPlayer > 1 ? measuredPlayer : playerWidth * 9 / 16
        let detailsWidth = isTheater
            ? max(0, width
                - WatchWideLayoutMath.theaterHorizontalPadding * 2
                - WatchWideLayoutMath.theaterColumnSpacing
                - sidebar)
            : max(0, contentWidth - sidebar - WatchWideLayoutMath.normalColumnSpacing)
        let detailsHeight = measuredHeight(subviews: subviews, index: 2, width: detailsWidth)
        let sidebarHeight = measuredHeight(subviews: subviews, index: 3, width: sidebar)
        return WatchWideLayoutMath.frames(
            width: width,
            sidebarWidth: sidebarWidth,
            playerHeight: playerHeight,
            detailsHeight: detailsHeight,
            sidebarHeight: sidebarHeight,
            isTheater: isTheater,
            isFullScreenTheater: isFullScreenTheater
        )
    }

    private func measuredHeight(subviews: Subviews, index: Int, width: CGFloat) -> CGFloat {
        guard index < subviews.count, width > 1 else { return 0 }
        let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return size.height.isFinite ? max(0, size.height) : 0
    }
}

/// Pure pointer-region rule for theater page fading: only the non-video page
/// area counts as "over the page". The video shell and anything outside the
/// view (window chrome/sidebar, or outside the window) do not hold it awake.
enum TheaterPagePointerPolicy {
    static func isOverPage(point: CGPoint, pageBounds: CGRect, videoFrame: CGRect) -> Bool {
        pageBounds.contains(point) && !videoFrame.contains(point)
    }
}

/// Paints the theater page black everywhere except the measured player shell
/// using an even-odd cutout.
private struct TheaterPageCutoutShape: Shape {
    var videoFrame: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        guard videoFrame.width > 0.5, videoFrame.height > 0.5 else { return path }
        let cutout = videoFrame.intersection(rect)
        if !cutout.isNull, cutout.width > 0.5, cutout.height > 0.5 {
            path.addRect(cutout)
        }
        return path
    }
}

enum TheaterPageFadeTiming {
    static let fadeToBlack: TimeInterval = 1.6
    static let reveal: TimeInterval = 0.22

    static func animation(isFaded: Bool) -> Animation {
        // Fade out to black slowly; reveal quickly when the pointer comes back
        // onto the page so the content is immediately usable.
        isFaded ? .easeInOut(duration: fadeToBlack) : .easeOut(duration: reveal)
    }

    static func opacity(isFaded: Bool, darkness: Double) -> Double {
        guard isFaded else { return 0 }
        return min(max(darkness, 0), 1)
    }
}

private struct TheaterPageFadeOverlay: View {
    let videoFrame: CGRect
    let isFaded: Bool
    let darkness: Double

    var body: some View {
        TheaterPageCutoutShape(videoFrame: videoFrame)
            .fill(Color.black, style: FillStyle(eoFill: true))
            .opacity(TheaterPageFadeTiming.opacity(isFaded: isFaded, darkness: darkness))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(TheaterPageFadeTiming.animation(isFaded: isFaded), value: isFaded)
    }
}

/// Polls the actual screen pointer against this page's bounds and the measured
/// video shell. Polling catches pointer movement off-window and app/window key
/// changes that local mouse-moved events would miss.
private struct TheaterPagePointerMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let videoFrame: CGRect
    let onOverPageChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.update(parent: self)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var parent: TheaterPagePointerMonitor
        private weak var view: MonitorView?
        private var timer: Timer?
        private var lastReported: Bool?
        private var evaluateScheduled = false

        init(parent: TheaterPagePointerMonitor) {
            self.parent = parent
        }

        func attach(to view: MonitorView) {
            self.view = view
            if parent.isEnabled { startTimerIfNeeded() }
            scheduleEvaluate()
        }

        deinit {
            timer?.invalidate()
        }

        func update(parent: TheaterPagePointerMonitor) {
            self.parent = parent
            if parent.isEnabled {
                startTimerIfNeeded()
                scheduleEvaluate()
            } else {
                stopTimer()
                scheduleEvaluate()
            }
        }

        func detach() {
            stopTimer()
            view = nil
        }

        private func startTimerIfNeeded() {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.evaluate()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func stopTimer() {
            timer?.invalidate()
            timer = nil
        }

        private func scheduleEvaluate() {
            guard !evaluateScheduled else { return }
            evaluateScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.evaluateScheduled = false
                    self.evaluate()
                }
            }
        }

        @MainActor
        private func evaluate() {
            guard parent.isEnabled,
                  let view, let window = view.window,
                  window.isVisible, !window.isMiniaturized,
                  window.isKeyWindow else {
                report(false)
                return
            }
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let point = view.convert(windowPoint, from: nil)
            let overPage = TheaterPagePointerPolicy.isOverPage(
                point: point,
                pageBounds: view.bounds,
                videoFrame: parent.videoFrame
            )
            report(overPage)
        }

        @MainActor
        private func report(_ overPage: Bool) {
            guard lastReported != overPage else { return }
            lastReported = overPage
            parent.onOverPageChange(overPage)
        }
    }
}

struct WatchView: View {
    let videoID: String
    let playlistID: String?
    let startAt: Double?
    var isFullScreenTheater = false
    var isWindowFullScreen = false

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var isTheater: Bool
    @State private var narrowSection: WatchNarrowSection = .upNext
    @State private var showNotificationMenu = false
    @State private var channelInfoWidth: CGFloat = 0
    @State private var detailsRowWidth: CGFloat = 0
    @State private var subscriptionControlWidth: CGFloat = 0
    @State private var actionPillLeadingEdges: [CGFloat] = []
    @State private var descriptionExpanded = false
    @State private var chaptersExpanded = false
    @State private var showingAllChapters = false
    @State private var extraRelated: [VideoItem] = []
    @State private var relatedContinuation: String?
    @State private var failedRelatedToken: String?
    @State private var loadingRelatedToken: String?
    @State private var relatedLoadGeneration = 0
    @State private var likeState: LikeKind?
    @State private var likeBusy = false
    @State private var isAtTop = true
    @State private var topEntryTime: TimeInterval?
    @State private var hasScrolledBelowTop = false
    @State private var isNarrowLayout = false
    @State private var theaterVideoFrame: CGRect = .zero
    @State private var pointerOverTheaterPage = false
    @State private var dynamicTheaterWindowPhase: DynamicTheaterWindowPhase = .expanded

    init(videoID: String, playlistID: String?, startAt: Double?,
         isFullScreenTheater: Bool = false, isWindowFullScreen: Bool = false,
         initialTheater: Bool = false) {
        self.videoID = videoID
        self.playlistID = playlistID
        self.startAt = startAt
        self.isFullScreenTheater = isFullScreenTheater
        self.isWindowFullScreen = isWindowFullScreen
        _isTheater = State(initialValue: initialTheater)
    }

    private var deArrowEnabled: Bool {
        let settings = app.settings.data
        return settings.dearrowTitles || settings.dearrowThumbnails
    }

    private var player: PlayerController { app.player }

    private var commentsToken: String? {
        guard !app.settings.data.hideComments,
              let token = player.watchInfo?.commentsToken,
              !token.isEmpty else { return nil }
        return token
    }

    private var hasComments: Bool { commentsToken != nil }

    private func playerChrome(showsTheaterButton: Bool) -> some View {
        PlayerChrome(
            player: player, showTheaterButton: showsTheaterButton, isTheater: isTheater,
            onToggleTheater: { toggleTheater() },
            showFullscreenButton: true, isFullscreen: false,
            onToggleFullscreen: { app.isFullscreenPlayer = true },
            onMiniPlayer: { app.enterMiniPlayer() }
        )
    }

    private var usesEdgeToEdgeTheaterPresentation: Bool {
        isTheater || isNarrowLayout
    }

    private var monitorsTheaterPagePointer: Bool {
        usesEdgeToEdgeTheaterPresentation && !app.isFullscreenPlayer
    }

    private var theaterFadeDarkness: Double {
        app.settings.data.effectiveTheaterFadeDarkness(isWindowFullScreen: isWindowFullScreen)
    }

    private var dynamicTheaterModeActive: Bool {
        app.settings.data.dynamicTheaterModeEnabled
            && usesEdgeToEdgeTheaterPresentation
            && !isWindowFullScreen
            && !app.isFullscreenPlayer
            && !app.isMiniPlayerActive
            && app.playerPresentation.phase == .inline
            && theaterVideoFrame.width > 1
            && theaterVideoFrame.height > 1
    }

    private var theaterPageFadeActive: Bool {
        usesEdgeToEdgeTheaterPresentation && !pointerOverTheaterPage
            && theaterVideoFrame.width > 0.5 && theaterVideoFrame.height > 0.5
            && app.playerPresentation.phase == .inline
            && !app.isMiniPlayerActive
            && !app.isFullscreenPlayer
    }

    private func toggleTheater() {
        guard !isNarrowLayout else { return }
        guard app.playerPresentation.beginTheaterTransition() else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isTheater.toggle()
        } else {
            // Match the player's measured theater morph so the details,
            // comments, and Up Next columns slide down/up in step with it.
            withAnimation(.spring(
                response: PlayerSpringSpec.theater.response,
                dampingFraction: PlayerSpringSpec.theater.dampingFraction
            )) {
                isTheater.toggle()
            }
        }
        // Remember the user's theater choice for Watch pages created after
        // a relaunch. Seeded pages and mini-player restores never write
        // memory; only an explicit user toggle does.
        app.rememberTheaterMode(isTheater)
    }

    private var inlineCorners: PlayerCornerRadii {
        .uniform(PlayerStageGeometry.inlineCornerRadius)
    }

    private var theaterCorners: PlayerCornerRadii {
        // Full-screen theater clips the root viewport to the viewport corner
        // radius on all four corners. Give the shared player surface the same
        // radii on its own layer mask so its expanding corners stay inside the
        // root clip throughout the measured flight, without masking the whole
        // stage overlay in SwiftUI (which makes the full-screen morph choppy).
        if isFullScreenTheater {
            return .uniform(AppWindowMetrics.viewportCornerRadius)
        }
        // Dynamic Theater keeps the video's rounded bottom corners throughout
        // its shrink/expand phases.
        return .theater(bottomRadius: AppWindowMetrics.viewportCornerRadius)
    }

    /// Full-screen theater settled on the inline player uses a black page
    /// backing behind the rounded root clip so the light page background can't
    /// bleed through the antialiased corners; during the morph the page keeps
    /// the theme background so the transparent shell doesn't flash black.
    /// Dynamic Theater keeps the page on the theme background throughout.
    private var watchPageBackground: Color {
        if app.isFullscreenPlayer { return .black }
        return isFullScreenTheater && app.playerPresentation.phase == .inline ? .black : theme.background
    }

    /// A fixed 16:9 sizing shell; the shared player surface portal and chrome
    /// live in an overlay so wide paused controls can never force the whole
    /// page wider than the window. While the surface is in the stage overlay
    /// during a transition the shell stays transparent rather than showing an
    /// opaque placeholder.
    private var playerSurface: some View {
        playerSurface(corners: inlineCorners)
    }

    private func playerSurface(corners: PlayerCornerRadii, showsTheaterButton: Bool = true) -> some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { geo in
                    ZStack {
                        PlayerInlinePortalView(owner: app.playerSurfaceOwner, corners: corners)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        playerChrome(showsTheaterButton: showsTheaterButton)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
    }

    @ViewBuilder
    private var widePlayer: some View {
        if isTheater {
            theaterPlayer()
        } else {
            playerSurface
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    /// In full-screen minimal-titlebar theater the root viewport is clipped with
    /// rounded corners. Give the player's rounded bottom corners their page-
    /// matching backing without painting an opaque shell behind the whole
    /// player, since the surface is hosted in the stage overlay while the
    /// normal-to-theater morph is in flight.
    private func theaterPlayer(showsTheaterButton: Bool = true) -> some View {
        // The player surface's CALayer mask rounds the video corners. Avoid an
        // additional SwiftUI clipShape here: its antialiased edge over the black
        // Dynamic Theater backing leaves a bright hairline around the corners.
        playerSurface(corners: theaterCorners, showsTheaterButton: showsTheaterButton)
            .background(alignment: .bottom) {
                if isFullScreenTheater || usesEdgeToEdgeTheaterPresentation {
                    ZStack(alignment: .bottom) {
                        // Full-screen theater settled backing stays black
                        // behind the video so the rounded root clip has no
                        // light antialias rim; the morph keeps this clear.
                        if isFullScreenTheater, app.playerPresentation.phase == .inline {
                            Color.black
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        // Dynamic Theater's collapsed window hides exposed
                        // page-colored corner gaps. With theater dimming active
                        // the edge-to-edge fade layer below already colors the
                        // corners with the page's gradient, so only use opaque
                        // backing when dimming is off.
                        if !isFullScreenTheater,
                           dynamicTheaterWindowPhase.usesCollapsedCornerBacking,
                           theaterFadeDarkness <= 0.001 {
                            Color.black
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        // Keep the revealed corner backing matching the page
                        // background behind the video's rounded bottom
                        // corners, so they read as rounded against the page
                        // (and let the dimming fade layer tint them in sync).
                        if isFullScreenTheater {
                            theme.background
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                        }
                        // ...but fade the backing black in sync with the page
                        // overlay so the video's rounded bottom corners are
                        // blacked out instead of leaking white page color.
                        if usesEdgeToEdgeTheaterPresentation {
                            Color.black
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(TheaterPageFadeTiming.opacity(
                                    isFaded: theaterPageFadeActive,
                                    darkness: theaterFadeDarkness
                                ))
                                .animation(
                                    TheaterPageFadeTiming.animation(isFaded: theaterPageFadeActive),
                                    value: theaterPageFadeActive
                                )
                        }
                    }
                }
            }
    }

    private var tabScrollRoute: Route {
        .watch(videoID: videoID, playlistID: playlistID, start: startAt)
    }

    var body: some View {
        GeometryReader { geo in
            let compactSidebar = WatchSidebarLayout.isCompact(contentWidth: geo.size.width)
            let narrowWatch = WatchSidebarLayout.isNarrow(contentWidth: geo.size.width)
            let edgeToEdgeVideo = WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: geo.size.width, isTheater: isTheater)
            let sidebarWidth = WatchSidebarLayout.sidebarWidth(contentWidth: geo.size.width, isTheater: isTheater)
            let sidebarTopPadding = WatchSidebarLayout.sidebarTopPadding(
                isTheater: isTheater,
                isFullScreenTheater: isFullScreenTheater,
                isNarrow: narrowWatch
            )
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id("watch-top")
                        VStack(alignment: .leading, spacing: isFullScreenTheater ? 0 : 22) {
                            if narrowWatch {
                                narrowWatchContent(compactSidebar: compactSidebar)
                            } else {
                                WatchWideContentLayout(
                                    isTheater: isTheater,
                                    isFullScreenTheater: isFullScreenTheater,
                                    sidebarWidth: sidebarWidth
                                ) {
                                    Rectangle()
                                        .fill(theme.background)
                                        .opacity(isTheater && isFullScreenTheater ? 1 : 0)
                                        .allowsHitTesting(false)
                                    widePlayer
                                        .onGeometryChange(for: CGRect.self) { proxy in
                                            proxy.frame(in: .named("watchTheaterPage"))
                                        } action: { _, frame in
                                            let next = (isTheater || isNarrowLayout) ? frame : .zero
                                            if theaterVideoFrame != next {
                                                theaterVideoFrame = next
                                            }
                                        }
                                        .animation(nil, value: isTheater)
                                        .animation(nil, value: isFullScreenTheater)
                                    detailsColumn()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    sidebarColumn(stacked: compactSidebar)
                                        .frame(width: sidebarWidth)
                                        .padding(.top, sidebarTopPadding)
                                }
                            }
                        }
                        .padding(.bottom, isFullScreenTheater ? 0 : 40)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .preserveTabScrollPosition(tabScrollRoute)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top <= 1
                } action: { _, atTop in
                    if atTop != isAtTop { isAtTop = atTop }
                    if atTop {
                        // Only arrival from below records a fresh top-entry
                        // time; sitting idle at the top keeps the old value
                        // so a deliberate pull can minimize on the first try.
                        if hasScrolledBelowTop {
                            topEntryTime = CACurrentMediaTime()
                            hasScrolledBelowTop = false
                            // A fresh top arrival starts a new confirmation
                            // context; discard any arm from an earlier visit.
                            app.playerPresentation.cancelWatchPullConfirmation()
                        }
                    } else {
                        hasScrolledBelowTop = true
                        topEntryTime = nil
                    }
                }
                .background(
                    WatchMiniPlayerPullMonitor(
                        isEnabled: !app.isFullscreenPlayer && !app.isMiniPlayerActive && player.videoID != nil,
                        isAtTop: isAtTop,
                        topEntryTime: topEntryTime,
                        onBegin: { requiresConfirmation in
                            _ = app.playerPresentation.beginMinimizeGesture(
                                trigger: .pull,
                                pullRequiresConfirmation: requiresConfirmation
                            )
                        },
                        onUpdate: { progress, velocity in
                            app.playerPresentation.updateMinimizeGesture(progress: progress, velocity: velocity)
                        },
                        onEnd: { release in
                            app.playerPresentation.endMinimizeGesture(release)
                        },
                        onCancel: {
                            app.playerPresentation.cancelMinimizeGesture()
                        }
                    )
                )
                .task(id: "\(videoID)|\(playlistID ?? "none")|\(startAt ?? 0)") {
                    app.playerPresentation.cancelWatchPullConfirmation()
                    topEntryTime = nil
                    hasScrolledBelowTop = false
                    descriptionExpanded = false
                    chaptersExpanded = false
                    showingAllChapters = false
                    showNotificationMenu = false
                    narrowSection = .upNext
                    resetRelatedPagination(to: nil)
                    likeState = nil
                    player.load(videoID: videoID, playlistID: playlistID, mode: .watch, startAt: startAt)
                }
                .onChange(of: videoID) { _, _ in
                    proxy.scrollTo("watch-top", anchor: .top)
                }
                .onChange(of: isTheater) { _, _ in
                    // Keep the watch page pinned to the top immediately while
                    // the details/Up Next columns slide to their new positions.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo("watch-top", anchor: .top)
                    }
                    // The theater/normal layout swap replaces the inline portal
                    // and may also jump the scroll view to the player; re-read
                    // the measured anchor once that layout pass has landed.
                    DispatchQueue.main.async {
                        app.playerPresentation.notifyInlinePortalReady()
                    }
                }
                .onChange(of: edgeToEdgeVideo, initial: true) { _, value in
                    app.isWatchTheater = value
                }
                .onChange(of: player.watchInfo?.id, initial: true) { _, _ in
                    resetRelatedPagination(to: player.watchInfo?.relatedContinuation)
                    if let info = player.watchInfo {
                        app.updateActiveWatchTitle(videoID: info.id, title: player.displayTitle)
                        if app.library.isSubscribed(info.channel.id) {
                            app.library.updateSubscription(channelID: info.channel.id, name: info.channel.name, avatar: info.channel.avatar)
                        }
                    }
                }
                .onChange(of: player.displayTitle) { _, title in
                    if let id = player.watchInfo?.id {
                        app.updateActiveWatchTitle(videoID: id, title: title)
                    }
                }
                .onChange(of: player.recommendationsRefreshID) { _, _ in
                    resetRelatedPagination(to: player.watchInfo?.relatedContinuation)
                }
                .onDisappear {
                    if !app.route.isWatchRoute { app.isWatchTheater = false }
                }
            }
        }
        .coordinateSpace(name: "watchTheaterPage")
        .overlay {
            TheaterPageFadeOverlay(
                videoFrame: theaterVideoFrame,
                isFaded: theaterPageFadeActive,
                darkness: theaterFadeDarkness
            )
        }
        // Keep the theme/page background behind the watch player through the
        // theater morph; once full-screen theater settles with the inline
        // player, use black behind the rounded clip so no light rim shows at
        // the top corners of the video viewport.
        .background(watchPageBackground)
        .onAppear {
            app.consumePendingWatchTheater()
            app.playerPresentation.notifyInlinePortalReady()
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { isNarrowLayout = WatchSidebarLayout.isNarrow(contentWidth: proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, width in
                        let narrow = WatchSidebarLayout.isNarrow(contentWidth: width)
                        if narrow != isNarrowLayout { isNarrowLayout = narrow }
                    }
            }
        )
        .onChange(of: isTheater, initial: true) { _, value in
            app.watchTheaterActive = value
        }
        .background(
            TheaterPagePointerMonitor(
                isEnabled: monitorsTheaterPagePointer,
                videoFrame: theaterVideoFrame,
                onOverPageChange: { over in
                    if pointerOverTheaterPage != over { pointerOverTheaterPage = over }
                }
            )
        )
        .background(
            DynamicTheaterWindowMonitor(
                isEnabled: dynamicTheaterModeActive,
                videoFrame: theaterVideoFrame,
                isAspectRatioLockEnabled: app.settings.data.dynamicTheaterAspectRatioLockEnabled,
                onPhaseChange: { phase in
                    if dynamicTheaterWindowPhase != phase {
                        dynamicTheaterWindowPhase = phase
                    }
                }
            )
        )
        .background(
            KeyMonitorView { event in
                guard !app.isFullscreenPlayer, app.route.isWatchRoute else { return false }
                if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView || responder is NSTextField { return false }
                if event.charactersIgnoringModifiers?.lowercased() == "t", event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                    if event.isARepeat { return true }
                    guard !isNarrowLayout else { return false }
                    toggleTheater()
                    return true
                }
                return handleWatchKey(event, app: app, isOverlay: false)
            }
        )
    }

    // MARK: - Narrow watch layout

    @ViewBuilder
    private func narrowWatchContent(compactSidebar: Bool) -> some View {
        theaterPlayer(showsTheaterButton: false)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("watchTheaterPage"))
            } action: { _, frame in
                if theaterVideoFrame != frame {
                    theaterVideoFrame = frame
                }
            }

        VStack(alignment: .leading, spacing: 18) {
            detailsColumn(includeComments: false)

            if hasComments {
                WatchSectionPicker(selection: $narrowSection)
            }

            if let playlist = player.watchInfo?.playlist, !playlist.items.isEmpty {
                playlistPanel(playlist)
            }

            if narrowSection == .comments, hasComments {
                commentsSection
            } else {
                upNext(stacked: compactSidebar)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, isFullScreenTheater ? 22 : 0)
        .padding(.bottom, isFullScreenTheater ? 40 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isFullScreenTheater ? theme.background : Color.clear)
    }

    @ViewBuilder
    private var commentsSection: some View {
        if let info = player.watchInfo, let token = commentsToken {
            CommentsSection(
                watchInfo: info,
                initialToken: token,
                sortTopToken: info.commentsSortTopToken,
                sortNewToken: info.commentsSortNewToken
            )
        }
    }

    // MARK: - Details column

    @ViewBuilder
    private func detailsColumn(includeComments: Bool = true) -> some View {
        let title = player.displayTitle
        let original = player.originalTitle

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title.isEmpty ? "Loading video…" : title)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !title.isEmpty, !original.isEmpty, title != original, app.settings.data.dearrowShowOriginalTitle {
                    HStack(spacing: 5) {
                        Text("DeArrow title · Original:")
                            .foregroundStyle(theme.textTertiary)
                        Text(original)
                            .foregroundStyle(theme.textSecondary)
                            .strikethrough(color: theme.textTertiary)
                    }
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                }
            }

            metadataRow
            channelRow
            WatchActionRow(player: player, isWindowFullScreen: isWindowFullScreen,
                           likeState: $likeState, likeBusy: $likeBusy) { kind, videoID in
                toggleLike(kind, videoID: videoID)
            }

            if let info = player.watchInfo, !info.description.isEmpty {
                descriptionCard(info.description)
            }

            if let info = player.watchInfo, !info.chapters.isEmpty {
                chaptersCard(info.chapters)
            }

            if includeComments, let info = player.watchInfo, let token = commentsToken {
                CommentsSection(
                    watchInfo: info,
                    initialToken: token,
                    sortTopToken: info.commentsSortTopToken,
                    sortNewToken: info.commentsSortNewToken
                )
            }
        }
        .coordinateSpace(name: "watchDetails")
        .onPreferenceChange(ActionPillLeadingEdgesKey.self) { edges in
            let normalized = Array(Set(edges.map { ($0 * 2).rounded() / 2 })).sorted()
            if normalized != actionPillLeadingEdges {
                actionPillLeadingEdges = normalized
            }
        }
    }

    private var metadataRow: some View {
        HStack(spacing: 14) {
            if let info = player.watchInfo {
                if info.isLive {
                    HStack(spacing: 5) {
                        Circle().fill(Color(hex: 0xFF1744)).frame(width: 7, height: 7)
                        Text("Live").fontWeight(.semibold)
                    }
                    .foregroundStyle(theme.textPrimary)
                } else if !app.settings.data.hideViewCounts, !info.viewsText.isEmpty {
                    Text(info.viewsText).foregroundStyle(theme.textSecondary)
                }
                if !info.dateText.isEmpty {
                    Text(info.dateText).foregroundStyle(theme.textSecondary)
                }
            }
            if let votes = player.rydVotes {
                HStack(spacing: 10) {
                    Label("\(TimeFormat.compactNumber(votes.likes))", systemImage: "hand.thumbsup.fill")
                        .foregroundStyle(theme.textSecondary)
                    Label("\(TimeFormat.compactNumber(votes.dislikes))", systemImage: "hand.thumbsdown.fill")
                        .foregroundStyle(theme.textSecondary)
                }
                .help("Likes and dislikes from Return YouTube Dislike")
            } else if let likes = player.watchInfo?.likesText, !likes.isEmpty {
                Label(likes, systemImage: "hand.thumbsup")
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .font(.system(size: 13))
        .lineLimit(1)
    }

    /// Leading offset between the channel info block and the Subscribe/bell
    /// control. The control snaps its left edge to the first action pill below
    /// that clears the account name/subscriber block, jumping to the next pill
    /// when a long account name would otherwise collide.
    private var subscriptionAlignmentSpacing: CGFloat {
        WatchSubscriptionAlignment.spacing(
            channelWidth: channelInfoWidth,
            controlWidth: subscriptionControlWidth,
            rowWidth: detailsRowWidth,
            actionPillLeadingEdges: actionPillLeadingEdges
        )
    }

    @ViewBuilder
    private var channelRow: some View {
        if let info = player.watchInfo {
            HStack(spacing: 0) {
                Button {
                    app.openChannel(info.channel.id)
                } label: {
                    HStack(spacing: 11) {
                        AvatarView(url: info.channel.avatar, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.channel.name.isEmpty ? "Unknown channel" : info.channel.name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                            if let subs = info.channel.subscribersText, !subs.isEmpty {
                                Text(subs)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(info.channel.id.isEmpty)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { _, width in
                    let normalized = (width * 2).rounded() / 2
                    if normalized != channelInfoWidth { channelInfoWidth = normalized }
                }

                if !info.channel.id.isEmpty {
                    Color.clear
                        .frame(width: subscriptionAlignmentSpacing)
                        .frame(height: 1)
                    let subscribed = app.library.isSubscribed(info.channel.id)
                    if subscribed {
                        let level = app.library.notificationLevel(for: info.channel.id)
                        Button {
                            showNotificationMenu.toggle()
                        } label: {
                            Image(systemName: level.buttonSymbol)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(width: 36, height: 36)
                                .glassSurface(
                                    in: Circle(),
                                    interactive: true,
                                    fallbackFill: theme.chip,
                                    fallbackStroke: theme.hairline
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.width
                        } action: { _, width in
                            let normalized = (width * 2).rounded() / 2
                            if normalized != subscriptionControlWidth { subscriptionControlWidth = normalized }
                        }
                        .help("Notifications: \(level.title)")
                        .accessibilityLabel("Notification settings")
                        .accessibilityValue(level.title)
                        .popover(isPresented: $showNotificationMenu, arrowEdge: .bottom) {
                            notificationMenu(for: info, level: level)
                        }
                    } else {
                        Button {
                            toggleSubscription(info)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text("Subscribe")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassSurface(
                                in: Capsule(style: .continuous),
                                tint: theme.accent,
                                interactive: true,
                                fallbackFill: theme.accent
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.width
                        } action: { _, width in
                            let normalized = (width * 2).rounded() / 2
                            if normalized != subscriptionControlWidth { subscriptionControlWidth = normalized }
                        }
                        .help("Subscribe to \(info.channel.name)")
                    }
                    Spacer(minLength: 0)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { _, width in
                let normalized = (width * 2).rounded() / 2
                if normalized != detailsRowWidth { detailsRowWidth = normalized }
            }
        }
    }

    private func toggleSubscription(_ info: WatchInfo) {
        let channelID = info.channel.id
        let name = info.channel.name
        let avatar = info.channel.avatar
        Task {
            let change = await app.toggleSubscription(channelID: channelID, name: name, avatar: avatar)
            guard change.didChange else { return }
            app.showToast(change.isSubscribed ? "Subscribed to \(name)" : "Unsubscribed from \(name)", style: .success)
        }
    }

    private func notificationMenu(for info: WatchInfo,
                                  level: SubscriptionNotificationLevel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SubscriptionNotificationLevel.allCases) { option in
                Button {
                    showNotificationMenu = false
                    guard level != option else { return }
                    app.library.setNotificationLevel(option, for: info.channel.id)
                    app.showToast("\(option.title) notifications for \(info.channel.name)", style: .success)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: option.buttonSymbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(level == option ? theme.accent : theme.textSecondary)
                            .frame(width: 16)
                        Text(option.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 0)
                        if level == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle(theme: theme, radius: 6, horizontalPadding: 0,
                                              verticalPadding: 0, hoverFill: theme.hover))
            }
            Divider()
                .padding(.vertical, 4)
            Button {
                showNotificationMenu = false
                toggleSubscription(info)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16)
                    Text("Unsubscribe")
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.danger)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle(theme: theme, radius: 6, horizontalPadding: 0,
                                          verticalPadding: 0, hoverFill: theme.danger.opacity(0.1)))
        }
        .padding(6)
        .frame(minWidth: 210)
        .environment(app)
        .environment(\.theme, theme)
        .tint(theme.accent)
        .preferredColorScheme(app.settings.resolvedColorScheme)
    }

    /// Sends Like/Dislike to the signed-in YouTube account. Tapping the active
    /// rating again removes it.
    private func toggleLike(_ kind: LikeKind, videoID: String) {
        guard !likeBusy, app.account.isSignedIn else { return }
        likeBusy = true
        let newState: LikeKind? = likeState == kind ? nil : kind
        let action: LikeKind = newState ?? .remove
        Task {
            defer { likeBusy = false }
            do {
                try await app.account.like(videoID: videoID, kind: action)
                guard player.videoID == videoID else { return }
                likeState = newState
            } catch {
                app.showToast("YouTube did not accept that: \(error.localizedDescription)", style: .error)
            }
        }
    }

    private func descriptionCard(_ description: String) -> some View {
        let long = description.count > 260 || description.components(separatedBy: .newlines).count > 4
        return VStack(alignment: .leading, spacing: 10) {
            Text(description)
                .font(.system(size: 13.5))
                .foregroundStyle(theme.textPrimary.opacity(0.9))
                .lineSpacing(3.5)
                .lineLimit(descriptionExpanded ? nil : 4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if long {
                Button(descriptionExpanded ? "Show less" : "Show more") {
                    withAnimation(.easeInOut(duration: 0.18)) { descriptionExpanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(theme.accent)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(theme)
    }

    private func chaptersCard(_ chapters: [Chapter]) -> some View {
        let visible = showingAllChapters ? chapters : Array(chapters.prefix(6))
        return VStack(alignment: .leading, spacing: chaptersExpanded ? 4 : 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { chaptersExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Label("Chapters", systemImage: "list.number")
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("\(chapters.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                        .rotationEffect(.degrees(chaptersExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(chaptersExpanded ? "Minimize chapters" : "Expand chapters")
            .accessibilityLabel(chaptersExpanded ? "Minimize chapters" : "Expand chapters")

            if chaptersExpanded {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, chapter in
                    WatchChapterRow(player: player, chapter: chapter, index: index, chapters: chapters)
                }
                if chapters.count > 6 {
                    Button(showingAllChapters ? "Show fewer chapters" : "View all \(chapters.count) chapters") {
                        withAnimation(.easeInOut(duration: 0.18)) { showingAllChapters.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
            }
        }
        .padding(14)
        .cardSurface(theme)
    }

    // MARK: - Sidebar column

    @ViewBuilder
    private func sidebarColumn(stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let playlist = player.watchInfo?.playlist, !playlist.items.isEmpty {
                playlistPanel(playlist)
            }
            upNext(stacked: stacked)
        }
    }

    private func playlistPanel(_ playlist: WatchPlaylist) -> some View {
        let currentIndex = playlist.items.firstIndex { $0.id == player.videoID } ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.title.isEmpty ? "Playlist" : playlist.title)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                    Text("\(currentIndex + 1) / \(playlist.items.count)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer()
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 3) {
                    ForEach(Array(playlist.items.enumerated()), id: \.element.id) { index, item in
                        let current = item.id == player.videoID
                        let title = DeArrowService.displayTitle(for: item, settings: app.settings.data)
                        let thumbnail = DeArrowService.thumbnailSource(for: item, settings: app.settings.data)
                        Button {
                            if !current {
                                app.push(.watch(videoID: item.id, playlistID: playlist.id))
                            }
                        } label: {
                            HStack(spacing: 9) {
                                Text("\(index + 1)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(current ? theme.accent : theme.textTertiary)
                                    .frame(width: 22, alignment: .trailing)
                                RemoteImage(url: thumbnail.url, fallbackURL: thumbnail.fallback)
                                    .frame(width: 72, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .overlay(alignment: .bottomTrailing) {
                                        if let duration = item.durationText {
                                            Text(duration)
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 3).padding(.vertical, 1)
                                                .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                                                .padding(2)
                                        }
                                    }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(title.isEmpty ? "Untitled video" : title)
                                        .font(.system(size: 12.5, weight: current ? .bold : .medium))
                                        .foregroundStyle(current ? theme.accent : theme.textPrimary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if !current, !item.channelName.isEmpty {
                                        Text(item.channelName)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.textTertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                if current {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(current ? theme.accent.opacity(0.1) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(title)
                        .task(id: "\(item.id)|\(deArrowEnabled)|\(app.deArrowRefreshID)") {
                            if deArrowEnabled { DeArrowService.shared.prefetch([item.id]) }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .cardSurface(theme)
    }

    private var stackedUpNextColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 210, maximum: 340), spacing: 14, alignment: .top)]
    }

    private func upNext(stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: stacked ? 10 : 8) {
            HStack {
                Text("Up Next")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Toggle(isOn: Binding(get: { app.settings.data.autoplayNext }, set: { app.settings.data.autoplayNext = $0 })) {
                    Text("Autoplay")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
                .fixedSize()
            }
            if let info = player.watchInfo {
                let combined = ContentFilter.dedupe((info.related + extraRelated).filter { $0.id != info.id })
                let related = ContentFilter.filter(combined, settings: app.settings.data, watched: app.library.watchedVideoIDs)
                if related.isEmpty {
                    Text("No recommendations for this video.")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.vertical, 14)
                } else {
                    if stacked {
                        LazyVGrid(columns: stackedUpNextColumns, alignment: .leading, spacing: 10) {
                            ForEach(related) { video in
                                VideoRow(video: video, style: .related, playlistID: info.playlist?.id, stacked: true)
                            }
                        }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(related) { video in
                                VideoRow(video: video, style: .related, playlistID: info.playlist?.id, stacked: false)
                            }
                        }
                    }
                    if let token = relatedContinuation {
                        PaginationFooter(failed: failedRelatedToken == token, height: 36) {
                            failedRelatedToken = nil
                            Task { await loadMoreRelated(token: token) }
                        }
                        .id("\(relatedLoadGeneration)|\(token)")
                        .onScrollVisibilityChange(threshold: 0.1) { visible in
                            guard visible, failedRelatedToken != token else { return }
                            Task { await loadMoreRelated(token: token) }
                        }
                    }
                }
            } else if player.phase == .loading {
                if stacked {
                    LazyVGrid(columns: stackedUpNextColumns, alignment: .leading, spacing: 12) {
                        ForEach(0..<4, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(theme.elevated)
                                    .aspectRatio(16 / 9, contentMode: .fit)
                                RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(height: 11)
                                RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 110, height: 10)
                                RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 80, height: 9)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .redacted(reason: .placeholder)
                    .padding(.top, 4)
                } else {
                    VStack(spacing: 12) {
                        ForEach(0..<4, id: \.self) { _ in
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 8).fill(theme.elevated).frame(width: 168, height: 94)
                                VStack(alignment: .leading, spacing: 7) {
                                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(height: 11)
                                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 110, height: 10)
                                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 80, height: 9)
                                }
                            }
                        }
                    }
                    .redacted(reason: .placeholder)
                    .padding(.top, 4)
                }
            }
        }
    }

    private func resetRelatedPagination(to continuation: String?) {
        relatedLoadGeneration += 1
        loadingRelatedToken = nil
        failedRelatedToken = nil
        extraRelated = []
        relatedContinuation = continuation
    }

    private func loadMoreRelated(token: String) async {
        guard relatedContinuation == token, loadingRelatedToken == nil else { return }
        loadingRelatedToken = token
        let generation = relatedLoadGeneration
        defer {
            if relatedLoadGeneration == generation, loadingRelatedToken == token {
                loadingRelatedToken = nil
            }
        }
        do {
            let page = try await InnerTubeClient.shared.relatedContinue(token)
            guard !Task.isCancelled, relatedLoadGeneration == generation, relatedContinuation == token else { return }
            let existing = Set(((player.watchInfo?.related ?? []) + extraRelated).map(\.id))
            extraRelated.append(contentsOf: page.items.compactMap(\.video).filter { !existing.contains($0.id) })
            failedRelatedToken = nil
            relatedContinuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, relatedLoadGeneration == generation,
                  relatedContinuation == token else { return }
            failedRelatedToken = token
            app.showToast("Could not load more recommendations", style: .error)
        }
    }
}

// MARK: - Watch page rows

private struct WatchChapterRow: View {
    let player: PlayerController
    let chapter: Chapter
    let index: Int
    let chapters: [Chapter]
    @Environment(\.theme) private var theme

    private var isActive: Bool {
        let start = chapter.start
        let end = index + 1 < chapters.count ? chapters[index + 1].start : .greatestFiniteMagnitude
        let time = player.currentTime
        return time >= start && time < end
    }

    var body: some View {
        let active = isActive
        Button {
            player.seek(to: chapter.start, playAfter: true)
        } label: {
            HStack(spacing: 12) {
                if let thumb = chapter.thumbnail {
                    RemoteImage(url: thumb)
                        .frame(width: 86, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Text(chapter.startText)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(active ? theme.accent : theme.textSecondary)
                    .frame(width: 48, alignment: .leading)
                Text(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title)
                    .font(.system(size: 13, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? theme.accent : theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? theme.accent.opacity(0.1) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WatchActionRow: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let player: PlayerController
    let isWindowFullScreen: Bool
    @Binding var likeState: LikeKind?
    @Binding var likeBusy: Bool
    let onToggleLike: (LikeKind, String) -> Void

    private var currentVideoItem: VideoItem? {
        guard let id = player.videoID else { return nil }
        let info = player.watchInfo
        return VideoItem(
            id: id,
            title: player.originalTitle,
            channelName: info?.channel.name ?? player.channelName,
            channelID: info?.channel.id,
            channelAvatar: info?.channel.avatar,
            thumbnail: InnerTubeParser.defaultThumbnail(id),
            durationText: player.duration > 0 ? TimeFormat.duration(player.duration) : nil,
            durationSeconds: player.duration > 0 ? Int(player.duration) : nil,
            isLive: player.isLive
        )
    }

    private var isCurrentVideoSaved: Bool {
        guard let id = player.videoID else { return false }
        return app.library.playlists.contains { playlist in playlist.items.contains { $0.id == id } }
    }

    var body: some View {
        glassContainer(spacing: 9) {
            HStack(spacing: 9) {
                if let video = currentVideoItem {
                    if app.account.isSignedIn {
                        Button {
                            onToggleLike(.like, video.id)
                        } label: {
                            actionLabel(symbol: likeState == .like ? "hand.thumbsup.fill" : "hand.thumbsup",
                                        text: likeState == .like ? "Liked" : "Like", prominent: likeState == .like)
                        }
                        .buttonStyle(.plain)
                        .disabled(likeBusy)
                        .help(likeState == .like ? "Remove like" : "Like on YouTube")

                        Button {
                            onToggleLike(.dislike, video.id)
                        } label: {
                            actionLabel(symbol: likeState == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                                        text: likeState == .dislike ? "Disliked" : "Dislike", prominent: likeState == .dislike)
                        }
                        .buttonStyle(.plain)
                        .disabled(likeBusy)
                        .help(likeState == .dislike ? "Remove dislike" : "Dislike on YouTube")
                    }

                    Button {
                        app.presentSaveSheet(video)
                    } label: {
                        actionLabel(symbol: "text.badge.plus", text: isCurrentVideoSaved ? "Saved" : "Save", prominent: isCurrentVideoSaved)
                    }
                    .buttonStyle(.plain)

                    WatchShareButton(video: video, player: player) {
                        actionLabel(symbol: "link", text: "Share", prominent: false)
                    }

                    DownloadMenuButton(video: video) {
                        actionLabel(symbol: "arrow.down.circle", text: "Download", prominent: false)
                    }

                    TheaterDimmingButton(isWindowFullScreen: isWindowFullScreen)
                }
                Spacer(minLength: 0)
                if player.isLive {
                    Button {
                        app.reload()
                    } label: {
                        actionLabel(symbol: "arrow.clockwise", text: "Reload", prominent: false,
                                    reportsLeadingEdge: false)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func actionLabel(symbol: String, text: String, prominent: Bool,
                             reportsLeadingEdge: Bool = true) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .semibold))
            Text(text).font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(prominent ? Color.white : theme.textPrimary)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .glassSurface(
            in: Capsule(style: .continuous),
            tint: prominent ? theme.accent : nil,
            interactive: true,
            fallbackFill: prominent ? theme.accent : theme.chip,
            fallbackStroke: prominent ? nil : theme.hairline
        )
        .background {
            if reportsLeadingEdge {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ActionPillLeadingEdgesKey.self,
                        value: [proxy.frame(in: .named("watchDetails")).minX]
                    )
                }
            }
        }
    }
}

private struct TheaterDimmingButton: View {
    let isWindowFullScreen: Bool
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showingStrength = false
    @State private var draftDarkness: Double?

    private var isEnabled: Bool {
        app.settings.data.dynamicTheaterModeEnabled || app.settings.data.theaterDimmingEnabled
    }

    private var activeDarkness: Double {
        draftDarkness ?? app.settings.data.theaterFadeDarkness(isWindowFullScreen: isWindowFullScreen)
    }

    private func commitDarkness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        var data = app.settings.data
        data.setTheaterFadeDarkness(clamped, isWindowFullScreen: isWindowFullScreen)
        if clamped > 0.001 { data.theaterDimmingEnabled = true }
        app.settings.data = data
        draftDarkness = nil
    }

    private var darknessBinding: Binding<Double> {
        Binding(
            get: { activeDarkness },
            set: { draftDarkness = min(max($0, 0), 1) }
        )
    }

    private var dynamicTheaterModeBinding: Binding<Bool> {
        Binding(
            get: { app.settings.data.dynamicTheaterModeEnabled },
            set: { newValue in
                var data = app.settings.data
                data.dynamicTheaterModeEnabled = newValue
                app.settings.data = data
            }
        )
    }

    private var aspectRatioLockBinding: Binding<Bool> {
        Binding(
            get: { app.settings.data.dynamicTheaterAspectRatioLockEnabled },
            set: { newValue in
                var data = app.settings.data
                data.dynamicTheaterAspectRatioLockEnabled = newValue
                app.settings.data = data
            }
        )
    }

    private func toggleTheaterMode() {
        var data = app.settings.data
        data.toggleTheaterMode(isWindowFullScreen: isWindowFullScreen)
        app.settings.data = data
    }

    var body: some View {
        Button(action: toggleTheaterMode) {
            Image(systemName: "eye")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(isEnabled ? theme.accent : theme.textPrimary)
                .frame(width: 34, height: 34)
                .glassSurface(
                    in: Circle(),
                    interactive: true,
                    fallbackFill: theme.chip,
                    fallbackStroke: theme.hairline
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isEnabled
              ? "Theater mode on — click to turn off, right-click to adjust \(isWindowFullScreen ? "full-screen" : "windowed") strength"
              : "Theater mode off — click to enable dimming and Dynamic Theater Mode, right-click to adjust strength")
        .accessibilityLabel("Theater mode")
        .accessibilityValue(isEnabled ? "On" : "Off")
        .onRightClick { showingStrength = true }
        .popover(isPresented: $showingStrength, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "eye")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    Text("Theater dimming")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: 8)
                    Text("\(Int((activeDarkness * 100).rounded()))%")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary)
                }
                Text(isWindowFullScreen ? "Full-screen strength" : "Windowed strength")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                Slider(
                    value: darknessBinding,
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing, let draftDarkness {
                            commitDarkness(draftDarkness)
                        }
                    }
                )
                    .tint(theme.accent)
                    .frame(width: 208)
                Divider()
                Toggle(isOn: dynamicTheaterModeBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dynamic Theater Mode")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text(isWindowFullScreen
                             ? "Windowed mode only"
                             : "Shrink the window to the video when the pointer leaves the page")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
                Toggle(isOn: aspectRatioLockBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Aspect Ratio Lock")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Resize the shrunk window QuickTime-style, keeping the video's shape")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
                .disabled(!app.settings.data.dynamicTheaterModeEnabled)
            }
            .padding(12)
            .frame(width: 232)
            .environment(app)
            .environment(\.theme, theme)
            .tint(theme.accent)
            .preferredColorScheme(app.settings.resolvedColorScheme)
            .onDisappear {
                if let draftDarkness { commitDarkness(draftDarkness) }
            }
        }
    }
}

private struct WatchShareButton<Label: View>: View {
    let video: VideoItem
    let player: PlayerController
    @ViewBuilder var label: () -> Label
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showingOptions = false

    var body: some View {
        Button {
            showingOptions.toggle()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .help("Share")
        .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
            let time = player.currentTime
            VStack(alignment: .leading, spacing: 2) {
                option("Share at current time", detail: TimeFormat.duration(time), symbol: "clock") {
                    app.copyLink(video, at: time)
                }
                Divider()
                    .padding(.vertical, 4)
                option("Share video link", symbol: "link") {
                    app.copyLink(video)
                }
            }
            .padding(6)
            .frame(minWidth: 250)
            .environment(app)
            .environment(\.theme, theme)
            .tint(theme.accent)
            .preferredColorScheme(app.settings.resolvedColorScheme)
        }
    }

    private func option(_ title: String, detail: String? = nil, symbol: String,
                        action: @escaping () -> Void) -> some View {
        Button {
            showingOptions = false
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(theme: theme, radius: 6, horizontalPadding: 0,
                                      verticalPadding: 0, hoverFill: theme.hover))
    }
}

private struct ActionPillLeadingEdgesKey: PreferenceKey {
    static let defaultValue: [CGFloat] = []

    static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - Keyboard handling

struct KeyMonitorView: NSViewRepresentable {
    let handler: @MainActor @Sendable (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(handler: handler) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(in: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.handler = handler
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator: @unchecked Sendable {
        var handler: @MainActor @Sendable (NSEvent) -> Bool
        private weak var view: NSView?
        private var monitor: Any?

        init(handler: @escaping @MainActor @Sendable (NSEvent) -> Bool) {
            self.handler = handler
        }

        func install(in view: NSView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let box = WatchKeyEventBox(event: event)
                var handled = false
                MainActor.assumeIsolated {
                    guard let window = self.view?.window, box.event.window === window else { return }
                    handled = self.handler(box.event)
                }
                return handled ? nil : event
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Shared playback shortcuts for the watch page, Shorts and fullscreen overlay.
@MainActor
func handleWatchKey(_ event: NSEvent, app: AppState, isOverlay: Bool) -> Bool {
    if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
    if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView || responder is NSTextField { return false }

    let player = app.player
    if event.keyCode == 53 {
        if isOverlay {
            app.isFullscreenPlayer = false
            return true
        }
        return false
    }
    guard player.videoID != nil else { return false }

    switch event.keyCode {
    case 49: // Space
        if event.isARepeat { return true }
        player.togglePlayPause()
        return true
    case 123: // Left arrow
        player.skip(by: -5)
        return true
    case 124: // Right arrow
        player.skip(by: 5)
        return true
    case 125: // Down arrow
        player.setVolume(player.volume - 0.05, persist: true)
        return true
    case 126: // Up arrow
        player.setVolume(player.volume + 0.05, persist: true)
        return true
    default:
        break
    }

    guard let characters = event.charactersIgnoringModifiers?.lowercased(), let first = characters.first else { return false }
    switch first {
    case "k":
        if event.isARepeat { return true }
        player.togglePlayPause()
    case "j":
        player.skip(by: -10)
    case "l":
        player.skip(by: 10)
    case "m":
        if event.isARepeat { return true }
        player.toggleMute()
    case "f":
        if event.modifierFlags.contains(.function) { return false }
        if event.isARepeat { return true }
        app.isFullscreenPlayer.toggle()
    case "c":
        if event.isARepeat { return true }
        player.toggleCaptions()
    case "p":
        if event.isARepeat { return true }
        player.togglePictureInPicture()
    case "i":
        if event.isARepeat { return true }
        app.enterMiniPlayer()
    case "-":
        stepSpeed(player, delta: -0.25)
    case "+", "=":
        stepSpeed(player, delta: 0.25)
    case ",":
        player.seek(to: max(0, player.currentTime - 1))
    case ".":
        player.seek(to: min(player.duration > 0 ? player.duration : player.currentTime + 1, player.currentTime + 1))
    case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
        guard let digit = first.wholeNumberValue else { return false }
        if digit == 0 { player.seek(to: 0) }
        else if player.duration > 0 { player.seek(to: player.duration * Double(digit) / 10.0) }
    default:
        return false
    }
    return true
}

@MainActor
private func stepSpeed(_ player: PlayerController, delta: Double) {
    player.setSpeed(PlaybackSpeed.nearest(to: player.speed + delta))
}

/// Box for NSEvents delivered synchronously on the main thread by an event
/// monitor, letting them cross into MainActor-isolated closures under Swift 6.
fileprivate struct WatchKeyEventBox: @unchecked Sendable {
    let event: NSEvent
}
