import Foundation
import Testing
import AppKit
@testable import SwifTube

@Suite("SwifTube core")
struct SwifTubeCoreTests {

    // MARK: Filter encoding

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

    // MARK: Minimal title-bar layout

    @Test func minimalTitleBarReclaimsTopBarHeight() {
        var data = AppSettingsData()
        #expect(!data.isMinimalTitleBar)
        data.setMinimalTitleBar(true)
        #expect(data.isMinimalTitleBar)
        #expect(TopBarView.resolvedHeight(for: data) == 0)
        #expect(TopBarView.chromeAnchorHeight(for: data) == TopBarView.compactHeight)

        data.compactTitleBarHeight = false
        #expect(!data.isMinimalTitleBar)
        #expect(TopBarView.resolvedHeight(for: data) == TopBarView.height)
        #expect(TopBarView.chromeAnchorHeight(for: data) == TopBarView.height)

        data = AppSettingsData()
        data.compactTitleBarHeight = true
        #expect(TopBarView.resolvedHeight(for: data) == TopBarView.compactHeight)
        #expect(TopBarView.chromeAnchorHeight(for: data) == TopBarView.compactHeight)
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
        reopened.move(from: .watch(videoID: "v1"), to: .watch(videoID: "v2"))
        #expect(!reopened.visible)
        #expect(reopened.autoCollapsed)
        reopened.toggle()
        reopened.move(from: .watch(videoID: "v2"), to: .home)
        #expect(reopened.visible)
    }

    // MARK: Watch sidebar responsive layout

    @Test func watchSidebarSwitchesToCompactLayout() {
        #expect(WatchSidebarLayout.isCompact(contentWidth: 1131))
        #expect(WatchSidebarLayout.isCompact(contentWidth: 1199))
        #expect(!WatchSidebarLayout.isCompact(contentWidth: 1200))
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1131, isTheater: false) == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1131, isTheater: true) == WatchSidebarLayout.compactWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1200, isTheater: false) == WatchSidebarLayout.regularWidth)
        #expect(WatchSidebarLayout.sidebarWidth(contentWidth: 1440, isTheater: true) == WatchSidebarLayout.theaterWidth)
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
        #expect(WatchSidebarLayout.isNarrow(contentWidth: 540))
        #expect(WatchSidebarLayout.isNarrow(contentWidth: 759))
        #expect(!WatchSidebarLayout.isNarrow(contentWidth: 760))
        #expect(WatchSidebarLayout.isCompact(contentWidth: 540))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 540, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 759, isTheater: false))
        #expect(!WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 760, isTheater: false))
        #expect(WatchSidebarLayout.usesEdgeToEdgeVideo(contentWidth: 1440, isTheater: true))
        #expect(AppWindowMetrics.minWidth == 540)
        #expect(AppWindowMetrics.minHeight == 360)
    }

    @Test func sidebarIconsOnlyNarrowsSidebar() {
        var data = AppSettingsData()
        #expect(SidebarLayout.width(for: data) == SidebarLayout.regularWidth)
        data.setMinimalTitleBar(true)
        #expect(SidebarLayout.width(for: data) == SidebarLayout.minimalWidth)
        data.sidebarIconsOnly = true
        #expect(SidebarLayout.width(for: data) == SidebarLayout.iconsOnlyWidth)
        #expect(SidebarLayout.iconsOnlyWidth == 80)
        #expect(SidebarLayout.iconButtonSize == 40)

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

        var other = BrowserTab(path: [.home])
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

        // The Home page keeps the strip visible even without title-bar hover.
        #expect(TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: false, isHomePage: true))
        #expect(TabStripVisibility.isVisible(tabCount: 2, isFullScreen: false, isPointerInTopBand: false, isHomePage: true))
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: false, isPointerInTopBand: false, isHomePage: false))
        #expect(!TabStripVisibility.isVisible(tabCount: 1, isFullScreen: true, isPointerInTopBand: true, isHomePage: true))
        #expect(TabStripVisibility.reservesContentSpace(isHomePage: true, isFullScreen: false))
        #expect(!TabStripVisibility.reservesContentSpace(isHomePage: false, isFullScreen: false))
        #expect(!TabStripVisibility.reservesContentSpace(isHomePage: true, isFullScreen: true))
        #expect(TabStripVisibility.height == 36)
        #expect(TabStripVisibility.topPadding == TabStripVisibility.horizontalPadding)
    }

    @Test func tabStripHoverBandsFollowTitleBarHeight() {
        var data = AppSettingsData()
        #expect(TopBarView.hoverRestBand(for: data) == TopBarView.height)
        #expect(
            TabStripVisibility.hoverRevealedBand(
                restBand: TopBarView.hoverRestBand(for: data),
                topBarHeight: TopBarView.resolvedHeight(for: data)
            ) == TopBarView.height + TabStripVisibility.height
        )

        data.compactTitleBarHeight = true
        #expect(TopBarView.hoverRestBand(for: data) == TopBarView.compactHeight)
        #expect(
            TabStripVisibility.hoverRevealedBand(
                restBand: TopBarView.hoverRestBand(for: data),
                topBarHeight: TopBarView.resolvedHeight(for: data)
            ) == TopBarView.compactHeight + TabStripVisibility.height
        )

        data.setMinimalTitleBar(true)
        #expect(TopBarView.resolvedHeight(for: data) == 0)
        #expect(TopBarView.hoverRestBand(for: data) == TopBarView.compactHeight)
        #expect(
            TabStripVisibility.hoverRevealedBand(
                restBand: TopBarView.hoverRestBand(for: data),
                topBarHeight: TopBarView.resolvedHeight(for: data)
            ) == TabStripVisibility.height
        )

        // Switching between page tabs and video tabs (which auto-collapse the
        // sidebar) must not shift the strip horizontally.
        #expect(TabStripVisibility.leadingInset(sidebarWidth: 80) == 80)
        for width in [SidebarLayout.iconsOnlyWidth, SidebarLayout.minimalWidth, SidebarLayout.regularWidth] {
            #expect(TabStripVisibility.leadingInset(sidebarWidth: width) == width)
            #expect(TabStripVisibility.contentLeadingOffset(sidebarWidth: width) == width + TabStripVisibility.horizontalPadding)
        }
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
        let missing = YtDlpStreamOutput.parse("NA\nNA\nNA\nhttps://cdn.example/video.mp4")
        #expect(missing?.width == 0)
        #expect(missing?.fps == 0)
        #expect(YtDlpStreamOutput.parse("no stream here") == nil)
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
        #expect(variants.map(\.label) == ["2160p60", "1080p60", "720p"])
        let best1080 = variants.first { $0.label == "1080p60" }
        #expect(best1080?.url == "https://manifest.example.com/v1080high.m3u8")
        #expect(best1080?.bandwidth == 8_000_000)
        #expect(best1080?.isHDR == false)
        #expect(variants.last?.url == "https://cdn.example.com/v720.m3u8")
        #expect(StreamResolver.qualityClass(width: 1920, height: 960) == 1080)
        #expect(StreamResolver.qualityClass(width: 1080, height: 1920) == 1080)
        #expect(StreamResolver.isHDRCodecs("vp09.02.51.10"))
        #expect(StreamResolver.isHDRCodecs("av01.0.12M.10.0.110.09.16.09.0"))
        #expect(!StreamResolver.isHDRCodecs("avc1.64002a"))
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
    }
}

