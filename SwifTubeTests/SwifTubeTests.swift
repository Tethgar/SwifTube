import Foundation
import Testing
import AppKit
@testable import SwifTube

@Suite("SwifTube core")
struct SwifTubeCoreTests {

    // MARK: Filter encoding

    // MARK: - Endless scrolling

    @Test func endlessScrollTriggersNearBottomAndResetsFailureAwayFromBottom() {
        #expect(EndlessScroll.bottomDistance(contentOffsetY: 0, contentHeight: 1200, containerHeight: 600) == 600)
        #expect(EndlessScroll.bottomDistance(contentOffsetY: 600, contentHeight: 1200, containerHeight: 600) == 0)
        #expect(EndlessScroll.bottomDistance(contentOffsetY: 900, contentHeight: 1200, containerHeight: 600) == 0)
        #expect(EndlessScroll.bottomDistance(contentOffsetY: -120, contentHeight: 1200, containerHeight: 600) == 720)
        #expect(EndlessScroll.bottomDistance(contentOffsetY: 0, contentHeight: 300, containerHeight: 600) == 0)
        #expect(EndlessScroll.shouldTrigger(distance: EndlessScroll.threshold))
        #expect(!EndlessScroll.shouldTrigger(distance: EndlessScroll.threshold + 1))

        // Re-arming must stay reachable even when a feed's total overflow is
        // much smaller than the nominal 560pt reset threshold.
        #expect(EndlessScroll.failureResetDistance(overflow: 1000) == 500)
        #expect(EndlessScroll.failureResetDistance(overflow: 600) == 300)
        #expect(EndlessScroll.failureResetDistance(overflow: 400) == 300)
        #expect(EndlessScroll.failureResetDistance(overflow: 320) == 300)
        #expect(EndlessScroll.failureResetDistance(overflow: 301) == 281)
        #expect(EndlessScroll.failureResetDistance(overflow: 300) == nil)
        #expect(EndlessScroll.failureResetDistance(overflow: 0) == nil)
        #expect(EndlessScroll.shouldResetFailure(distance: 501, overflow: 1000))
        #expect(!EndlessScroll.shouldResetFailure(distance: 500, overflow: 1000))
        #expect(EndlessScroll.shouldResetFailure(distance: 301, overflow: 400))
        #expect(!EndlessScroll.shouldResetFailure(distance: 300, overflow: 400))
        #expect(EndlessScroll.shouldResetFailure(distance: 321, overflow: 320))
        #expect(!EndlessScroll.shouldResetFailure(distance: 300, overflow: 320))
        // Very short feeds require the footer's explicit Retry button instead
        // of relying on a scroll-away distance that can never be reached.
        #expect(!EndlessScroll.shouldResetFailure(distance: 600, overflow: 300))
    }

    @Test func searchFilterEncodingMatchesYouTubeProtobuf() {
        #expect(SearchFilter().encode() == nil)
        #expect(SearchFilter(kind: 1).encode() == "EgIQAQ==")
        #expect(SearchFilter(sort: 2).encode() == "CAI=")
        var filter = SearchFilter()
        filter.kind = 1
        filter.sort = 2
        #expect(filter.encode() != nil)
        #expect(SearchFilter(duration: 2).encode() == "EgIYAg==")
        #expect(SearchFilter(hd: true).encode() == "EgIgAQ==")
    }

    @Test func singleInstanceLockRejectsSecondAcquirerUntilReleased() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftube-lock-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("instance.lock")

        var first: SingleInstanceLock?
        if case .acquired(let lock) = SingleInstanceLock.acquire(at: url) {
            first = lock
        } else {
            Issue.record("Expected first lock acquisition to succeed")
        }
        #expect(first != nil)

        if case .alreadyHeld = SingleInstanceLock.acquire(at: url) {
            // expected: another holder owns the lock
        } else {
            Issue.record("Expected second lock acquisition to report alreadyHeld")
        }