@Suite("Local library")
@MainActor
struct LibraryStoreTests {
    private func makeStore() -> (LibraryStore, String) {
        let path = NSTemporaryDirectory() + "swiftube-tests-\(UUID().uuidString).sqlite3"
        return (LibraryStore(path: path), path)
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
        #expect(settings.data.sponsorBlockActions == SponsorCategory.defaultActions)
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

    @Test func credentialFileStorePersistsWithoutKeychain() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("swiftube-credential-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("account.json")
        let expiry = Int(Date().timeIntervalSince1970) + 3600

        let manager = AccountManager(credentials: FileCredentialStore(url: url))
        #expect(!manager.isSignedIn)
        manager.activate(StoredAccount(accessToken: "a", refreshToken: "r", expiresAt: expiry,
                                       account: AccountInfo(name: "Disk User", handle: "@disk", avatar: nil)))
        #expect(FileManager.default.fileExists(atPath: url.path))
        let fileAttributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = fileAttributes?[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        let directoryPermissions = (try? FileManager.default.attributesOfItem(atPath: directory.path))?[.posixPermissions] as? NSNumber
        #expect(directoryPermissions?.intValue == 0o700)

        let reopened = AccountManager(credentials: FileCredentialStore(url: url))
        #expect(reopened.account?.name == "Disk User")
        reopened.activate(StoredAccount(accessToken: "b", refreshToken: "r2", expiresAt: expiry,
                                        account: AccountInfo(name: "Disk User 2", handle: "@disk2", avatar: nil)))
        #expect(reopened.otherAccounts.map(\.name) == ["Disk User"])
        let reopenedAgain = AccountManager(credentials: FileCredentialStore(url: url))
        #expect(reopenedAgain.account?.name == "Disk User 2")
        #expect((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber == 0o600)
        reopenedAgain.signOut()
        #expect(!AccountManager(credentials: FileCredentialStore(url: url)).isSignedIn)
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

/// URLProtocol stub for the DeArrow stateful tests (no real network).
final class DeArrowStubProtocol: URLProtocol {
    struct Reply {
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
        let deliver = { [weak self] in
            guard let self else { return }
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
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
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