        first = nil
        if case .acquired(let reacquired) = SingleInstanceLock.acquire(at: url) {
            _ = reacquired
        } else {
            Issue.record("Expected lock to be released after the holder went away")
        }
    }

    @Test func tabScrollRangeNormalizesOffsetsAndDetectsReachability() {
        let plain = TabScrollRange(documentHeight: 1200, viewportHeight: 600)
        #expect(plain.minimumRawY == 0)
        #expect(plain.maximumRawY == 600)
        #expect(plain.maxOffset == 600)
        #expect(plain.normalizedOffset(forRawY: 250) == 250)
        #expect(plain.normalizedOffset(forRawY: -40) == 0)
        #expect(plain.normalizedOffset(forRawY: 900) == 600)
        #expect(plain.rawOffset(forNormalized: 250) == 250)
        #expect(plain.rawOffset(forNormalized: 900) == 600)
        #expect(plain.canReach(600))
        #expect(!plain.canReach(900))
        #expect(plain.isReached(250, rawY: 250.5))
        #expect(!plain.isReached(250, rawY: 0))

        let inset = TabScrollRange(documentHeight: 1200, viewportHeight: 600, topInset: 44, bottomInset: 20)
        #expect(inset.minimumRawY == -44)
        #expect(inset.maximumRawY == 620)
        #expect(inset.maxOffset == 664)
        #expect(inset.normalizedOffset(forRawY: -44) == 0)
        #expect(inset.rawOffset(forNormalized: 0) == -44)
        #expect(inset.rawOffset(forNormalized: 100) == 56)
        #expect(inset.isReached(100, rawY: 56))

        let short = TabScrollRange(documentHeight: 300, viewportHeight: 600)
        #expect(short.maxOffset == 0)
        #expect(short.rawOffset(forNormalized: 200) == 0)
        #expect(short.canReach(0))
        #expect(!short.canReach(200))
    }

    @Test func miniPlayerExpandScrollRequiresPointerInsideMiniPlayer() {
        let bounds = NSRect(x: 0, y: 0, width: 360, height: 202.5)
        #expect(MiniPlayerExpandScrollMonitor.isPointerInside(NSPoint(x: 180, y: 100), bounds: bounds))
        #expect(MiniPlayerExpandScrollMonitor.isPointerInside(NSPoint(x: 0, y: 0), bounds: bounds))
        #expect(!MiniPlayerExpandScrollMonitor.isPointerInside(NSPoint(x: -1, y: 100), bounds: bounds))
        #expect(!MiniPlayerExpandScrollMonitor.isPointerInside(NSPoint(x: 361, y: 100), bounds: bounds))
        #expect(!MiniPlayerExpandScrollMonitor.isPointerInside(NSPoint(x: 180, y: 203), bounds: bounds))
    }

    @Test @MainActor func singleInstanceGuardSkipsTestHosts() {
        #expect(!SingleInstanceGuard.shouldEnforce)
    }

    // MARK: Minimal chrome layout

    @Test func minimalChromeIsAlwaysUsed() {
        #expect(AppSettingsData().sidebarIconsOnly)
        #expect(AppSettingsData().accentHex == 0x3B82F6)
        #expect(TopBarView.compactHeight == 36)
        #expect(TopBarView.minimalChromeAnchorHeight == 42)
        #expect(TopBarView.minimalContentTopInset == TabStripVisibility.height + TabStripVisibility.topPadding)
        #expect(HomeView.topPadding == TabStripVisibility.height + TabStripVisibility.topPadding)
        #expect(HomeView.topPadding == 44)
        #expect(TopAreaHoverMonitor.hideDelay >= 0.2 && TopAreaHoverMonitor.hideDelay <= 0.6)
    }

    // MARK: Sidebar navigation

    @Test func sidebarAutoCollapsesOnWatchAndRestoresOnLeave() {
        var state = SidebarNavigationState(visible: true)
        state.move(from: .home, to: .watch(videoID: "v1"))
        #expect(!state.visible)
        #expect(state.autoCollapsed)
        state.move(from: .watch(videoID: "v1"), to: .home)
        #expect(state.visible)
        #expect(!state.autoCollapsed)

        var hidden = SidebarNavigationState(visible: false)
        hidden.move(from: .home, to: .watch(videoID: "v1"))
        #expect(!hidden.visible)
        #expect(!hidden.autoCollapsed)
        hidden.move(from: .watch(videoID: "v1"), to: .settings(.general))
        #expect(!hidden.visible)
        #expect(!hidden.autoCollapsed)

        var reopened = SidebarNavigationState(visible: true)
        reopened.move(from: .home, to: .watch(videoID: "v1"))
        reopened.toggle()
        #expect(reopened.visible)
        #expect(!reopened.autoCollapsed)
        // A manual sidebar reveal on a watch page survives watch-to-watch
        // navigation instead of being auto-collapsed again.
        reopened.move(from: .watch(videoID: "v1"), to: .watch(videoID: "v2"))
        #expect(reopened.visible)
        #expect(!reopened.autoCollapsed)
        reopened.toggle()
        #expect(!reopened.visible)
        reopened.move(from: .watch(videoID: "v2"), to: .home)
        #expect(!reopened.visible)
        #expect(!reopened.autoCollapsed)

        var autoHidden = SidebarNavigationState(visible: true)
        autoHidden.move(from: .home, to: .watch(videoID: "v1"))
        autoHidden.move(from: .watch(videoID: "v1"), to: .watch(videoID: "v2"))
        #expect(!autoHidden.visible)
        #expect(autoHidden.autoCollapsed)
        autoHidden.move(from: .watch(videoID: "v2"), to: .home)
        #expect(autoHidden.visible)
        #expect(!autoHidden.autoCollapsed)
    }

    // MARK: Watch sidebar responsive layout

    @Test func subscriptionPillSnapsToNextActionPillOrigin() {
        let edges: [CGFloat] = [0, 156, 302, 470, 640]
        func spacing(_ channelWidth: CGFloat, edges: [CGFloat] = edges,
                     controlWidth: CGFloat = 40, rowWidth: CGFloat = 1400) -> CGFloat {
            WatchSubscriptionAlignment.spacing(
                channelWidth: channelWidth, controlWidth: controlWidth,
                rowWidth: rowWidth, actionPillLeadingEdges: edges
            )
        }
        // Channel block ends before the second pill: snap to its left edge.
        #expect(spacing(200) == 102)
        #expect(spacing(280) == 22)
        // A longer account name no longer clears the next pill and jumps right.
        #expect(spacing(291) == 179)
        #expect(spacing(100) == 56)
        // Unsorted input and fallback when no pill origin clears the account.
        #expect(spacing(291, edges: edges.reversed()) == 179)
        #expect(spacing(700) == 12)
        #expect(spacing(0) == 12)
        // A target pill that would push the control past the row is skipped.
        #expect(spacing(291, controlWidth: 100, rowWidth: 580) == 179)
        #expect(spacing(291, controlWidth: 100, rowWidth: 560) == 12)
    }

    @Test func watchSidebarSwitchesToCompactLayout() {
        #expect(WatchSidebarLayout.isCompact(contentWidth: 1131))
        #expect(WatchSidebarLayout.isCompact(contentWidth: 1199))
        #expect(!WatchSidebarLayout.isCompact(contentWidth: 1200))
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1131, isTheater: false) == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1131, isTheater: true) == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1200, isTheater: false) == WatchSidebarLayout.regularWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1440, isTheater: true) == WatchSidebarLayout.theaterWidth)
    }

    @Test func watchWideLayoutSlidesColumnsBetweenNormalAndTheater() {
        // Normal: player + details in the left column, Up Next sidebar on the right.
        let normal = WatchWideLayoutMath.frames(
            width: 1400,
            sidebarWidth: 360,
            playerHeight: 555.75,
            detailsHeight: 500,
            sidebarHeight: 630,
            isTheater: false,
            isFullScreenTheater: false
        )
        #expect(normal.player == CGRect(x: 14, y: 14, width: 988, height: 555.75))
        #expect(normal.details == CGRect(x: 14, y: 587.75, width: 988, height: 500))
        #expect(normal.sidebar == CGRect(x: 1026, y: 14, width: 360, height: 630))
        #expect(normal.totalHeight == 14 + 555.75 + 18 + 500)
        #expect(normal.background == .zero)

        // Theater: full-width player above the details and Up Next columns.
        let theater = WatchWideLayoutMath.frames(
            width: 1400,
            sidebarWidth: 370,
            playerHeight: 787.5,
            detailsHeight: 500,
            sidebarHeight: 600,
            isTheater: true,
            isFullScreenTheater: false
        )
        #expect(theater.player == CGRect(x: 0, y: 0, width: 1400, height: 787.5))
        #expect(theater.details == CGRect(x: 14, y: 809.5, width: 976, height: 500))
        #expect(theater.sidebar == CGRect(x: 1016, y: 809.5, width: 370, height: 600))
        #expect(theater.totalHeight == 809.5 + 600)
        #expect(theater.background == CGRect(x: 0, y: 787.5, width: 1400, height: 622))
        #expect(theater.details.minY > normal.details.minY)
        #expect(theater.sidebar.minY > normal.sidebar.minY)

        // Full-screen theater keeps the row backing covering the bottom inset.
        let fullScreen = WatchWideLayoutMath.frames(
            width: 1400,
            sidebarWidth: 370,
            playerHeight: 787.5,
            detailsHeight: 500,
            sidebarHeight: 600,
            isTheater: true,
            isFullScreenTheater: true
        )
        #expect(fullScreen.totalHeight == 809.5 + 600 + 40)
        #expect(fullScreen.background == CGRect(x: 0, y: 787.5, width: 1400, height: 662))
    }

    @Test func theaterPagePointerOnlyCountsNonVideoPageArea() {
        let page = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let video = CGRect(x: 0, y: 0, width: 1000, height: 562.5)
        #expect(TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 700), pageBounds: page, videoFrame: video
        ))
        // Cursor in the video still lets the page fade to black.
        #expect(!TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 200), pageBounds: page, videoFrame: video
        ))
        // Cursor outside the page/window does not hold the page awake.
        #expect(!TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: -5, y: 700), pageBounds: page, videoFrame: video
        ))
        #expect(!TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 900), pageBounds: page, videoFrame: video
        ))
        // A scrolled/offscreen video frame only excludes its visible position.
        let scrolledVideo = CGRect(x: 0, y: -400, width: 1000, height: 562.5)
        #expect(!TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 100), pageBounds: page, videoFrame: scrolledVideo
        ))
        #expect(TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 300), pageBounds: page, videoFrame: scrolledVideo
        ))
        // Before a frame is measured, the whole page counts as page.
        #expect(TheaterPagePointerPolicy.isOverPage(
            point: CGPoint(x: 300, y: 100), pageBounds: page, videoFrame: .zero
        ))
    }

    @Test func theaterPageFadeDarknessClampsAndHonorsActiveState() {
        #expect(TheaterPageFadeTiming.opacity(isFaded: false, darkness: 1) == 0)
        #expect(TheaterPageFadeTiming.opacity(isFaded: false, darkness: 0.4) == 0)
        #expect(TheaterPageFadeTiming.opacity(isFaded: true, darkness: 0.35) == 0.35)
        #expect(TheaterPageFadeTiming.opacity(isFaded: true, darkness: 0) == 0)
        #expect(TheaterPageFadeTiming.opacity(isFaded: true, darkness: 1) == 1)
        #expect(TheaterPageFadeTiming.opacity(isFaded: true, darkness: -0.2) == 0)
        #expect(TheaterPageFadeTiming.opacity(isFaded: true, darkness: 1.8) == 1)
        let defaults = AppSettingsData()
        #expect(!defaults.theaterDimmingEnabled)
        #expect(!defaults.dynamicTheaterModeEnabled)
        #expect(defaults.dynamicTheaterAspectRatioLockEnabled)
        #expect(defaults.theaterFadeDarknessWindowed == 0.0)
        #expect(defaults.theaterFadeDarknessFullScreen == 0.0)
        var dimming = defaults
        dimming.theaterDimmingEnabled = true
        dimming.theaterFadeDarknessWindowed = 0.25
        dimming.theaterFadeDarknessFullScreen = 0.75
        #expect(dimming.effectiveTheaterFadeDarkness(isWindowFullScreen: false) == 0.25)
        #expect(dimming.effectiveTheaterFadeDarkness(isWindowFullScreen: true) == 0.75)
        dimming.theaterDimmingEnabled = false
        #expect(dimming.effectiveTheaterFadeDarkness(isWindowFullScreen: false) == 0)
        #expect(dimming.effectiveTheaterFadeDarkness(isWindowFullScreen: true) == 0)
    }

    // MARK: Shorts shelf metadata

    @Test func shortsLockupReadsViewCountFromSecondRow() throws {
        let modern = try JSONValue.parse(Data(#"""
        {
          "entityId": "shorts-shelf-item-5-1Ven8-FsQ",
          "overlayMetadata": {
            "primaryText": { "content": "A Short title" },
            "secondRow": { "metadataParts": [{ "text": { "content": "27M views" } }] }
          }
        }
        """#.utf8))
        let shorts = InnerTubeParser.parseShortsLockup(modern)
        #expect(shorts?.id == "5-1Ven8-FsQ")
        #expect(shorts?.title == "A Short title")
        #expect(shorts?.viewsText == "27M views")
        #expect(shorts?.isShort == true)

        let legacy = try JSONValue.parse(Data(#"""
        {
          "entityId": "shorts-shelf-item-legacy123",
          "overlayMetadata": {
            "primaryText": { "content": "Legacy Short" },
            "secondaryText": { "content": "13M views" }
          }
        }
        """#.utf8))
        let legacyShorts = InnerTubeParser.parseShortsLockup(legacy)
        #expect(legacyShorts?.id == "legacy123")
        #expect(legacyShorts?.viewsText == "13M views")
    }

    @Test func videoAuthorOEmbedParsing() {
        #expect(VideoAuthorService.parseAuthor(Data(#"{"author_name":"Kseniia"}"#.utf8)) == "Kseniia")
        #expect(VideoAuthorService.parseAuthor(Data(#"{"author_name":"  "}"#.utf8)) == nil)
        #expect(VideoAuthorService.parseAuthor(Data("not json".utf8)) == nil)
        let url = VideoAuthorService.url(for: "5-1Ven8-FsQ")
        #expect(url != nil)
        let items = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains { $0.name == "url" && $0.value == "https://www.youtube.com/watch?v=5-1Ven8-FsQ" })
    }

    @Test func watchLayoutNarrowModeAndWindowMinimum() {
        #expect(WatchSidebarLayout.narrowThreshold == 900)
        #expect(WatchSidebarLayout.isNarrow(contentWidth: 540))
        #expect(WatchSidebarLayout.isNarrow(contentWidth: 759))
        #expect(WatchSidebarLayout.isNarrow(contentWidth: 899))
        #expect(!WatchSidebarLayout.isNarrow(contentWidth: 900))
        #expect(WatchSidebarLayout.isCompact(contentWidth: 540))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 540, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 759, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 899, isTheater: false))
        #expect(!WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 900, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 1440, isTheater: true))
        #expect(AppWindowMetrics.minWidth == 540)

        // The watch page sidebar clears the floating minimal title bar.
        #expect(TopBarView.minimalContentTopInset == 44)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: false, isFullScreenTheater: false, isNarrow: false) == 30)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: true, isFullScreenTheater: false, isNarrow: false) == 44)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: true, isFullScreenTheater: true, isNarrow: false) == 22)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: false, isFullScreenTheater: false, isNarrow: true) == 0)
        #expect(AppWindowMetrics.minHeight == 360)
    }

    @Test func fnFRoutesToAppFullScreenNotVideoFullScreen() {
        #expect(WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function]))
        #expect(WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function, .capsLock]))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: []))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function, .command]))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function, .control]))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function, .option]))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 3, modifiers: [.function, .shift]))
        #expect(!WindowFullScreenShortcut.isFnF(keyCode: 4, modifiers: [.function]))
    }

    @Test func fullScreenTheaterRoundsViewportCornersOverBlack() {
        let radius = AppWindowMetrics.resolvedViewportCornerRadius
        let blackViewport = AppWindowMetrics.usesBlackViewportBackground
        #expect(AppWindowMetrics.viewportCornerRadius == 17)

        // Full-screen theater rounds the viewport below the menu bar in both themes.
        #expect(radius(false, true, true) == AppWindowMetrics.viewportCornerRadius)
        #expect(radius(true, true, true) == AppWindowMetrics.viewportCornerRadius)

        // During a full-screen theater transition keep the page background
        // behind the transparent shell so the expanding video never exposes a
        // black backdrop. Settled full-screen theater uses black inside the
        // rounded root clip so light mode has no white antialias rim at the
        // top-left/top-right corners of the video viewport.
        #expect(!blackViewport(false, true, true, false))
        #expect(blackViewport(false, true, true, true))
        #expect(blackViewport(true, true, true, false))
        #expect(blackViewport(true, true, true, true))
        #expect(!blackViewport(false, true, false, true))

        // Existing windowed/light-full-screen behavior stays intact.
        #expect(radius(false, false, true) == AppWindowMetrics.viewportCornerRadius)
        #expect(radius(true, false, true) == 0)
        #expect(radius(false, true, false) == 0)
        #expect(radius(true, true, false) == 0)
        #expect(radius(false, false, false) == AppWindowMetrics.viewportCornerRadius)
        #expect(radius(true, false, false) == 0)
        #expect(!blackViewport(false, false, true, false))
        #expect(!blackViewport(false, false, false, false))
    }

    @Test func blackStageBackingAndCornerRadiusMatchVisualStages() {
        let blackStage = AppWindowMetrics.usesBlackStageBacking
        let radius = AppWindowMetrics.effectiveViewportCornerRadius

        // Light windowed browsing keeps the light viewport and native rounded corner.
        #expect(!blackStage(false, false, false, true, false))
        #expect(radius(false, false, false, true, false) == AppWindowMetrics.viewportCornerRadius)

        // Settled theater uses black corner backing and a square root clip so
        // SwiftUI cannot draw a light antialias hairline around round corners.
        #expect(blackStage(false, true, false, true, false))
        #expect(radius(false, true, false, true, false) == 0)
        #expect(blackStage(false, true, true, true, false))
        #expect(radius(false, true, true, true, false) == 0)

        // During the theater morph the theme background and rounded root clip stay.
        #expect(!blackStage(false, true, true, false, false))
        #expect(radius(false, true, true, false, false) == AppWindowMetrics.viewportCornerRadius)

        // Fullscreen player and dark mode always use the black full-stage backing.
        #expect(blackStage(false, false, false, false, true))
        #expect(radius(false, false, false, false, true) == 0)
        #expect(blackStage(true, false, false, true, false))
        #expect(radius(true, true, true, true, false) == 0)
    }

    @Test func watchLayoutBreakpointsStayConsistentAtEdges() {
        // Narrow/edge-to-edge switches exactly at the threshold in both modes.
        #expect(!WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 900, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 899.9, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 900, isTheater: true))
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 899, isTheater: false)
                == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1199, isTheater: true)
                == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1200, isTheater: true)
                == WatchSidebarLayout.theaterWidth)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: true, isFullScreenTheater: true,
                                                    isNarrow: true) == 0)
        #expect(WatchSidebarLayout.sidebarTopPadding(isTheater: false, isFullScreenTheater: true,
                                                    isNarrow: true) == 0)
    }

    @Test func softScrollEdgesOnlyFadeAtOverflowingEdges() {
        #expect(SoftScrollEdges.state(contentOffsetX: 0, contentInsetLeading: 0,
                                      contentSizeWidth: 700, containerWidth: 600) == .init(leading: false, trailing: true))
        #expect(SoftScrollEdges.state(contentOffsetX: 50, contentInsetLeading: 0,
                                      contentSizeWidth: 700, containerWidth: 600) == .init(leading: true, trailing: true))
        #expect(SoftScrollEdges.state(contentOffsetX: 100, contentInsetLeading: 0,
                                      contentSizeWidth: 700, containerWidth: 600) == .init(leading: true, trailing: false))
        #expect(SoftScrollEdges.state(contentOffsetX: -6, contentInsetLeading: 6,
                                      contentSizeWidth: 700, containerWidth: 600) == .init(leading: false, trailing: true))
        #expect(SoftScrollEdges.state(contentOffsetX: 0, contentInsetLeading: 0,
                                      contentSizeWidth: 500, containerWidth: 600) == .init(leading: false, trailing: false))
    }

    @Test @MainActor func middleClickTabOpeningPreferenceControlsFocus() {
        #expect(AppSettingsData().middleClickTabOpening == .focused)
        #expect(MiddleClickTabOpening.focused.label == "Focused")
        #expect(MiddleClickTabOpening.background.label == "Unfocused in background")
        #expect(MiddleClickTabOpening.focused.selectsNewTab(hasExistingTabs: true))
        #expect(!MiddleClickTabOpening.background.selectsNewTab(hasExistingTabs: true))
        #expect(MiddleClickTabOpening.background.selectsNewTab(hasExistingTabs: false))

        let defaults = UserDefaults(suiteName: "swiftube-tests-middle-click-\(UUID().uuidString)")!
        defaults.set(try! JSONEncoder().encode(["themeMode": "dark"]), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data.middleClickTabOpening == .focused)

        var settings = AppSettingsData()
        settings.middleClickTabOpening = .background
        let data = try! JSONEncoder().encode(settings)
        #expect(try! JSONDecoder().decode(AppSettingsData.self, from: data).middleClickTabOpening == .background)
    }

    @Test func browserTabMiniPlayerLandingSkipsTrailingPlayerRoutes() {
        var tab = BrowserTab(path: [.home, .search(query: "swift"), .watch(videoID: "a"), .watch(videoID: "b")],
                             cachedTitle: "Watch B")
        #expect(tab.miniPlayerLandingRoute == .search(query: "swift"))
        tab.popToMiniPlayerLandingRoute()
        #expect(tab.path == [.home, .search(query: "swift")])
        #expect(tab.cachedTitle == nil)
        #expect(tab.forwardStack == [.watch(videoID: "b"), .watch(videoID: "a")])
        #expect(tab.forwardTarget == .watch(videoID: "a"))

        var onlyWatch = BrowserTab(path: [.watch(videoID: "a")])
        #expect(onlyWatch.miniPlayerLandingRoute == nil)
        onlyWatch.popToMiniPlayerLandingRoute()
        #expect(onlyWatch.path == [.watch(videoID: "a")])

        let shortsTrail = BrowserTab(path: [.home, .shorts, .watch(videoID: "a")])
        #expect(shortsTrail.miniPlayerLandingRoute == .home)
    }

    @Test @MainActor func tabScrollMemoryKeepsOffsetsPerTabAndRoute() {
        let memory = TabScrollMemory()
        let tabA = UUID()
        let tabB = UUID()
        let aHome = TabScrollKey(tabID: tabA, route: .home)
        let aChannel = TabScrollKey(tabID: tabA, route: .channel(channelID: "UC1"))
        let bHome = TabScrollKey(tabID: tabB, route: .home)

        #expect(memory.offset(for: aHome) == 0)
        memory.setOffset(420.5, for: aHome)
        memory.setOffset(118, for: aChannel)
        memory.setOffset(75, for: bHome)
        #expect(memory.offset(for: aHome) == 420.5)
        #expect(memory.offset(for: aChannel) == 118)
        #expect(memory.offset(for: bHome) == 75)

        memory.setOffset(-30, for: aHome)
        #expect(memory.offset(for: aHome) == 0)
        memory.setOffset(.nan, for: aHome)
        #expect(memory.offset(for: aHome) == 0)
        memory.setOffset(90, for: aHome)

        memory.removeTab(tabA)
        #expect(memory.offset(for: aHome) == 0)
        #expect(memory.offset(for: aChannel) == 0)
        #expect(memory.offset(for: bHome) == 75)

        memory.setOffset(200, for: aHome)
        memory.setOffset(75, for: bHome)
        memory.removeOffsets(for: .home)
        #expect(memory.offset(for: aHome) == 0)
        #expect(memory.offset(for: bHome) == 0)
    }

    @Test func softVerticalScrollEdgesOnlyFadeAtOverflowingEdges() {
        #expect(SoftVerticalScrollEdges.state(contentOffsetY: 0, contentInsetTop: 0,
                                              contentSizeHeight: 900, containerHeight: 600) == .init(top: false, bottom: true))
        #expect(SoftVerticalScrollEdges.state(contentOffsetY: 150, contentInsetTop: 0,
                                              contentSizeHeight: 900, containerHeight: 600) == .init(top: true, bottom: true))
        #expect(SoftVerticalScrollEdges.state(contentOffsetY: 300, contentInsetTop: 0,
                                              contentSizeHeight: 900, containerHeight: 600) == .init(top: true, bottom: false))
        #expect(SoftVerticalScrollEdges.state(contentOffsetY: -6, contentInsetTop: 6,
                                              contentSizeHeight: 900, containerHeight: 600) == .init(top: false, bottom: true))
        #expect(SoftVerticalScrollEdges.state(contentOffsetY: 0, contentInsetTop: 0,
                                              contentSizeHeight: 600, containerHeight: 600) == .init(top: false, bottom: false))
    }

    @Test func sidebarIconsOnlyNarrowsSidebar() {
        let data = AppSettingsData()
        #expect(data.sidebarIconsOnly)
        #expect(SidebarLayout.width(for: data) == SidebarLayout.iconsOnlyWidth)
        var expanded = data
        expanded.sidebarIconsOnly = false
        #expect(SidebarLayout.width(for: expanded) == SidebarLayout.minimalWidth)
        #expect(SidebarLayout.iconsOnlyWidth == 80)
        #expect(SidebarLayout.iconButtonSize == 40)
        // First icon row center lines up with the Home chip bar center.
        #expect(SidebarLayout.rowsTop + SidebarLayout.iconButtonSize / 2 == HomeView.topPadding + 18)

        // Icons-only rows center their icon column beneath the yellow traffic
        // light (and under the custom full-screen one).
        #expect(AppWindowMetrics.trafficLightCenterX(isWindowFullScreen: false) == 44)
        #expect(SidebarLayout.iconsOnlyRowPadding() == (14, 6))
        #expect(AppWindowMetrics.trafficLightCenterX(isWindowFullScreen: true) == 44)
        #expect(SidebarLayout.iconsOnlyRowPadding(isWindowFullScreen: true) == (14, 6))
        let padding = SidebarLayout.iconsOnlyRowPadding()
        let rowCenter = padding.leading + SidebarLayout.iconsOnlyRowWidth / 2
        #expect(rowCenter == AppWindowMetrics.trafficLightCenterX(isWindowFullScreen: false))
        #expect(padding.leading + padding.trailing == SidebarLayout.iconsOnlyHorizontalPadding * 2)

        #expect(SettingsSection.appearance.title == "Appearance")
        #expect(!SettingsSection.allCases.contains { $0.title == "Visual Settings" })
    }

    // MARK: Browser tabs

    @Test func tabNavigationKeepsIndependentHistory() {
        var tab = BrowserTab(path: [.home])
        tab.push(.watch(videoID: "v1"), title: "Video One")
        #expect(tab.route == .watch(videoID: "v1"))
        #expect(tab.displayTitle == "Video One")
        tab.push(.channel(channelID: "c1"))
        #expect(tab.route == .channel(channelID: "c1"))
        #expect(tab.displayTitle == "Channel")
        #expect(tab.canGoBack)

        tab.goBack()
        #expect(tab.route == .watch(videoID: "v1"))
        #expect(tab.displayTitle == "Watch")
        #expect(tab.forwardTarget == .channel(channelID: "c1"))

        tab.goForward()
        #expect(tab.route == .channel(channelID: "c1"))
        #expect(!tab.canGoForward)

        tab.goBack()
        tab.push(.search(query: "swift"))
        #expect(tab.forwardTarget == nil)
        #expect(tab.route == .search(query: "swift"))

        var root = BrowserTab(path: [.home])
        #expect(root.backTarget == .home)
        root.goBack()
        #expect(root.route == .home)
        #expect(!root.canGoBack)
        #expect(root.forwardTarget == .home)
        root.goForward()
        #expect(root.route == .home)
        #expect(root.canGoBack)

        let other = BrowserTab(path: [.home])
        #expect(other.route == .home)
        #expect(other.forwardTarget == nil)

        var capped = BrowserTab(path: [])
        for index in 0..<105 {
            capped.push(.search(query: "q\(index)"))
        }
        #expect(capped.path.count == 101)
        #expect(capped.route == .search(query: "q104"))
        #expect(capped.path.first == .search(query: "q4"))
    }

    @Test func closingTabSelectsNeighbor() {
        #expect(TabClosePolicy.selectionAfterClosing(index: 0, count: 1) == nil)
        #expect(TabClosePolicy.selectionAfterClosing(index: 0, count: 2) == 0)
        #expect(TabClosePolicy.selectionAfterClosing(index: 1, count: 2) == 0)
        #expect(TabClosePolicy.selectionAfterClosing(index: 1, count: 3) == 1)
        #expect(TabClosePolicy.selectionAfterClosing(index: 2, count: 3) == 1)
        #expect(TabClosePolicy.selectionAfterClosing(index: 3, count: 3) == nil)
        #expect(TabClosePolicy.selectionAfterClosing(index: -1, count: 3) == nil)
    }

    @Test func tabStripAppearsForSingleAndMultipleTabsOnTopHover() {
        #expect(!TabStripVisibility.isAvailable(tabCount: 0, isFullScreen: false))
        #expect(TabStripVisibility.isAvailable(tabCount: 1, isFullScreen: false))
        #expect(TabStripVisibility.isAvailable(tabCount: 2, isFullScreen: false))
        #expect(!TabStripVisibility.isAvailable(tabCount: 1, isFullScreen: true))
        #expect(!TabStripVisibility.isAvailable(tabCount: 2, isFullScreen: true))
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: false))
        #expect(TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: true))
        #expect(!TabStripVisibility.isVisible(tabCount: 2, isFullScreen: false, isPointerInTopBand: false))
        #expect(TabStripVisibility.isVisible(tabCount: 2, isFullScreen: false, isPointerInTopBand: true))
        #expect(!TabStripVisibility.isVisible(tabCount: 3, isFullScreen: true, isPointerInTopBand: true))

        // Home keeps multiple tabs visible without hover, but a single tab's
        // hidden bubble leaves only the new-tab button, which waits for the
        // top-band hover just like on Shorts and other single-tab pages.
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: false, isHomePage: true))
        #expect(TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: true, isHomePage: true))
        #expect(TabStripVisibility.isVisible(tabCount: 2, isFullScreen: false, isPointerInTopBand: false, isHomePage: true))
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: false, isHomePage: false))
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: true, isPointerInTopBand: true, isHomePage: true))
        #expect(TabStripVisibility.height == 36)
        #expect(TabStripVisibility.topPadding == TabStripVisibility.horizontalPadding)
        #expect(TabStripVisibility.itemSpacing == 4)

        // Any single tab hides its bubble for every page; the new-tab button
        // then sits at the trailing edge of the strip.
        #expect(TabStripVisibility.hidesSingleTab(tabCount: 1))
        #expect(!TabStripVisibility.hidesSingleTab(tabCount: 0))
        #expect(!TabStripVisibility.hidesSingleTab(tabCount: 2))

        // Native full screen keeps traffic lights visible on Home and reveals
        // them on title-bar hover elsewhere.
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: false, isHomePage: true))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: true, isHomePage: true))
        #expect(!AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: false, isHomePage: false))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: true, isHomePage: false))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: false, isTopAreaHovering: false, isHomePage: true))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: false, isTopAreaHovering: false, isHomePage: false))
        #expect(!AppWindowMetrics.showsTrafficLightBackdrop(isDark: true, isTopAreaHovering: false))
        #expect(AppWindowMetrics.showsTrafficLightBackdrop(isDark: true, isTopAreaHovering: true))
        #expect(AppWindowMetrics.showsTrafficLightBackdrop(isDark: false, isTopAreaHovering: false))
        #expect(AppWindowMetrics.showsTrafficLightBackdrop(isDark: false, isTopAreaHovering: true))
        // Video pages collapse the sidebar: lights hide until top-band hover.
        #expect(!AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: false, isTopAreaHovering: false, isHomePage: false, isSidebarVisible: false))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: false, isTopAreaHovering: true, isHomePage: false, isSidebarVisible: false))
        #expect(AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: true, isHomePage: false, isSidebarVisible: false))
        #expect(!AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: false, isHomePage: false, isSidebarVisible: true))
        #expect(!AppWindowMetrics.showsTitleBarControls(isWindowFullScreen: true, isTopAreaHovering: false, isHomePage: true, isSidebarVisible: false))
    }

    @Test func tabStripHoverBandsUseMinimalChrome() {
        #expect(
            TabStripVisibility.hoverRevealedBand(
                restBand: TopBarView.compactHeight,
                topBarHeight: 0
            ) == TabStripVisibility.height
        )

        // Tabs stay anchored near the traffic lights regardless of sidebar
        // width/visibility or full-screen mode.
        for width in [SidebarLayout.iconsOnlyWidth, SidebarLayout.minimalWidth] {
            #expect(TabStripVisibility.leadingInset(sidebarWidth: width) == TabStripVisibility.trafficLightLeadingInset)
            #expect(TabStripVisibility.contentLeadingOffset(sidebarWidth: width) == TabStripVisibility.trafficLightLeadingInset + TabStripVisibility.horizontalPadding)
        }
        #expect(TabStripVisibility.trafficLightLeadingInset == 80)
        #expect(TabStripVisibility.contentLeadingOffset(sidebarWidth: SidebarLayout.iconsOnlyWidth) == 88)
    }

    @Test func tabTitlesFallBackToRouteNamesAndUseCachedVideoTitle() {
        #expect(TabTitleFormatter.title(for: .home, cached: nil) == "Home")
        #expect(TabTitleFormatter.title(for: .explore(ExploreCategory.all[0]), cached: nil) == "Music")
        #expect(TabTitleFormatter.title(for: .shorts, cached: nil) == "Shorts")
        #expect(TabTitleFormatter.title(for: .subscriptions, cached: nil) == "Subscriptions")
        #expect(TabTitleFormatter.title(for: .history, cached: nil) == "History")
        #expect(TabTitleFormatter.title(for: .playlists, cached: nil) == "Playlists")
        #expect(TabTitleFormatter.title(for: .localPlaylist(1), cached: nil) == "Playlist")
        #expect(TabTitleFormatter.title(for: .downloads, cached: nil) == "Downloads")
        #expect(TabTitleFormatter.title(for: .settings(.player), cached: nil) == "Player")
        #expect(TabTitleFormatter.title(for: .watch(videoID: "v1"), cached: nil) == "Watch")
        #expect(TabTitleFormatter.title(for: .watch(videoID: "v1"), cached: "  My Video  ") == "My Video")
        #expect(TabTitleFormatter.title(for: .watch(videoID: "v1"), cached: "   ") == "Watch")
        #expect(TabTitleFormatter.title(for: .channel(channelID: "c1"), cached: nil) == "Channel")
        #expect(TabTitleFormatter.title(for: .remotePlaylist(playlistID: "p1"), cached: nil) == "Playlist")
        #expect(TabTitleFormatter.title(for: .search(query: "swift"), cached: nil) == "Search: swift")
        #expect(TabTitleFormatter.title(for: .search(query: "   "), cached: nil) == "Search")

        var tab = BrowserTab(path: [.watch(videoID: "v1")], cachedTitle: "My Video")
        #expect(tab.displayTitle == "My Video")
        tab.replaceTop(.channel(channelID: "c1"))
        #expect(tab.displayTitle == "Channel")
        tab.goRoot(.settings(.appearance))
        #expect(tab.displayTitle == "Appearance")
    }

    // MARK: Gesture navigation

    @Test func swipeNavigationTrackerRequiresHorizontalGesture() {
        var tracker = SwipeNavigationTracker()
        #expect(tracker.end() == nil)
        tracker.add(horizontal: 100, vertical: 0)
        #expect(tracker.totalX == 0)

        tracker.begin()
        #expect(tracker.isTracking)
        tracker.add(horizontal: 20, vertical: 2)
        #expect(tracker.isHorizontalSwipe)
        tracker.add(horizontal: 40, vertical: 5)
        #expect(tracker.end() == .back)
        #expect(!tracker.isTracking)
        #expect(tracker.totalX == 0)

        tracker.begin()
        tracker.add(horizontal: -70, vertical: 10)
        #expect(tracker.end() == .forward)

        tracker.begin()
        tracker.add(horizontal: 80, vertical: 70)
        #expect(!tracker.isHorizontalSwipe)
        #expect(tracker.end() == nil)

        tracker.begin()
        tracker.add(horizontal: 30, vertical: 2)
        #expect(tracker.isHorizontalSwipe)
        tracker.cancel()
        #expect(tracker.end() == nil)

        tracker.begin()
        tracker.add(horizontal: 59, vertical: 0)
        #expect(tracker.end() == nil)

        tracker.begin()
        tracker.add(horizontal: 60, vertical: 50)
        #expect(tracker.end() == nil)
    }

    @Test @MainActor func swipeNavigationYieldsToOverflowingHorizontalScroller() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let horizontal = NSScrollView(frame: NSRect(x: 20, y: 100, width: 200, height: 40))
        horizontal.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 40))
        content.addSubview(horizontal)

        #expect(SwipeNavigationMonitor.containsOverflowingHorizontalScrollView(
            in: content, at: NSPoint(x: 100, y: 120)))
        #expect(!SwipeNavigationMonitor.containsOverflowingHorizontalScrollView(
            in: content, at: NSPoint(x: 300, y: 120)))

        let fitting = NSScrollView(frame: NSRect(x: 20, y: 20, width: 200, height: 40))
        fitting.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 40))
        content.addSubview(fitting)
        #expect(!SwipeNavigationMonitor.containsOverflowingHorizontalScrollView(
            in: content, at: NSPoint(x: 100, y: 40)))
    }

    @Test func shortsLayoutFitsWindowedWidthsWithoutOverflow() {
        // Typical window: card fills the height (with padding) and the info
        // panel narrows to fit alongside it.
        if case .sideBySide(let cardHeight, let infoWidth) = ShortsLayout.layout(contentWidth: 684, contentHeight: 733) {
            #expect(cardHeight == 733 - ShortsLayout.verticalPadding * 2)
            #expect(infoWidth >= ShortsLayout.minInfoWidth)
            #expect(infoWidth < ShortsLayout.maxInfoWidth)
            let cardWidth = ShortsLayout.cardWidth(forCardHeight: cardHeight)
            let total = cardWidth + infoWidth
                + ShortsLayout.compactColumnSpacing
                + ShortsLayout.compactHorizontalPadding
                + ShortsLayout.compactTrailingPadding
            #expect(abs(total - 684) < 0.01)
        } else {
            Issue.record("Expected side-by-side layout at 684pt content width")
        }

        // Full-width window keeps the tall card and the full info column.
        if case .sideBySide(let cardHeight, let infoWidth) = ShortsLayout.layout(contentWidth: 1200, contentHeight: 900) {
            #expect(cardHeight == 900 - ShortsLayout.verticalPadding * 2)
            #expect(infoWidth == ShortsLayout.maxInfoWidth)
        } else {
            Issue.record("Expected side-by-side layout in a wide window")
        }

        // When a full-height card leaves too little room for the info panel,
        // the card still fills the height but the info panel stacks below.
        if case .stacked(let cardHeight, let infoWidth) = ShortsLayout.layout(contentWidth: 555, contentHeight: 742) {
            #expect(infoWidth == 511)
            #expect(cardHeight == 742 - ShortsLayout.verticalPadding * 2)
        } else {
            Issue.record("Expected stacked layout at 555pt content width")
        }
        if case .stacked(let cardHeight, let infoWidth) = ShortsLayout.layout(contentWidth: 336, contentHeight: 727) {
            #expect(infoWidth == 292)
            #expect(cardHeight < 727 - ShortsLayout.verticalPadding * 2)
        } else {
            Issue.record("Expected stacked layout at 336pt content width")
        }
    }

    @Test func shortsSwipeTrackerMapsVerticalSwipesToNavigation() {
        var tracker = VerticalSwipeTracker()
        #expect(tracker.end() == nil)
        tracker.add(horizontal: 0, vertical: -100)
        #expect(tracker.totalY == 0)

        tracker.begin()
        #expect(tracker.isTracking)
        tracker.add(horizontal: 4, vertical: -30)
        #expect(tracker.isVerticalSwipe)
        tracker.add(horizontal: 8, vertical: -40)
        #expect(tracker.end() == .next)
        #expect(!tracker.isTracking)

        tracker.begin()
        tracker.add(horizontal: -5, vertical: 70)
        #expect(tracker.end() == .previous)

        tracker.begin()
        tracker.add(horizontal: 80, vertical: 60)
        #expect(!tracker.isVerticalSwipe)
        #expect(tracker.end() == nil)

        tracker.begin()
        tracker.add(horizontal: 2, vertical: -40)
        #expect(tracker.end() == nil)
    }

    @Test func pullToRefreshTrackerRequiresTopPullRelease() {
        var tracker = PullToRefreshTracker()
        tracker.begin(atTop: false)
        tracker.add(vertical: 100)
        #expect(tracker.progress == 0)
        var ended = tracker.end()
        #expect(!ended)

        tracker.begin(atTop: true)
        tracker.add(vertical: 32)
        #expect(abs(tracker.progress - 0.5) < 0.0001)
        #expect(!tracker.isTriggered)
        ended = tracker.end()
        #expect(!ended)
        #expect(!tracker.isTracking)

        tracker.begin(atTop: true)
        tracker.add(vertical: 80)
        #expect(tracker.progress == 1)
        #expect(tracker.isTriggered)
        ended = tracker.end()
        #expect(ended)
        #expect(!tracker.isTracking)

        // Reversing past the starting point cancels progress.
        tracker.begin(atTop: true)
        tracker.add(vertical: 40)
        tracker.add(vertical: -50)
        #expect(tracker.progress == 0)
        ended = tracker.end()
        #expect(!ended)

        tracker.begin(atTop: true)
        tracker.add(vertical: 100)
        tracker.cancel()
        #expect(tracker.progress == 0)
        ended = tracker.end()
        #expect(!ended)
    }

    // MARK: Scrub bar chapter lookup

    @Test func scrubBarChapterLookupMatchesHoveredTime() {
        let chapters = [
            Chapter(title: "Intro", start: 0, thumbnail: nil),
            Chapter(title: "Middle", start: 120, thumbnail: nil),
            Chapter(title: "End", start: 300, thumbnail: nil),
        ]
        #expect(PlayerScrubBar.chapter(at: 0, in: chapters)?.title == "Intro")
        #expect(PlayerScrubBar.chapter(at: 119.9, in: chapters)?.title == "Intro")
        #expect(PlayerScrubBar.chapter(at: 120, in: chapters)?.title == "Middle")
        #expect(PlayerScrubBar.chapter(at: 299.9, in: chapters)?.title == "Middle")
        #expect(PlayerScrubBar.chapter(at: 300, in: chapters)?.title == "End")
        #expect(PlayerScrubBar.chapter(at: 500, in: chapters)?.title == "End")
        #expect(PlayerScrubBar.chapter(at: -1, in: chapters) == nil)
        #expect(PlayerScrubBar.chapter(at: 10, in: []) == nil)
        let lateStart = [Chapter(title: "After intro", start: 15, thumbnail: nil)]
        #expect(PlayerScrubBar.chapter(at: 10, in: lateStart) == nil)
    }

    @Test func scrubBarTooltipFormatsPreviewTime() {
        #expect(PlayerScrubBar.previewTimeText(fraction: 0, duration: 120) == "0:00")
        #expect(PlayerScrubBar.previewTimeText(fraction: 0.5, duration: 120) == "1:00")
        #expect(PlayerScrubBar.previewTimeText(fraction: 1, duration: 3723.9) == "1:02:03")
        #expect(PlayerScrubBar.previewTimeText(fraction: 1.5, duration: 60) == "1:00")
        #expect(PlayerScrubBar.previewTimeText(fraction: -1, duration: 60) == "0:00")
        #expect(PlayerScrubBar.previewTimeText(fraction: nil, duration: 60) == nil)
        #expect(PlayerScrubBar.previewTimeText(fraction: 0.5, duration: 0) == nil)
        #expect(PlayerScrubBar.previewTimeText(fraction: 0.5, duration: .nan) == nil)
    }

    @Test func scrubBarPreviewRequestBuckets() {
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0, duration: 120) == 0)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.5, duration: 120) == 60)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.25, duration: 10) == 2.5)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.253, duration: 10) == 2.5)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.26, duration: 10) == 2.5)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.28, duration: 10) == 3)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: -1, duration: 10) == 0)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 2, duration: 10) == 10)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: nil, duration: 10) == nil)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.5, duration: 0) == nil)
        #expect(PlayerScrubBar.previewRequestSeconds(fraction: 0.5, duration: .nan) == nil)
    }

    @Test func storyboardSpecParsingAndTileMapping() throws {
        let base = "https://i.ytimg.com/sb/abc/storyboard3_L$L/$N.jpg?sqp=xyz"
        let spec = "\(base)|48#27#100#10#10#0#default#rs$A|80#45#128#10#10#5000#M$M#rs$B|160#90#128#5#5#5000#M$M#rs$C"
        let levels = StreamResolver.parseStoryboardSpec(spec)
        #expect(levels.count == 2)
        #expect(levels[0].level == 1)
        #expect(levels[0].tileWidth == 80 && levels[0].tileHeight == 45)
        #expect(levels[1].level == 2)
        #expect(levels[1].columns == 5 && levels[1].rows == 5 && levels[1].intervalMs == 5000)
        let preferred = StoryboardLevel.preferred(from: levels)
        #expect(preferred?.level == 2)
        #expect(preferred?.framesPerSheet == 25)
        #expect(preferred?.sheetCount == 6)
        #expect(preferred?.frameIndex(at: 0) == 0)
        #expect(preferred?.frameIndex(at: 4.9) == 0)
        #expect(preferred?.frameIndex(at: 5.0) == 1)
        #expect(preferred?.frameIndex(at: -5) == 0)
        #expect(preferred?.frameIndex(at: .nan) == 0)
        #expect(preferred?.frameIndex(at: 10_000) == 127)
        #expect(preferred?.sheetIndex(forFrame: 127) == 5)
        #expect(preferred?.tileIndex(forFrame: 127) == 2)
        #expect(preferred?.sheetURL(sheetIndex: 123)?.absoluteString
                == "https://i.ytimg.com/sb/abc/storyboard3_L2/M5.jpg?sqp=xyz&sigh=rs$C")

        let high = StoryboardLevel(baseURL: base, level: 3, tileWidth: 480, tileHeight: 270,
                                   frameCount: 10, columns: 5, rows: 2, intervalMs: 5000,
                                   nameTemplate: "M$M", signature: "rs$H")
        #expect(StoryboardLevel.preferred(from: [high])?.level == 3)
        #expect(StoryboardLevel.preferred(from: []) == nil)
        let invalid = StoryboardLevel(baseURL: "https://example.com/no-placeholders", level: 0,
                                      tileWidth: 160, tileHeight: 90, frameCount: 10, columns: 5,
                                      rows: 2, intervalMs: 5000, nameTemplate: "M$M", signature: "")
        #expect(StoryboardLevel.preferred(from: [invalid]) == nil)

        let json = try JSONValue.parse(Data(#"""
        {"storyboards":{"playerStoryboardSpecRenderer":{"spec":"\#(spec)"}}}
        """#.utf8))
        #expect(StreamResolver.parseStoryboards(from: json).count == 2)
        #expect(StreamResolver.parseStoryboardSpec("").isEmpty)
    }

    @Test func scrubBarHeatmapSmoothingAndVisibility() {
        let markers = [
            HeatMarker(start: 0, duration: 20, intensity: 0),
            HeatMarker(start: 20, duration: 20, intensity: 1),
            HeatMarker(start: 40, duration: 20, intensity: 0.2),
        ]
        let points = PlayerScrubBar.smoothHeatmapPoints(markers, duration: 60)
        #expect(points.count == 5)
        #expect(points.first?.x == 0)
        #expect(points.last?.x == 1)
        #expect(points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
        #expect(abs(points[1].x - 10.0 / 60.0) < 0.0001)
        #expect(abs(points[1].y - 0.25) < 0.0001)
        #expect(abs(points[2].y - 0.64) < 0.0001)
        #expect(abs(points[3].y - 0.40) < 0.0001)

        let single = PlayerScrubBar.smoothHeatmapPoints(
            [HeatMarker(start: 5, duration: 5, intensity: 0.3)],
            duration: 20
        )
        #expect(single.count == 3)
        #expect(single.first?.x == 0 && single.last?.x == 1)
        #expect(single.allSatisfy { abs($0.y - 0.3) < 0.0001 })
        #expect(PlayerScrubBar.smoothHeatmapPoints([], duration: 60).isEmpty)
        #expect(PlayerScrubBar.smoothHeatmapPoints(markers, duration: 0).isEmpty)

        #expect(PlayerScrubBar.shouldShowHeatmap(isActive: true, isEnabled: true, duration: 60, markers: markers))
        #expect(!PlayerScrubBar.shouldShowHeatmap(isActive: false, isEnabled: true, duration: 60, markers: markers))
        #expect(!PlayerScrubBar.shouldShowHeatmap(isActive: true, isEnabled: false, duration: 60, markers: markers))
        #expect(!PlayerScrubBar.shouldShowHeatmap(isActive: true, isEnabled: true, duration: 0, markers: markers))
        #expect(!PlayerScrubBar.shouldShowHeatmap(isActive: true, isEnabled: true, duration: 60, markers: []))

        if let paths = PlayerScrubBar.heatmapPaths(points: points, size: CGSize(width: 200, height: 36)) {
            let strokeBounds = paths.stroke.boundingRect
            let fillBounds = paths.fill.boundingRect
            #expect(strokeBounds.minX >= -0.01 && strokeBounds.maxX <= 200.01)
            #expect(strokeBounds.minY >= -0.01 && strokeBounds.maxY <= 36.01)
            #expect(fillBounds.minX >= -0.01 && fillBounds.maxX <= 200.01)
            #expect(fillBounds.minY >= -0.01 && abs(fillBounds.maxY - 36) < 0.01)
        } else {
            Issue.record("Expected heatmap paths for a valid canvas")
        }
        #expect(PlayerScrubBar.heatmapPaths(points: [], size: CGSize(width: 200, height: 36)) == nil)
    }

    // MARK: Signed-in playback helpers

    @Test func ytDlpStreamHelpersFormatCookiesAndParseOutput() throws {
        let cookies = ["SID": "sid-value", "SAPISID": "sapi-value"]
        let contents = YtDlpStreamOutput.cookieFileContents(cookies: cookies)
        #expect(contents.hasPrefix("# Netscape HTTP Cookie File\n"))
        #expect(contents.contains(".youtube.com\tTRUE\t/\tTRUE\t2147483647\tSAPISID\tsapi-value"))
        #expect(contents.contains(".youtube.com\tTRUE\t/\tTRUE\t2147483647\tSID\tsid-value"))
        #expect(contents.split(separator: "\n").count == 3)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftube-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cookieURL = try YtDlpStreamOutput.writeCookieFile(cookies: cookies, in: directory)
        #expect(cookieURL.lastPathComponent.hasPrefix("swiftube-cookies-"))
        #expect((try String(contentsOf: cookieURL, encoding: .utf8)) == contents)
        let attributes = try FileManager.default.attributesOfItem(atPath: cookieURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let arguments = YtDlpStreamOutput.arguments(cookiePath: cookieURL.path, videoID: "vid123")
        #expect(arguments.contains("--cookies"))
        #expect(arguments.contains(cookieURL.path))
        #expect(arguments.last == "https://www.youtube.com/watch?v=vid123")

        let parsed = YtDlpStreamOutput.parse("640\n360\n25\nhttps://cdn.example/video.mp4\n")
        #expect(parsed?.url == "https://cdn.example/video.mp4")
        #expect(parsed?.width == 640)
        #expect(parsed?.height == 360)
        #expect(parsed?.fps == 25)
        #expect(parsed?.dynamicRange == "")
        let hdrParsed = YtDlpStreamOutput.parse("3840\n2160\n60\nHDR10\nav01.0.13M.10\nhttps://cdn.example/hdr.mp4\n")
        #expect(hdrParsed?.url == "https://cdn.example/hdr.mp4")
        #expect(hdrParsed?.width == 3840)
        #expect(hdrParsed?.height == 2160)
        #expect(hdrParsed?.fps == 60)
        #expect(hdrParsed?.dynamicRange == "HDR10")
        #expect(hdrParsed?.codec == "av01.0.13M.10")
        let missing = YtDlpStreamOutput.parse("NA\nNA\nNA\nhttps://cdn.example/video.mp4")
        #expect(missing?.width == 0)
        #expect(missing?.fps == 0)
        #expect(YtDlpStreamOutput.parse("no stream here") == nil)

        let hdrQuality = DownloadQuality.bestHDR
        #expect(DownloadQuality.allCases.contains(.bestHDR))
        #expect(hdrQuality.ffmpegSelector.contains("dynamic_range^=HDR"))
        #expect(hdrQuality.muxedSelector.contains("dynamic_range^=HDR"))
    }

    @Test @MainActor func playbackAuthUsesActiveAccountCredential() async {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let browserManager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let browserAuth = await browserManager.playbackAuth()
        if case .browser(let cookies)? = browserAuth {
            #expect(cookies["SID"] == "sid-value")
            #expect(cookies["SAPISID"] == "sapi-value")
        } else {
            Issue.record("Expected browser playback auth")
        }

        let tvJSON = """
        {"active":{"tv":{"_0":{"accessToken":"tv-token","refreshToken":"refresh-token","expiresAt":9999999999,"account":{"name":"TV User","handle":null,"avatar":null}}}},"saved":[]}
        """
        let tvManager = AccountManager(credentials: MemoryCredentialStore(initial: Data(tvJSON.utf8)))
        let tvAuth = await tvManager.playbackAuth()
        if case .tv(let token)? = tvAuth {
            #expect(token == "tv-token")
        } else {
            Issue.record("Expected TV playback auth")
        }

        let signedOut = AccountManager(credentials: MemoryCredentialStore())
        let signedOutAuth = await signedOut.playbackAuth()
        if case nil = signedOutAuth {
        } else {
            Issue.record("Signed-out manager should not provide playback auth")
        }

        // Watch-history pings must never attach session cookies to another host.
        let rejected = await browserManager.sendWatchHistoryPing(
            url: URL(string: "https://example.com/api/stats/watchtime?docid=x")!,
            videoID: "dQw4w9WgXcQ", auth: browserAuth!
        )
        #expect(!rejected)
    }

    // MARK: Time helpers

    @Test func durationFormattingAndParsing() {
        #expect(TimeFormat.parseDuration("1:02:03") == 3723)
        #expect(TimeFormat.parseDuration("4:03") == 243)
        #expect(TimeFormat.parseDuration("live") == nil)
        #expect(TimeFormat.duration(3723) == "1:02:03")
        #expect(TimeFormat.duration(243) == "4:03")
        #expect(TimeFormat.duration(0) == "0:00")
        #expect(TimeFormat.duration(3723.9) == "1:02:03")
    }

    @Test func relativeTimes() {
        let day = 86_400
        #expect(TimeFormat.relativeSeconds("3 days ago") == 3 * day)
        #expect(TimeFormat.relativeSeconds("Streamed 2 weeks ago") == 14 * day)
        #expect(TimeFormat.relativeSeconds("17y") == 17 * 365 * day)
        #expect(TimeFormat.relativeSeconds("2mo") == 60 * day)
        #expect(TimeFormat.relativeSeconds("5 minutes ago") == 300)
        #expect(TimeFormat.relativeSeconds("5m") == 300)
        #expect(TimeFormat.relativeSeconds("il y a 1 m.") == 30 * day)
        #expect(TimeFormat.relativeSeconds("vor 3 Tagen") == 3 * day)
        #expect(TimeFormat.relativeSeconds("20 часов назад") == 20 * 3600)
        #expect(TimeFormat.relativeSeconds("1.2M views") == nil)
        #expect(TimeFormat.relativeSeconds("450 watching") == nil)
        #expect(TimeFormat.relativeSeconds("21\u{00a0}M") == nil)
        #expect(TimeFormat.relativeSeconds("Ed Sheeran") == nil)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TimeFormat.relativeFromTimestamp(1_800_000_000 - 3 * day, now: now) == "3 days ago")
        #expect(TimeFormat.compactNumber(1_234_567) == "1.2M")
        #expect(TimeFormat.parseCount("27K") == 27_000)
        #expect(TimeFormat.parseCount("Like") == nil)
    }

    @Test func youtubeURLParsing() {
        #expect(InnerTubeParser.parseYouTubeURL("https://youtu.be/dQw4w9WgXcQ?t=1") == .video("dQw4w9WgXcQ"))
        #expect(InnerTubeParser.parseYouTubeURL("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123") == .videoInPlaylist(videoID: "dQw4w9WgXcQ", playlistID: "PL123"))
        #expect(InnerTubeParser.parseYouTubeURL("https://youtu.be/dQw4w9WgXcQ?list=PL123") == .videoInPlaylist(videoID: "dQw4w9WgXcQ", playlistID: "PL123"))
        #expect(InnerTubeParser.parseYouTubeURL("https://www.youtube.com/shorts/oImytUi5y-w") == .video("oImytUi5y-w"))
        #expect(InnerTubeParser.parseYouTubeURL("https://www.youtube.com/playlist?list=PLBCF2DAC6FFB574DE") == .playlist("PLBCF2DAC6FFB574DE"))
        #expect(InnerTubeParser.parseYouTubeURL("https://www.youtube.com/channel/UCsBjURrPoezykLs9EqgamOA") == .channel("UCsBjURrPoezykLs9EqgamOA"))
        #expect(InnerTubeParser.parseYouTubeURL("https://example.com/watch?v=dQw4w9WgXcQ") == nil)
        #expect(InnerTubeParser.parseYouTubeURL("how to make coffee") == nil)
        // Scheme-less links pasted into the top bar must still open directly.
        #expect(InnerTubeParser.parseYouTubeURL("youtube.com/watch?v=dQw4w9WgXcQ") == .video("dQw4w9WgXcQ"))
        #expect(InnerTubeParser.parseYouTubeURL("www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123") == .videoInPlaylist(videoID: "dQw4w9WgXcQ", playlistID: "PL123"))
        #expect(InnerTubeParser.parseYouTubeURL("youtu.be/dQw4w9WgXcQ?t=1") == .video("dQw4w9WgXcQ"))
        #expect(InnerTubeParser.parseYouTubeURL("youtube.com/shorts/oImytUi5y-w") == .video("oImytUi5y-w"))

        #expect(AppState.validatedYouTubeLink("https://www.youtube.com/watch?v=dQw4w9WgXcQ")?.host == "www.youtube.com")
        #expect(AppState.validatedYouTubeLink("https://youtu.be/dQw4w9WgXcQ?t=1")?.host == "youtu.be")
        #expect(AppState.validatedYouTubeLink("http://music.youtube.com/watch?v=dQw4w9WgXcQ") != nil)
        #expect(AppState.validatedYouTubeLink("ftp://www.youtube.com/watch?v=dQw4w9WgXcQ") == nil)
        #expect(AppState.validatedYouTubeLink("https://example.com/watch?v=dQw4w9WgXcQ") == nil)
        #expect(AppState.validatedYouTubeLink("https://notyoutube.com/watch?v=dQw4w9WgXcQ") == nil)
        #expect(AppState.validatedYouTubeLink("   ") == nil)
    }

    // MARK: JSON traversal

    @Test func jsonValueHelpers() throws {
        let json = try JSONValue.parse(Data(#"{"a":{"b":[{"c":"hello"},{"c":"world"}]},"title":{"runs":[{"text":"Hi "},{"text":"there"}]}}"#.utf8))
        #expect(json.pointer("/a/b/1/c")?.stringValue == "world")
        #expect(json.find("c")?.stringValue == "hello")
        #expect(json.findAll("c").compactMap(\.stringValue) == ["hello", "world"])
        #expect(json["title"]?.text == "Hi there")
        #expect(json.pointer("/missing/x") == nil)
    }

    @Test func feedFilterChipsParseWebsiteSuggestions() throws {
        let classic = try JSONValue.parse(Data(#"""
        {
          "contents": { "richGridRenderer": { "header": { "feedFilterChipBarRenderer": { "contents": [
            { "chipCloudChipRenderer": { "text": { "simpleText": "All" }, "navigationEndpoint": { "continuationCommand": { "token": "tok-all" } }, "isSelected": true } },
            { "chipCloudChipRenderer": { "text": { "runs": [{ "text": "Podcasts" }] }, "navigationEndpoint": { "continuationCommand": { "token": "tok-pod" } }, "isSelected": false } },
            { "chipCloudChipRenderer": { "text": { "simpleText": "Your custom feed" }, "navigationEndpoint": { "continuationCommand": { "token": "custom-token" } }, "isSelected": false } }
          ] } } } }
        }
        """#.utf8))
        let classicChips = InnerTubeParser.parseFeedChips(classic)
        #expect(classicChips.map(\.title) == ["All", "Podcasts"])
        #expect(classicChips.map(\.token) == ["tok-all", "tok-pod"])
        #expect(classicChips.first?.selected == true)

        let modern = try JSONValue.parse(Data(#"""
        {
          "onResponseReceivedEndpoints": [{ "reloadContinuationItemsCommand": { "continuationItems": [
            { "chipViewModel": { "text": "All", "selected": true, "tapCommand": { "innertubeCommand": { "continuationCommand": { "token": "all-2" } } } } },
            { "chipViewModel": { "text": "Computer Hardware", "selected": false, "tapCommand": { "innertubeCommand": { "continuationCommand": { "token": "hw-2" } } } } }
          ] } }]
        }
        """#.utf8))
        let modernChips = InnerTubeParser.parseFeedChips(modern)
        #expect(modernChips.map(\.title) == ["All", "Computer Hardware"])
        #expect(modernChips.map(\.token) == ["all-2", "hw-2"])
    }

    // MARK: Feed parsing

    @Test func collectsVideosAndSkipsAds() throws {
        let json = try JSONValue.parse(Data(#"""
        {
          "contents": [
            { "videoRenderer": {
                "videoId": "dQw4w9WgXcQ",
                "title": { "runs": [{ "text": "A real video" }] },
                "ownerText": { "runs": [{ "text": "Real Channel", "navigationEndpoint": { "browseEndpoint": { "browseId": "UCreal" } } }] },
                "lengthText": { "simpleText": "3:33" },
                "shortViewCountText": { "simpleText": "1.2M views" },
                "publishedTimeText": { "simpleText": "2 days ago" },
                "thumbnail": { "thumbnails": [ { "url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hq720.jpg", "width": 720, "height": 404 } ] }
            }},
            { "adSlotRenderer": { "fulfillmentContent": { "lockupViewModel": { "contentId": "adVid000001", "contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "metadata": { "lockupMetadataViewModel": { "title": { "content": "Buy now" } } } } } } },
            { "lockupViewModel": {
                "contentId": "abc12345678",
                "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "contentImage": { "thumbnailViewModel": {
                    "image": { "sources": [{ "url": "https://i.ytimg.com/vi/abc12345678/hq720.jpg", "width": 720, "height": 404 }] },
                    "overlays": [{ "thumbnailOverlayBadgeViewModel": { "thumbnailBadges": [{ "thumbnailBadgeViewModel": { "text": "12:34" } }] } }]
                }},
                "metadata": { "lockupMetadataViewModel": {
                    "title": { "content": "Lockup title" },
                    "metadata": { "contentMetadataViewModel": { "metadataRows": [
                        { "metadataParts": [
                            { "text": { "content": "Lockup Channel" }, "leadingAccessory": { "avatar": {} }, "title": { "commandRuns": [{ "onTap": { "innertubeCommand": { "browseEndpoint": { "browseId": "UCchannel" } } } }] } },
                            { "text": { "content": "45K views" } },
                            { "text": { "content": "5 hours ago" } }
                        ] }
                    ] } }
                }}
            }},
            { "videoRenderer": { "videoId": "adVid000004", "title": { "simpleText": "Sponsored" }, "badges": [{ "metadataBadgeRenderer": { "style": "BADGE_STYLE_TYPE_AD", "label": "Ad" } }] } },
            { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "next-page-token" } } } }
          ]
        }
        """#.utf8))
        let page = InnerTubeParser.collectItems(json)
        let videos = page.items.compactMap(\.video)
        #expect(videos.map(\.id) == ["dQw4w9WgXcQ", "abc12345678"])
        let first = videos[0]
        #expect(first.title == "A real video")
        #expect(first.channelName == "Real Channel")
        #expect(first.channelID == "UCreal")
        #expect(first.durationSeconds == 213)
        #expect(first.viewsText == "1.2M views")
        #expect(first.publishedText == "2 days ago")
        #expect(first.publishedTimestamp != nil)
        #expect(!first.isLive)
        let lockup = videos[1]
        #expect(lockup.title == "Lockup title")
        #expect(lockup.durationText == "12:34")
        #expect(lockup.viewsText == "45K views")
        #expect(lockup.publishedText == "5 hours ago")
        #expect(lockup.channelID == "UCchannel")
        #expect(page.continuation == "next-page-token")
    }

    @Test func liveBadgesAndLockupPlaylists() throws {
        let live = try JSONValue.parse(Data(#"{"videoRenderer":{"videoId":"liveVid0001","title":{"simpleText":"Live now"},"badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_LIVE_NOW","label":"LIVE"}}],"thumbnail":{"thumbnails":[{"url":"//i.ytimg.com/vi/liveVid0001/hqdefault.jpg","width":480,"height":360}]}}}"#.utf8))
        let video = InnerTubeParser.collectItems(live).items.compactMap(\.video).first
        #expect(video?.isLive == true)
        #expect(video?.thumbnail == "https://i.ytimg.com/vi/liveVid0001/hqdefault.jpg")

        let playlist = try JSONValue.parse(Data(#"{"lockupViewModel":{"contentId":"PL123","contentType":"LOCKUP_CONTENT_TYPE_PLAYLIST","contentImage":{"thumbnailViewModel":{"image":{"sources":[{"url":"https://example.com/p.jpg","width":720,"height":404}]},"overlays":[{"thumbnailOverlayBadgeViewModel":{"thumbnailBadges":[{"thumbnailBadgeViewModel":{"text":"25 videos"}}]}}]}},"metadata":{"lockupMetadataViewModel":{"title":{"content":"My Playlist"},"metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"Creator"},"title":{"commandRuns":[{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCcreator"}}}}]}}]}]}},"image":{"decoratedAvatarViewModel":{"rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCcreator"}}}}}}}}}}}"#.utf8))
        let first = InnerTubeParser.collectItems(playlist).items.first
        guard case .playlist(let item) = first else {
            Issue.record("Expected a playlist item")
            return
        }
        #expect(item.id == "PL123")
        #expect(item.title == "My Playlist")
        #expect(item.channelID == "UCcreator")
        #expect(item.videoCountText == "25 videos")
    }

    @Test func chaptersFromDescription() {
        let description = """
        In this video:
        0:00 Introduction
        1:30 - Setting things up
        (3:05) The main demo
        5:10 Wrap-up
        """
        let chapters = InnerTubeParser.chaptersFromDescription(description)
        #expect(chapters.count == 4)
        #expect(chapters[0].start == 0)
        #expect(chapters[1].title == "Setting things up")
        #expect(chapters[1].start == 90)
        #expect(InnerTubeParser.chaptersFromDescription("0:00 only one").isEmpty)
    }

    @Test func watchInfoParsesMostReplayedHeatmap() throws {
        let json = try JSONValue.parse(Data(#"""
        {
          "contents": { "twoColumnWatchNextResults": {} },
          "engagementPanels": [
            { "macroMarkersListEntity": { "markersList": {
              "markerType": "MARKER_TYPE_CHAPTERS",
              "markers": [{ "startMillis": "0", "durationMillis": "1000", "intensityScoreNormalized": "1" }]
            } } },
            { "macroMarkersListEntity": { "markersList": {
              "markerType": "MARKER_TYPE_HEATMAP",
              "markers": [
                { "startMillis": "0", "durationMillis": "15000", "intensityScoreNormalized": "0.25" },
                { "startMillis": 15000, "durationMillis": 15000, "intensityScoreNormalized": 1 }
              ]
            } } }
          ]
        }
        """#.utf8))
        let info = InnerTubeParser.parseWatchInfo(json, videoID: "heatmapVid", requestedPlaylistID: nil)
        #expect(info.heatmap == [
            HeatMarker(start: 0, duration: 15, intensity: 0.25),
            HeatMarker(start: 15, duration: 15, intensity: 1),
        ])
    }

    @Test func commentsFromEntityPayloads() throws {
        let json = try JSONValue.parse(Data(#"""
        {
          "frameworkUpdates": { "entityBatchUpdate": { "mutations": [
            { "entityKey": "commentKey", "payload": { "commentEntityPayload": {
                "properties": { "commentId": "c1", "content": { "content": "Great video!" }, "publishedTime": "2 hours ago" },
                "author": { "displayName": "Alice", "avatarThumbnailUrl": "https://example.com/a.jpg", "isCreator": true, "isVerified": true },
                "toolbar": { "likeCountLiked": "15", "likeCountNotliked": "14", "replyCount": "2" }
            }}},
            { "entityKey": "stateKey", "payload": { "engagementToolbarStateEntityPayload": { "likeState": "TOOLBAR_LIKE_STATE_LIKED", "heartState": "HEART_STATE_HEARTED" } }}
          ]}},
          "onResponseReceivedEndpoints": [{ "reloadContinuationItemsCommand": { "continuationItems": [
            { "commentsHeaderRenderer": { "countText": { "runs": [{ "text": "42 Comments" }] } } },
            { "commentThreadRenderer": {
                "commentViewModel": { "commentViewModel": { "commentKey": "commentKey", "toolbarStateKey": "stateKey" } },
                "replies": { "commentRepliesRenderer": { "contents": [{ "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "replies-token" } } } }] } }
            }},
            { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "more-comments" } } } }
          ]}}]
        }
        """#.utf8))
        let page = InnerTubeParser.parseComments(json)
        #expect(page.comments.count == 1)
        #expect(page.countText == "42 Comments")
        #expect(page.continuation == "more-comments")
        let comment = page.comments[0]
        #expect(comment.id == "c1")
        #expect(comment.author == "Alice")
        #expect(comment.text == "Great video!")
        #expect(comment.likes == "15")
        #expect(comment.replyCount == "2")
        #expect(comment.isCreator)
        #expect(comment.hearted)
        #expect(comment.repliesToken == "replies-token")
    }

    // MARK: HLS & captions

    @Test func hlsVariantParsingAndDeduplication() {
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:URI="audio.m3u8",TYPE=AUDIO,GROUP-ID="a",NAME="English",DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="avc1.64002a,mp4a.40.2"
        v1080.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="avc1.64002a,mp4a.40.2"
        v1080high.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720,FRAME-RATE=30,CODECS="avc1.64001f,mp4a.40.2"
        https://cdn.example.com/v720.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=7000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="vp09.02.51.10"
        v1080hdr.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=18000000,RESOLUTION=3840x2160,FRAME-RATE=60,CODECS="hvc1.2.4.L150.B0"
        v2160.m3u8
        """
        let variants = StreamResolver.parseVariants(master, masterURL: "https://manifest.example.com/master.m3u8")
        #expect(variants.map(\.label) == ["2160p60", "1080p60 HDR", "1080p60", "720p"])
        let best1080 = variants.first { $0.label == "1080p60" }
        #expect(best1080?.url == "https://manifest.example.com/v1080high.m3u8")
        #expect(best1080?.bandwidth == 8_000_000)
        #expect(best1080?.isHDR == false)
        let hdr1080 = variants.first { $0.label == "1080p60 HDR" }
        #expect(hdr1080?.url == "https://manifest.example.com/v1080hdr.m3u8")
        #expect(hdr1080?.isHDR == true)
        #expect(hdr1080?.videoCodec == "vp09.02.51.10")
        #expect(variants.last?.url == "https://cdn.example.com/v720.m3u8")
        #expect(StreamResolver.qualityClass(width: 1920, height: 960) == 1080)
        #expect(StreamResolver.qualityClass(width: 1080, height: 1920) == 1080)
        #expect(StreamResolver.isHDRCodecs("vp09.02.51.10"))
        #expect(StreamResolver.isHDRCodecs("av01.0.12M.10.0.110.09.16.09.0"))
        #expect(StreamResolver.isHDRCodecs("dvh1.08.06"))
        #expect(!StreamResolver.isHDRCodecs("avc1.64002a"))
        #expect(!StreamResolver.isHDRCodecs("hvc1.2.4.L150.B0"))
    }

    @Test func hlsVariantParsingHonorsHDRRangeAndCodecLabels() {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=12000000,RESOLUTION=3840x2160,FRAME-RATE=60,CODECS="vp09.00.51.08,mp4a.40.2",VIDEO-RANGE=SDR
        sdr-vp9.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=16000000,RESOLUTION=3840x2160,FRAME-RATE=60,CODECS="vp09.02.51.10,mp4a.40.2",VIDEO-RANGE=PQ
        hdr10.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=15000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="hvc1.2.4.L150.B0,mp4a.40.2",VIDEO-RANGE=HLG
        hlg.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="av01.0.09M.10.0.110.09.16.09.0",VIDEO-RANGE=PQ
        av1-hdr10.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="avc1.64002a,mp4a.40.2",VIDEO-RANGE=SDR
        avc-sdr.m3u8
        """
        let variants = StreamResolver.parseVariants(master, masterURL: "https://manifest.example.com/master.m3u8")
        #expect(variants.map(\.label) == ["2160p60 HDR", "2160p60", "1080p60 HDR", "1080p60"])
        // Both HDR and SDR 4K renditions survive even though they share
        // resolution and frame rate; SDR VP9 stays SDR because VIDEO-RANGE=SDR.
        #expect(variants[0].url == "https://manifest.example.com/hdr10.m3u8")
        #expect(variants[0].isHDR && variants[0].videoCodec == "vp09.02.51.10")
        #expect(variants[1].url == "https://manifest.example.com/sdr-vp9.m3u8")
        #expect(!variants[1].isHDR)
        // At 1080p60 HDR, HEVC wins the codec preference over AV1.
        #expect(variants[2].url == "https://manifest.example.com/hlg.m3u8")
        #expect(variants.filter { $0.height == 1080 && $0.isHDR }.count == 1)
        #expect(variants[3].url == "https://manifest.example.com/avc-sdr.m3u8")
    }

    @Test func masterPlaylistFilteringKeepsAudioAndDropsVP9CodecAttribute() throws {
        let master = """
        #EXTM3U
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English",DEFAULT=YES,URI="audio/en.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Spanish",URI="https://cdn.example.com/audio/es.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=16000000,RESOLUTION=3840x2160,FRAME-RATE=60,CODECS="vp09.02.51.10,mp4a.40.2",VIDEO-RANGE=PQ,AUDIO="aac"
        variants/hdr.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="avc1.64002a,mp4a.40.2",VIDEO-RANGE=SDR,AUDIO="aac"
        https://cdn.example.com/variants/sdr.m3u8
        """
        let normalized = StreamResolver.normalizedMasterPlaylist(master, baseURL: "https://manifest.example.com/master.m3u8")
        #expect(normalized.contains("URI=\"https://manifest.example.com/audio/en.m3u8\""))
        #expect(normalized.contains("https://manifest.example.com/variants/hdr.m3u8"))
        let variants = StreamResolver.parseVariants(normalized, masterURL: "https://manifest.example.com/master.m3u8")
        let hdr = try #require(variants.first { $0.isHDR })
        let sdr = try #require(variants.first { !$0.isHDR })

        let hdrOnly = try #require(StreamResolver.filteredMasterPlaylist(normalized, variants: [hdr]))
        #expect(hdrOnly.contains("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aac\",NAME=\"English\",DEFAULT=YES,URI=\"https://manifest.example.com/audio/en.m3u8\""))
        #expect(hdrOnly.contains("https://manifest.example.com/variants/hdr.m3u8"))
        #expect(!hdrOnly.contains("sdr.m3u8"))
        #expect(!hdrOnly.contains("CODECS="))
        #expect(hdrOnly.contains("VIDEO-RANGE=PQ"))
        #expect(hdrOnly.contains("RESOLUTION=3840x2160"))

        let sdrOnly = try #require(StreamResolver.filteredMasterPlaylist(normalized, variants: [sdr]))
        #expect(sdrOnly.contains("CODECS=\"avc1.64002a,mp4a.40.2\""))
        #expect(sdrOnly.contains("https://cdn.example.com/variants/sdr.m3u8"))
        #expect(!sdrOnly.contains("hdr.m3u8"))
        #expect(StreamResolver.filteredMasterPlaylist(normalized, variants: []) == nil)
    }

    @Test func playbackVariantSelectionPrefersHDRWhenEligible() throws {
        let hevcSDR = VideoVariant(url: "sdr4k", width: 3840, height: 2160, fps: 60, bandwidth: 20_000_000,
                                   codecs: "hvc1.2.4.L150.B0", label: "2160p60", isHDR: false,
                                   videoCodec: "hvc1")
        let vp9HD = VideoVariant(url: "hdr1080", width: 1920, height: 1080, fps: 60, bandwidth: 8_000_000,
                                 codecs: "vp09.02.41.10", label: "1080p60 HDR", isHDR: true,
                                 videoCodec: "vp09.02.41.10")
        let vp9HDR4K = VideoVariant(url: "hdr4k", width: 3840, height: 2160, fps: 60, bandwidth: 32_000_000,
                                    codecs: "vp09.02.51.10", label: "2160p60 HDR", isHDR: true,
                                    videoCodec: "vp09.02.51.10")
        let all = [vp9HDR4K, hevcSDR, vp9HD]
        let mac27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        let mac26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)

        let autoHDR = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: nil, preferHDR: true, hdrDisplayEligible: true, osVersion: mac27))
        #expect(autoHDR.isHDR)
        #expect(autoHDR.selectedVariantID == nil)
        #expect(autoHDR.variants.map(\.url) == ["hdr4k", "hdr1080"])

        // No HDR display, HDR preference off, or a Mac that cannot decode VP9
        // falls back to the SDR rendition in Auto.
        let sdrDisplay = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: nil, preferHDR: true, hdrDisplayEligible: false, osVersion: mac27))
        #expect(!sdrDisplay.isHDR)
        #expect(sdrDisplay.variants.map(\.url) == ["sdr4k"])
        let prefOff = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: nil, preferHDR: false, hdrDisplayEligible: true, osVersion: mac27))
        #expect(prefOff.variants.map(\.url) == ["sdr4k"])
        let oldOS = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: nil, preferHDR: true, hdrDisplayEligible: true, osVersion: mac26))
        #expect(oldOS.variants.map(\.url) == ["sdr4k"])

        // Default-quality ceiling narrows the HDR pool and records the cap.
        let capped = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: nil, preferHDR: true, hdrDisplayEligible: true,
            defaultQualityHeight: 1080, respectDefaultQuality: true, osVersion: mac27))
        #expect(capped.isHDR)
        #expect(capped.selectedVariantID == "hdr1080")
        #expect(capped.variants.map(\.url) == ["hdr1080"])

        // A quality group offering both AV1 and VP9 HDR keeps a decodable
        // alternative: on M3 macOS 27 AV1 is fine, on pre-M3 macOS 27 VP9 is
        // retained, and on macOS 26 (no VP9) hardware AV1 is retained.
        let av1HDR = VideoVariant(url: "av1", width: 1920, height: 1080, fps: 60, bandwidth: 6_000_000,
                                  codecs: "av01.0.09M.10", label: "1080p60 HDR", isHDR: true,
                                  videoCodec: "av01.0.09m.10")
        let vp9HDR = VideoVariant(url: "vp9", width: 1920, height: 1080, fps: 60, bandwidth: 7_000_000,
                                  codecs: "vp09.02.41.10", label: "1080p60 HDR", isHDR: true,
                                  videoCodec: "vp09.02.41.10")
        let mixedMaster = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="av01.0.09M.10",VIDEO-RANGE=PQ
        https://cdn.example.com/av1.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=7000000,RESOLUTION=1920x1080,FRAME-RATE=60,CODECS="vp09.02.41.10",VIDEO-RANGE=PQ
        https://cdn.example.com/vp9.m3u8
        """
        let m3 = StreamResolver.parseVariants(mixedMaster, masterURL: "https://manifest.example.com/master.m3u8",
                                              osVersion: mac27, av1Supported: true)
        #expect(m3.map(\.url) == ["https://cdn.example.com/av1.m3u8"])
        let preM3 = StreamResolver.parseVariants(mixedMaster, masterURL: "https://manifest.example.com/master.m3u8",
                                                 osVersion: mac27, av1Supported: false)
        #expect(preM3.map(\.url) == ["https://cdn.example.com/vp9.m3u8"])
        let mac26HardwareAV1 = StreamResolver.parseVariants(mixedMaster, masterURL: "https://manifest.example.com/master.m3u8",
                                                            osVersion: mac26, av1Supported: true)
        #expect(mac26HardwareAV1.map(\.url) == ["https://cdn.example.com/av1.m3u8"])
        #expect(!av1HDR.videoCodec.isEmpty && !vp9HDR.videoCodec.isEmpty)

        // When no HDR rendition fits under the default cap, the closest
        // (lowest) HDR rendition is pinned instead of leaving Auto uncapped.
        let capFallback = try #require(StreamResolver.selectPlaybackVariants(
            [vp9HDR4K, hevcSDR], manual: nil, preferHDR: true, hdrDisplayEligible: true,
            defaultQualityHeight: 720, respectDefaultQuality: true,
            osVersion: mac27, av1Supported: true))
        #expect(capFallback.variants.map(\.url) == ["hdr4k"])
        #expect(capFallback.selectedVariantID == "hdr4k")

        // Explicit manual picks override Auto, and unsupported manual codecs
        // are rejected instead of producing an unplayable item.
        let manualSDR = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: hevcSDR, preferHDR: true, hdrDisplayEligible: true, osVersion: mac27))
        #expect(!manualSDR.isHDR)
        #expect(manualSDR.selectedVariantID == "sdr4k")
        #expect(manualSDR.variants.map(\.url) == ["sdr4k"])
        let manualHDR = try #require(StreamResolver.selectPlaybackVariants(
            all, manual: vp9HDR4K, preferHDR: false, hdrDisplayEligible: false, osVersion: mac27))
        #expect(manualHDR.isHDR)
        #expect(manualHDR.selectedVariantID == "hdr4k")
        #expect(StreamResolver.selectPlaybackVariants(
            all, manual: vp9HDR4K, preferHDR: true, hdrDisplayEligible: true, osVersion: mac26) == nil)
    }

    @Test func variantPlaybackGatingAndFormatHDRDetection() throws {
        let vp9 = VideoVariant(url: "v1", width: 3840, height: 2160, fps: 60, bandwidth: 30_000_000,
                               codecs: "vp09.02.51.10", label: "2160p60 HDR", isHDR: true,
                               videoCodec: "vp09.02.51.10")
        #expect(StreamResolver.isVariantPlayable(vp9, osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)))
        #expect(!StreamResolver.isVariantPlayable(vp9, osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)))
        let hevc = VideoVariant(url: "v2", width: 3840, height: 2160, fps: 60, bandwidth: 20_000_000,
                                codecs: "hvc1.2.4.L150.B0", label: "2160p60 HDR", isHDR: true,
                                videoCodec: "hvc1")
        #expect(StreamResolver.isVariantPlayable(hevc, osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)))

        let hdrJSON = try JSONValue.parse(Data(#"{"mimeType":"video/mp4; codecs=\"av01.0.13M.10.0.110.09.16.09.0\"","qualityLabel":"2160p60 HDR","dynamicRange":"HDR10","colorInfo":{"transferCharacteristics":"COLOR_TRANSFER_CHARACTERISTICS_SMPTEST2084"}}"#.utf8))
        #expect(StreamResolver.isHDRFormat(hdrJSON))
        let sdrJSON = try JSONValue.parse(Data(#"{"mimeType":"video/mp4; codecs=\"avc1.64002A\"","qualityLabel":"1080p60","dynamicRange":"SDR","colorInfo":{"transferCharacteristics":"COLOR_TRANSFER_CHARACTERISTICS_BT709"}}"#.utf8))
        #expect(!StreamResolver.isHDRFormat(sdrJSON))
        #expect(StreamResolver.isHDRMetadata(dynamicRange: "HDR10+", codecs: "av01.0.13M.10"))
        #expect(StreamResolver.isHDRMetadata(dynamicRange: "HLG", codecs: "hvc1.2.4.L150.B0"))
        #expect(StreamResolver.isHDRMetadata(dynamicRange: "", qualityLabel: "2160p60 HDR"))
        #expect(StreamResolver.videoCodec(fromMimeType: "video/mp4; codecs=\"av01.0.13M.10.0.110.09.16.09.0, mp4a.40.2\"") == "av01.0.13m.10.0.110.09.16.09.0")
        #expect(StreamResolver.videoCodec(fromCodecString: "mp4a.40.2, hvc1.2.4.L150.B0") == "hvc1.2.4.l150.b0")
    }

    @Test func playerDetailsExtractsCaptionsAndMetadata() throws {
        let json = try JSONValue.parse(Data(#"""
        {
          "videoDetails": { "videoId": "dQw4w9WgXcQ", "title": "Never Gonna Give You Up", "author": "Rick Astley", "channelId": "UCuAXFkgsw1L7xaCfnd5JJOw", "lengthSeconds": "213", "isLive": false },
          "captions": { "playerCaptionsTracklistRenderer": { "captionTracks": [
            { "baseUrl": "https://www.youtube.com/api/timedtext?v=x&lang=en&fmt=srv3", "languageCode": "en", "name": { "simpleText": "English" } },
            { "baseUrl": "https://www.youtube.com/api/timedtext?v=x&lang=es&fmt=srv3", "languageCode": "es", "name": { "runs": [{ "text": "Spanish" }] }, "kind": "asr" }
          ] } }
        }
        """#.utf8))
        let details = StreamResolver.playerDetails(from: json, fallbackID: "dQw4w9WgXcQ")
        #expect(details.title == "Never Gonna Give You Up")
        #expect(details.lengthSeconds == 213)
        #expect(details.captions.count == 2)
        #expect(details.captions[0].url == "https://www.youtube.com/api/timedtext?v=x&lang=en&fmt=vtt")
        #expect(details.captions[1].auto)
        #expect(details.captions[1].name == "Spanish")
    }

    @Test func captionVTTIsCleanedForOverlay() {
        let vtt = """
        WEBVTT
        Kind: captions
        Language: en

        00:00:00.160 --> 00:00:03.359 align:start position:0%
        hello<00:00:00.720><c> guys</c> &amp; welcome

        00:00:03.359 --> 00:00:03.369 align:start position:0%
        hello guys &amp; welcome

        00:00:03.369 --> 00:00:06.000 align:start position:0%
        to<00:00:03.800><c> the</c><00:00:04.000><c> show</c>
        """
        let cues = CaptionParser.parseVTT(vtt)
        #expect(cues.count == 2)
        #expect(cues[0].start == 0.16)
        #expect(cues[0].end == 3.369)
        #expect(cues[0].text == "hello guys & welcome")
        #expect(cues[1].text == "to the show")
        #expect(CaptionParser.parseTime("01:02:03.500") == 3723.5)
        #expect(CaptionParser.parseTime("00:05.000") == 5.0)
    }

    // MARK: Services helpers

    @Test func deArrowThumbnailSelection() throws {
        let locked = try JSONValue.parse(Data(#"{"thumbnails":[{"timestamp":12,"votes":5,"locked":false,"original":false},{"timestamp":45.12,"votes":1,"locked":true,"original":false},{"timestamp":3,"votes":9,"locked":false,"original":false}]}"#.utf8))
        #expect(DeArrowService.thumbnailTime(locked) == 45.12)
        let originalWins = try JSONValue.parse(Data(#"{"thumbnails":[{"original":true,"votes":4,"locked":true},{"timestamp":30,"votes":1}]}"#.utf8))
        #expect(DeArrowService.thumbnailTime(originalWins) == nil)
        let random = try JSONValue.parse(Data(#"{"thumbnails":[],"randomTime":0.25,"videoDuration":200}"#.utf8))
        #expect(DeArrowService.thumbnailTime(random) == 50)
        let tooEarly = try JSONValue.parse(Data(#"{"thumbnails":[{"timestamp":0,"votes":3,"original":false},{"timestamp":20.5,"votes":1,"original":false}]}"#.utf8))
        #expect(DeArrowService.thumbnailTime(tooEarly) == 20.5)
    }

    @Test func deArrowBrandingParsingAndDisplayResolution() throws {
        let entry = try JSONValue.parse(Data(#"""
        {"titles":[{"title":"ORIGINAL","original":true,"votes":99},{"title":"Clickbait >cleaned","original":false,"votes":3,"locked":false},{"title":"Locked >title","original":false,"votes":1,"locked":true}],"thumbnails":[{"timestamp":45.12,"votes":5,"locked":false,"original":false}],"randomTime":0.5,"videoDuration":200}
        """#.utf8))
        let branding = DeArrowService.parseBranding(entry)
        // The first accepted community title wins; ">" placeholders are stripped.
        #expect(branding?.title == "Clickbait cleaned")
        #expect(branding?.thumbnailTime == 45.12)

        // Only a downvoted title, "keep original" thumbnail and no usable random frame: nothing to replace.
        let nothing = try JSONValue.parse(Data(#"{"titles":[{"title":"Downvoted","original":false,"votes":-2}],"thumbnails":[{"original":true,"votes":4,"locked":true}]}"#.utf8))
        #expect(DeArrowService.parseBranding(nothing) == nil)

        // Resolution honors the settings: replacements on, then off.
        var settings = AppSettingsData()
        settings.dearrowTitles = true
        settings.dearrowThumbnails = true
        let resolved = DeArrowBranding(title: "De-clickbaited", thumbnailTime: 12.5)
        #expect(DeArrowService.resolvedTitle(original: "CLICKBAIT!!!", branding: resolved, settings: settings) == "De-clickbaited")
        let thumb = DeArrowService.resolvedThumbnail(original: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg", videoID: "dQw4w9WgXcQ", branding: resolved, settings: settings)
        #expect(thumb.url == "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=dQw4w9WgXcQ&time=12.5")
        #expect(thumb.fallback == "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")

        settings.dearrowTitles = false
        settings.dearrowThumbnails = false
        #expect(DeArrowService.resolvedTitle(original: "Original", branding: resolved, settings: settings) == "Original")
        let plain = DeArrowService.resolvedThumbnail(original: "https://i.ytimg.com/x.jpg", videoID: "dQw4w9WgXcQ", branding: resolved, settings: settings)
        #expect(plain.url == "https://i.ytimg.com/x.jpg")
        #expect(plain.fallback == nil)

        // No DeArrow frame: YouTube's thumbnail is kept and no fallback is needed.
        let noFrame = DeArrowBranding(title: "Title only", thumbnailTime: nil)
        let kept = DeArrowService.resolvedThumbnail(original: "https://i.ytimg.com/x.jpg", videoID: "dQw4w9WgXcQ", branding: noFrame, settings: AppSettingsData())
        #expect(kept.url == "https://i.ytimg.com/x.jpg")
        #expect(kept.fallback == nil)
        #expect(DeArrowService.resolvedTitle(original: "Original", branding: nil, settings: AppSettingsData()) == "Original")
    }

    @Test func sponsorBlockHelpers() {
        #expect(SponsorBlockService.hashPrefix("dQw4w9WgXcQ").count == 4)
        #expect(SponsorBlockService.hashPrefix("dQw4w9WgXcQ") == SponsorBlockService.hashPrefix("dQw4w9WgXcQ"))
        #expect(SponsorBlockService.percentEncode("[\"sponsor\",\"intro\"]") == "%5B%22sponsor%22%2C%22intro%22%5D")
        #expect(SponsorCategory.colorHex(for: "sponsor") == 0x00D400)
        #expect(SponsorCategory.displayName(for: "poi_highlight") == "Highlight")
    }

    @Test func contentFiltersHideUnwantedVideos() {
        let settings = AppSettingsData()
        var watched = Set<String>()
        let videos = [
            VideoItem(id: "shortVid001", title: "A short", thumbnail: "", isShort: true),
            VideoItem(id: "liveVid0001", title: "Live news", thumbnail: "", isLive: true),
            VideoItem(id: "normalVid01", title: "Cooking pasta", channelName: "Chef", thumbnail: ""),
            VideoItem(id: "blockedVid1", title: "SPOILER alert", channelName: "Movies", thumbnail: ""),
        ]
        let defaults = ContentFilter.filter(videos, settings: settings, watched: watched)
        #expect(defaults.count == 4)
        var filtered = settings
        filtered.hideShorts = true
        filtered.hideLive = true
        filtered.blockedKeywords = ["spoiler"]
        #expect(ContentFilter.filter(videos, settings: filtered, watched: watched).map(\.id) == ["normalVid01"])
        watched.insert("normalVid01")
        filtered = settings
        filtered.hideWatched = true
        #expect(ContentFilter.filter(videos, settings: filtered, watched: watched).map(\.id) == ["shortVid001", "liveVid0001", "blockedVid1"])
    }

    @Test func blockedKeywordsAreCaseInsensitiveAndIsolatedPerCall() {
        var settings = AppSettingsData()
        settings.blockedKeywords = ["  SPOILER ", "", "   "]
        let videos = [
            VideoItem(id: "a1", title: "A spoiler alert", channelName: "Chan", thumbnail: ""),
            VideoItem(id: "a2", title: "Cooking", channelName: "Spoiler Chef", thumbnail: ""),
            VideoItem(id: "a3", title: "Safe title", channelName: "Safe", thumbnail: ""),
        ]
        #expect(ContentFilter.filter(videos, settings: settings, watched: []).map(\.id) == ["a3"])

        let clean = AppSettingsData()
        #expect(ContentFilter.filter(videos, settings: clean, watched: []).map(\.id) == ["a1", "a2", "a3"])
        #expect(ContentFilter.allows(videos[0], settings: clean, watched: []))

        var watchedSettings = AppSettingsData()
        watchedSettings.hideWatched = true
        #expect(ContentFilter.filter(videos, settings: watchedSettings, watched: ["a2"]).map(\.id) == ["a1", "a3"])

        let items: [FeedItem] = [
            .video(videos[0]),
            .channel(ChannelItem(id: "c")),
            .playlist(PlaylistItem(id: "p")),
            .video(videos[2]),
        ]
        #expect(ContentFilter.filter(items, settings: settings, watched: []).map(\.id) == ["c-c", "p-p", "v-a3"])
    }

    // MARK: JSON parsing

    @Test func jsonValueParseHandlesPrimitivesFragmentsAndNesting() throws {
        #expect(try JSONValue.parse(Data("true".utf8)) == .bool(true))
        #expect(try JSONValue.parse(Data("false".utf8)) == .bool(false))
        #expect(try JSONValue.parse(Data("1".utf8)) == .number(1))
        #expect(try JSONValue.parse(Data("1.5".utf8)) == .number(1.5))
        #expect(try JSONValue.parse(Data("null".utf8)) == .null)
        #expect(try JSONValue.parse(Data("\"hello\"".utf8)) == .string("hello"))
        #expect(try JSONValue.parse(Data("123".utf8)) == .number(123))

        let nested = try JSONValue.parse(Data(#"{"a":[1,true,null,{"b":"c"}],"d":{"e":2.5}}"#.utf8))
        #expect(nested["a"]?[0]?.intValue == 1)
        #expect(nested["a"]?[1]?.boolValue == true)
        #expect(nested["a"]?[1]?.intValue == nil, "booleans are not numbers")
        #expect(nested["a"]?[2]?.isNull == true)
        #expect(nested.pointer("/a/3/b")?.stringValue == "c")
        #expect(nested["d"]?["e"]?.doubleValue == 2.5)
        #expect(nested.pointer("/missing") == nil)

        do {
            _ = try JSONValue.parse(Data("not json".utf8))
            Issue.record("Invalid JSON should throw")
        } catch {}
        do {
            _ = try JSONValue.parse(Data())
            Issue.record("Empty data should throw")
        } catch {}
    }

    // MARK: Stream cache

    @Test func streamCacheCapsEntriesAndExpiresByTTL() async {
        let cache = StreamCache(ttl: 0.12, maxEntries: 2)
        func info(_ id: String, live: Bool = false) -> StreamInfo {
            StreamInfo(videoID: id, isLive: live, hlsURL: "https://example.com/\(id).m3u8", source: "test")
        }
        await cache.put("v1", info: info("v1"))
        await cache.put("v2", info: info("v2"))
        let gotV1 = await cache.get("v1")
        #expect(gotV1?.videoID == "v1")
        await cache.put("v3", info: info("v3"))
        let evicted = await cache.get("v1")
        #expect(evicted == nil, "oldest entry is evicted when over capacity")
        let keptV2 = await cache.get("v2")
        let keptV3 = await cache.get("v3")
        #expect(keptV2?.videoID == "v2")
        #expect(keptV3?.videoID == "v3")

        await cache.put("live", info: info("live", live: true))
        let live = await cache.get("live")
        #expect(live == nil, "live streams are never cached")

        try? await Task.sleep(for: .milliseconds(300))
        let expiredV2 = await cache.get("v2")
        let expiredV3 = await cache.get("v3")
        #expect(expiredV2 == nil, "entries expire after the TTL")
        #expect(expiredV3 == nil, "entries expire after the TTL")

        await cache.put("fresh", info: info("fresh"))
        await cache.remove("fresh")
        let removed = await cache.get("fresh")
        #expect(removed == nil, "forced refreshes discard the stale cached manifest")
    }
}

@Suite("Stale stream recovery")
struct StreamRecoveryTests {
    @Test func stallDetectorTimesOutWithoutProgress() {
        var detector = StreamStallDetector()
        let start = Date(timeIntervalSince1970: 1000)
        #expect(detector.update(playbackTime: 10, wantsPlayback: true, now: start, timeout: 8)
                == .stalled(elapsed: 0))
        let stillStalled = detector.update(playbackTime: 10.01, wantsPlayback: true,
                                           now: start.addingTimeInterval(7.9), timeout: 8)
        guard case .stalled(let elapsed) = stillStalled else {
            Issue.record("Expected stalled before timeout")
            return
        }
        #expect(abs(elapsed - 7.9) < 0.001)
        #expect(detector.update(playbackTime: 10.01, wantsPlayback: true,
                                now: start.addingTimeInterval(8), timeout: 8) == .timedOut)
    }

    @Test func stallDetectorRequiresMeaningfulProgressAndTracksHealthyDuration() {
        var detector = StreamStallDetector()
        let start = Date(timeIntervalSince1970: 2000)
        #expect(detector.update(playbackTime: 0, wantsPlayback: true, now: start, timeout: 8)
                == .stalled(elapsed: 0))
        // Sub-epsilon jitter is not playback progress.
        #expect(detector.update(playbackTime: 0.04, wantsPlayback: true,
                                now: start.addingTimeInterval(1), timeout: 8)
                == .stalled(elapsed: 1))
        #expect(detector.update(playbackTime: 0.1, wantsPlayback: true,
                                now: start.addingTimeInterval(2), timeout: 8)
                == .progressing(healthyDuration: 0))
        #expect(detector.update(playbackTime: 0.6, wantsPlayback: true,
                                now: start.addingTimeInterval(3), timeout: 8)
                == .progressing(healthyDuration: 1))
        // Stalling clears the healthy streak and starts a fresh stall timer.
        #expect(detector.update(playbackTime: 0.6, wantsPlayback: true,
                                now: start.addingTimeInterval(4), timeout: 8)
                == .stalled(elapsed: 0))
        #expect(detector.update(playbackTime: 0.7, wantsPlayback: true,
                                now: start.addingTimeInterval(5), timeout: 8)
                == .progressing(healthyDuration: 0))
    }

    @Test func stallDetectorPausedOrResetStateStartsFresh() {
        var detector = StreamStallDetector()
        let start = Date(timeIntervalSince1970: 3000)
        _ = detector.update(playbackTime: 5, wantsPlayback: true, now: start, timeout: 8)
        #expect(detector.update(playbackTime: 5, wantsPlayback: false,
                                now: start.addingTimeInterval(20), timeout: 8) == .idle)
        #expect(detector.update(playbackTime: 5, wantsPlayback: true,
                                now: start.addingTimeInterval(21), timeout: 8)
                == .stalled(elapsed: 0))
        detector.reset()
        #expect(detector.update(playbackTime: 5, wantsPlayback: true,
                                now: start.addingTimeInterval(30), timeout: 8)
                == .stalled(elapsed: 0))
    }

    @Test func recoveryPolicyBoundsCyclesAndShortensWakeTimeout() {
        #expect(StreamRecoveryPolicy.canStartRefreshCycle(completedCycles: 0))
        #expect(StreamRecoveryPolicy.canStartRefreshCycle(completedCycles: 1))
        #expect(!StreamRecoveryPolicy.canStartRefreshCycle(completedCycles: 2))
        let wake = Date(timeIntervalSince1970: 4000)
        let wakeEnd = wake.addingTimeInterval(StreamRecoveryPolicy.wakeWindow)
        #expect(StreamRecoveryPolicy.timeout(now: wake, wakeWindowEndsAt: wakeEnd)
                == StreamRecoveryPolicy.wakeStallTimeout)
        #expect(StreamRecoveryPolicy.timeout(now: wakeEnd.addingTimeInterval(1), wakeWindowEndsAt: wakeEnd)
                == StreamRecoveryPolicy.stallTimeout)
        #expect(StreamRecoveryPolicy.wakeStallTimeout < StreamRecoveryPolicy.stallTimeout)
        #expect(StreamRecoveryPolicy.itemReadyTimeout > 0)
    }

    @Test func externalPauseOnlyClearsIntentOutsideInternalTransitions() {
        #expect(PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: true, pendingAutoplayAfterSeek: false,
            isApplyingPendingSeek: false, hasPendingSeek: false, itemReady: true
        ))
        // Internal player.pause() calls during item replacement/recovery must
        // keep playback intent so the next item resumes.
        #expect(!PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: false, pendingAutoplayAfterSeek: false,
            isApplyingPendingSeek: false, hasPendingSeek: false, itemReady: true
        ))
        #expect(!PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: true, pendingAutoplayAfterSeek: true,
            isApplyingPendingSeek: false, hasPendingSeek: false, itemReady: true
        ))
        #expect(!PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: true, pendingAutoplayAfterSeek: false,
            isApplyingPendingSeek: true, hasPendingSeek: false, itemReady: true
        ))
        #expect(!PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: true, pendingAutoplayAfterSeek: false,
            isApplyingPendingSeek: false, hasPendingSeek: true, itemReady: true
        ))
        // An item failure also pauses AVPlayer, but stale-stream recovery must
        // retain intent and resume playback instead of installing a paused item.
        #expect(!PlaybackIntentPolicy.shouldClearExternalPause(
            recoveryIdle: true, pendingAutoplayAfterSeek: false,
            isApplyingPendingSeek: false, hasPendingSeek: false, itemReady: false
        ))
    }

    @Test func matchingVariantPreservesManualQualityAcrossRefresh() {
        func variant(_ url: String, height: Int, fps: Int, bandwidth: Int,
                     hdr: Bool = false, codec: String = "avc1") -> VideoVariant {
            VideoVariant(url: url, width: height * 16 / 9, height: height, fps: fps,
                         bandwidth: bandwidth, codecs: codec, label: "\(height)p",
                         isHDR: hdr, videoCodec: codec)
        }
        let previous = variant("old", height: 1080, fps: 60, bandwidth: 4_000_000)
        let sameHeight30 = variant("new-30", height: 1080, fps: 30, bandwidth: 9_000_000)
        let exact = variant("new-60", height: 1080, fps: 60, bandwidth: 3_000_000)
        let hdr = variant("new-hdr", height: 1080, fps: 60, bandwidth: 9_000_000, hdr: true)
        let match = StreamResolver.matchingVariant(for: previous,
                                                   in: [sameHeight30, hdr, exact])
        #expect(match?.url == "new-60", "same quality, fps and codec wins despite lower bitrate")

        let fallback = StreamResolver.matchingVariant(for: previous,
                                                      in: [hdr, sameHeight30])
        #expect(fallback?.url == "new-30", "falls back to highest-bitrate same-height SDR variant")
        #expect(StreamResolver.matchingVariant(for: previous,
                                               in: [variant("720", height: 720, fps: 60, bandwidth: 2_000_000)])
                == nil)
        #expect(StreamResolver.matchingVariant(for: nil, in: [exact]) == nil)
    }
}

@Suite("Display sleep prevention")
@MainActor
struct DisplaySleepPreventionTests {
    private final class ActivityToken: NSObject {}

    @Test func holdsOneActivityOnlyWhilePlaybackIsActive() {
        var begins = 0
        var ends = 0
        var reasons: [String] = []
        let token = ActivityToken()
        let prevention = DisplaySleepPrevention(
            beginActivity: { reason in
                begins += 1
                reasons.append(reason)
                return token
            },
            endActivity: { _ in ends += 1 }
        )

        #expect(!prevention.isPreventingSleep)
        prevention.setPreventing(true)
        prevention.setPreventing(true)
        #expect(prevention.isPreventingSleep)
        #expect(begins == 1)
        #expect(ends == 0)
        #expect(reasons == [DisplaySleepPrevention.reason])
        #expect(DisplaySleepPrevention.reason == "SwifTube video playback")
        #expect(DisplaySleepPrevention.options.contains(.userInitiated))
        #expect(DisplaySleepPrevention.options.contains(.idleDisplaySleepDisabled))

        prevention.setPreventing(false)
        prevention.setPreventing(false)
        #expect(!prevention.isPreventingSleep)
        #expect(begins == 1)
        #expect(ends == 1)

        prevention.setPreventing(true)
        #expect(prevention.isPreventingSleep)
        #expect(begins == 2)
        #expect(ends == 1)
        prevention.setPreventing(false)
        #expect(!prevention.isPreventingSleep)
        #expect(ends == 2)
    }
}

@Suite("Local library")
@MainActor
struct LibraryStoreTests {
    private func makeStore() -> (LibraryStore, String) {
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        return (LibraryStore(path: path), path)
    }

    @Test func seenShortsPersistAcrossReopen() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(!store.hasSeenShort("short-a"))
        store.markShortSeen("short-a")
        store.markShortSeen("short-a")
        #expect(store.hasSeenShort("short-a"))
        store.recordHistory(
            video: VideoItem(id: "short-b", title: "Short B", thumbnail: "", isShort: true),
            progress: 1,
            duration: 15
        )
        #expect(store.hasSeenShort("short-b"))

        let reopened = LibraryStore(path: path)
        #expect(reopened.hasSeenShort("short-a"))
        #expect(reopened.hasSeenShort("short-b"))
        #expect(!reopened.hasSeenShort("short-c"))
    }

    @Test func playlistsSeededAndItemsToggle() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(store.playlists.count == 2)
        #expect(store.playlists.first?.systemKey == "favorites")
        #expect(store.playlists.last?.systemKey == "watch_later")
        guard let favorites = store.favoritesID else { Issue.record("Missing favorites playlist"); return }
        let video = VideoItem(id: "dQw4w9WgXcQ", title: "Video", thumbnail: "https://example.com/t.jpg")
        #expect(store.addToPlaylist(favorites, video: video))
        #expect(store.isInPlaylist(favorites, videoID: video.id))
        #expect(!store.addToPlaylist(favorites, video: video))
        #expect(store.toggleInPlaylist(favorites, video: video) == false)
        #expect(!store.isInPlaylist(favorites, videoID: video.id))

        guard let custom = store.createPlaylist(name: "Watch with friends") else { Issue.record("Could not create playlist"); return }
        store.renamePlaylist(custom.id, name: "Weekend")
        store.addToPlaylist(custom.id, video: video)
        #expect(store.playlists.first { $0.id == custom.id }?.name == "Weekend")
        #expect(store.playlists.first { $0.id == custom.id }?.items.count == 1)
        store.deletePlaylist(custom.id)
        #expect(store.playlists.first { $0.id == custom.id } == nil)
        store.deletePlaylist(favorites)
        #expect(store.favoritesID != nil, "System playlists cannot be deleted")
    }

    @Test func subscriptionNotificationLevelDefaultsMigratesAndPersists() {
        let path = NSTemporaryDirectory() + "swiftube-notification-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let legacy = SQLiteDatabase(path: path)
            legacy.execute("""
                CREATE TABLE subscriptions (
                    channel_id TEXT PRIMARY KEY, name TEXT NOT NULL, avatar TEXT, added_at INTEGER NOT NULL
                )
                """)
            legacy.execute("INSERT INTO subscriptions(channel_id, name, avatar, added_at) VALUES('UCOld', 'Old Channel', NULL, 1)")
        }
        let store = LibraryStore(path: path)
        #expect(store.notificationLevel(for: "UCOld") == .all, "legacy rows migrate with default All notifications")
        store.setNotificationLevel(.personalized, for: "UCOld")
        #expect(store.notificationLevel(for: "UCOld") == .personalized)

        // Account sync refreshes channel metadata without clobbering the choice.
        store.applySubscriptionChanges(remove: [], upsert: [
            (channelID: "UCOld", name: "Renamed Channel", avatar: "https://example.com/a.jpg")
        ])
        #expect(store.notificationLevel(for: "UCOld") == .personalized)
        let reopened = LibraryStore(path: path)
        #expect(reopened.notificationLevel(for: "UCOld") == .personalized)
        #expect(reopened.subscriptions.first { $0.channelID == "UCOld" }?.name == "Renamed Channel")

        // Re-subscribing starts with the default notification level again.
        #expect(reopened.toggleSubscription(channelID: "UCOld", name: "Renamed Channel") == false)
        #expect(reopened.toggleSubscription(channelID: "UCOld", name: "Renamed Channel") == true)
        #expect(reopened.notificationLevel(for: "UCOld") == .all)
    }

    @Test func subscriptionsHistoryAndSearchPersist() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(store.toggleSubscription(channelID: "UC123", name: "Channel", avatar: "https://example.com/a.jpg"))
        #expect(store.isSubscribed("UC123"))
        let video = VideoItem(id: "dQw4w9WgXcQ", title: "Title", channelName: "Channel", thumbnail: "t")
        store.recordHistory(video: video, progress: 42, duration: 200)
        #expect(store.history.first?.progress == 42)
        #expect(store.watchedVideoIDs.contains("dQw4w9WgXcQ"))
        store.recordHistory(video: video, progress: 80, duration: 200)
        #expect(store.history.count == 1)
        #expect(store.history.first?.progress == 80)
        store.addSearch("swift programming")
        store.addSearch("swift programming")
        store.addSearch("macOS apps")
        #expect(store.searchHistory == ["macOS apps", "swift programming"])
        store.removeHistory(videoID: video.id)
        #expect(store.history.isEmpty)

        // Reopen the same database and verify persistence.
        let reopened = LibraryStore(path: path)
        #expect(reopened.isSubscribed("UC123"))
        #expect(reopened.searchHistory == ["macOS apps", "swift programming"])
        #expect(reopened.toggleSubscription(channelID: "UC123", name: "Channel") == false)
    }

    @Test func historyCapPrunesOldestAndIncrementsIndexes() {
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path, maxHistoryEntries: 3)
        func video(_ id: String, _ title: String) -> VideoItem {
            VideoItem(id: id, title: title, thumbnail: "https://example.com/t.jpg")
        }
        var watchedRevisions: [Int] = []
        for index in 1...5 {
            let id = "capVid0000\(index)"
            store.recordHistory(video: video(id, "Video \(index)"), progress: Double(index * 10), duration: 100)
            watchedRevisions.append(store.watchedRevision)
        }
        #expect(store.history.map(\.video.id) == ["capVid00005", "capVid00004", "capVid00003"])
        #expect(store.watchedVideoIDs == Set(["capVid00003", "capVid00004", "capVid00005"]))
        #expect(store.historyEntry(for: "capVid00001") == nil)
        #expect(store.historyEntry(for: "capVid00005")?.progress == 50)
        #expect(watchedRevisions.last! > watchedRevisions[1], "watchedRevision follows set changes")

        // Progress-only updates do not change the watched set, but do bump historyRevision.
        let historyRevisionBefore = store.historyRevision
        let watchedRevisionBefore = store.watchedRevision
        store.recordHistory(video: video("capVid00004", "Video 4"), progress: 75, duration: 100)
        #expect(store.historyRevision > historyRevisionBefore)
        #expect(store.watchedRevision == watchedRevisionBefore)
        #expect(store.history.map(\.video.id) == ["capVid00004", "capVid00005", "capVid00003"])
        #expect(store.historyEntry(for: "capVid00004")?.progress == 75)
        #expect(store.historyEntry(for: "capVid00004")?.watchedAt ?? 0 > 0)

        // History survives a reopen within the cap, preserving newest-first order
        // (including the just-updated video, whose row was re-inserted).
        let reopened = LibraryStore(path: path, maxHistoryEntries: 3)
        #expect(reopened.history.count == 3)
        #expect(reopened.history.map(\.video.id) == ["capVid00004", "capVid00005", "capVid00003"])
        #expect(reopened.history.map(\.video.id) == store.history.map(\.video.id))
        #expect(reopened.historyEntry(for: "capVid00004")?.progress == 75)
        #expect(reopened.watchedVideoIDs == Set(["capVid00003", "capVid00004", "capVid00005"]))
        #expect(reopened.historyEntry(for: "capVid00001") == nil)
    }

    @Test func playlistMutationsAreIncrementalAndPersist() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let favorites = store.favoritesID, let watchLater = store.watchLaterID else {
            Issue.record("Missing system playlists")
            return
        }
        #expect(store.playlists.map(\.systemKey) == ["favorites", "watch_later"])
        let v1 = VideoItem(id: "plVid000001", title: "One", thumbnail: "t")
        let v2 = VideoItem(id: "plVid000002", title: "Two", thumbnail: "t")

        let rev0 = store.playlistsRevision
        #expect(store.addToPlaylist(watchLater, video: v1))
        #expect(store.playlistsRevision > rev0)
        #expect(store.playlists.first { $0.id == watchLater }?.items.map(\.id) == [v1.id])
        #expect(store.playlists.first { $0.id == favorites }?.items.isEmpty == true)

        guard let custom = store.createPlaylist(name: "Custom") else { Issue.record("Could not create playlist"); return }
        #expect(store.playlists.map(\.id) == [favorites, watchLater, custom.id])
        #expect(store.addToPlaylist(custom.id, video: v2))
        #expect(store.addToPlaylist(custom.id, video: v1))
        #expect(store.playlists.first { $0.id == custom.id }?.items.map(\.id) == [v2.id, v1.id])

        let beforeRename = store.playlistsRevision
        store.renamePlaylist(custom.id, name: "Weekend")
        #expect(store.playlistsRevision == beforeRename + 1)
        #expect(store.playlists.first { $0.id == custom.id }?.name == "Weekend")
        store.renamePlaylist(custom.id, name: "Weekend")
        #expect(store.playlistsRevision == beforeRename + 1, "no-op rename does not bump revisions")

        store.removeFromPlaylist(custom.id, videoID: v2.id)
        #expect(store.playlists.first { $0.id == custom.id }?.items.map(\.id) == [v1.id])
        #expect(store.playlists.first { $0.id == favorites }?.items.isEmpty == true)

        // Reopen before deleting to verify every mutation persisted.
        let reopened = LibraryStore(path: path)
        #expect(reopened.playlists.first { $0.id == custom.id }?.name == "Weekend")
        #expect(reopened.playlists.first { $0.id == custom.id }?.items.map(\.id) == [v1.id])
        #expect(reopened.playlists.first { $0.id == watchLater }?.items.map(\.id) == [v1.id])

        reopened.deletePlaylist(custom.id)
        #expect(reopened.playlists.first { $0.id == custom.id } == nil)
        reopened.deletePlaylist(favorites)
        #expect(reopened.favoritesID != nil, "System playlists cannot be deleted")
        let reopenedAgain = LibraryStore(path: path)
        #expect(reopenedAgain.playlists.first { $0.id == custom.id } == nil)
        #expect(reopenedAgain.favoritesID != nil)
    }

    @Test func subscriptionBatchSyncAndNoOpUpdate() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let initialRevision = store.subscriptionsRevision
        store.applySubscriptionChanges(remove: [], upsert: [
            (channelID: "UC1", name: "Zeta", avatar: "https://example.com/1.jpg"),
            (channelID: "UC2", name: "alpha", avatar: nil),
        ])
        #expect(store.subscriptionsRevision == initialRevision + 1)
        #expect(store.subscriptions.map(\.channelID) == ["UC2", "UC1"], "sorted case-insensitively by name")
        let originalAddedAt = store.subscriptions.first { $0.channelID == "UC1" }?.addedAt

        store.applySubscriptionChanges(remove: ["UC2"], upsert: [
            (channelID: "UC1", name: "Beta", avatar: nil),
            (channelID: "UC3", name: "Gamma", avatar: nil),
        ])
        #expect(store.subscriptionsRevision == initialRevision + 2)
        let byID = Dictionary(uniqueKeysWithValues: store.subscriptions.map { ($0.channelID, $0) })
        #expect(byID["UC1"]?.name == "Beta")
        #expect(byID["UC1"]?.avatar == "https://example.com/1.jpg", "nil avatar keeps the existing one")
        #expect(byID["UC1"]?.addedAt == originalAddedAt, "upsert keeps the original addedAt")
        #expect(byID["UC2"] == nil)
        #expect(byID["UC3"]?.name == "Gamma")
        #expect(store.subscriptions.map(\.channelID) == ["UC1", "UC3"])

        // Re-applying the same batch is a no-op and must not bump revisions.
        let revisionBeforeIdenticalBatch = store.subscriptionsRevision
        store.applySubscriptionChanges(remove: ["UC2"], upsert: [
            (channelID: "UC1", name: "Beta", avatar: nil),
            (channelID: "UC3", name: "Gamma", avatar: nil),
        ])
        #expect(store.subscriptionsRevision == revisionBeforeIdenticalBatch)
        #expect(store.subscriptions.map(\.channelID) == ["UC1", "UC3"])

        let revisionBeforeNoOp = store.subscriptionsRevision
        store.updateSubscription(channelID: "UC1", name: "Beta", avatar: nil)
        #expect(store.subscriptionsRevision == revisionBeforeNoOp)
        store.updateSubscription(channelID: "UC1", name: "Beta", avatar: "https://example.com/1.jpg")
        #expect(store.subscriptionsRevision == revisionBeforeNoOp)
        store.updateSubscription(channelID: "UC1", name: "Delta", avatar: nil)
        #expect(store.subscriptionsRevision == revisionBeforeNoOp + 1)
        #expect(store.subscriptions.map(\.channelID) == ["UC1", "UC3"])

        let reopened = LibraryStore(path: path)
        #expect(reopened.isSubscribed("UC1"))
        #expect(reopened.subscriptions.first { $0.channelID == "UC1" }?.name == "Delta")
        #expect(reopened.subscriptions.first { $0.channelID == "UC1" }?.avatar == "https://example.com/1.jpg")
        #expect(!reopened.isSubscribed("UC2"))
    }
}

@Suite("Branding and settings migration")
@MainActor
struct BrandingSettingsTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "swiftube-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func olderSavesKeepExistingChoicesAndGainNewFields() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = Data(#"{"themeMode":"light","accentHex":65535,"startPage":"history"}"#.utf8)
        defaults.set(legacy, forKey: AppSettings.storageKey)
        let settings = AppSettings(store: defaults)
        #expect(settings.data.themeMode == .light)
        #expect(settings.data.accentHex == 65535)
        #expect(settings.data.startPage == "history")
        #expect(settings.data.brandingMode == .swiftube)
        #expect(settings.data.appIcon == .swiftube)
        #expect(settings.data.autoPiP == .both)
        #expect(settings.data.dearrowShowOriginalTitle == true)
        #expect(settings.data.showHeatmap == true)
        #expect(settings.data.sponsorBlockActions == SponsorCategory.defaultActions)
        #expect(settings.data.autoCheckForUpdates)
    }

    @Test func legacyTheaterDarknessMigratesToBothModes() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data(#"{"theaterFadeDarkness":0.4}"#.utf8), forKey: AppSettings.storageKey)
        let settings = AppSettings(store: defaults)
        #expect(abs(settings.data.theaterFadeDarknessWindowed - 0.4) < 0.0001)
        #expect(abs(settings.data.theaterFadeDarknessFullScreen - 0.4) < 0.0001)
        #expect(settings.data.theaterDimmingEnabled)

        // New per-mode values take precedence over the legacy key.
        defaults.set(Data(#"{"theaterFadeDarkness":0.4,"theaterFadeDarknessWindowed":0.2}"#.utf8),
                     forKey: AppSettings.storageKey)
        let partial = AppSettings(store: defaults)
        #expect(abs(partial.data.theaterFadeDarknessWindowed - 0.2) < 0.0001)
        #expect(abs(partial.data.theaterFadeDarknessFullScreen - 0.4) < 0.0001)
    }

    @Test @MainActor func theaterDimmingSettingsClampTargetModeAndPersistDynamicFlag() {
        var data = AppSettingsData()
        data.setTheaterFadeDarkness(0.25, isWindowFullScreen: false)
        #expect(data.theaterFadeDarknessWindowed == 0.25)
        #expect(data.theaterFadeDarknessFullScreen == 0)
        data.setTheaterFadeDarkness(1.8, isWindowFullScreen: false)
        #expect(data.theaterFadeDarkness(isWindowFullScreen: false) == 1)
        #expect(data.theaterFadeDarknessFullScreen == 0)
        data.setTheaterFadeDarkness(0.7, isWindowFullScreen: true)
        #expect(data.theaterFadeDarknessWindowed == 1)
        #expect(data.theaterFadeDarkness(isWindowFullScreen: true) == 0.7)
        data.setTheaterFadeDarkness(-0.4, isWindowFullScreen: true)
        #expect(data.theaterFadeDarkness(isWindowFullScreen: true) == 0)
        #expect(data.theaterFadeDarknessWindowed == 1)

        // Eye-button master toggle enables both features, never overrides a 0%
        // preset, and turns both off regardless of the preset.
        var master = AppSettingsData()
        master.setTheaterFadeDarkness(0.35, isWindowFullScreen: false)
        master.toggleTheaterMode(isWindowFullScreen: false)
        #expect(master.dynamicTheaterModeEnabled)
        #expect(master.theaterDimmingEnabled)
        #expect(master.theaterFadeDarkness(isWindowFullScreen: false) == 0.35)
        master.toggleTheaterMode(isWindowFullScreen: false)
        #expect(!master.dynamicTheaterModeEnabled)
        #expect(!master.theaterDimmingEnabled)

        var zeroPreset = AppSettingsData()
        zeroPreset.toggleTheaterMode(isWindowFullScreen: false)
        #expect(zeroPreset.dynamicTheaterModeEnabled)
        #expect(!zeroPreset.theaterDimmingEnabled)
        #expect(zeroPreset.theaterFadeDarkness(isWindowFullScreen: false) == 0)

        var fullScreenPreset = AppSettingsData()
        fullScreenPreset.setTheaterFadeDarkness(0.25, isWindowFullScreen: false)
        fullScreenPreset.setTheaterFadeDarkness(0, isWindowFullScreen: true)
        fullScreenPreset.toggleTheaterMode(isWindowFullScreen: true)
        #expect(fullScreenPreset.dynamicTheaterModeEnabled)
        #expect(!fullScreenPreset.theaterDimmingEnabled)

        var dimmingOnly = AppSettingsData()
        dimmingOnly.theaterDimmingEnabled = true
        dimmingOnly.toggleTheaterMode(isWindowFullScreen: false)
        #expect(!dimmingOnly.dynamicTheaterModeEnabled)
        #expect(!dimmingOnly.theaterDimmingEnabled)

        // Persist the recent dynamic-theater flag and per-mode dimming values.
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(store: defaults)
        settings.data.dynamicTheaterModeEnabled = true
        settings.data.dynamicTheaterAspectRatioLockEnabled = false
        settings.data.theaterDimmingEnabled = true
        settings.data.theaterFadeDarknessWindowed = 0.35
        settings.data.theaterFadeDarknessFullScreen = 0.9
        let relaunched = AppSettings(store: defaults)
        #expect(relaunched.data.dynamicTheaterModeEnabled)
        #expect(!relaunched.data.dynamicTheaterAspectRatioLockEnabled)
        #expect(relaunched.data.theaterDimmingEnabled)
        #expect(abs(relaunched.data.theaterFadeDarknessWindowed - 0.35) < 0.0001)
        #expect(abs(relaunched.data.theaterFadeDarknessFullScreen - 0.9) < 0.0001)
        #expect(abs(relaunched.data.effectiveTheaterFadeDarkness(isWindowFullScreen: false) - 0.35) < 0.0001)
        #expect(abs(relaunched.data.effectiveTheaterFadeDarkness(isWindowFullScreen: true) - 0.9) < 0.0001)
    }

    @Test func corruptAndUnknownValuesFallBackToDefaults() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        // Not JSON at all.
        defaults.set(Data("not json".utf8), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data == AppSettingsData())
        // Valid JSON, but an enum value this build does not know.
        defaults.set(Data(#"{"brandingMode":"bogus"}"#.utf8), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data == AppSettingsData())
        // Explicit nulls are treated as missing and filled from defaults.
        defaults.set(Data(#"{"themeMode":"light","brandingMode":null}"#.utf8), forKey: AppSettings.storageKey)
        let settings = AppSettings(store: defaults)
        #expect(settings.data.themeMode == .light)
        #expect(settings.data.brandingMode == .swiftube)
        // A legacy blob saved before the aspect-ratio lock setting existed
        // gains the current default (on) instead of failing to decode.
        defaults.set(Data(#"{"dynamicTheaterModeEnabled":true}"#.utf8), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data.dynamicTheaterAspectRatioLockEnabled)
    }

    @Test func downloadFolderBookmarkPersistsAndResolves() throws {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftube-download-folder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let settings = AppSettings(store: defaults)
        try settings.setDownloadDirectory(directory)
        let bookmark = try #require(settings.data.downloadDirectoryBookmark)
        #expect(!bookmark.isEmpty)
        #expect(settings.data.downloadDirectory == directory.standardizedFileURL.path)
        let resolved = settings.resolvedDownloadFolder()
        #expect(resolved.url.standardizedFileURL.path == directory.standardizedFileURL.path)
        #expect(resolved.requiresSecurityScope)

        let reopened = AppSettings(store: defaults)
        #expect(reopened.data.downloadDirectoryBookmark == bookmark)
        let reopenedFolder = reopened.resolvedDownloadFolder()
        #expect(reopenedFolder.url.standardizedFileURL.path == directory.standardizedFileURL.path)
        #expect(reopenedFolder.requiresSecurityScope)

        // The default Downloads folder relies on the Downloads entitlement and
        // does not keep a security-scoped bookmark.
        let defaultURL = URL(fileURLWithPath: AppSettingsData.defaultDownloadDirectory, isDirectory: true)
        try settings.setDownloadDirectory(defaultURL)
        #expect(settings.data.downloadDirectoryBookmark == nil)
        let defaultFolder = settings.resolvedDownloadFolder()
        #expect(defaultFolder.url.path == defaultURL.path)
        #expect(!defaultFolder.requiresSecurityScope)

        // Legacy saves with only a raw path still resolve for non-sandboxed runs.
        defaults.set(Data(#"{"downloadDirectory":"/tmp/swiftube-legacy-downloads"}"#.utf8),
                     forKey: AppSettings.storageKey)
        let legacy = AppSettings(store: defaults)
        let legacyFolder = legacy.resolvedDownloadFolder()
        #expect(legacyFolder.url.path == "/tmp/swiftube-legacy-downloads")
        #expect(!legacyFolder.requiresSecurityScope)
    }

    @Test func brandingChoicesPersistAcrossLaunches() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(store: defaults)
        settings.data.brandingMode = .youtube
        settings.data.appIcon = .youtube
        let reopened = AppSettings(store: defaults)
        #expect(reopened.data.brandingMode == .youtube)
        #expect(reopened.data.appIcon == .youtube)
        settings.reset()
        #expect(settings.data.brandingMode == .swiftube)
        #expect(settings.data.appIcon == .swiftube)
    }

    @Test func automaticUpdateChecksPersistAndResetToDefault() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppSettingsData().autoCheckForUpdates)
        let settings = AppSettings(store: defaults)
        settings.data.autoCheckForUpdates = false
        #expect(!AppSettings(store: defaults).data.autoCheckForUpdates)
        settings.reset()
        #expect(settings.data.autoCheckForUpdates)
    }

    @Test func brandArtAndDisplayNames() {
        let mark = YouTubeBrandArt.playButton(size: 64)
        #expect(mark.size == NSSize(width: 64, height: 64))
        let icon = YouTubeBrandArt.appIcon(size: 64)
        #expect(icon.size == NSSize(width: 64, height: 64))

        // Pixel-level checks so a blank or mis-clipped drawing cannot pass.
        guard let iconRep = rasterized(icon), let markRep = rasterized(mark) else {
            Issue.record("Could not rasterize brand art")
            return
        }
        // Official app-icon style: white squircle, red play button, white triangle.
        #expect(isBright(iconRep.colorAt(x: 32, y: 32)), "appIcon triangle should be white")
        #expect(isRed(iconRep.colorAt(x: 17, y: 32)), "appIcon button should be red")
        #expect(isBright(iconRep.colorAt(x: 48, y: 14)), "appIcon background should be white")
        // The dock icon uses the standard macOS icon-grid margin inside its canvas.
        #expect(isTransparent(iconRep.colorAt(x: 1, y: 32)), "appIcon should keep the macOS dock margin")
        // Sidebar mark: red squircle with a white triangle.
        #expect(isBright(markRep.colorAt(x: 32, y: 32)), "playButton triangle should be white")
        #expect(isRed(markRep.colorAt(x: 8, y: 32)), "playButton background should be red")
        // Both are clipped to the squircle, so corners are transparent.
        #expect(isTransparent(iconRep.colorAt(x: 1, y: 1)), "appIcon corners should be clipped")
        #expect(isTransparent(markRep.colorAt(x: 1, y: 1)), "playButton corners should be clipped")

        var data = AppSettingsData()
        data.brandingMode = .youtube
        #expect(Branding.displayName(for: data) == "YouTube")
        data.brandingMode = .swiftube
        #expect(Branding.displayName(for: data) == "SwifTube")
    }

    private func rasterized(_ image: NSImage, size: Int = 64) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func srgb(_ color: NSColor?) -> NSColor? { color?.usingColorSpace(.sRGB) }

    private func isBright(_ color: NSColor?) -> Bool {
        guard let color = srgb(color) else { return false }
        return color.redComponent > 0.9 && color.greenComponent > 0.9 && color.blueComponent > 0.9 && color.alphaComponent > 0.9
    }

    private func isRed(_ color: NSColor?) -> Bool {
        guard let color = srgb(color) else { return false }
        return color.redComponent > 0.8 && color.greenComponent < 0.25 && color.blueComponent < 0.25 && color.alphaComponent > 0.9
    }

    private func isTransparent(_ color: NSColor?) -> Bool {
        guard let color = srgb(color) else { return false }
        return color.alphaComponent < 0.05
    }
}

@Suite("Automatic Picture in Picture")
@MainActor
struct AutoPiPTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "swiftube-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    // MARK: Enter decisions

    @Test func spaceSwitchModeOnlyTriggersForLeftBehindWindows() {
        // Window left behind on another Space: trigger.
        #expect(AutoPiPDecision.shouldEnterPiP(mode: .spaceSwitch, appIsActive: false, windowOnActiveSpace: false,
                                               playbackEligible: true, isPiPActive: false))
        // Focus loss on the current Space: not this mode's job.
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .spaceSwitch, appIsActive: false, windowOnActiveSpace: true,
                                                playbackEligible: true, isPiPActive: false))
        // Still focused: nothing happened.
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .spaceSwitch, appIsActive: true, windowOnActiveSpace: false,
                                                playbackEligible: true, isPiPActive: false))
    }

    @Test func focusLossModeTriggersOnTheCurrentSpaceOnly() {
        #expect(AutoPiPDecision.shouldEnterPiP(mode: .focusLoss, appIsActive: false, windowOnActiveSpace: true,
                                               playbackEligible: true, isPiPActive: false))
        // A Space switch is handled by the spaceSwitch mode, not here.
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .focusLoss, appIsActive: false, windowOnActiveSpace: false,
                                                playbackEligible: true, isPiPActive: false))
    }

    @Test func bothModeCoversEitherTrigger() {
        #expect(AutoPiPDecision.shouldEnterPiP(mode: .both, appIsActive: false, windowOnActiveSpace: false,
                                               playbackEligible: true, isPiPActive: false))
        #expect(AutoPiPDecision.shouldEnterPiP(mode: .both, appIsActive: false, windowOnActiveSpace: true,
                                               playbackEligible: true, isPiPActive: false))
    }

    @Test func offModeAndIneligibleStatesNeverTrigger() {
        for windowOnActiveSpace in [true, false] {
            #expect(!AutoPiPDecision.shouldEnterPiP(mode: .off, appIsActive: false, windowOnActiveSpace: windowOnActiveSpace,
                                                    playbackEligible: true, isPiPActive: false))
        }
        // Not watching, already floating, or app still focused: never trigger.
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .both, appIsActive: false, windowOnActiveSpace: false,
                                                playbackEligible: false, isPiPActive: false))
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .both, appIsActive: false, windowOnActiveSpace: true,
                                                playbackEligible: true, isPiPActive: true))
        #expect(!AutoPiPDecision.shouldEnterPiP(mode: .both, appIsActive: true, windowOnActiveSpace: true,
                                                playbackEligible: true, isPiPActive: false))
    }

    // MARK: Dock-back decisions

    @Test func dockBackOnlyWhenUserReturnsToTheMainWindow() {
        #expect(AutoPiPDecision.shouldDockPiPBack(mode: .both, appIsActive: true, mainWindowFocused: true, isPiPActive: true, autoStarted: true))
        // User clicked the PiP panel or another window instead of the main one.
        #expect(!AutoPiPDecision.shouldDockPiPBack(mode: .both, appIsActive: true, mainWindowFocused: false, isPiPActive: true, autoStarted: true))
        // Nothing floating: nothing to dock.
        #expect(!AutoPiPDecision.shouldDockPiPBack(mode: .both, appIsActive: true, mainWindowFocused: true, isPiPActive: false, autoStarted: true))
        // Still away, or the feature is off.
        #expect(!AutoPiPDecision.shouldDockPiPBack(mode: .both, appIsActive: false, mainWindowFocused: true, isPiPActive: true, autoStarted: true))
        #expect(!AutoPiPDecision.shouldDockPiPBack(mode: .off, appIsActive: true, mainWindowFocused: true, isPiPActive: true, autoStarted: true))
    }

    @Test func desktopReturnDocksWithoutRequiringAppActivation() {
        // Returning to the player window's desktop docks PiP even when SwifTube
        // was not the selected app, so it never becomes active.
        #expect(AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .spaceSwitch, isPiPActive: true, autoStarted: true, windowVisibleOnActiveSpace: true))
        #expect(AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .focusLoss, isPiPActive: true, autoStarted: true, windowVisibleOnActiveSpace: true))
        #expect(AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .both, isPiPActive: true, autoStarted: true, windowVisibleOnActiveSpace: true))
        // Window still on another Space (or hidden): stay floating.
        #expect(!AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .both, isPiPActive: true, autoStarted: true, windowVisibleOnActiveSpace: false))
        // Nothing floating, or the feature is off.
        #expect(!AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .both, isPiPActive: false, autoStarted: true, windowVisibleOnActiveSpace: true))
        #expect(!AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .off, isPiPActive: true, autoStarted: true, windowVisibleOnActiveSpace: true))
    }

    @Test func manualPiPIsNeverAutoDocked() {
        // Auto-PiP only closes what it opened itself: a PiP the user started
        // with the button/shortcut stays floating on focus return or Space return.
        #expect(!AutoPiPDecision.shouldDockPiPBack(mode: .both, appIsActive: true, mainWindowFocused: true, isPiPActive: true, autoStarted: false))
        #expect(!AutoPiPDecision.shouldDockPiPOnDesktopReturn(mode: .both, isPiPActive: true, autoStarted: false, windowVisibleOnActiveSpace: true))
    }

    @Test func detachedPlaybackStopsWhenPiPEnds() {
        // Video playing only in PiP after leaving the player page: once no PiP
        // remains there is no UI to fall back to, so playback must stop.
        #expect(AutoPiPDecision.shouldStopPlaybackWhenPiPStops(isDetached: true, isPiPRunning: false))
        // Still floating (or another controller still active): keep playing.
        #expect(!AutoPiPDecision.shouldStopPlaybackWhenPiPStops(isDetached: true, isPiPRunning: true))
        // Inline player still on screen: docking keeps playback alive.
        #expect(!AutoPiPDecision.shouldStopPlaybackWhenPiPStops(isDetached: false, isPiPRunning: false))
    }

    // MARK: Setting persistence

    @Test func autoPiPDefaultsAndPersistsAcrossLaunches() {
        #expect(AppSettingsData().autoPiP == .both)
        #expect(AutoPiPMode.off.isEnabled == false)
        #expect(AutoPiPMode.spaceSwitch.handlesSpaceSwitch && !AutoPiPMode.spaceSwitch.handlesFocusLoss)
        #expect(AutoPiPMode.focusLoss.handlesFocusLoss && !AutoPiPMode.focusLoss.handlesSpaceSwitch)
        #expect(AutoPiPMode.both.handlesFocusLoss && AutoPiPMode.both.handlesSpaceSwitch)

        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(store: defaults)
        settings.data.autoPiP = .spaceSwitch
        #expect(AppSettings(store: defaults).data.autoPiP == .spaceSwitch)
        settings.reset()
        #expect(settings.data.autoPiP == .both)

        // An unknown stored value falls back to defaults (matches the corrupt-save behavior).
        defaults.set(Data(#"{"autoPiP":"bogus","themeMode":"light"}"#.utf8), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data == AppSettingsData())
    }

    @Test func mostReplayedGraphSettingDefaultsOnAndPersists() {
        #expect(AppSettingsData().showHeatmap)
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(store: defaults)
        settings.data.showHeatmap = false
        #expect(AppSettings(store: defaults).data.showHeatmap == false)
        settings.reset()
        #expect(settings.data.showHeatmap)
    }

    @Test func hdrPlaybackSettingDefaultsOnAndPersists() {
        #expect(AppSettingsData().preferHDR)
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(store: defaults)
        settings.data.preferHDR = false
        #expect(AppSettings(store: defaults).data.preferHDR == false)
        settings.reset()
        #expect(settings.data.preferHDR)

        // Saves written before the toggle existed keep HDR enabled.
        defaults.set(Data(#"{"preferHDR":null,"themeMode":"dark"}"#.utf8), forKey: AppSettings.storageKey)
        #expect(AppSettings(store: defaults).data.preferHDR)
    }
}

@Suite("Account and sign-in")
@MainActor
struct AccountTests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONValue.parse(Data(text.utf8))
    }

    private func makeStore() -> (LibraryStore, String) {
        let path = NSTemporaryDirectory() + "swiftube-account-tests-\(UUID().uuidString).sqlite3"
        return (LibraryStore(path: path), path)
    }

    // MARK: Sign-in flow

    @Test func deviceCodeParsingAndActivationURL() {
        let value: JSONValue = .object([
            "device_code": .string("dev-123"),
            "user_code": .string("HDZ-QKX-JSMD"),
            "interval": .number(5),
            "expires_in": .number(1800),
        ])
        let code = AccountParsing.parseDeviceCode(value)
        #expect(code?.deviceCode == "dev-123")
        #expect(code?.userCode == "HDZ-QKX-JSMD")
        #expect(code?.interval == 5)
        #expect(code?.expiresIn == 1800)
        // Opens YouTube's activation page with the code filled in.
        #expect(code?.signInURL.absoluteString == "https://www.youtube.com/activate?user_code=HDZ-QKX-JSMD")
        let special = AccountParsing.parseDeviceCode(.object([
            "device_code": .string("d"), "user_code": .string("A&B C"),
        ]))
        // Special characters are percent-encoded into the URL.
        #expect(special?.signInURL.absoluteString == "https://www.youtube.com/activate?user_code=A%26B%20C")
        #expect(DeviceCode.manualURLText == "youtube.com/activate")
        #expect(AccountParsing.parseDeviceCode(.object(["user_code": .string("X")])) == nil)
    }

    @Test func pollOutcomesAndTokenGrant() {
        #expect(AccountParsing.parsePollOutcome(.object(["error": .string("authorization_pending")])) == .pending)
        #expect(AccountParsing.parsePollOutcome(.object(["error": .string("slow_down")])) == .slowDown)
        #expect(AccountParsing.parsePollOutcome(.object(["error": .string("expired_token")])) == .expired)
        #expect(AccountParsing.parsePollOutcome(.object(["error": .string("access_denied")])) == .accessDenied)
        #expect(AccountParsing.parsePollOutcome(.object(["error": .string("invalid_grant")])) == .failed("invalid_grant"))
        // No error field means tokens were granted.
        #expect(AccountParsing.parsePollOutcome(.object(["access_token": .string("a")])) == nil)

        let tokens = AccountParsing.parseTokens(
            .object(["access_token": .string("at"), "refresh_token": .string("rt"), "expires_in": .number(3600)]),
            now: 1000
        )
        #expect(tokens?.accessToken == "at")
        #expect(tokens?.refreshToken == "rt")
        #expect(tokens?.expiresAt == 1000 + 3600 - 60)
        // A grant without a refresh token cannot be kept signed in.
        #expect(AccountParsing.parseTokens(.object(["access_token": .string("at"), "refresh_token": .string("")]), now: 1000) == nil)
    }

    @Test func accountProfileParsing() throws {
        let response = try json("""
        { "contents": { "accountItem": {
            "accountName": { "simpleText": "Ada Lovelace" },
            "channelHandle": { "simpleText": "@ada" },
            "accountPhoto": { "thumbnails": [
                { "url": "https://yt3.ggpht.com/a=s88", "width": 88, "height": 88 },
                { "url": "https://yt3.ggpht.com/a=s800", "width": 800, "height": 800 }
            ] }
        } } }
        """)
        let info = AccountParsing.parseAccountInfo(response)
        #expect(info.name == "Ada Lovelace")
        #expect(info.handle == "@ada")
        #expect(info.avatar?.contains("yt3.ggpht.com") == true)

        let fallback = AccountParsing.parseAccountInfo(try json("""
        { "accountItemRenderer": { "accountName": "Brand Channel" } }
        """))
        #expect(fallback.name == "Brand Channel")
        #expect(fallback.handle == nil)
        #expect(AccountParsing.parseAccountInfo(.object([:])).name == "YouTube account")
    }

    @Test func sameAccountRules() {
        func stored(_ token: String, _ name: String, _ handle: String?) -> StoredAccount {
            StoredAccount(accessToken: "a", refreshToken: token, expiresAt: 0, account: AccountInfo(name: name, handle: handle, avatar: nil))
        }
        #expect(AccountParsing.sameAccount(stored("a", "Me", "@me"), stored("b", "Me", "@me")))
        #expect(AccountParsing.sameAccount(stored("a", "Me", nil), stored("b", "Me", nil)))
        #expect(AccountParsing.sameAccount(stored("a", "X", nil), stored("a", "Y", nil)))
        // Brand accounts with the same name stay apart.
        #expect(!AccountParsing.sameAccount(stored("a", "Me", "@me"), stored("b", "Me", "@me2")))
        #expect(!AccountParsing.sameAccount(stored("a", "Me", "@me"), stored("b", "Me", nil)))
        #expect(!AccountParsing.sameAccount(stored("a", "", nil), stored("b", "", nil)))
    }

    // MARK: Feeds

    @Test func longVideosDropsShortsChannellessAndDuplicates() {
        let page = FeedPage(
            items: [
                .video(VideoItem(id: "regular1", title: "Regular", channelName: "Creator", publishedText: "2 days ago")),
                .video(VideoItem(id: "short1", title: "A Short", channelName: "Creator", viewsText: "1M views", isShort: true)),
                .video(VideoItem(id: "noChannel", title: "No channel", viewsText: "5K views")),
                .video(VideoItem(id: "regular1", title: "Duplicate", channelName: "Creator")),
                .channel(ChannelItem(id: "UCchannel")),
            ],
            continuation: "next-token",
            chips: [FeedChip(title: "All", selected: true)]
        )
        let filtered = AccountParsing.longVideos(page)
        #expect(filtered.items.compactMap(\.video?.id) == ["regular1"])
        #expect(filtered.items.first?.video?.publishedTimestamp != nil)
        #expect(filtered.continuation == "next-token")
        #expect(filtered.chips.map(\.title) == ["All"])
    }

    // MARK: Subscriptions

    @Test func channelIDFromBrowseParams() {
        let id = "UC" + String(repeating: "aB3_-", count: 4) + "xy"   // 24 characters
        #expect(id.count == 24)
        // Opaque protobuf bytes around the id include invalid UTF-8 (0xFF 0xFE):
        // the decoder must stay lenient instead of returning nil.
        var bytes: [UInt8] = [0x12, 0x00, 0x0a, 0x02, 0xff, 0xfe, 0x0a, UInt8(id.utf8.count)]
        bytes.append(contentsOf: Array(id.utf8))
        let encoded = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(AccountParsing.channelIDFromParams(encoded) == id)
        #expect(AccountParsing.channelIDFromParams(encoded + "%3D") == id)
        #expect(AccountParsing.channelIDFromParams("not-a-channel") == nil)
    }

    @Test func subscribedChannelsFromTVSubscriptionsPage() throws {
        let id = "UC" + String(repeating: "Z", count: 22)
        let params = Data([0x0a, 0x02, 0x0a, 0x00, 0x62, 0x18, 0xff, 0xfe, 0x0a, 0x16] + Array(id.utf8)).base64EncodedString()
        let response = try json("""
        { "contents": { "tabs": [
            { "tabRenderer": { "title": "Videos" } },
            { "tabRenderer": {
                "title": "Channel One",
                "endpoint": { "browseEndpoint": { "params": "\(params)" } },
                "thumbnail": { "thumbnails": [ { "url": "https://yt3.ggpht.com/c1=s88", "width": 88, "height": 88 } ] }
            } },
            { "tabRenderer": {
                "title": "Channel Two",
                "endpoint": { "browseEndpoint": { "browseId": "UCdirectchannel0000001" } }
            } },
            { "tabRenderer": {
                "title": "Duplicate One",
                "endpoint": { "browseEndpoint": { "params": "\(params)" } }
            } }
        ] } }
        """)
        let channels = AccountParsing.parseSubscribedChannels(response)
        #expect(channels.count == 2)
        #expect(channels[0].id == id)
        #expect(channels[0].name == "Channel One")
        #expect(channels[0].avatar?.contains("yt3.ggpht.com") == true)
        #expect(channels[1].id == "UCdirectchannel0000001")
        #expect(channels[1].name == "Channel Two")
    }

    @Test func planAccountSwitchMatchesUpstream() {
        func ids(_ values: [String]) -> [String] { values }
        // Another account takes the previous account's channels away.
        let prev = AccountSubscriptionsRecord(account: "@old", channels: ids(["UCa", "UCb", "UCshared"]), local: [])
        let switched = AccountParsing.planAccountSwitch(previous: prev, account: "@new", current: ids(["UCshared", "UCc"]), subscribed: { _ in false })
        #expect(switched.remove == ["UCa", "UCb"])
        #expect(switched.record == AccountSubscriptionsRecord(account: "@new", channels: ["UCshared", "UCc"], local: []))

        // First sync removes nothing.
        let first = AccountParsing.planAccountSwitch(previous: nil, account: "@me", current: ids(["UCa"]), subscribed: { _ in false })
        #expect(first.remove.isEmpty)
        #expect(first.record.channels == ["UCa"])

        // Channels followed before signing in survive an account switch.
        let local: (String) -> Bool = { $0 == "UClocal" }
        let (_, firstRecord) = AccountParsing.planAccountSwitch(previous: nil, account: "@old", current: ids(["UClocal", "UCa"]), subscribed: local)
        #expect(firstRecord.local == ["UClocal"])
        let (_, again) = AccountParsing.planAccountSwitch(previous: firstRecord, account: "@old", current: ids(["UClocal", "UCa"]), subscribed: { $0 == "UClocal" || $0 == "UCa" })
        #expect(again.local == ["UClocal"])
        let (removed, next) = AccountParsing.planAccountSwitch(previous: again, account: "@new", current: ids(["UCb"]), subscribed: { $0 == "UClocal" || $0 == "UCa" })
        #expect(removed == ["UCa"])
        #expect(next.local.isEmpty)
    }

    // MARK: Search history

    @Test func suggestedSearchesParsing() throws {
        let value = try json(#"["youtube", [["swift concurrency", 0], ["macos menubar app", 0], ["", 0], ["swiftui", 0]]]"#)
        #expect(AccountParsing.parseSuggestedSearches(value) == ["swift concurrency", "macos menubar app", "swiftui"])
        #expect(AccountParsing.parseSuggestedSearches(try json(#"["youtube", []]"#)).isEmpty)
        #expect(AccountParsing.parseSuggestedSearches(.object([:])).isEmpty)
        // Web clients can wrap the array in JSONP; the parser pulls out the array.
        #expect(AccountParsing.parseSuggestedSearchesResponse(#"window.google.ac.h(["youtube", [["swift", 0]]])"#) == ["swift"])
        #expect(AccountParsing.parseSuggestedSearchesResponse(#"["youtube", [["plain", 0]]]"#) == ["plain"])
        #expect(AccountParsing.parseSuggestedSearchesResponse("not json").isEmpty)
    }

    // MARK: Playlists

    @Test func accountPlaylistsAndContainingParsing() throws {
        let playlists = try json("""
        { "contents": [
            { "tileRenderer": {
                "contentType": "TILE_CONTENT_TYPE_PLAYLIST", "contentId": "PLwatchlater",
                "metadata": { "tileMetadataRenderer": {
                    "title": { "simpleText": "Watch later" },
                    "lines": [ { "lineRenderer": { "items": [ { "lineItemRenderer": { "text": { "simpleText": "12 videos" } } } ] } } ]
                } },
                "header": { "tileHeaderRenderer": { "thumbnail": { "thumbnails": [ { "url": "https://i.ytimg.com/vi/x/hq.jpg", "width": 480, "height": 270 } ] } } }
            } },
            { "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_PLAYLIST", "contentId": "PLwatchlater", "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "Duplicate" } } } } },
            { "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "notAPlaylist" } }
        ] }
        """)
        let parsed = AccountParsing.parseAccountPlaylists(playlists)
        #expect(parsed.count == 1)
        #expect(parsed.first?.id == "PLwatchlater")
        #expect(parsed.first?.title == "Watch later")
        #expect(parsed.first?.videoCountText == "12 videos")
        #expect(parsed.first?.thumbnail != nil)

        let containing = try json("""
        { "contents": [
            { "playlistAddToOptionRenderer": { "playlistId": "PL1", "containsSelectedVideos": "ALL" } },
            { "playlistAddToOptionRenderer": { "playlistId": "PL2", "containsSelectedVideos": "NONE" } }
        ] }
        """)
        #expect(AccountParsing.parsePlaylistsContaining(containing) == ["PL1": true, "PL2": false])
    }

    @Test func sidebarPlaylistShortcutsResolveAccountPlaylists() {
        let liked = PlaylistItem(id: "LL", title: "Favorites")
        let watchLater = PlaylistItem(id: "WL", title: "Watch later")
        let custom = PlaylistItem(id: "PLcustom", title: "Favorites")
        let legacy = PlaylistItem(id: "FLlegacy", title: "Избранное")
        #expect(AccountPlaylistShortcut.favoritesID(in: [liked, custom, legacy]) == "FLlegacy")
        #expect(AccountPlaylistShortcut.favoritesID(in: [liked, custom]) == "PLcustom")
        #expect(AccountPlaylistShortcut.favoritesID(in: [liked, watchLater]) == nil)
        #expect(AccountPlaylistShortcut.favoritesID(in: [
            PlaylistItem(id: "PLtrimmed", title: "  favorites  "),
        ]) == "PLtrimmed")
        #expect(AccountPlaylistShortcut.watchLaterID == "WL")

        // Watch later switches from the local built-in playlist to the signed-in
        // account's YouTube Watch later playlist and back when signed out.
        #expect(AccountPlaylistShortcut.watchLaterRoute(signedIn: true, localPlaylistID: 2)
                == .remotePlaylist(playlistID: "WL"))
        #expect(AccountPlaylistShortcut.watchLaterRoute(signedIn: false, localPlaylistID: 2)
                == .localPlaylist(2))
        #expect(AccountPlaylistShortcut.watchLaterRoute(signedIn: false, localPlaylistID: nil) == nil)
    }

    @Test func accountPlaylistPageParsesEntityMetadata() throws {
        let response = try json("""
        { "contents": [
            { "entityMetadataRenderer": {
                "title": { "simpleText": "Liked videos" },
                "metadata": { "metadataRowContainer": {
                    "rows": [
                        { "metadataRowRenderer": { "contents": [ { "lineItemRenderer": { "text": { "simpleText": "Ada Lovelace" } } } ] } },
                        { "metadataRowRenderer": { "contents": [ { "lineItemRenderer": { "text": { "simpleText": "•" } } }, { "lineItemRenderer": { "text": { "simpleText": "7 videos" } } } ] } }
                    ]
                } }
            } },
            { "videoRenderer": {
                "videoId": "dQw4w9WgXcQ",
                "title": { "simpleText": "First liked video" },
                "lengthText": { "simpleText": "3:32" },
                "ownerText": { "runs": [ { "text": "Rick", "navigationEndpoint": { "browseEndpoint": { "browseId": "UC1234567890123456789012" } } } ] },
                "navigationEndpoint": { "watchEndpoint": { "videoId": "dQw4w9WgXcQ", "startTimeSeconds": 83 } }
            } }
        ] }
        """)
        let page = AccountParsing.parseAccountPlaylistPage(response, playlistID: "LL")
        #expect(page.info.id == "LL")
        #expect(page.info.title == "Liked videos")
        #expect(page.info.videoCountText == "7 videos")
        #expect(page.info.channelName == "Ada Lovelace")
        #expect(page.info.firstVideoID == "dQw4w9WgXcQ")
        #expect(page.videos.count == 1)
    }

    // MARK: Watch history

    @Test func historyPageParsesWebAndTVEntries() throws {
        let response = try json("""
        { "contents": [
            { "videoRenderer": {
                "videoId": "webHistory1",
                "title": { "simpleText": "Web video" },
                "lengthText": { "simpleText": "10:00" },
                "navigationEndpoint": { "watchEndpoint": { "videoId": "webHistory1", "startTimeSeconds": "83" } },
                "thumbnailOverlays": [ { "thumbnailOverlayResumePlaybackRenderer": { "percentDurationWatched": 15 } } ],
                "menu": { "menuRenderer": { "items": [
                    { "menuServiceItemRenderer": { "icon": { "iconType": "NOT_INTERESTED" }, "serviceEndpoint": { "feedbackEndpoint": { "feedbackToken": "unrelated" } } } },
                    { "menuServiceItemRenderer": { "icon": { "iconType": "DELETE" }, "serviceEndpoint": { "feedbackEndpoint": { "feedbackToken": "remove-video" } } } }
                ] } }
            } },
            { "tileRenderer": {
                "contentId": "tvHistory01",
                "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "TV video" } } },
                "header": { "tileHeaderRenderer": { "thumbnail": { "overlays": [
                    { "thumbnailOverlayTimeStatusRenderer": { "text": { "simpleText": "10:00" } } },
                    { "thumbnailOverlayResumePlaybackRenderer": { "percentDurationWatched": 30 } }
                ] } } }
            } },
            { "videoRenderer": { "videoId": "noPosition1", "title": { "simpleText": "Missing progress" } } }
        ] }
        """)
        let page = AccountParsing.parseHistoryPage(response)
        #expect(page.entries.count == 3)
        #expect(page.entries.allSatisfy { $0.watchedDay != nil })
        #expect(page.entries.first?.importedDateLabel == "on an earlier date")
        #expect(page.entries[0].progress == 83)
        #expect(page.entries[0].removalToken == "remove-video")
        #expect(page.entries[0].video.durationSeconds == 600)
        #expect(page.entries[1].progress == 180)
        #expect(page.entries[1].progressPrecision == 6)
        #expect(page.entries[1].video.title == "TV video")
        #expect(page.entries[2].progress == nil)

        // Web continuation commands with the newer progress bar view model.
        let continued = try json("""
        { "onResponseReceivedCommands": [ { "appendContinuationItemsAction": { "continuationItems": [
            { "lockupViewModel": {
                "contentId": "videoAfter1",
                "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "metadata": { "lockupMetadataViewModel": { "title": { "content": "Next video" } } },
                "contentImage": { "thumbnailViewModel": { "overlays": [
                    { "thumbnailBadgeViewModel": { "text": "5:00" } },
                    { "thumbnailOverlayProgressBarViewModel": { "startPercent": 40 } }
                ] } }
            } },
            { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "next" } } } }
        ] } } ] }
        """)
        let next = AccountParsing.parseHistoryPage(continued)
        #expect(next.continuation == "next")
        #expect(next.entries.count == 1)
        #expect(next.entries[0].progress == 120)
    }

    @Test func historySectionsResolveDayHeadersAndContinuation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 13))!
        func dayStart(_ year: Int, _ month: Int, _ day: Int) -> Int {
            Int(calendar.startOfDay(for: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
                .timeIntervalSince1970)
        }
        func section(_ title: String, _ id: String) -> String {
            """
            {"itemSectionRenderer":{"header":{"itemSectionHeaderRenderer":{"title":{"simpleText":"\(title)"}}},
             "contents":[{"videoRenderer":{"videoId":"\(id)","title":{"simpleText":"Video"}}}]}}
            """
        }
        let root = try json("""
        {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[
            \(section("Today", "todayVid01")),
            \(section("Today", "todayVid02")),
            \(section("Yesterday", "yestVid0001")),
            \(section("Monday", "monVid00001")),
            \(section("Dec 16", "dec16Vid001")),
            \(section("Dec 16, 2024", "oldVid00001")),
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next-page"}}}}
        ]}}}}]}}}
        """)
        let page = AccountParsing.parseHistoryPage(root, now: now, calendar: calendar)
        #expect(page.entries.map(\.video.id) == ["todayVid01", "todayVid02", "yestVid0001", "monVid00001", "dec16Vid001", "oldVid00001"])
        #expect(page.continuation == "next-page")
        #expect(page.entries.map(\.watchedDay) == [
            dayStart(2026, 12, 23), dayStart(2026, 12, 23), dayStart(2026, 12, 22),
            dayStart(2026, 12, 21), dayStart(2026, 12, 16), dayStart(2024, 12, 16),
        ])

        let continued = try json("""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
            \(section("Dec 15", "dec15Vid001")),
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"page-three"}}}}
        ]}}]}
        """)
        let next = AccountParsing.parseHistoryPage(continued, now: now, calendar: calendar)
        #expect(next.entries.map(\.video.id) == ["dec15Vid001"])
        #expect(next.entries.first?.watchedDay == dayStart(2026, 12, 15))
        #expect(next.continuation == "page-three")

        #expect(TimeFormat.historyDayLabel(for: dayStart(2026, 12, 23), now: now, calendar: calendar) == "today")
        #expect(TimeFormat.historyDayLabel(for: dayStart(2026, 12, 22), now: now, calendar: calendar) == "yesterday")
        #expect(TimeFormat.historyDayLabel(for: dayStart(2026, 12, 21), now: now, calendar: calendar) == "Monday")
        #expect(TimeFormat.historyDayLabel(for: dayStart(2026, 12, 16), now: now, calendar: calendar) == "Dec 16")
        #expect(TimeFormat.historyDayLabel(for: dayStart(2024, 12, 16), now: now, calendar: calendar) == "Dec 16, 2024")
    }

    @Test @MainActor func historyImportWalksAllContinuationPages() async throws {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let manager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)

        let pages: [[String: Any]] = [
            // An empty first page must not stop older history from importing.
            ["contents": [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "t1"]]]]]],
            ["contents": [
                ["videoRenderer": ["videoId": "histPage2a", "title": ["simpleText": "Two A"]]],
                ["videoRenderer": ["videoId": "histPage2b", "title": ["simpleText": "Two B"]]],
                ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "t2"]]]],
            ]],
            ["contents": [
                ["videoRenderer": ["videoId": "histPage3a", "title": ["simpleText": "Three A"]]],
                ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "t3"]]]],
            ]],
            ["contents": [
                ["videoRenderer": ["videoId": "histPage4a", "title": ["simpleText": "Four A"]]],
                ["videoRenderer": ["videoId": "histPage4b", "title": ["simpleText": "Four B"]]],
                ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "t4"]]]],
            ]],
            ["contents": [
                // Duplicate of an earlier page is ignored by the importer.
                ["videoRenderer": ["videoId": "histPage2a", "title": ["simpleText": "Two A"]]],
                ["videoRenderer": ["videoId": "histPage5a", "title": ["simpleText": "Five A"]]],
            ]],
        ]
        var requestedTokens: [String?] = []
        manager.historyPageFetcher = { body in
            let token = body["continuation"] as? String
            requestedTokens.append(token)
            let index = token.flatMap { Int($0.dropFirst()) } ?? 0
            let data = try JSONSerialization.data(withJSONObject: pages[index])
            return try JSONValue.parse(data)
        }
        let imported = await manager.importWatchHistory(into: store)
        #expect(requestedTokens == [nil, "t1", "t2", "t3", "t4"])
        #expect(imported == 6)
        #expect(store.history.count == 6)
        #expect(Set(store.history.map(\.video.id)) == Set(
            ["histPage2a", "histPage2b", "histPage3a", "histPage4a", "histPage4b", "histPage5a"]
        ))
        #expect(store.historyEntry(for: "histPage5a") != nil)
    }

    @Test func historySectionsParseDayFirstDatesAndCarryAcrossPages() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 13))!
        func dayStart(_ year: Int, _ month: Int, _ day: Int) -> Int {
            Int(calendar.startOfDay(for: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
                .timeIntervalSince1970)
        }
        func section(_ title: String, _ id: String) -> String {
            """
            {"itemSectionRenderer":{"header":{"itemSectionHeaderRenderer":{"title":{"simpleText":"\(title)"}}},
             "contents":[{"videoRenderer":{"videoId":"\(id)","title":{"simpleText":"Video"}}}]}}
            """
        }
        let dayFirst = try json("""
        {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[
            \(section("16 Dec 2026", "dayFirst001")),
            \(section("16 Dec", "dayFirst002")),
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"older-day"}}}}
        ]}}}}]}}}
        """)
        let firstPage = AccountParsing.parseHistoryPage(dayFirst, now: now, calendar: calendar)
        #expect(firstPage.entries.map(\.watchedDay) == [
            dayStart(2026, 12, 16), dayStart(2026, 12, 16),
        ])
        #expect(firstPage.trailingWatchedDay == dayStart(2026, 12, 16))

        let continued = try json("""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
            {"videoRenderer":{"videoId":"carryVid001","title":{"simpleText":"Carried"}}}
        ]}}]}
        """)
        let secondPage = AccountParsing.parseHistoryPage(
            continued,
            now: now,
            calendar: calendar,
            carriedWatchedDay: firstPage.trailingWatchedDay
        )
        #expect(secondPage.entries.count == 1)
        #expect(secondPage.entries.first?.watchedDay == dayStart(2026, 12, 16))
        #expect(secondPage.trailingWatchedDay == dayStart(2026, 12, 16))

        let nextHeader = try json("""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
            \(section("Yesterday", "newDayVid01"))
        ]}}]}
        """)
        let thirdPage = AccountParsing.parseHistoryPage(
            nextHeader,
            now: now,
            calendar: calendar,
            carriedWatchedDay: dayStart(2026, 12, 16)
        )
        #expect(thirdPage.entries.first?.watchedDay == dayStart(2026, 12, 22))
        #expect(thirdPage.trailingWatchedDay == dayStart(2026, 12, 22))
    }

    @Test func historySectionBucketsResolveAndPersist() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 13))!
        func dayStart(_ year: Int, _ month: Int, _ day: Int) -> Int {
            Int(calendar.startOfDay(for: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
                .timeIntervalSince1970)
        }
        func section(_ title: String, _ id: String) -> String {
            """
            {"itemSectionRenderer":{"header":{"itemSectionHeaderRenderer":{"title":{"simpleText":"\(title)"}}},
             "contents":[{"videoRenderer":{"videoId":"\(id)","title":{"simpleText":"Video"}}}]}}
            """
        }
        let root = try json("""
        {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[
            \(section("This week", "weekVid0001")),
            \(section("Last week", "prevVid0001")),
            \(section("December 2024", "monthVid001")),
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"older-bucket"}}}}
        ]}}}}]}}}
        """)
        let page = AccountParsing.parseHistoryPage(root, now: now, calendar: calendar)
        #expect(page.entries.map(\.video.id) == ["weekVid0001", "prevVid0001", "monthVid001"])
        #expect(page.entries.map(\.watchedDay) == [
            dayStart(2026, 12, 21), dayStart(2026, 12, 14), dayStart(2024, 12, 1),
        ])
        #expect(page.entries.map(\.watchedPrecision) == [.week, .week, .month])
        #expect(page.entries.allSatisfy { $0.importedDateLabel == nil })
        #expect(page.trailingPrecision == .month)
        #expect(page.trailingDateLabel == nil)

        let sundayNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 13))!
        let sundayThisWeek = AccountParsing.historySectionDate(for: "This week", now: sundayNow, calendar: calendar)
        #expect(sundayThisWeek?.day == dayStart(2026, 12, 21))
        #expect(sundayThisWeek?.precision == .week)
        #expect(sundayThisWeek?.customLabel == nil)
        let sundayLastWeek = AccountParsing.historySectionDate(for: "Last week", now: sundayNow, calendar: calendar)
        #expect(sundayLastWeek?.day == dayStart(2026, 12, 14))
        #expect(sundayLastWeek?.precision == .week)
        #expect(AccountParsing.historySectionDate(for: "December 2024", now: sundayNow, calendar: calendar)?.day == dayStart(2024, 12, 1))
        #expect(AccountParsing.historySectionDate(for: "December 2024", now: sundayNow, calendar: calendar)?.precision == .month)
        #expect(AccountParsing.historySectionDate(for: "Today", now: sundayNow, calendar: calendar)?.precision == nil)
        #expect(AccountParsing.historySectionDate(for: "Today", now: sundayNow, calendar: calendar)?.customLabel == nil)

        let continued = try json("""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
            {"videoRenderer":{"videoId":"carryBkt001","title":{"simpleText":"Carried bucket"}}}
        ]}}]}
        """)
        let carried = AccountParsing.parseHistoryPage(
            continued,
            now: now,
            calendar: calendar,
            carriedWatchedDay: page.trailingWatchedDay,
            carriedPrecision: page.trailingPrecision,
            carriedDateLabel: page.trailingDateLabel
        )
        #expect(carried.entries.first?.watchedDay == dayStart(2024, 12, 1))
        #expect(carried.entries.first?.watchedPrecision == .month)
        #expect(carried.entries.first?.importedDateLabel == nil)

        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        let importedAt = Int(now.timeIntervalSince1970)
        #expect(store.mergeRemoteHistory(page.entries, importedAt: importedAt) == 3)
        #expect(store.historyEntry(for: "weekVid0001")?.importedPrecision == .week)
        #expect(store.historyEntry(for: "monthVid001")?.importedPrecision == .month)
        #expect(store.historyEntry(for: "weekVid0001")?.importedDateLabel == nil)
        #expect(store.mergeRemoteHistory(page.entries, importedAt: importedAt + 10) == 0)

        let reopened = LibraryStore(path: path)
        #expect(reopened.historyEntry(for: "prevVid0001")?.importedPrecision == .week)
        #expect(reopened.historyEntry(for: "monthVid001")?.isImported == true)
        let relabeled = RemoteHistoryEntry(
            video: page.entries[2].video,
            watchedDay: dayStart(2025, 1, 1),
            watchedPrecision: .week
        )
        #expect(reopened.mergeRemoteHistory([relabeled], importedAt: importedAt + 20) == 1)
        #expect(reopened.historyEntry(for: "monthVid001")?.importedPrecision == .week)
        #expect(LibraryStore(path: path).historyEntry(for: "monthVid001")?.importedPrecision == .week)
        let custom = RemoteHistoryEntry(
            video: page.entries[2].video,
            watchedDay: dayStart(2025, 2, 1),
            importedDateLabel: "earlier in 2025"
        )
        #expect(reopened.mergeRemoteHistory([custom], importedAt: importedAt + 30) == 1)
        #expect(reopened.historyEntry(for: "monthVid001")?.importedPrecision == nil)
        #expect(reopened.historyEntry(for: "monthVid001")?.importedDateLabel == "earlier in 2025")
        #expect(LibraryStore(path: path).historyEntry(for: "monthVid001")?.importedDateLabel == "earlier in 2025")

        // Coarse labels are derived relative to "now" so they age instead of
        // displaying stale phrases forever.
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2026, 12, 21),
            isImported: true,
            importedPrecision: .week,
            now: now,
            calendar: calendar
        ) == "this week")
        let nextWeek = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 13))!
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2026, 12, 21),
            isImported: true,
            importedPrecision: .week,
            now: nextWeek,
            calendar: calendar
        ) == "last week")
        let laterYear = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 13))!
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2026, 12, 21),
            isImported: true,
            importedPrecision: .week,
            now: laterYear,
            calendar: calendar
        ) == "the week of Dec 21, 2026")
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2026, 12, 1),
            isImported: true,
            importedPrecision: .month,
            now: now,
            calendar: calendar
        ) == "this month")
        let nextMonth = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 13))!
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2026, 12, 1),
            isImported: true,
            importedPrecision: .month,
            now: nextMonth,
            calendar: calendar
        ) == "last month")
        let laterMonth = calendar.date(from: DateComponents(year: 2027, month: 2, day: 10, hour: 13))!
        #expect(TimeFormat.historyWatchedLabel(
            for: dayStart(2024, 12, 1),
            isImported: true,
            importedPrecision: .month,
            now: laterMonth,
            calendar: calendar
        ) == "in December 2024")
    }

    @Test func historyUnknownAndAlternativeHeadersStayImported() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 13))!
        func dayStart(_ year: Int, _ month: Int, _ day: Int) -> Int {
            Int(calendar.startOfDay(for: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
                .timeIntervalSince1970)
        }
        func section(_ title: String, _ id: String) -> String {
            """
            {"itemSectionRenderer":{"header":{"itemSectionHeaderRenderer":{"title":{"simpleText":"\(title)"}}},
             "contents":[{"videoRenderer":{"videoId":"\(id)","title":{"simpleText":"Video"}}}]}}
            """
        }
        let root = try json("""
        {"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[
            \(section("Yesterday", "knownDay001")),
            \(section("Earlier this year", "customVid01")),
            \(section("16th Dec 2026", "ordinalVid1")),
            \(section("2024-12-16", "isoDateVid1")),
            \(section("December", "monthName01"))
        ]}}}}]}}}
        """)
        let page = AccountParsing.parseHistoryPage(root, now: now, calendar: calendar)
        #expect(page.entries.map(\.video.id) == [
            "knownDay001", "customVid01", "ordinalVid1", "isoDateVid1", "monthName01",
        ])
        #expect(page.entries.map(\.watchedDay) == [
            dayStart(2026, 12, 22), dayStart(2026, 12, 21), dayStart(2026, 12, 16),
            dayStart(2024, 12, 16), dayStart(2026, 12, 1),
        ])
        #expect(page.entries.map(\.watchedPrecision) == [nil, nil, nil, nil, .month])
        #expect(page.entries[1].importedDateLabel == "earlier this year")

        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        #expect(store.mergeRemoteHistory(page.entries, importedAt: Int(now.timeIntervalSince1970)) == 5)
        #expect(store.history.allSatisfy { $0.isImported })
        #expect(store.history.allSatisfy { $0.watchedAt >= dayStart(2024, 12, 1) })
        let custom = try #require(store.historyEntry(for: "customVid01"))
        #expect(custom.isImported)
        #expect(TimeFormat.historyWatchedLabel(
            for: custom.watchedAt,
            isImported: custom.isImported,
            importedPrecision: custom.importedPrecision,
            importedDateLabel: custom.importedDateLabel,
            now: now,
            calendar: calendar
        ) == "earlier this year")
        #expect(TimeFormat.historyWatchedLabel(
            for: custom.watchedAt,
            isImported: custom.isImported,
            importedPrecision: custom.importedPrecision,
            importedDateLabel: custom.importedDateLabel,
            now: now,
            calendar: calendar
        ) != "1 hour ago")
    }

    @Test @MainActor func historyImportStopsAtKnownEntryWhenIncremental() async throws {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let manager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        let calendar = Calendar.current
        let now = Date()
        let nowInt = Int(now.timeIntervalSince1970)
        let todayStart = Int(calendar.startOfDay(for: now).timeIntervalSince1970)
        let known = VideoItem(id: "knownVid001", title: "Known", durationSeconds: 300)
        #expect(store.mergeRemoteHistory([
            RemoteHistoryEntry(video: known, progress: 30, watchedDay: todayStart),
        ], importedAt: nowInt) == 1)
        let knownWatchedAt = store.historyEntry(for: known.id)!.watchedAt
        let identity = try #require(manager.activeIdentity)
        store.setKV(identity, forKey: "history_sync_account")
        store.setKV("1", forKey: "history_timezone_sync_v1")

        var requestedTokens: [String?] = []
        manager.historyPageFetcher = { body in
            let token = body["continuation"] as? String
            requestedTokens.append(token)
            if token != nil {
                let extra = try JSONSerialization.data(withJSONObject: [
                    "contents": [[
                        "videoRenderer": ["videoId": "shouldNot01", "title": ["simpleText": "Older page"]],
                    ]],
                ])
                return try JSONValue.parse(extra)
            }
            let root: [String: Any] = [
                "contents": [
                    "twoColumnBrowseResultsRenderer": [
                        "tabs": [[
                            "tabRenderer": [
                                "content": [
                                    "sectionListRenderer": [
                                        "contents": [
                                            ["itemSectionRenderer": [
                                                "header": ["itemSectionHeaderRenderer": ["title": ["simpleText": "Today"]]],
                                                "contents": [
                                                    ["videoRenderer": ["videoId": "newHist0001", "title": ["simpleText": "New"]]],
                                                    ["videoRenderer": ["videoId": "knownVid001", "title": ["simpleText": "Known"]]],
                                                ],
                                            ]],
                                            ["continuationItemRenderer": [
                                                "continuationEndpoint": ["continuationCommand": ["token": "older-page"]],
                                            ]],
                                        ],
                                    ],
                                ],
                            ],
                        ]],
                    ],
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: root)
            return try JSONValue.parse(data)
        }
        let imported = await manager.importWatchHistory(into: store)
        #expect(requestedTokens == [nil], "stops once the first known imported entry is reached")
        #expect(imported == 1)
        let newEntry = try #require(store.historyEntry(for: "newHist0001"))
        #expect(newEntry.isImported)
        #expect(newEntry.watchedAt >= todayStart && newEntry.watchedAt <= nowInt)
        #expect(store.historyEntry(for: known.id)?.watchedAt == knownWatchedAt)
        #expect(store.historyEntry(for: "shouldNot01") == nil)
    }

    @Test @MainActor func historyImportFullScansOnceAfterTimeZoneFix() async throws {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let manager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        let calendar = Calendar.current
        let now = Date()
        let todayStart = Int(calendar.startOfDay(for: now).timeIntervalSince1970)
        let yesterdayStart = Int(calendar.date(byAdding: .day, value: -1,
                                               to: calendar.startOfDay(for: now))!.timeIntervalSince1970)
        let known = VideoItem(id: "knownVid001", title: "Known", durationSeconds: 300)
        let older = VideoItem(id: "olderVid001", title: "Older", durationSeconds: 300)
        #expect(store.mergeRemoteHistory([
            RemoteHistoryEntry(video: known, watchedDay: yesterdayStart),
            RemoteHistoryEntry(video: older, watchedDay: yesterdayStart),
        ], importedAt: Int(now.timeIntervalSince1970)) == 2)
        let identity = try #require(manager.activeIdentity)
        // Simulate a library imported before the local-timezone request fix:
        // the account scan was complete, but the timezone repair never ran.
        store.setKV(identity, forKey: "history_sync_account")

        func section(_ title: String, _ ids: [String]) -> [String: Any] {
            [
                "itemSectionRenderer": [
                    "header": ["itemSectionHeaderRenderer": ["title": ["simpleText": title]]],
                    "contents": ids.map { id in
                        ["videoRenderer": ["videoId": id, "title": ["simpleText": id]]]
                    },
                ],
            ]
        }
        var requestedTokens: [String?] = []
        manager.historyPageFetcher = { body in
            let token = body["continuation"] as? String
            requestedTokens.append(token)
            let root: [String: Any] = token == nil
                ? ["contents": [
                    "twoColumnBrowseResultsRenderer": [
                        "tabs": [[
                            "tabRenderer": [
                                "content": [
                                    "sectionListRenderer": [
                                        "contents": [
                                            section("Today", ["newToday001", "knownVid001"]),
                                            ["continuationItemRenderer": [
                                                "continuationEndpoint": ["continuationCommand": ["token": "older-page"]],
                                            ]],
                                        ],
                                    ],
                                ],
                            ],
                        ]],
                    ],
                ]]
                : ["onResponseReceivedActions": [[
                    "appendContinuationItemsAction": [
                        "continuationItems": [section("Yesterday", ["olderVid001"])],
                    ],
                ]]]
            let data = try JSONSerialization.data(withJSONObject: root)
            return try JSONValue.parse(data)
        }
        let imported = await manager.importWatchHistory(into: store)
        #expect(requestedTokens == [nil, "older-page"], "runs one full scan to relabel older imports")
        #expect(imported == 2)
        #expect(store.kvValue(forKey: "history_timezone_sync_v1") == "1")
        let knownAfter = try #require(store.historyEntry(for: "knownVid001"))
        #expect(calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(knownAfter.watchedAt)))
            == calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(todayStart))))
        #expect(store.historyEntry(for: "newToday001") != nil)
        #expect(store.historyEntry(for: "olderVid001") != nil)

        // Later automatic refreshes return to incremental single-page imports.
        requestedTokens.removeAll()
        _ = await manager.importWatchHistory(into: store)
        #expect(requestedTokens == [nil])
    }

    @Test @MainActor func historyImportCoalescesConcurrentRefreshes() async throws {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let manager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        var fetchCount = 0
        manager.historyPageFetcher = { _ in
            fetchCount += 1
            try await Task.sleep(for: .milliseconds(60))
            let data = try JSONSerialization.data(withJSONObject: [
                "contents": [[
                    "videoRenderer": ["videoId": "coalesce001", "title": ["simpleText": "Coalesced"]],
                ]],
            ])
            return try JSONValue.parse(data)
        }
        async let first = manager.importWatchHistory(into: store)
        async let second = manager.importWatchHistory(into: store)
        let firstResult = await first
        let secondResult = await second
        #expect(fetchCount == 1)
        #expect(firstResult == 1)
        #expect(secondResult == 1)
        #expect(store.history.count == 1)
    }

    @Test @MainActor func historyImportPartialOrEmptyScanDoesNotMarkAccountComplete() async throws {
        let browserJSON = """
        {"active":{"browser":{"_0":{"account":{"name":"Test User","handle":"@test","avatar":null},"cookies":{"SID":"sid-value","SAPISID":"sapi-value"}}}},"saved":[]}
        """
        let manager = AccountManager(credentials: MemoryCredentialStore(initial: Data(browserJSON.utf8)))
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        var requestedTokens: [String?] = []
        manager.historyPageFetcher = { body in
            requestedTokens.append(body["continuation"] as? String)
            let root: [String: Any] = [
                "contents": [
                    ["videoRenderer": ["videoId": "partial0001", "title": ["simpleText": "Partial"]]],
                    ["continuationItemRenderer": [
                        "continuationEndpoint": ["continuationCommand": ["token": "next-page"]],
                    ]],
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: root)
            return try JSONValue.parse(data)
        }
        let partial = await manager.importWatchHistory(into: store, includeOlder: false)
        #expect(partial == 1)
        #expect(requestedTokens == [nil])
        #expect(store.kvValue(forKey: "history_sync_account") == nil)

        manager.historyPageFetcher = { _ in try JSONValue.parse(Data("{}".utf8)) }
        let empty = await manager.importWatchHistory(into: store)
        #expect(empty == 0)
        #expect(store.kvValue(forKey: "history_sync_account") == nil)
    }

    @Test func historyTimelineGroupsAndImportedLabels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15))!
        func time(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Int {
            Int(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
                .timeIntervalSince1970)
        }
        func entry(_ id: String, _ watchedAt: Int, imported: Bool = false) -> HistoryEntry {
            HistoryEntry(video: VideoItem(id: id, title: id), watchedAt: watchedAt,
                         progress: 0, duration: 0, isImported: imported)
        }
        let todayLocal = entry("todayLocal1", time(2026, 12, 26, 12))
        let todayImported = entry("todayImprt1", time(2026, 12, 26, 10), imported: true)
        let yesterdayImported = entry("yestImprt01", time(2026, 12, 25, 23, 59), imported: true)
        let weekLocal = entry("weekLocal01", time(2026, 12, 23, 9))
        let weekImported = entry("weekImprt01", time(2026, 12, 23, 23, 59), imported: true)
        let olderImported = entry("oldImprt001", time(2026, 12, 16, 23, 59), imported: true)
        let history = [todayLocal, todayImported, yesterdayImported, weekLocal, weekImported, olderImported]

        let groups = HistoryTimeline.groups(history, now: now, calendar: calendar)
        #expect(groups.map(\.label) == ["Today", "Yesterday", "This week", "Earlier"])
        #expect(groups[0].entries.map(\.id) == [todayLocal.id, todayImported.id])
        #expect(groups[1].entries.map(\.id) == [yesterdayImported.id])
        #expect(groups[2].entries.map(\.id) == [weekLocal.id, weekImported.id])
        #expect(groups[3].entries.map(\.id) == [olderImported.id])

        #expect(TimeFormat.historyWatchedLabel(for: todayLocal.watchedAt, isImported: false, now: now, calendar: calendar) == "3 hours ago")
        #expect(TimeFormat.historyWatchedLabel(for: todayImported.watchedAt, isImported: true, now: now, calendar: calendar) == "today")
        #expect(TimeFormat.historyWatchedLabel(for: yesterdayImported.watchedAt, isImported: true, now: now, calendar: calendar) == "yesterday")
        #expect(TimeFormat.historyWatchedLabel(for: weekImported.watchedAt, isImported: true, now: now, calendar: calendar) == "3 days ago")
        #expect(TimeFormat.historyWatchedLabel(for: weekLocal.watchedAt, isImported: false, now: now, calendar: calendar) == "3 days ago")
        #expect(TimeFormat.historyWatchedLabel(for: olderImported.watchedAt, isImported: true, now: now, calendar: calendar) == "Dec 16")
    }

    @Test func historyAutoSyncPolicyThrottlesBursts() {
        var policy = HistoryAutoSyncPolicy()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = policy.consumeAttempt(now: start)
        let burst = policy.consumeAttempt(now: start.addingTimeInterval(1))
        let beforeInterval = policy.consumeAttempt(now: start.addingTimeInterval(HistoryAutoSyncPolicy.minimumInterval - 0.01))
        let afterInterval = policy.consumeAttempt(now: start.addingTimeInterval(HistoryAutoSyncPolicy.minimumInterval))
        let secondBurst = policy.consumeAttempt(now: start.addingTimeInterval(HistoryAutoSyncPolicy.minimumInterval + 0.5))
        #expect(first)
        #expect(!burst)
        #expect(!beforeInterval)
        #expect(afterInterval)
        #expect(!secondBurst)
    }

    @Test func statsPingURLMergesAndDeduplicatesFields() {
        let base = "https://www.youtube.com/api/stats/watchtime?ns=yt&el=detailpage&cpn=oldcpn&len=999&c=OLD"
        let url = AccountParsing.statsPingURL(
            base: base, cpn: "NEWCPN", length: 620.5, elapsed: 12.5,
            fields: [("cmt", "83.000"), ("st", "83.000"), ("state", "playing"), ("final", "1")]
        )
        let text = url?.absoluteString ?? ""
        #expect(text.hasPrefix("https://www.youtube.com/api/stats/watchtime?"))
        #expect(text.contains("cpn=NEWCPN"))
        #expect(!text.contains("cpn=oldcpn"))
        #expect(text.contains("len=620.500"))
        #expect(!text.contains("len=999"))
        #expect(text.contains("c=TVHTML5"), "existing keys are replaced in place")
        #expect(!text.contains("c=OLD"))
        // Every query key appears once.
        let query = text.split(separator: "?").last.map(String.init) ?? ""
        let keys = query.split(separator: "&").compactMap { $0.split(separator: "=").first.map(String.init) }
        #expect(Set(keys).count == keys.count)
        #expect(text.contains("ver=2"))
        #expect(text.contains("cver=\(AccountParsing.tvPlaybackVersion)"))
        #expect(text.contains("cplatform=TV"))
        #expect(text.contains("state=playing"))
        #expect(text.contains("final=1"))
        #expect(text.contains("rt=12.500"))
    }

    @Test func webWatchHistoryPingURLAndBootstrapParsers() {
        let base = "https://www.youtube.com/api/stats/watchtime?ns=yt&el=detailpage&cpn=oldcpn&len=999&c=OLD&ver=1"
        let url = AccountParsing.statsPingURL(
            base: base, cpn: "WEB-CPN_12345678", length: 300.5, elapsed: 12.25,
            fields: [("cmt", "12.000"), ("st", "0.000"), ("et", "12.000"),
                     ("state", "playing"), ("rtn", "1"), ("rti", "1"),
                     ("idpj", "-1"), ("ldpj", "-1")],
            client: .web, clientVersion: "2.20261222.00.00"
        )
        let text = url?.absoluteString ?? ""
        #expect(text.contains("cpn=WEB-CPN_12345678"))
        #expect(!text.contains("cpn=oldcpn"))
        #expect(text.contains("c=WEB"))
        #expect(!text.contains("TVHTML5"))
        #expect(text.contains("cver=2.20261222.00.00"))
        #expect(text.contains("cplayer=UNIPLAYER"))
        #expect(text.contains("cplatform=DESKTOP"))
        #expect(text.contains("cos=Windows"))
        #expect(text.contains("cosver=10.0"))
        #expect(text.contains("cbr=Chrome"))
        #expect(text.contains("cbrver=140.0.0.0"))
        #expect(text.contains("ver=2"))
        #expect(text.contains("len=300.500"))
        #expect(text.contains("rt=12.250"))
        #expect(text.contains("state=playing"))

        let html = #"{"INNERTUBE_CLIENT_VERSION":"2.20261222.00.00","jsUrl":"\/s\/player\/abc123\/player_embed_es6_tcl.vflset\/en_US\/base.js"}"#
        #expect(AccountParsing.parseWebClientVersion(html) == "2.20261222.00.00")
        #expect(AccountParsing.parseWebPlayerScriptURL(html)
                == "https://www.youtube.com/s/player/abc123/player_embed_es6_tcl.vflset/en_US/base.js")
        #expect(AccountParsing.parseWebPlayerScriptURL(#"{"jsUrl":"https://evil.example/s/player/abc/base.js"}"#) == nil)
        #expect(AccountParsing.parseWebPlayerScriptURL(#"{"jsUrl":"https://www.youtube.com/s/player/abc/other.js"}"#) == nil)
        #expect(AccountParsing.parseSignatureTimestamp("var x={signatureTimestamp:20802001};") == 20802001)
        #expect(AccountParsing.parseSignatureTimestamp("var x={signatureTimestamp: notANumber};") == nil)
    }

    @Test func remoteHistoryAndSearchMerge() {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }

        // A locally watched video keeps its local position when remote history is merged.
        let local = VideoItem(id: "localVid001", title: "Local", durationSeconds: 200)
        store.recordHistory(video: local, progress: 42, duration: 200)

        let remote1 = RemoteHistoryEntry(
            video: VideoItem(id: "remoteVid01", title: "Remote one", channelName: "Chan", durationSeconds: 600),
            progress: 120, removalToken: nil
        )
        let remote2 = RemoteHistoryEntry(video: VideoItem(id: "localVid001", title: "Local", durationSeconds: 200), progress: 180)
        let remote3 = RemoteHistoryEntry(video: VideoItem(id: "remoteVid02", title: "Remote two", durationSeconds: 300), progress: nil)
        let imported = store.mergeRemoteHistory([remote1, remote2, remote3], importedAt: 1_000_000_000)
        #expect(imported == 2)
        #expect(store.history.count == 3)
        #expect(store.historyEntry(for: "localVid001")?.progress == 42, "local progress wins")
        #expect(store.historyEntry(for: "remoteVid01")?.progress == 120)
        #expect(store.historyEntry(for: "remoteVid01")?.duration == 600)
        // Remote order is preserved: newest first below local watches.
        let migrated = store.history.filter { $0.video.id.hasPrefix("remote") }.map(\.video.id)
        #expect(migrated == ["remoteVid01", "remoteVid02"])
        // Merging again adds nothing.
        #expect(store.mergeRemoteHistory([remote1, remote3], importedAt: 1_000_000_100) == 0)

        store.addSearch("local search")
        let added = store.mergeRemoteSearchHistory(["remote newest", "remote older", "local search"])
        #expect(added == 2)
        #expect(store.searchHistory.first == "local search")
        #expect(store.searchHistory.contains("remote newest"))
        #expect(store.searchHistory.firstIndex(of: "remote newest")! < store.searchHistory.firstIndex(of: "remote older")!)
        #expect(store.mergeRemoteSearchHistory(["remote newest"]) == 0)
    }

    @Test @MainActor func remoteHistoryDayDatesMarkImportedAndRepairLegacy() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        func dayStart(_ year: Int, _ month: Int, _ day: Int) -> Int {
            Int(calendar.startOfDay(for: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
                .timeIntervalSince1970)
        }
        func remote(_ id: String, day: Int? = nil) -> RemoteHistoryEntry {
            RemoteHistoryEntry(video: VideoItem(id: id, title: id, durationSeconds: 300),
                               progress: 30, watchedDay: day)
        }
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = LibraryStore(path: path)
        let local = VideoItem(id: "localVid001", title: "Local", durationSeconds: 200)
        store.recordHistory(video: local, progress: 42, duration: 200)
        let localBefore = store.historyEntry(for: local.id)!
        #expect(localBefore.localWatchedAt == localBefore.watchedAt)

        // Old-style imported rows with artificial one-hour-ago timestamps.
        let importedAt = localBefore.watchedAt - 86_400
        #expect(store.mergeRemoteHistory([
            remote("legacyA0001"), remote("legacyB0001"), remote("legacyC0001"),
            remote("legacyD0001"),
        ], importedAt: importedAt) == 4)
        #expect(!store.historyEntry(for: "legacyA0001")!.isImported)
        #expect(store.historyEntry(for: "legacyA0001")!.watchedAt == importedAt - 3600)

        let day = dayStart(2026, 12, 16)
        let entries = [
            remote("legacyA0001", day: day), remote("legacyB0001", day: day),
            remote("legacyC0001", day: day), remote("legacyD0001", day: day),
            remote("newVid00001", day: day), remote("localVid001", day: day),
        ]
        let merged = store.mergeRemoteHistory(entries, importedAt: localBefore.watchedAt + 10)
        #expect(merged == 6, "four legacy repairs + local promotion + one new import")
        for id in ["legacyA0001", "legacyB0001", "legacyC0001", "legacyD0001", "newVid00001", "localVid001"] {
            let entry = store.historyEntry(for: id)!
            #expect(entry.isImported)
            #expect(entry.watchedAt >= day && entry.watchedAt < day + 86_400)
            #expect(TimeFormat.historyDayLabel(for: entry.watchedAt, now: Date(timeIntervalSince1970: TimeInterval(localBefore.watchedAt)),
                                              calendar: calendar) == "Dec 16")
        }
        // A locally watched video that also appears in YouTube history is
        // promoted to the imported timeline while keeping its resume progress.
        let localAfter = store.historyEntry(for: local.id)!
        #expect(localAfter.progress == 42)
        #expect(localAfter.duration == 200)
        #expect(localAfter.localWatchedAt == localBefore.watchedAt)
        // Legacy/date-less rows are promoted for YouTube mode but must not
        // gain fabricated local timestamps or appear in Local history.
        let legacyAfter = try #require(store.historyEntry(for: "legacyA0001"))
        #expect(legacyAfter.isImported)
        #expect(legacyAfter.localWatchedAt == nil)
        #expect(HistoryVisibility.entries(store.history, source: .local).map(\.video.id) == [local.id])
        // Re-syncing the same day is a no-op (no repeated timestamp churn).
        #expect(store.mergeRemoteHistory(entries, importedAt: localBefore.watchedAt + 20) == 0)

        let reopened = LibraryStore(path: path)
        #expect(reopened.historyEntry(for: "legacyA0001")?.isImported == true)
        #expect(reopened.historyEntry(for: "newVid00001")?.isImported == true)
        #expect(reopened.historyEntry(for: local.id)?.isImported == true)
        #expect(reopened.historyEntry(for: local.id)?.progress == 42)
        #expect(reopened.historyEntry(for: local.id)?.localWatchedAt == localBefore.watchedAt)
        #expect(reopened.historyEntry(for: "legacyA0001")?.localWatchedAt == nil)
        #expect(reopened.historyEntry(for: "legacyA0001")?.watchedAt == store.historyEntry(for: "legacyA0001")?.watchedAt)
    }

    @Test func remoteHistoryAnchorsSyncedDayEntriesBelowLocalWatches() throws {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let calendar = Calendar.current
        let todayStart = Int(calendar.startOfDay(for: Date()).timeIntervalSince1970)
        let local = VideoItem(id: "localVid001", title: "Local", durationSeconds: 300)
        let raw = SQLiteDatabase(path: path)
        let localJSON = String(data: try JSONEncoder().encode(local), encoding: .utf8)!
        #expect(raw.execute(
            "INSERT INTO history(video_id, json, watched_at, progress, duration, is_imported) VALUES(?, ?, ?, ?, ?, 0)",
            [local.id, localJSON, todayStart + 12 * 3600, 42.0, 300.0]
        ))
        store.reloadAll()

        let syncedOne = VideoItem(id: "syncedOne01", title: "Synced one", durationSeconds: 600)
        let syncedTwo = VideoItem(id: "syncedTwo01", title: "Synced two", durationSeconds: 300)
        let firstSync = [
            RemoteHistoryEntry(video: syncedOne, progress: 120, watchedDay: todayStart),
            RemoteHistoryEntry(video: syncedTwo, progress: 30, watchedDay: todayStart),
        ]
        let importedAt = todayStart + 18 * 3600
        #expect(store.mergeRemoteHistory(firstSync, importedAt: importedAt) == 2)

        let localEntry = try #require(store.historyEntry(for: local.id))
        let one = try #require(store.historyEntry(for: syncedOne.id))
        let two = try #require(store.historyEntry(for: syncedTwo.id))
        #expect(localEntry.watchedAt == todayStart + 12 * 3600)
        #expect(one.watchedAt < localEntry.watchedAt)
        #expect(two.watchedAt < localEntry.watchedAt)
        #expect(one.watchedAt > two.watchedAt)
        #expect(one.watchedAt >= todayStart)

        let groups = HistoryTimeline.groups(
            store.history,
            now: Date(timeIntervalSince1970: TimeInterval(importedAt)),
            calendar: calendar
        )
        #expect(groups.first?.label == "Today")
        #expect(groups.first?.entries.map(\.video.id) == [local.id, syncedOne.id, syncedTwo.id])

        let syncedNew = VideoItem(id: "syncedNew01", title: "Synced new", durationSeconds: 60)
        let secondSync = [
            RemoteHistoryEntry(video: syncedNew, watchedDay: todayStart),
            firstSync[0],
            firstSync[1],
        ]
        #expect(store.mergeRemoteHistory(secondSync, importedAt: importedAt + 60) == 1)
        #expect(store.history.prefix(4).map(\.video.id) == [
            local.id, syncedNew.id, syncedOne.id, syncedTwo.id,
        ])
        #expect(store.mergeRemoteHistory(secondSync, importedAt: importedAt + 120) == 0)
        #expect(store.history.prefix(4).map(\.video.id) == [
            local.id, syncedNew.id, syncedOne.id, syncedTwo.id,
        ])
    }

    @Test func historyMigrationClustersExistingImportedEntriesBelowLocalWatches() throws {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let calendar = Calendar.current
        let todayStart = Int(calendar.startOfDay(for: Date()).timeIntervalSince1970)
        let raw = SQLiteDatabase(path: path)
        #expect(raw.execute("DELETE FROM kv WHERE key = 'history_timeline_cluster_v1'"))
        #expect(raw.execute("DELETE FROM kv WHERE key = 'history_local_reference_v1'"))

        func insert(_ video: VideoItem, watchedAt: Int, imported: Bool) throws {
            let json = String(data: try JSONEncoder().encode(video), encoding: .utf8)!
            #expect(raw.execute(
                "INSERT INTO history(video_id, json, watched_at, progress, duration, is_imported) VALUES(?, ?, ?, ?, ?, ?)",
                [video.id, json, watchedAt, 10.0, 300.0, imported ? 1 : 0]
            ))
        }
        let local = VideoItem(id: "localVid002", title: "Local")
        let olderSynced = VideoItem(id: "syncedOld01", title: "Older synced")
        let newerSynced = VideoItem(id: "syncedNew02", title: "Newer synced")
        try insert(local, watchedAt: todayStart + 12 * 3600, imported: false)
        try insert(olderSynced, watchedAt: todayStart + 17 * 3600, imported: true)
        try insert(newerSynced, watchedAt: todayStart + 18 * 3600, imported: true)

        let reopened = LibraryStore(path: path)
        let localEntry = try #require(reopened.historyEntry(for: local.id))
        let older = try #require(reopened.historyEntry(for: olderSynced.id))
        let newer = try #require(reopened.historyEntry(for: newerSynced.id))
        #expect(localEntry.watchedAt == todayStart + 12 * 3600)
        #expect(localEntry.localWatchedAt == todayStart + 12 * 3600)
        #expect(newer.watchedAt < localEntry.watchedAt)
        #expect(older.watchedAt < localEntry.watchedAt)
        #expect(newer.watchedAt > older.watchedAt)
        #expect(reopened.history.prefix(3).map(\.video.id) == [
            local.id, newerSynced.id, olderSynced.id,
        ])
        #expect(reopened.kvValue(forKey: "history_timeline_cluster_v1") == "1")
        #expect(reopened.kvValue(forKey: "history_local_reference_v1") == "1")

        let again = LibraryStore(path: path)
        #expect(again.historyEntry(for: newerSynced.id)?.watchedAt == newer.watchedAt)
        #expect(again.historyEntry(for: olderSynced.id)?.watchedAt == older.watchedAt)
    }

    @Test @MainActor func historySourceSeparatesYouTubeAndLocalHistory() throws {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let local = VideoItem(id: "localOnly01", title: "Local only", durationSeconds: 120)
        let imported = VideoItem(id: "imported001", title: "Imported", durationSeconds: 120)
        store.recordHistory(video: local, progress: 30, duration: 120)
        let localEntryBefore = try #require(store.historyEntry(for: local.id))
        #expect(localEntryBefore.localWatchedAt == localEntryBefore.watchedAt)
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        #expect(store.mergeRemoteHistory([
            RemoteHistoryEntry(video: imported, watchedDay: day),
        ], importedAt: day + 3600) == 1)

        let youTube = HistoryVisibility.entries(store.history, source: .youTube)
        #expect(youTube.map(\.video.id) == [imported.id])
        let localOnly = HistoryVisibility.entries(store.history, source: .local)
        #expect(localOnly.map(\.video.id) == [local.id])
        #expect(localOnly.first?.watchedAt == localEntryBefore.watchedAt)
        #expect(localOnly.first?.isImported == false)
        #expect(localOnly.first?.importedPrecision == nil)
        // Local-visible views keep the local progress reference.
        #expect(store.historyEntry(for: local.id)?.progress == 30)

        // A video present in both sources appears in YouTube mode at its
        // imported day and in Local mode at its exact local watch time.
        #expect(store.mergeRemoteHistory([
            RemoteHistoryEntry(video: local, watchedDay: day),
        ], importedAt: day + 4000) == 1)
        let both = try #require(store.historyEntry(for: local.id))
        #expect(both.isImported)
        #expect(both.localWatchedAt == localEntryBefore.watchedAt)
        #expect(both.progress == 30)
        #expect(Set(HistoryVisibility.entries(store.history, source: .youTube).map(\.video.id)) == [
            local.id, imported.id,
        ])
        let localAfterPromotion = try #require(
            HistoryVisibility.entries(store.history, source: .local).first { $0.video.id == local.id }
        )
        #expect(localAfterPromotion.watchedAt == localEntryBefore.watchedAt)
        #expect(localAfterPromotion.isImported == false)
    }

    @Test func historySearchFiltersByTitleAndChannel() {
        let entries = [
            HistoryEntry(
                video: VideoItem(id: "searchVid01", title: "Café Cooking Show", channelName: "Chef Penguin"),
                watchedAt: 1_800_000_030, progress: 0, duration: 0
            ),
            HistoryEntry(
                video: VideoItem(id: "searchVid02", title: "Memory Prices", channelName: "TechAltar"),
                watchedAt: 1_800_000_020, progress: 0, duration: 0
            ),
            HistoryEntry(
                video: VideoItem(id: "searchVid03", title: "Cooking Live", channelName: "Sizzlek Street Food"),
                watchedAt: 1_800_000_010, progress: 0, duration: 0
            ),
        ]
        #expect(HistorySearch.filter(entries, query: "   ").map(\.video.id) == [
            "searchVid01", "searchVid02", "searchVid03",
        ])
        #expect(HistorySearch.filter(entries, query: "cafe").map(\.video.id) == ["searchVid01"])
        #expect(HistorySearch.filter(entries, query: "COOKING").map(\.video.id) == ["searchVid01", "searchVid03"])
        #expect(HistorySearch.filter(entries, query: "cooking penguin").map(\.video.id) == ["searchVid01"])
        #expect(HistorySearch.filter(entries, query: "techaltar").map(\.video.id) == ["searchVid02"])
        #expect(HistorySearch.filter(entries, query: "CAFÉ").map(\.video.id) == ["searchVid01"])
        #expect(HistorySearch.filter(entries, query: "does not exist").isEmpty)

        let localOnly = HistoryEntry(
            video: VideoItem(id: "hiddenLocal", title: "Hidden Local Cooking"),
            watchedAt: 1_800_000_000, progress: 0, duration: 0,
            localWatchedAt: 1_800_000_000
        )
        let imported = HistoryEntry(
            video: VideoItem(id: "importedOne", title: "Imported Cooking"),
            watchedAt: 1_800_000_000, progress: 0, duration: 0, isImported: true
        )
        let youTubeVisible = HistoryVisibility.entries([localOnly, imported], source: .youTube)
        #expect(HistorySearch.filter(youTubeVisible, query: "cooking").map(\.video.id) == ["importedOne"])
        #expect(HistorySearch.filter(youTubeVisible, query: "hidden").isEmpty)
        let localVisible = HistoryVisibility.entries([localOnly, imported], source: .local)
        #expect(HistorySearch.filter(localVisible, query: "hidden").map(\.video.id) == ["hiddenLocal"])
        #expect(HistorySearch.filter(localVisible, query: "cooking").map(\.video.id) == ["hiddenLocal"])
        let cafeEntry = HistoryEntry(
            video: VideoItem(id: "accentTitle", title: "Cafe Cooking"),
            watchedAt: 1_800_000_000, progress: 0, duration: 0
        )
        #expect(HistorySearch.filter([cafeEntry], query: "café").map(\.video.id) == ["accentTitle"])
    }

    @Test func historyPaginationDefaultsToTenAndCapsPageSizeAtHundred() {
        let entries = (0..<101).map { index in
            HistoryEntry(
                video: VideoItem(id: "pagination", title: "Video \(index)"),
                watchedAt: 1_800_000_000 - index,
                progress: 0,
                duration: 0
            )
        }
        let first = HistoryPagination.page(entries, pageSize: HistoryPagination.defaultPageSize, requestedIndex: 0)
        #expect(first.index == 0)
        #expect(first.pageCount == 11)
        #expect(first.entries.count == 10)
        #expect(first.entries.first?.video.title == "Video 0")
        #expect(first.entries.last?.video.title == "Video 9")

        let clampedLow = HistoryPagination.page(entries, requestedIndex: -4)
        #expect(clampedLow.index == 0)
        let clampedHigh = HistoryPagination.page(entries, requestedIndex: 99)
        #expect(clampedHigh.index == 10)
        #expect(clampedHigh.entries.count == 1)
        #expect(clampedHigh.entries.first?.video.title == "Video 100")

        let twentyFive = HistoryPagination.page(entries, pageSize: 25, requestedIndex: 1)
        #expect(twentyFive.pageCount == 5)
        #expect(twentyFive.entries.count == 25)
        #expect(twentyFive.entries.first?.video.title == "Video 25")

        let maxed = HistoryPagination.page(entries, pageSize: 500, requestedIndex: 0)
        #expect(maxed.pageCount == 2)
        #expect(maxed.entries.count == 100)
        #expect(maxed.entries.first?.video.title == "Video 0")
        let maxedSecond = HistoryPagination.page(entries, pageSize: 500, requestedIndex: 1)
        #expect(maxedSecond.index == 1)
        #expect(maxedSecond.entries.count == 1)
        #expect(maxedSecond.entries.first?.video.title == "Video 100")

        let hundred = Array(entries.prefix(100))
        let exactLast = HistoryPagination.page(hundred, pageSize: 10, requestedIndex: 9)
        #expect(exactLast.pageCount == 10)
        #expect(exactLast.entries.count == 10)
        #expect(exactLast.entries.last?.video.title == "Video 99")
        let tiny = HistoryPagination.page(entries, pageSize: 0, requestedIndex: 0)
        #expect(tiny.entries.count == 1)
        #expect(tiny.pageCount == 101)

        #expect(HistoryPagination.pageSizeOptions.allSatisfy { $0 > 0 && $0 <= HistoryPagination.maxPageSize })
        #expect(HistoryPagination.pageSizeOptions.contains(10))
        #expect(HistoryPagination.pageSizeOptions.contains(100))

        let empty = HistoryPagination.page([], requestedIndex: 0)
        #expect(empty.pageCount == 0)
        #expect(empty.entries.isEmpty)
    }

    @Test @MainActor func recordHistoryUpdatesImportedResumeProgressWithoutMovingTimeline() throws {
        let (store, path) = makeStore()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let imported = VideoItem(id: "imported002", title: "Imported", durationSeconds: 300)
        #expect(store.mergeRemoteHistory([
            RemoteHistoryEntry(video: imported, watchedDay: day),
        ], importedAt: day + 1800) == 1)
        let before = try #require(store.historyEntry(for: imported.id))
        #expect(before.localWatchedAt == nil)

        store.recordHistory(video: imported, progress: 123, duration: 300)
        let after = try #require(store.historyEntry(for: imported.id))
        #expect(after.watchedAt == before.watchedAt)
        #expect(after.isImported)
        #expect(after.importedPrecision == before.importedPrecision)
        #expect(after.importedDateLabel == before.importedDateLabel)
        #expect(after.progress == 123)
        #expect(after.duration == 300)
        #expect(after.localWatchedAt != nil)
        #expect(store.history.first?.video.id == imported.id)
        let localEntry = try #require(HistoryVisibility.entries(store.history, source: .local).first)
        #expect(localEntry.watchedAt == after.localWatchedAt)
        #expect(localEntry.progress == 123)

        let reopened = LibraryStore(path: path)
        let persisted = try #require(reopened.historyEntry(for: imported.id))
        #expect(persisted.watchedAt == before.watchedAt)
        #expect(persisted.isImported)
        #expect(persisted.localWatchedAt == after.localWatchedAt)
        #expect(persisted.progress == 123)
        #expect(persisted.duration == 300)
    }

    // MARK: Persistence & multi-account

    @Test func credentialsPersistAndAccountsSwitch() {
        let store = MemoryCredentialStore()
        let manager = AccountManager(credentials: store)
        #expect(!manager.isSignedIn)
        let expiry = Int(Date().timeIntervalSince1970) + 3600
        let alice = StoredAccount(accessToken: "a1", refreshToken: "r1", expiresAt: expiry,
                                  account: AccountInfo(name: "Alice", handle: "@alice", avatar: nil))
        let bob = StoredAccount(accessToken: "b1", refreshToken: "r2", expiresAt: expiry,
                                account: AccountInfo(name: "Bob", handle: "@bob", avatar: "https://example.com/b.jpg"))
        manager.activate(alice)
        #expect(manager.account?.name == "Alice")
        #expect(manager.otherAccounts.isEmpty)
        manager.activate(bob)
        #expect(manager.account?.name == "Bob")
        #expect(manager.otherAccounts.map(\.name) == ["Alice"])

        // Saved grants are restored on the next launch.
        let reopened = AccountManager(credentials: store)
        #expect(reopened.account?.name == "Bob")
        #expect(reopened.otherAccounts.map(\.name) == ["Alice"])
        // Signing in again with the same channel keeps one saved entry.
        reopened.activate(StoredAccount(accessToken: "a2", refreshToken: "r3", expiresAt: expiry,
                                        account: AccountInfo(name: "Alice", handle: "@alice", avatar: nil)))
        #expect(reopened.account?.name == "Alice")
        #expect(reopened.otherAccounts.map(\.name) == ["Bob"])

        reopened.switchAccount(to: 0)
        #expect(reopened.account?.name == "Bob")
        #expect(reopened.otherAccounts.map(\.name) == ["Alice"])

        reopened.signOut()
        #expect(!reopened.isSignedIn)
        #expect(reopened.otherAccounts.isEmpty)
        let afterSignOut = AccountManager(credentials: store)
        #expect(!afterSignOut.isSignedIn)
    }

    @Test func innerTubeContextsIncludeLocalTimeZone() throws {
        let timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let fields = AccountParsing.timeZoneContextFields(
            timeZone: timeZone,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(fields["timeZone"] as? String == "Asia/Kolkata")
        #expect(fields["utcOffsetMinutes"] as? Int == 330)

        let web = InnerTubeClient.makeWebContext(language: "en", region: "US", timeZone: timeZone)
        let webClient = try #require(web["client"] as? [String: Any])
        #expect(webClient["timeZone"] as? String == "Asia/Kolkata")
        #expect(webClient["utcOffsetMinutes"] as? Int == 330)

        let tv = AccountManager.makeTVContext(language: "en", region: "US", timeZone: timeZone)
        let tvClient = try #require(tv["client"] as? [String: Any])
        #expect(tvClient["timeZone"] as? String == "Asia/Kolkata")
        #expect(tvClient["utcOffsetMinutes"] as? Int == 330)
    }

    @Test func browserSignInHelpersAndWebAccountParsing() throws {
        let cookies = [
            "SAPISID": "s",
            "SID": "session",
            "__Secure-1PAPISID": "p1",
            "__Secure-3PAPISID": "s3",
            "__Secure-3PSID": "session3",
        ]
        #expect(AccountParsing.hasBrowserLogin(cookies))
        #expect(AccountParsing.hasBrowserLogin(["__Secure-3PAPISID": "a", "__Secure-3PSID": "b"]))
        #expect(!AccountParsing.hasBrowserLogin(["SAPISID": "s"]))
        #expect(!AccountParsing.hasBrowserLogin(["SID": "session"]))

        let headers = AccountParsing.webAuthHeaders(cookies: cookies, now: 1_700_000_000)
        #expect(headers["User-Agent"] == InnerTubeClient.browserUA)
        #expect(headers["Cookie"]?.contains("SAPISID=s") == true)
        #expect(headers["Cookie"]?.contains("__Secure-3PSID=session3") == true)
        #expect(headers["X-Origin"] == "https://www.youtube.com")
        #expect(headers["Referer"] == "https://www.youtube.com/")
        #expect(headers["X-Goog-AuthUser"] == "0")
        #expect(headers["X-Youtube-Bootstrap-Logged-In"] == "true")
        let authorization = headers["Authorization"] ?? ""
        let expected = "SAPISIDHASH 1700000000_dca2fad6da3c023136cc520e9283f85210a9edb5 "
            + "SAPISID1PHASH 1700000000_07743c4e7b758e943c3a6f456edc46b9008124a7 "
            + "SAPISID3PHASH 1700000000_b195a4d0ffd7ca3afade472be6658610e277114a"
        #expect(authorization == expected)

        let response = try json("""
        { "contents": { "activeAccountHeaderRenderer": {
            "accountName": { "simpleText": "Grace Hopper" },
            "channelHandle": { "simpleText": "@grace" },
            "accountPhoto": { "thumbnails": [
                { "url": "https://yt3.ggpht.com/a=s88", "width": 88, "height": 88 },
                { "url": "https://yt3.ggpht.com/a=s800", "width": 800, "height": 800 }
            ] }
        } } }
        """)
        let info = AccountParsing.parseWebAccountInfo(response)
        #expect(info?.name == "Grace Hopper")
        #expect(info?.handle == "@grace")
        #expect(info?.avatar?.contains("yt3.ggpht.com") == true)
        #expect(AccountParsing.parseWebAccountInfo(.object([:])) == nil)
    }

    @Test func browserAccountPersistsAcrossLaunchesAndSwitches() {
        let store = MemoryCredentialStore()
        let manager = AccountManager(credentials: store)
        let expiry = Int(Date().timeIntervalSince1970) + 3600
        let browser = BrowserAccount(
            cookies: ["SAPISID": "s1", "SID": "session", "__Secure-3PAPISID": "s1", "__Secure-3PSID": "session"],
            account: AccountInfo(name: "Browser User", handle: "@browser", avatar: nil)
        )
        manager.activate(browser)
        #expect(manager.isSignedIn)
        #expect(manager.account?.name == "Browser User")
        #expect(manager.activeIdentity?.hasPrefix("browser:") == true)

        // Signing in again with the same browser account replaces it instead of duplicating.
        let refreshedBrowser = BrowserAccount(
            cookies: ["SAPISID": "s1", "SID": "session2", "__Secure-3PAPISID": "s1", "__Secure-3PSID": "session2"],
            account: AccountInfo(name: "Browser User", handle: "@browser", avatar: "https://example.com/avatar.jpg")
        )
        manager.activate(refreshedBrowser)
        #expect(manager.otherAccounts.isEmpty)

        let tv = StoredAccount(accessToken: "a1", refreshToken: "r1", expiresAt: expiry,
                               account: AccountInfo(name: "TV User", handle: "@tv", avatar: nil))
        manager.activate(tv)
        #expect(manager.account?.name == "TV User")
        #expect(manager.otherAccounts.map(\.name) == ["Browser User"])

        // Both session kinds survive an app restart, including the browser cookies.
        let reopened = AccountManager(credentials: store)
        #expect(reopened.account?.name == "TV User")
        #expect(reopened.otherAccounts.map(\.name) == ["Browser User"])
        reopened.switchAccount(to: 0)
        #expect(reopened.account?.name == "Browser User")
        #expect(reopened.otherAccounts.map(\.name) == ["TV User"])
        #expect(AccountManager(credentials: store).account?.name == "Browser User")

        reopened.signOut()
        #expect(!AccountManager(credentials: store).isSignedIn)
    }

    @Test func keychainCredentialStorePersistsAndClears() throws {
        let service = "com.tethgar.swiftube.tests.\(UUID().uuidString)"
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftube-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyURL = directory.appendingPathComponent("account.json")
        let expiry = Int(Date().timeIntervalSince1970) + 3600
        let store = KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL)
        defer { store.clear() }

        let manager = AccountManager(credentials: store)
        #expect(!manager.isSignedIn)
        manager.activate(StoredAccount(accessToken: "a", refreshToken: "r", expiresAt: expiry,
                                       account: AccountInfo(name: "Keychain User", handle: "@keychain", avatar: nil)))
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))

        let reopened = AccountManager(credentials: KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL))
        #expect(reopened.account?.name == "Keychain User")
        reopened.activate(StoredAccount(accessToken: "b", refreshToken: "r2", expiresAt: expiry,
                                        account: AccountInfo(name: "Keychain User 2", handle: "@keychain2", avatar: nil)))
        #expect(reopened.otherAccounts.map(\.name) == ["Keychain User"])
        let reopenedAgain = AccountManager(credentials: KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL))
        #expect(reopenedAgain.account?.name == "Keychain User 2")
        reopenedAgain.signOut()
        #expect(KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL).load() == nil)
        #expect(!AccountManager(credentials: KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL)).isSignedIn)
    }

    @Test func keychainCredentialStoreMigratesLegacyFileAndDeletesIt() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftube-credential-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyURL = directory.appendingPathComponent("account.json")
        let service = "com.tethgar.swiftube.tests.\(UUID().uuidString)"
        let expiry = Int(Date().timeIntervalSince1970) + 3600

        // Seed the old plaintext file with the blob AccountManager used to write.
        let memory = MemoryCredentialStore()
        let seedManager = AccountManager(credentials: memory)
        seedManager.activate(StoredAccount(accessToken: "a", refreshToken: "r", expiresAt: expiry,
                                           account: AccountInfo(name: "Legacy User", handle: "@legacy", avatar: nil)))
        let legacyData = try #require(memory.savedData)
        try legacyData.write(to: legacyURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacyURL.path)

        let store = KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL)
        defer { store.clear() }
        let migrated = AccountManager(credentials: store)
        #expect(migrated.account?.name == "Legacy User")
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))

        // The migrated account is read from the Keychain without the legacy file.
        let reopened = AccountManager(credentials: KeychainCredentialStore(service: service, account: "account", legacyFileURL: legacyURL))
        #expect(reopened.account?.name == "Legacy User")
    }

    @Test func accountPlaylistsIncludeWebLockupLayout() throws {
        let response = try json("""
        { "contents": [
            { "lockupViewModel": {
                "contentId": "PLweb", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
                "contentImage": { "thumbnailViewModel": {
                    "image": { "sources": [ { "url": "https://example.com/p.jpg", "width": 720, "height": 404 } ] },
                    "overlays": [ { "thumbnailOverlayBadgeViewModel": { "thumbnailBadges": [
                        { "thumbnailBadgeViewModel": { "text": "25 videos" } }
                    ] } } ]
                } },
                "metadata": { "lockupMetadataViewModel": {
                    "title": { "content": "My Playlist" },
                    "metadata": { "contentMetadataViewModel": { "metadataRows": [
                        { "metadataParts": [ { "text": { "content": "Creator" },
                            "title": { "commandRuns": [ { "onTap": { "innertubeCommand": { "browseEndpoint": { "browseId": "UCcreator" } } } } ] } } ] }
                    ] } }
                } }
            } }
        ] }
        """)
        let playlists = AccountParsing.parseAccountPlaylists(response)
        #expect(playlists.map(\.id) == ["PLweb"])
        #expect(playlists.first?.title == "My Playlist")
        #expect(playlists.first?.videoCountText == "25 videos")
    }

    @Test func webPlaylistPageHeaderFallback() throws {
        let response = try json("""
        { "header": { "playlistHeaderRenderer": {
            "numVideosText": { "simpleText": "5 videos" },
            "ownerText": { "simpleText": "Creator" },
            "descriptionText": { "simpleText": "A web playlist" }
        } }, "contents": [
            { "playlistVideoRenderer": {
                "videoId": "webVid00001",
                "title": { "simpleText": "First web playlist video" }
            } }
        ] }
        """)
        let page = AccountParsing.parseAccountPlaylistPage(response, playlistID: "PLweb")
        #expect(page.info.id == "PLweb")
        #expect(page.info.videoCountText == "5 videos")
        #expect(page.info.channelName == "Creator")
        #expect(page.description == "A web playlist")
        #expect(page.videos.map(\.id) == ["webVid00001"])
    }

    @Test func tileRendererShowSurfacesLatestEpisodeAndShowPlaylist() throws {
        let response = try json("""
        { "contents": [
            { "tileRenderer": {
                "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "episodeVid1",
                "onSelectCommand": { "browseEndpoint": { "browseId": "VLPLshow123" } },
                "metadata": { "tileMetadataRenderer": {
                    "title": { "simpleText": "My Show" },
                    "lines": [ { "lineRenderer": { "items": [
                        { "lineItemRenderer": { "text": { "simpleText": "Latest Episode" } } },
                        { "lineItemRenderer": { "text": { "simpleText": "Channel Name" } } }
                    ] } } ]
                } },
                "header": { "tileHeaderRenderer": { "thumbnail": {
                    "thumbnails": [ { "url": "https://i.ytimg.com/vi/episodeVid1/hq.jpg", "width": 480, "height": 270 } ],
                    "overlays": [ { "thumbnailOverlayTimeStatusRenderer": { "text": { "simpleText": "12 episodes" } } } ]
                } } }
            } }
        ] }
        """)
        let page = InnerTubeParser.collectItems(response)
        guard case .video(let video)? = page.items.first else { Issue.record("Expected a show tile"); return }
        #expect(video.id == "episodeVid1")
        #expect(video.title == "Latest Episode")
        #expect(video.channelName == "Channel Name")
        #expect(video.viewsText == "My Show • 12 episodes")
        #expect(video.playlistID == "PLshow123")
        #expect(video.durationText == nil)
        #expect(video.durationSeconds == nil)
    }

    @Test func tileRendererParsingForSignedInFeeds() throws {
        let response = try json("""
        { "contents": [
            { "tileRenderer": {
                "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "dQw4w9WgXcQ",
                "metadata": { "tileMetadataRenderer": {
                    "title": { "simpleText": "Rick Astley - Never Gonna Give You Up" },
                    "lines": [ { "lineRenderer": { "items": [
                        { "lineItemRenderer": { "text": { "simpleText": "Rick Astley" }, "navigationEndpoint": { "browseEndpoint": { "browseId": "UCuAXFkgsw1L7xaCfnd5JJOw" } } } },
                        { "lineItemRenderer": { "text": { "simpleText": "•" } } },
                        { "lineItemRenderer": { "text": { "simpleText": "15M views" } } },
                        { "lineItemRenderer": { "text": { "simpleText": "•" } } },
                        { "lineItemRenderer": { "text": { "simpleText": "14 years ago" } } }
                    ] } } ]
                } },
                "header": { "tileHeaderRenderer": { "thumbnail": {
                    "thumbnails": [ { "url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hq.jpg", "width": 480, "height": 270 } ],
                    "overlays": [ { "thumbnailOverlayTimeStatusRenderer": { "text": { "simpleText": "3:33" } } } ]
                } } }
            } },
            { "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_PLAYLIST", "contentId": "PLnotavideo", "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "A playlist" } } } } }
        ] }
        """)
        let page = InnerTubeParser.collectItems(response)
        #expect(page.items.count == 1)
        guard case .video(let video)? = page.items.first else { Issue.record("Expected a video tile"); return }
        #expect(video.id == "dQw4w9WgXcQ")
        #expect(video.title == "Rick Astley - Never Gonna Give You Up")
        #expect(video.channelName == "Rick Astley")
        #expect(video.channelID == "UCuAXFkgsw1L7xaCfnd5JJOw")
        #expect(video.viewsText == "15M views")
        #expect(video.publishedText == "14 years ago")
        #expect(video.durationText == "3:33")
        #expect(video.durationSeconds == 213)
    }
}

/// URLProtocol stub for image-loading tests (no real network).
final class ImageStubProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var data: Data
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) private static var _requestCount = 0
    private static let lock = NSLock()

    static var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _requestCount
    }

    static func incrementRequestCount() {
        lock.lock(); _requestCount += 1; lock.unlock()
    }

    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        _requestCount = 0
        self.handler = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.incrementRequestCount()
        let reply = Self.handler?(request) ?? .init(status: 500, data: Data())
        let response = HTTPURLResponse(url: request.url ?? URL(string: "https://i.ytimg.com")!, statusCode: reply.status,
                                       httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.data.isEmpty { client?.urlProtocol(self, didLoad: reply.data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Image loader", .serialized)
@MainActor
struct ImageLoaderTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageStubProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    private func pngData(width: Int = 2, height: Int = 2) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.setColor(.red, atX: 0, y: 0)
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func emptyDeArrowReplyIsMarkedFailedForFallback() async {
        let url = "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=xsO7ValBg64&time=405.47"
        ImageStubProtocol.reset { _ in .init(status: 204, data: Data()) }
        let loader = ImageLoader(session: makeSession())

        let task = loader.load(url)
        await task?.value
        #expect(loader.image(for: url) == nil)
        #expect(loader.hasFailed(url), "an empty 204 reply must trigger the fallback thumbnail")

        loader.clearDeArrowFailures()
        #expect(!loader.hasFailed(url))
    }

    @Test func validImageLoadsAndInvalidResponsesFail() async {
        let png = pngData()
        ImageStubProtocol.reset { request in
            let value = request.url?.absoluteString ?? ""
            if value.contains("dQw4w9WgXcQ") { return .init(status: 200, data: png) }
            if value.contains("empty.jpg") { return .init(status: 200, data: Data()) }
            return .init(status: 503, data: Data("unavailable".utf8))
        }
        let loader = ImageLoader(session: makeSession())

        let validURL = "https://i.ytimg.com/vi/dQw4w9WgXcQ/hq720.jpg"
        let validTask = loader.load(validURL)
        await validTask?.value
        #expect(loader.image(for: validURL) != nil)
        #expect(!loader.hasFailed(validURL))

        let emptyURL = "https://i.ytimg.com/vi/empty.jpg"
        let emptyTask = loader.load(emptyURL)
        await emptyTask?.value
        #expect(loader.hasFailed(emptyURL))

        let errorURL = "https://i.ytimg.com/vi/server-error.jpg"
        let errorTask = loader.load(errorURL)
        await errorTask?.value
        #expect(loader.hasFailed(errorURL))
    }

    @Test func decodeDownsamplesLargeImagesAndRejectsInvalidData() {
        let data = pngData(width: 900, height: 450)
        guard let decoded = ImageLoader.decodeImage(data) else {
            Issue.record("Expected the generated PNG to decode")
            return
        }
        let cg = decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #expect((cg?.width ?? 0) <= 640)
        #expect((cg?.height ?? 0) <= 640)
        #expect(cg?.width == 640)
        #expect(cg?.height == 320)
        #expect(decoded.cost == (cg?.width ?? 0) * (cg?.height ?? 0) * 4)

        #expect(ImageLoader.decodeImage(Data()) == nil)
        #expect(ImageLoader.decodeImage(Data("not an image".utf8)) == nil)
    }

    @Test func duplicateLoadsShareOneRequestAndLoadAndWaitReturnsCached() async {
        let png = pngData(width: 900, height: 450)
        ImageStubProtocol.reset { _ in .init(status: 200, data: png) }
        let loader = ImageLoader(session: makeSession())
        let url = "https://i.ytimg.com/vi/dupLoad0001/hq720.jpg"
        #expect(loader.load("") == nil)

        let first = loader.load(url)
        let second = loader.load(url)
        #expect(first != nil)
        #expect(second != nil)
        await first?.value
        await second?.value
        #expect(ImageStubProtocol.requestCount == 1, "duplicate loads share one request")
        #expect(loader.load(url) == nil, "a cached URL launches no new request")
        if let image = loader.image(for: url),
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            #expect(cg.width <= 640 && cg.height <= 640)
        } else {
            Issue.record("Expected a downsampled cached image")
        }

        let waited = await loader.loadAndWait(url)
        #expect(waited != nil)
        #expect(ImageStubProtocol.requestCount == 1)

        let otherURL = "https://i.ytimg.com/vi/dupLoad0002/hq720.jpg"
        let other = await loader.loadAndWait(otherURL)
        #expect(other != nil)
        #expect(ImageStubProtocol.requestCount == 2)
    }
}

/// Holds a weak reference to a non-Sendable test object so @Sendable
/// dispatch closures can safely capture it.
private final class WeakSendableBox<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?

    init(_ value: Value) {
        self.value = value
    }
}

/// URLProtocol stub for the DeArrow stateful tests (no real network).
final class DeArrowStubProtocol: URLProtocol {
    struct Reply: Sendable {
        var status: Int
        var body: String
        var delay: TimeInterval = 0
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) private static var _requestCount = 0
    private static let lock = NSLock()

    static var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _requestCount
    }

    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        _requestCount = 0
        self.handler = handler
        lock.unlock()
    }

    static func recordRequest() {
        lock.lock(); _requestCount += 1; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.recordRequest()
        let reply = Self.handler?(request) ?? .init(status: 500, body: "{}")
        let box = WeakSendableBox(self)
        let deliver: @Sendable () -> Void = { [box] in
            guard let self = box.value else { return }
            let response = HTTPURLResponse(url: self.request.url ?? URL(string: "https://sponsor.ajay.app")!, statusCode: reply.status,
                                           httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if reply.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {}
}

@Suite("DeArrow service", .serialized)
@MainActor
struct DeArrowServiceTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeArrowStubProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    @Test func concurrentLookupsAreDedupedAndMissesAreCached() async {
        let videoID = "dQw4w9WgXcQ"
        let body = #"{"\#(videoID)":{"titles":[{"title":"Clean title","original":false,"votes":5,"locked":false}],"thumbnails":[{"timestamp":42,"votes":3,"locked":false,"original":false}]}}"#
        DeArrowStubProtocol.reset { request in
            if request.url?.path.contains("branding") == true {
                return .init(status: 200, body: body)
            }
            return .init(status: 404, body: "")
        }
        let service = DeArrowService(session: makeSession())

        // Two concurrent lookups for the same video share one request.
        async let first = service.branding(videoID: videoID)
        async let second = service.branding(videoID: videoID)
        let results = await [first, second]
        #expect(results[0]?.title == "Clean title")
        #expect(results[1]?.thumbnailTime == 42)
        #expect(DeArrowStubProtocol.requestCount == 1)
        #expect(service.cachedCount == 1)
        #expect(service.hasLookedUp(videoID))

        // A cached answer never hits the network again.
        let cached = await service.branding(videoID: videoID)
        #expect(cached?.title == "Clean title")
        #expect(DeArrowStubProtocol.requestCount == 1)

        // A 200 answer without an entry for the video is remembered as a miss.
        let missingID = "missVid0001"
        let miss = await service.branding(videoID: missingID)
        #expect(miss == nil)
        #expect(DeArrowStubProtocol.requestCount == 2)
        #expect(service.missCount == 1)
        #expect(service.hasLookedUp(missingID))
        let missAgain = await service.branding(videoID: missingID)
        #expect(missAgain == nil)
        #expect(DeArrowStubProtocol.requestCount == 2)

        // A server error is not cached as a miss, so it can be retried later.
        let errorID = "errorVid001"
        DeArrowStubProtocol.reset { _ in .init(status: 503, body: "") }
        let failed = await service.branding(videoID: errorID)
        #expect(failed == nil)
        #expect(!service.hasLookedUp(errorID))
        let retried = await service.branding(videoID: errorID)
        #expect(retried == nil)
        #expect(DeArrowStubProtocol.requestCount == 2)
    }

    @Test func clearDropsInFlightAnswersAndCachedData() async {
        let slowID = "slowVid0001"
        let body = #"{"\#(slowID)":{"titles":[{"title":"Late answer","original":false,"votes":5,"locked":false}]}}"#
        DeArrowStubProtocol.reset { _ in .init(status: 200, body: body, delay: 0.25) }
        let service = DeArrowService(session: makeSession())

        let pending = Task { await service.branding(videoID: slowID) }
        try? await Task.sleep(for: .milliseconds(60))
        service.clear()
        let result = await pending.value
        // The answer arrived after clear(): it must not be cached or recorded.
        #expect(result == nil, "an in-flight answer from before clear() is dropped")
        #expect(service.cachedCount == 0)
        #expect(!service.hasLookedUp(slowID))

        // A fresh lookup after clear() asks again and caches normally.
        DeArrowStubProtocol.reset { _ in .init(status: 200, body: body) }
        let fresh = await service.branding(videoID: slowID)
        #expect(fresh?.title == "Late answer")
        #expect(service.cachedCount == 1)
        service.clear()
        #expect(service.cachedCount == 0)
        #expect(service.missCount == 0)
    }

    @Test func entriesAreIndependentAndClearResetsExistingBoxes() async {
        let foundID = "entryVidA01"
        let missID = "entryVidB01"
        let body = #"{"\#(foundID)":{"titles":[{"title":"A title","original":false,"votes":5,"locked":false}]}}"#
        DeArrowStubProtocol.reset { request in
            let path = request.url?.path ?? ""
            if path.contains(SponsorBlockService.hashPrefix(foundID)) {
                return .init(status: 200, body: body)
            }
            return .init(status: 200, body: "{}")
        }
        let service = DeArrowService(session: makeSession())
        let entryA = service.entry(for: foundID)
        let entryB = service.entry(for: missID)
        #expect(entryA !== entryB)
        #expect(entryA.branding == nil)
        #expect(entryB.branding == nil)

        let found = await service.branding(videoID: foundID)
        let missed = await service.branding(videoID: missID)
        #expect(found?.title == "A title")
        #expect(missed == nil)
        #expect(entryA.branding?.title == "A title")
        #expect(entryB.branding == nil)
        #expect(entryA !== entryB, "updating A keeps B's entry box independent")
        #expect(service.cachedCount == 1)
        #expect(service.missCount == 1)

        service.clear()
        #expect(entryA.branding == nil)
        #expect(!entryA.isLookedUp)
        #expect(!entryB.isLookedUp)
        if case .idle = entryA.state {} else { Issue.record("clear() should reset existing entries to idle") }
        if case .idle = entryB.state {} else { Issue.record("clear() should reset existing entries to idle") }
        #expect(service.entry(for: foundID) !== entryA, "clear() drops cached entries")
        #expect(service.cachedCount == 0)
        #expect(service.missCount == 0)
    }

    @Test func prefetchBoundsConcurrentRequests() async {
        let ids = (1...5).map { "prefVid0000\($0)" }
        let entries = ids.map { "\"\($0)\":{\"titles\":[{\"title\":\"Title \($0)\",\"original\":false,\"votes\":5}]}" }
            .joined(separator: ",")
        ConcurrencyStubProtocol.configure(body: "{\(entries)}", delay: 0.06)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConcurrencyStubProtocol.self]
        configuration.urlCache = nil
        let service = DeArrowService(session: URLSession(configuration: configuration),
                                     maxEntries: 64, maxConcurrentPrefetch: 2)

        service.prefetch(ids)
        var waited = 0
        while service.cachedCount + service.missCount < ids.count, waited < 200 {
            try? await Task.sleep(for: .milliseconds(20))
            waited += 1
        }
        #expect(service.cachedCount == ids.count)
        #expect(service.missCount == 0)
        let tracker = ConcurrencyStubProtocol.tracker
        #expect(tracker.total == ids.count)
        #expect(tracker.total <= ids.count)
        #expect(tracker.maxConcurrent <= 2, "prefetch must respect maxConcurrentPrefetch")
        #expect(tracker.maxConcurrent >= 1)
    }

    @Test func settledEntriesEvictOverCapacity() async {
        let aID = "evictVidA01"
        let bID = "evictVidB01"
        let cID = "evictVidC01"
        let body = #"{"\#(aID)":{"titles":[{"title":"A","original":false,"votes":1}]},"\#(cID)":{"titles":[{"title":"C","original":false,"votes":1}]}}"#
        DeArrowStubProtocol.reset { _ in .init(status: 200, body: body) }
        let service = DeArrowService(session: makeSession(), maxEntries: 2, maxConcurrentPrefetch: 4)
        let boxA = service.entry(for: aID)

        _ = await service.branding(videoID: aID)
        _ = await service.branding(videoID: bID)
        _ = await service.branding(videoID: cID)
        #expect(service.cachedCount == 1)
        #expect(service.missCount == 1)
        #expect(service.cachedCount + service.missCount <= 2)
        #expect(!service.hasLookedUp(aID), "least-recently-used settled entry is evicted")
        #expect(!boxA.isLookedUp)
        #expect(boxA.branding == nil)
        #expect(service.hasLookedUp(bID))
        #expect(service.hasLookedUp(cID))
    }

    @Test func idleEntryBoxesSurviveEvictionAndRemainObservable() async {
        let idleID = "idleVid0001"
        let foundID = "foundVid001"
        let missID = "missVid0001"
        let body = #"{"\#(foundID)":{"titles":[{"title":"Found","original":false,"votes":1}]}}"#
        DeArrowStubProtocol.reset { _ in .init(status: 200, body: body) }
        let service = DeArrowService(session: makeSession(), maxEntries: 1, maxConcurrentPrefetch: 4)
        let idleBox = service.entry(for: idleID)
        let foundBox = service.entry(for: foundID)

        _ = await service.branding(videoID: foundID)
        #expect(foundBox.branding?.title == "Found")
        _ = await service.branding(videoID: missID)

        // The settled box is evicted (and notified) to respect maxEntries, but
        // the idle box observed by a visible card is never silently removed.
        #expect(service.cachedCount == 0)
        #expect(service.missCount == 1)
        if case .idle = foundBox.state {} else { Issue.record("evicted settled box should reset to idle") }
        #expect(!service.hasLookedUp(foundID))
        #expect(service.hasLookedUp(missID))

        #expect(service.entry(for: idleID) === idleBox)
        if case .idle = idleBox.state {} else { Issue.record("idle box should remain idle and observable") }
        #expect(idleBox.branding == nil)
    }
}

/// URLProtocol stub with a shared in-flight tracker for prefetch concurrency tests.
final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var maxActive = 0
    private var totalCount = 0

    func started() {
        lock.lock()
        active += 1
        totalCount += 1
        if active > maxActive { maxActive = active }
        lock.unlock()
    }

    func finished() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    var maxConcurrent: Int {
        lock.lock(); defer { lock.unlock() }
        return maxActive
    }

    var total: Int {
        lock.lock(); defer { lock.unlock() }
        return totalCount
    }
}

final class ConcurrencyStubProtocol: URLProtocol {
    nonisolated(unsafe) static var tracker = ConcurrencyTracker()
    nonisolated(unsafe) private static var body = ""
    nonisolated(unsafe) private static var delay: TimeInterval = 0.05
    private static let lock = NSLock()

    static func configure(body: String, delay: TimeInterval) {
        lock.lock()
        self.body = body
        self.delay = delay
        tracker = ConcurrencyTracker()
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let tracker = Self.tracker
        let body = Self.body
        let delay = Self.delay
        Self.lock.unlock()
        tracker.started()
        let box = WeakSendableBox(self)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [box] in
            guard let self = box.value else { return }
            tracker.finished()
            let response = HTTPURLResponse(url: self.request.url ?? URL(string: "https://sponsor.ajay.app")!,
                                           statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite("Player transition model")
@MainActor
struct PlayerTransitionModelTests {
    private func expectRect(_ rect: CGRect, _ expected: CGRect, accuracy: CGFloat = 0.01) {
        #expect(abs(rect.minX - expected.minX) <= accuracy)
        #expect(abs(rect.minY - expected.minY) <= accuracy)
        #expect(abs(rect.width - expected.width) <= accuracy)
        #expect(abs(rect.height - expected.height) <= accuracy)
    }

    @Test func miniDockIsBottomTrailing16By9AndClamped() {
        let stage = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let mini = PlayerStageGeometry.miniRect(in: stage)
        expectRect(mini.rect, CGRect(x: 622, y: 479.5, width: 360, height: 202.5))
        #expect(mini.corners == .uniform(13))
        #expect(abs(mini.rect.width / mini.rect.height - 16.0 / 9.0) < 0.0001)

        let narrowStage = CGRect(x: 0, y: 0, width: 300, height: 400)
        let narrow = PlayerStageGeometry.miniRect(in: narrowStage)
        expectRect(narrow.rect, CGRect(x: 18, y: 400 - 18 - 264 / (16.0 / 9.0), width: 264, height: 264 / (16.0 / 9.0)))
        #expect(narrow.rect.maxX <= narrowStage.maxX - 18 + 0.01)

        let tiny = PlayerStageGeometry.miniRect(in: CGRect(x: 0, y: 0, width: 20, height: 20))
        #expect(tiny.rect.width == 0)
        #expect(tiny.rect.height == 0)
    }

    @Test func interpolationMorphsRectAndPerCornerRadii() {
        let source = PlayerSurfaceRect(rect: CGRect(x: 10, y: 20, width: 400, height: 225), corners: .uniform(14))
        let target = PlayerSurfaceRect(rect: CGRect(x: 600, y: 500, width: 360, height: 202.5), corners: .theater(bottomRadius: 17))
        let mid = PlayerStageGeometry.interpolate(source, target, progress: 0.5)
        expectRect(mid.rect, CGRect(x: 305, y: 260, width: 380, height: 213.75))
        #expect(abs(mid.corners.topLeading - 7) < 0.001)
        #expect(abs(mid.corners.bottomLeading - 15.5) < 0.001)
        #expect(abs(mid.corners.bottomTrailing - 15.5) < 0.001)

        #expect(PlayerStageGeometry.interpolate(source, target, progress: -3).rect == source.rect)
        let clamped = PlayerStageGeometry.interpolate(source, target, progress: 4)
        #expect(clamped.rect == target.rect)
        #expect(clamped.corners == target.corners)
    }

    @Test func peekAndClosePreviewGeometry() {
        let stage = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let mini = PlayerStageGeometry.miniRect(in: stage)
        #expect(PlayerStageGeometry.peekRect(from: mini, amount: 0).rect == mini.rect)

        let peek = PlayerStageGeometry.peekRect(from: mini, amount: 1)
        let expectedWidth = mini.rect.width * 1.06
        let expectedHeight = mini.rect.height * 1.06
        #expect(abs(peek.rect.width - expectedWidth) < 0.01)
        #expect(abs(peek.rect.height - expectedHeight) < 0.01)
        #expect(abs(peek.rect.maxX - mini.rect.maxX) < 0.01)
        #expect(peek.rect.minY < mini.rect.minY)
        #expect(peek.rect.maxY < mini.rect.maxY)
        #expect(peek.rect.width / peek.rect.height > 1.77)

        let close = PlayerStageGeometry.closeRect(from: mini, progress: 1)
        #expect(abs(close.rect.width - mini.rect.width * 0.9) < 0.01)
        #expect(abs(close.rect.height - mini.rect.height * 0.9) < 0.01)
        #expect(abs(close.rect.maxX - mini.rect.maxX) < 0.01)
        #expect(abs(close.rect.maxY - mini.rect.maxY) < 0.01)
        #expect(PlayerStageGeometry.closeRect(from: mini, progress: 0).rect == mini.rect)
    }

    @Test func rubberProgressIsLinearThenCapped() {
        #expect(PlayerStageGeometry.rubberProgress(distance: -10, fullTravel: 160) == 0)
        #expect(PlayerStageGeometry.rubberProgress(distance: 0, fullTravel: 160) == 0)
        #expect(abs(PlayerStageGeometry.rubberProgress(distance: 80, fullTravel: 160) - 0.5) < 0.0001)
        #expect(PlayerStageGeometry.rubberProgress(distance: 160, fullTravel: 160) == 1)
        let overscrolled = PlayerStageGeometry.rubberProgress(distance: 640, fullTravel: 160)
        #expect(overscrolled > 1)
        #expect(overscrolled <= PlayerStageGeometry.progressLimit)
        #expect(PlayerStageGeometry.rubberProgress(distance: 100, fullTravel: 0) == 0)
    }

    @Test func offscreenPlayerUsesVisibleEdgeProxy() {
        let stage = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let visible = CGRect(x: 100, y: 60, width: 400, height: 225)
        #expect(PlayerStageGeometry.visibleAnchorRect(visible, in: stage) == visible)

        let mostlyVisible = CGRect(x: 100, y: -100, width: 400, height: 225)
        #expect(PlayerStageGeometry.visibleAnchorRect(mostlyVisible, in: stage) == mostlyVisible)

        let above = CGRect(x: 100, y: -300, width: 400, height: 225)
        let topProxy = PlayerStageGeometry.visibleAnchorRect(above, in: stage)
        #expect(topProxy.minY == 14)
        #expect(topProxy.minX >= 14)
        #expect(abs(topProxy.width / topProxy.height - 16.0 / 9.0) < 0.001)
        #expect(stage.contains(topProxy))

        let below = CGRect(x: 100, y: 800, width: 400, height: 225)
        let bottomProxy = PlayerStageGeometry.visibleAnchorRect(below, in: stage)
        #expect(abs(bottomProxy.maxY - (stage.maxY - 14)) < 0.01)
        #expect(stage.contains(bottomProxy))
        #expect(abs(bottomProxy.width / bottomProxy.height - 16.0 / 9.0) < 0.001)
    }

    @Test func fallbackInlineAnchorFitsStageAndKeepsAspect() {
        for stage in [CGRect(x: 0, y: 0, width: 1400, height: 900),
                      CGRect(x: 0, y: 0, width: 800, height: 600),
                      CGRect(x: 0, y: 0, width: 540, height: 360)] {
            let anchor = PlayerStageGeometry.fallbackInlineRect(in: stage)
            #expect(anchor.rect.width > 1)
            #expect(anchor.rect.height > 1)
            #expect(stage.contains(anchor.rect))
            #expect(abs(anchor.rect.width / anchor.rect.height - 16.0 / 9.0) < 0.001)
            #expect(anchor.corners == .uniform(PlayerStageGeometry.inlineCornerRadius))
        }
    }

    @Test func cornerPathRespectsFrameAndFlip() {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 80)
        let radii = PlayerCornerRadii(topLeading: 0, topTrailing: 8, bottomLeading: 12, bottomTrailing: 20)
        let path = radii.path(in: rect)
        let flipped = radii.path(in: rect, verticallyFlipped: true)
        #expect(path.boundingBoxOfPath.width == 120)
        #expect(path.boundingBoxOfPath.height == 80)
        #expect(flipped.boundingBoxOfPath.width == 120)
        #expect(flipped.boundingBoxOfPath.height == 80)
        #expect(radii.clamped(to: CGRect(x: 0, y: 0, width: 10, height: 6)).bottomTrailing == 3)
        #expect(PlayerCornerRadii.zero.isZero)
        #expect(PlayerCornerRadii.zero.path(in: rect).boundingBoxOfPath == rect)
    }

    @Test func springSolverConvergesWithVelocityContinuityAndStableSteps() {
        var solver = PlayerSpringSolver(position: 0, velocity: 0, target: 1, spec: .programmaticMinimize)
        var settled = false
        var steps = 0
        while !settled, steps < 300 {
            settled = solver.advance(by: 1.0 / 120.0)
            steps += 1
        }
        #expect(settled)
        #expect(solver.position == 1)
        #expect(solver.velocity == 0)
        #expect(steps < 150)

        var moving = PlayerSpringSolver(position: 0, velocity: 4, target: 1, spec: .programmaticRestore)
        var still = PlayerSpringSolver(position: 0, velocity: 0, target: 1, spec: .programmaticRestore)
        for _ in 0..<6 {
            _ = moving.advance(by: 0.008)
            _ = still.advance(by: 0.008)
        }
        #expect(moving.position > still.position)

        var stable = PlayerSpringSolver(position: 0, velocity: 0, target: 1, spec: .programmaticRestore)
        for dt in [0.001, 0.05, 0.0001, 0.2, 0.016, 0.5, 0.001, 0.5] {
            _ = stable.advance(by: dt)
            #expect(stable.position.isFinite)
            #expect(stable.velocity.isFinite)
        }
        #expect(PlayerSpringSpec.cancel.response >= 0.25)
        #expect(PlayerSpringSpec.programmaticMinimize.stiffness > 0)
        #expect(PlayerSpringSpec.theater.stiffness > 0)
        #expect(PlayerSpringSpec.theater.dampingFraction > 0.8)
    }

    @Test func gestureTrackerProjectsVelocityAndCommits() {
        var tracker = PlayerGestureTracker(fullTravel: 160, activationDistance: 4, commitThreshold: 0.45, projectionHorizon: 0.14)
        tracker.begin(at: 0)
        let belowDeadZone = tracker.update(rawDistance: 2, at: 0.1)
        #expect(!belowDeadZone)
        #expect(tracker.progress > 0)
        let firstPull = tracker.update(rawDistance: 40, at: 0.2)
        #expect(firstPull)
        #expect(tracker.isActive)
        #expect(abs(tracker.progress - 0.25) < 0.0001)
        let secondPull = tracker.update(rawDistance: 80, at: 0.3)
        #expect(secondPull)
        #expect(abs(tracker.velocity - 2.43125) < 0.01)
        let flick = tracker.end(at: 0.3)
        #expect(abs(flick.progress - 0.5) < 0.0001)
        #expect(flick.projected > 0.7)
        #expect(flick.shouldCommit)
        #expect(!tracker.isTracking)

        tracker.begin(at: 0)
        let slowPull = tracker.update(rawDistance: 64, at: 0.1)
        #expect(slowPull)
        let slow = tracker.end(at: 0.1)
        #expect(!slow.shouldCommit)
        #expect(slow.velocity == 0)

        tracker.begin(at: 0)
        let stalePull = tracker.update(rawDistance: 32, at: 0.1)
        #expect(stalePull)
        let stale = tracker.end(at: 0.4)
        #expect(stale.velocity == 0)
        #expect(!stale.shouldCommit)

        tracker.begin(at: 0)
        let cancelPull = tracker.update(rawDistance: 10, at: 0.05)
        #expect(cancelPull)
        tracker.cancel()
        let cancelled = tracker.end(at: 0.06)
        #expect(!cancelled.shouldCommit)
        #expect(cancelled.progress == 0)

        tracker.begin(at: 0)
        let overPull = tracker.update(rawDistance: 1600, at: 0.1)
        #expect(overPull)
        #expect(tracker.progress <= PlayerStageGeometry.progressLimit)
        #expect(tracker.progress > 1)
    }

    @Test func playbackSpeedOptionsFormatAndStepCorrectly() {
        #expect(PlaybackSpeed.options == [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5])
        #expect(PlaybackSpeed.label(1) == "1×")
        #expect(PlaybackSpeed.label(1.25) == "1.25×")
        #expect(PlaybackSpeed.label(1.75) == "1.75×")
        #expect(PlaybackSpeed.label(2) == "2×")
        #expect(PlaybackSpeed.label(2.25) == "2.25×")
        #expect(PlaybackSpeed.label(2.5) == "2.5×")
        #expect(PlaybackSpeed.nearest(to: 2.2) == 2.25)
        #expect(PlaybackSpeed.nearest(to: 0.1) == 0.25)
        #expect(PlaybackSpeed.nearest(to: 9) == 2.5)
    }

    @Test func searchOverlayGateReferenceCountsOwners() {
        let a = UUID()
        let b = UUID()
        #expect(!SearchOverlayScrollGate.isActive)
        SearchOverlayScrollGate.setActive(true, id: a)
        #expect(SearchOverlayScrollGate.isActive)
        SearchOverlayScrollGate.setActive(true, id: b)
        SearchOverlayScrollGate.setActive(false, id: a)
        #expect(SearchOverlayScrollGate.isActive)
        SearchOverlayScrollGate.setActive(false, id: b)
        #expect(!SearchOverlayScrollGate.isActive)
        SearchOverlayScrollGate.setActive(false, id: b)
        #expect(!SearchOverlayScrollGate.isActive)
    }

    @Test func theaterPinchGestureDetectsZoomInAndOut() {
        #expect(!TheaterPinchGesture.wantsTheater(magnification: 1.0))
        #expect(!TheaterPinchGesture.wantsTheater(magnification: 1.1))
        #expect(TheaterPinchGesture.wantsTheater(magnification: 1.12))
        #expect(TheaterPinchGesture.wantsTheater(magnification: 1.2))
        #expect(!TheaterPinchGesture.wantsExitTheater(magnification: 1.0))
        #expect(!TheaterPinchGesture.wantsExitTheater(magnification: 0.9))
        #expect(TheaterPinchGesture.wantsExitTheater(magnification: 0.88))
        #expect(TheaterPinchGesture.wantsExitTheater(magnification: 0.8))
    }

    @Test func watchPullConfirmationRequiresSecondBumpWithinWindow() {
        var gate = WatchPullConfirmationGate()
        #expect(gate.armedUntil == nil)

        // Idle top: a deliberate pull minimizes on the first try.
        let idleFirst = gate.shouldMinimize(at: 5, requiresConfirmation: false, window: 3)
        #expect(idleFirst)
        #expect(gate.armedUntil == nil)

        // Just reached top: first pull arms+bounces, second confirms.
        let first = gate.shouldMinimize(at: 10, requiresConfirmation: true, window: 3)
        #expect(!first)
        #expect(gate.armedUntil == 13)
        // Second pull confirms even after its own recent-top window passed.
        let second = gate.shouldMinimize(at: 12.9, requiresConfirmation: false, window: 3)
        #expect(second)
        #expect(gate.armedUntil == nil)

        // Expired arm: recent-top pull re-arms rather than confirming.
        let expiredRecent = gate.shouldMinimize(at: 17, requiresConfirmation: true, window: 3)
        #expect(!expiredRecent)
        #expect(gate.armedUntil == 20)
        // Expired arm + idle-top pull minimizes immediately and clears arm.
        let idleAfterExpiry = gate.shouldMinimize(at: 21, requiresConfirmation: false, window: 3)
        #expect(idleAfterExpiry)
        #expect(gate.armedUntil == nil)

        let rearmed = gate.shouldMinimize(at: 25, requiresConfirmation: true, window: 3)
        #expect(!rearmed)
        gate.cancel()
        #expect(gate.armedUntil == nil)
        let afterCancel = gate.shouldMinimize(at: 26, requiresConfirmation: true, window: 3)
        #expect(!afterCancel)
    }

    @Test func watchPullTriggerPolicyOnlyGuardsRecentTopEntry() {
        #expect(!WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: nil, now: 100))
        #expect(WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: 100, now: 100))
        #expect(WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: 100, now: 100.25))
        #expect(WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: 100, now: 100.5))
        #expect(!WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: 100, now: 100.51))
        #expect(!WatchPullTriggerPolicy.requiresConfirmation(topEntryTime: 100, now: 99.9))
    }

    @Test func watchMiniPlayerPullEligibilityEndsWhenPageLeavesTop() {
        var eligibleAtTop = WatchMiniPlayerPullEligibility()
        eligibleAtTop.begin(inside: true, atTop: true)
        #expect(eligibleAtTop.isEligible)
        #expect(eligibleAtTop.decide(isAtTop: true, didBeginTransition: false) == .accumulate)

        // Scrolling down leaves the top and permanently ends this gesture's
        // pull eligibility; reversing back to the top in the same gesture must
        // not start a minimize or bypass the recent-top confirmation.
        #expect(eligibleAtTop.decide(isAtTop: false, didBeginTransition: false) == .ignore)
        #expect(!eligibleAtTop.isEligible)
        #expect(eligibleAtTop.decide(isAtTop: true, didBeginTransition: false) == .ignore)

        var offTop = WatchMiniPlayerPullEligibility()
        offTop.begin(inside: true, atTop: false)
        #expect(!offTop.isEligible)
        #expect(offTop.decide(isAtTop: true, didBeginTransition: false) == .ignore)

        var outside = WatchMiniPlayerPullEligibility()
        outside.begin(inside: false, atTop: true)
        #expect(!outside.isEligible)

        // If the page leaves the top after a minimize has already started,
        // the transition is canceled instead of continuing on stale top state.
        var transition = WatchMiniPlayerPullEligibility()
        transition.begin(inside: true, atTop: true)
        #expect(transition.decide(isAtTop: false, didBeginTransition: true) == .cancelTransition)
        #expect(!transition.isEligible)
        transition.begin(inside: true, atTop: true)
        #expect(transition.isEligible)
        transition.reset()
        #expect(!transition.isEligible)
    }

    @Test @MainActor func watchPullMonitorIgnoresEventsOverNestedScrollViews() {
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1200))
        outer.documentView = content
        let inner = NSScrollView(frame: NSRect(x: 500, y: 0, width: 280, height: 260))
        content.addSubview(inner)
        let innerContent = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 900))
        inner.documentView = innerContent

        #expect(!WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: nil))
        #expect(!WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: content))
        #expect(!WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: outer))
        #expect(WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: innerContent))
        #expect(WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: inner))
    }

    @Test func watchMiniPlayerPullRequiresLongerDrag() {
        var tracker = WatchMiniPlayerPullGesture.makeTracker()
        tracker.begin(at: 0)
        let belowOldActivation = tracker.update(rawDistance: 5, at: 1.0)
        #expect(!belowOldActivation)
        let active = tracker.update(rawDistance: 6, at: 1.0)
        #expect(active)

        tracker.begin(at: 0)
        let shortDrag = tracker.update(rawDistance: 72, at: 1.0)
        #expect(shortDrag)
        var release = tracker.end(at: 1.01)
        #expect(!release.shouldCommit)

        tracker.begin(at: 0)
        let committedDrag = tracker.update(rawDistance: 120, at: 1.0)
        #expect(committedDrag)
        release = tracker.end(at: 1.01)
        #expect(release.shouldCommit)

        // A flick just below the release threshold stays canceled with the
        // tightened projection horizon instead of committing on momentum.
        var flick = WatchMiniPlayerPullGesture.makeTracker()
        flick.begin(at: 1.0)
        let flickStart = flick.update(rawDistance: 94.8, at: 1.0)
        #expect(flickStart)
        let flickEnd = flick.update(rawDistance: 105.6, at: 1.1)
        #expect(flickEnd)
        let flickRelease = flick.end(at: 1.11)
        #expect(abs(flickRelease.projected - 0.494) < 0.001)
        #expect(!flickRelease.shouldCommit)
    }

    @Test @MainActor func playbackEndPredicateGuardsMiniPlayerEngagement() {
        // The final half second counts as ended so an almost-finished video
        // closes like a finished one when the mini player is engaged.
        #expect(PlayerController.reachesPlaybackEnd(duration: 100, currentTime: 100))
        #expect(PlayerController.reachesPlaybackEnd(duration: 100, currentTime: 99.5))
        #expect(!PlayerController.reachesPlaybackEnd(duration: 100, currentTime: 99.49))
        // Live/unknown durations never report an end.
        #expect(!PlayerController.reachesPlaybackEnd(duration: 0, currentTime: 0))
        #expect(!PlayerController.reachesPlaybackEnd(duration: 1, currentTime: 1))
        #expect(!PlayerController.reachesPlaybackEnd(duration: 0.5, currentTime: 0.5))
    }

    @Test func dynamicTheaterGeometryShrinksToVideoBottomAndDetectsPage() {
        let expanded = CGRect(x: 100, y: 100, width: 1000, height: 600)
        let video = CGRect(x: 100, y: 137.5, width: 1000, height: 562.5)
        let shrunk = DynamicTheaterGeometry.shrunkWindowFrame(from: expanded, videoScreenRect: video)
        #expect(DynamicTheaterGeometry.bottomPixelCrop == 1)
        // The bottom sits one point into the video so the window border crops
        // its bottom pixel; width, horizontal origin, and top remain unchanged.
        #expect(shrunk == CGRect(x: 100, y: 138.5, width: 1000, height: 561.5))

        // Pointer below the video inside the pre-shrunken window is over page.
        #expect(DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: 500, y: 120), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        // Pointer over the video or outside the expanded window allows shrinking.
        #expect(!DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: 500, y: 200), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: 50, y: 120), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        // The bottom-edge band keeps an expanded window open when the pointer
        // rests near the video bottom on either side of the boundary (the page
        // seam and the bottom control bar), while still respecting the
        // expanded frame horizontally and not requiring a page point. A
        // shrunk window no longer expands on pointer position at all.
        let boundary = video.minY
        #expect(DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary - 18), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary + 18), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary - 30), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary + 40), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 50, y: boundary), expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: 500, y: boundary), expandedWindowFrame: expanded, videoScreenRect: .zero
        ))

        // Missing video geometry keeps the window expanded and safe.
        #expect(DynamicTheaterGeometry.shrunkWindowFrame(from: expanded, videoScreenRect: .zero) == expanded)
        #expect(DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: 500, y: 120), expandedWindowFrame: expanded, videoScreenRect: .zero
        ))

        // A scrolled/cropped video is never eligible for dynamic shrinking.
        #expect(DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: video, in: expanded
        ))
        // The intentional 1pt bottom crop keeps the collapsed frame valid.
        #expect(DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: video, in: shrunk
        ))
        let scrolledUp = video.offsetBy(dx: 0, dy: 30)
        #expect(!DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: scrolledUp, in: expanded
        ))
        #expect(DynamicTheaterTiming.shrinkDelay == 2.0)

        // Another application's window covering the page region while the
        // pointer is over it makes the expanded window shrink-eligible, but
        // empty desktop space excluded from the on-screen list does not.
        let onScreen: [DynamicTheaterGeometry.OnScreenWindow] = [
            .init(windowNumber: 42, ownerPID: 100),
            .init(windowNumber: 77, ownerPID: 100),
            .init(windowNumber: 99, ownerPID: 200)
        ]
        #expect(!DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
            topWindowNumber: 42, mainWindowNumber: 42, ownedWindowNumbers: [42],
            ownPID: 100, onScreenWindows: onScreen
        ))
        #expect(!DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
            topWindowNumber: 77, mainWindowNumber: 42, ownedWindowNumbers: [42, 77],
            ownPID: 100, onScreenWindows: onScreen
        ))
        #expect(DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
            topWindowNumber: 99, mainWindowNumber: 42, ownedWindowNumbers: [42],
            ownPID: 100, onScreenWindows: onScreen
        ))
        #expect(!DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
            topWindowNumber: 0, mainWindowNumber: 42, ownedWindowNumbers: [42],
            ownPID: 100, onScreenWindows: onScreen
        ))
        // Desktop elements excluded from the on-screen list don't cover.
        #expect(!DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
            topWindowNumber: 500, mainWindowNumber: 42, ownedWindowNumbers: [42],
            ownPID: 100, onScreenWindows: onScreen
        ))

        #expect(DynamicTheaterWindowPhase.shrunk.usesCollapsedCornerBacking)
        #expect(!DynamicTheaterWindowPhase.shrinking.usesCollapsedCornerBacking)
        #expect(!DynamicTheaterWindowPhase.expanding.usesCollapsedCornerBacking)
        #expect(!DynamicTheaterWindowPhase.expanded.usesCollapsedCornerBacking)
    }

    @Test func dynamicTheaterGeometryEdgeSafetyAndCropHeadroom() {
        let expanded = CGRect(x: 100, y: 100, width: 1000, height: 600)
        let video = CGRect(x: 100, y: 137.5, width: 1000, height: 562.5)
        let shrunk = DynamicTheaterGeometry.shrunkWindowFrame(from: expanded, videoScreenRect: video)

        // Only the bottom edge moves, and it stops exactly one point inside the video.
        #expect(shrunk.minX == expanded.minX)
        #expect(shrunk.width == expanded.width)
        #expect(shrunk.maxY == expanded.maxY)
        #expect(shrunk.minY == video.minY + DynamicTheaterGeometry.bottomPixelCrop)

        // The intentional bottom crop has tolerance headroom, but a genuinely
        // clipped bottom edge still disqualifies shrinking.
        var atCropLimit = expanded
        atCropLimit.origin.y = video.minY + 1.5 + DynamicTheaterGeometry.bottomPixelCrop
        atCropLimit.size.height = expanded.maxY - atCropLimit.minY
        #expect(DynamicTheaterGeometry.isVideoFullyVisible(videoScreenRect: video, in: atCropLimit))
        var pastCropLimit = atCropLimit
        pastCropLimit.origin.y += 0.1
        pastCropLimit.size.height = expanded.maxY - pastCropLimit.minY
        #expect(!DynamicTheaterGeometry.isVideoFullyVisible(videoScreenRect: video, in: pastCropLimit))

        // Top, left, and right clipping are still rejected.
        #expect(!DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: video.offsetBy(dx: 0, dy: 2), in: expanded
        ))
        #expect(!DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: video.offsetBy(dx: -2, dy: 0), in: expanded
        ))
        #expect(!DynamicTheaterGeometry.isVideoFullyVisible(
            videoScreenRect: video.offsetBy(dx: 2, dy: 0), in: expanded
        ))

        // Degenerate layouts clamp to a safe positive height and keep width/top.
        let degenerate = DynamicTheaterGeometry.shrunkWindowFrame(
            from: CGRect(x: 10, y: 10, width: 300, height: 200),
            videoScreenRect: CGRect(x: 10, y: 400, width: 300, height: 100)
        )
        #expect(degenerate.height == 1)
        #expect(degenerate.minX == 10)
        #expect(degenerate.width == 300)
        #expect(degenerate.maxY == 210)

        // Boundary hover band is tight around the video bottom and inside the
        // pre-shrunken window horizontally.
        let boundary = video.minY
        #expect(DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: expanded.minX, y: boundary),
            expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: expanded.midX, y: boundary + DynamicTheaterGeometry.bottomBoundaryTolerance),
            expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerNearBottomBoundary(
            CGPoint(x: expanded.midX, y: boundary + DynamicTheaterGeometry.bottomBoundaryTolerance + 0.1),
            expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(!DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: expanded.midX, y: boundary),
            expandedWindowFrame: expanded, videoScreenRect: video
        ))
        #expect(DynamicTheaterGeometry.isPointerOverPage(
            CGPoint(x: expanded.midX, y: boundary - 0.1),
            expandedWindowFrame: expanded, videoScreenRect: video
        ))
    }

    @Test func dynamicTheaterAspectRatioLockPolicyAndNormalization() throws {
        // The lock is active only while settled shrunk, armed, and enabled.
        #expect(DynamicTheaterAspectLock.isActive(
            phase: .shrunk, gateArmed: true, lockEnabled: true
        ))
        for phase in [DynamicTheaterWindowPhase.expanded, .shrinking, .expanding] {
            #expect(!DynamicTheaterAspectLock.isActive(
                phase: phase, gateArmed: true, lockEnabled: true
            ))
        }
        #expect(!DynamicTheaterAspectLock.isActive(
            phase: .shrunk, gateArmed: false, lockEnabled: true
        ))
        #expect(!DynamicTheaterAspectLock.isActive(
            phase: .shrunk, gateArmed: true, lockEnabled: false
        ))

        // Ratio guards reject degenerate, out-of-range, and non-finite geometry.
        let video = CGRect(x: 100, y: 137.5, width: 1000, height: 562.5)
        let ratio = try #require(DynamicTheaterAspectLock.aspectRatio(videoScreenRect: video))
        #expect(abs(ratio - 1000.0 / 562.5) < 0.0001)
        #expect(DynamicTheaterAspectLock.aspectRatio(videoScreenRect: .zero) == nil)
        #expect(DynamicTheaterAspectLock.aspectRatio(
            videoScreenRect: CGRect(x: 0, y: 0, width: 1, height: 500)
        ) == nil)
        #expect(DynamicTheaterAspectLock.aspectRatio(
            videoScreenRect: CGRect(x: 0, y: 0, width: 5000, height: 100)
        ) == nil)
        #expect(DynamicTheaterAspectLock.aspectRatio(
            videoScreenRect: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100)
        ) == nil)

        // Normalization preserves width/top and the exact ratio; the minimum
        // height grows the width instead of distorting it; an invalid ratio is
        // a no-op.
        let aspect = 16.0 / 9.0
        let normalized = DynamicTheaterAspectLock.normalizedFrame(
            CGRect(x: 100, y: 100, width: 800, height: 600),
            aspectRatio: aspect
        )
        #expect(normalized.minX == 100)
        #expect(normalized.width == 800)
        #expect(abs(normalized.height - 450) < 0.001)
        #expect(abs(normalized.maxY - 700) < 0.001)
        let grown = DynamicTheaterAspectLock.normalizedFrame(
            CGRect(x: 10, y: 20, width: 200, height: 100),
            aspectRatio: aspect,
            minimumHeight: 450
        )
        #expect(abs(grown.height - 450) < 0.001)
        #expect(abs(grown.width - 800) < 0.001)
        #expect(grown.minX == 10)
        #expect(abs(grown.maxY - 120) < 0.001)
        let original = CGRect(x: 1, y: 2, width: 100, height: 50)
        #expect(DynamicTheaterAspectLock.normalizedFrame(original, aspectRatio: 0) == original)
    }

    @Test func dynamicTheaterLockedShrinkKeepsBottomCropAndLocksToSettledAspect() throws {
        let expanded = CGRect(x: 100, y: 100, width: 1000, height: 600)
        let video = CGRect(x: 100, y: 137.5, width: 1000, height: 562.5)
        // The aspect-locked shrink keeps the 1 pt bottom crop like the
        // unlocked mode: the window border cuts the video's bottom pixel
        // instead of sitting exactly on the video edge and leaving a seam.
        let locked = DynamicTheaterGeometry.shrunkWindowFrame(from: expanded, videoScreenRect: video)
        #expect(locked.minY == video.minY + DynamicTheaterGeometry.bottomPixelCrop)
        #expect(DynamicTheaterGeometry.isVideoFullyVisible(videoScreenRect: video, in: locked))

        // The lock holds the settled frame's crop-inclusive aspect, so
        // normalization keeps the cropped frame untouched...
        let settledRatio = try #require(DynamicTheaterAspectLock.settledShrunkAspectRatio(locked))
        #expect(abs(settledRatio - locked.width / locked.height) < 0.0001)
        let normalized = DynamicTheaterAspectLock.normalizedFrame(locked, aspectRatio: settledRatio)
        #expect(abs(normalized.minY - locked.minY) < 0.001)
        #expect(abs(normalized.height - locked.height) < 0.001)

        // ...while locking to the raw video aspect would push the window back
        // down onto the video's bottom edge and undo the crop (regression
        // guard for the hairline seam the crop exists to prevent).
        let videoRatio = try #require(DynamicTheaterAspectLock.aspectRatio(videoScreenRect: video))
        let undoCrop = DynamicTheaterAspectLock.normalizedFrame(locked, aspectRatio: videoRatio)
        #expect(undoCrop.minY < locked.minY)
        #expect(undoCrop.minY == video.minY)

        #expect(DynamicTheaterTiming.minimumShrinkHeight == 80)
        #expect(DynamicTheaterTiming.liveResizeGracePeriod == 0.25)
    }

    @Test func dynamicTheaterResizeFoldFoldsUserChangesIntoExpandedFrame() {
        // The remembered expanded page frame and the settled shrunk frame
        // (video flush with the window top, bottom cropped 1 pt: minY 138.5,
        // maxY 700).
        let expanded = CGRect(x: 100, y: 100, width: 1000, height: 600)
        let last = CGRect(x: 100, y: 138.5, width: 1000, height: 561.5)

        // Identical or sub-pixel-jittered frames are not user moves.
        #expect(DynamicTheaterAspectLock.fold(expanded: expanded, last: last, current: last)
                == .noChange)
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 100.002, y: 138.502, width: 1000.002, height: 561.502)
        ) == .noChange)

        // Dynamic Theater's own bottom-edge animation (top anchored, height
        // changes, width fixed) only moves the shrunk target.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 100, y: 138.5, width: 1000, height: 500)
        ) == .targetOnly)

        // Pure move offsets the expanded target in both axes.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 130, y: 158.5, width: 1000, height: 561.5)
        ) == .foldedExpanded(CGRect(x: 130, y: 120, width: 1000, height: 600)))

        // Right-edge drag: keep the left edge; expanded height is preserved.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 100, y: 109.375, width: 1100, height: 618.75)
        ) == .foldedExpanded(CGRect(x: 100, y: 100, width: 1100, height: 600)))

        // Left-edge drag: keep the right edge.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 200, y: 165.625, width: 900, height: 506.25)
        ) == .foldedExpanded(CGRect(x: 200, y: 100, width: 900, height: 600)))

        // Symmetric horizontal change: preserve the horizontal center.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 50, y: 109.375, width: 1100, height: 618.75)
        ) == .foldedExpanded(CGRect(x: 50, y: 100, width: 1100, height: 600)))

        // Asymmetric horizontal change: offset by the top-edge delta.
        #expect(DynamicTheaterAspectLock.fold(
            expanded: expanded,
            last: last,
            current: CGRect(x: 200, y: 112.5, width: 1050, height: 590.625)
        ) == .foldedExpanded(CGRect(x: 200, y: 100, width: 1050, height: 600)))
    }

    @Test func watchTheaterMemoryRoundTripsRememberedChoice() {
        let suiteName = "swiftube-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Could not create test defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Nothing stored starts collapsed.
        #expect(WatchTheaterMemory.rememberedEnabled(store: defaults) == false)

        WatchTheaterMemory.remember(true, store: defaults)
        #expect(WatchTheaterMemory.rememberedEnabled(store: defaults))

        WatchTheaterMemory.remember(false, store: defaults)
        #expect(!WatchTheaterMemory.rememberedEnabled(store: defaults))

        // A corrupt stored value falls back to collapsed.
        defaults.set("theater", forKey: WatchTheaterMemory.rememberedEnabledKey)
        #expect(!WatchTheaterMemory.rememberedEnabled(store: defaults))
    }

    @Test @MainActor func dynamicTheaterRecoveryRestoresExpandedFrameAfterQuit() throws {
        let suiteName = "swiftube-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Could not create test defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let autosaveName = "swiftube-test-recovery-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(autosaveName)") }

        let expanded = CGRect(x: 100, y: 100, width: 786, height: 800)
        let shrunk = CGRect(x: 100, y: 500, width: 786, height: 400)
        DynamicTheaterWindowRecovery.rememberExpandedFrame(expanded, store: defaults)
        #expect(DynamicTheaterWindowRecovery.pendingExpandedFrame(store: defaults) == expanded)

        let window = NSWindow(
            contentRect: shrunk,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setFrameAutosaveName(autosaveName)
        window.setFrame(shrunk, display: false)
        #expect(abs(window.frame.height - shrunk.height) < 0.5)

        let visible = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let restored = DynamicTheaterWindowRecovery.restorePendingExpandedFrameIfNeeded(
            on: window,
            store: defaults,
            visibleFrames: visible
        )
        #expect(restored)
        expectRect(window.frame, expanded)
        #expect(DynamicTheaterWindowRecovery.pendingExpandedFrame(store: defaults) == nil)
        let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(autosaveName)")?
            .split(separator: " ")
            .compactMap { Double($0) }
        #expect(saved?.count == 8)
        #expect(abs((saved?[2] ?? 0) - Double(expanded.width)) < 0.5)
        #expect(abs((saved?[3] ?? 0) - Double(expanded.height)) < 0.5)
    }

    @Test @MainActor func dynamicTheaterRecoverySavesUsingFallbackAutosaveName() {
        let suiteName = "swiftube-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fallbackName = "swiftube-test-main-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(fallbackName)") }

        let expanded = CGRect(x: 100, y: 100, width: 786, height: 800)
        let shrunk = CGRect(x: 100, y: 500, width: 786, height: 400)
        DynamicTheaterWindowRecovery.rememberExpandedFrame(expanded, store: defaults)

        let window = NSWindow(
            contentRect: shrunk,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setFrame(shrunk, display: false)
        #expect(window.frameAutosaveName.isEmpty)

        let visible = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let restored = DynamicTheaterWindowRecovery.restorePendingExpandedFrameIfNeeded(
            on: window,
            store: defaults,
            visibleFrames: visible,
            fallbackAutosaveName: fallbackName
        )
        #expect(restored)
        expectRect(window.frame, expanded)
        #expect(DynamicTheaterWindowRecovery.pendingExpandedFrame(store: defaults) == nil)
        let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(fallbackName)")
        let values = saved?.split(separator: " ").compactMap { Double($0) }
        #expect(values?.count == 8)
        #expect(abs((values?[3] ?? 0) - Double(expanded.height)) < 0.5)
    }

    @Test func dynamicTheaterRecoveryFallsBackToNearestScreen() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let nearLeft = CGRect(x: -800, y: 0, width: 700, height: 400)
        expectRect(
            DynamicTheaterWindowRecovery.adjustedFrame(nearLeft, visibleFrames: [right, left]) ?? .zero,
            CGRect(x: 0, y: 0, width: 700, height: 400)
        )
        let nearRight = CGRect(x: 3500, y: 200, width: 700, height: 400)
        expectRect(
            DynamicTheaterWindowRecovery.adjustedFrame(nearRight, visibleFrames: [left, right]) ?? .zero,
            CGRect(x: 2660, y: 200, width: 700, height: 400)
        )
        let preserved = CGRect(x: -800, y: 0, width: 700, height: 400)
        expectRect(
            DynamicTheaterWindowRecovery.adjustedFrame(preserved, visibleFrames: []) ?? .zero,
            preserved
        )
    }

    @Test func dynamicTheaterRecoveryClampsSavedFrameToVisibleScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let offscreen = CGRect(x: 1400, y: 500, width: 786, height: 800)
        let adjusted = DynamicTheaterWindowRecovery.adjustedFrame(offscreen, visibleFrames: [screen])
        expectRect(adjusted ?? .zero, CGRect(x: 654, y: 100, width: 786, height: 800))
        #expect(DynamicTheaterWindowRecovery.adjustedFrame(CGRect(x: 0, y: 0, width: 0, height: 400), visibleFrames: [screen]) == nil)

        let defaultsName = "swiftube-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        DynamicTheaterWindowRecovery.rememberExpandedFrame(CGRect(x: 0, y: 0, width: 0, height: 400), store: defaults)
        #expect(DynamicTheaterWindowRecovery.pendingExpandedFrame(store: defaults) == nil)
        DynamicTheaterWindowRecovery.rememberExpandedFrame(screen, store: defaults)
        DynamicTheaterWindowRecovery.clearPendingExpandedFrame(store: defaults)
        #expect(DynamicTheaterWindowRecovery.pendingExpandedFrame(store: defaults) == nil)
    }

    @Test func homeRefreshIndicatorSitsBelowCategoryPills() {
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 0) == 46)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 0.5) == 46)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 1) == 46)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 1.5) == 11.5)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 36) == 46)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: 42) == 52)
        #expect(HomeView.refreshIndicatorOffset(chipBarHeight: -8) == 46)
    }

    @Test func historyRefreshIndicatorSitsBelowHeader() {
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 0) == 46)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 0.5) == 46)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 1) == 46)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 1.5) == 11.5)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 36) == 46)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: 42) == 52)
        #expect(HistoryView.refreshIndicatorOffset(headerHeight: -8) == 46)
    }

    @Test @MainActor func windowAccessorIgnoresTransientReparenting() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        window.contentView = host
        let accessor = WindowAccessor.WindowAccessorView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        var reported: [NSWindow?] = []
        accessor.onWindowChange = { reported.append($0) }
        host.addSubview(accessor)
        #expect(reported.count == 1)
        #expect(reported.first! === window)

        WindowContentViewContainer.installIfNeeded(on: window)
        try await Task.sleep(for: .milliseconds(50))

        #expect(window.contentView?.isFlipped == false)
        #expect(window.contentView?.subviews.contains(host) == true)
        #expect(!reported.contains(where: { $0 == nil }))
        #expect(reported.allSatisfy { $0 === window })
    }

    @Test @MainActor func windowContentViewContainerClampsOversizedHostAfterResize() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 786, height: 767),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 786, height: 767))
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        WindowContentViewContainer.installIfNeeded(on: window)
        let container = window.contentView
        #expect(container is NonFlippedWindowContentView)
        #expect(container?.subviews.contains(host) == true)

        func expectHostFits() {
            guard let container else { return }
            let contentSize = window.contentRect(forFrameRect: window.frame).size
            #expect(abs(container.frame.width - contentSize.width) < 0.5)
            #expect(abs(container.frame.height - contentSize.height) < 0.5)
            #expect(abs(container.frame.width - window.frame.width) < 0.5)
            #expect(abs(container.frame.height - window.frame.height) < 0.5)
            let bounds = container.bounds
            #expect(abs(host.frame.minX - bounds.minX) < 0.5)
            #expect(abs(host.frame.minY - bounds.minY) < 0.5)
            #expect(abs(host.frame.width - bounds.width) < 0.5)
            #expect(abs(host.frame.height - bounds.height) < 0.5)
        }
        expectHostFits()

        for _ in 0..<4 {
            window.setFrame(NSRect(x: 0, y: 642, width: 786, height: 442), display: false)
            container?.layoutSubtreeIfNeeded()
            await Task.yield()
            expectHostFits()

            window.setFrame(NSRect(x: 0, y: 317, width: 786, height: 767), display: false)
            container?.layoutSubtreeIfNeeded()
            await Task.yield()
            expectHostFits()
        }

        // Simulate SwiftUI leaving the hosting view taller than the window.
        host.frame = NSRect(x: 0, y: 0, width: 786, height: 1010)
        container?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        expectHostFits()

        // Even if AppKit frame-change notifications are suppressed, the frame
        // observation must still re-pin the hosting view.
        host.postsFrameChangedNotifications = false
        host.frame = NSRect(x: 0, y: 0, width: 786, height: 1092)
        try await Task.sleep(for: .milliseconds(100))
        expectHostFits()

        // Reinstalling must not wrap the container again or add a second host.
        WindowContentViewContainer.installIfNeeded(on: window)
        #expect(window.contentView === container)
        #expect(container?.subviews.filter { $0 === host }.count == 1)
        expectHostFits()
    }
}
