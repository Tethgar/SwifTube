import AppKit
import Foundation
import Observation
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, appearance, player, sponsorblock, filters, downloads, about

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .player: return "Player"
        case .sponsorblock: return "SponsorBlock & DeArrow"
        case .filters: return "Content Filters"
        case .downloads: return "Downloads"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .player: return "play.circle"
        case .sponsorblock: return "checkmark.shield"
        case .filters: return "line.3.horizontal.decrease.circle"
        case .downloads: return "arrow.down.circle"
        case .about: return "info.circle"
        }
    }
}

enum Route: Hashable {
    case home
    case explore(ExploreCategory)
    case shorts
    case subscriptions
    case history
    case playlists
    case localPlaylist(Int64)
    case downloads
    case settings(SettingsSection)
    case watch(videoID: String, playlistID: String? = nil, start: Double? = nil)
    case channel(channelID: String)
    case remotePlaylist(playlistID: String)
    case search(query: String)
}

extension Notification.Name {
    static let focusSearch = Notification.Name("SwifTube.focusSearch")
    static let dismissSearchFocus = Notification.Name("SwifTube.dismissSearchFocus")
}

struct ToastMessage: Identifiable, Equatable {
    enum Style { case info, success, error }
    let id = UUID()
    var message: String
    var style: Style = .info
}

/// Route-driven sidebar visibility: collapses on entering a watch page and
/// restores only when that collapse was automatic.
struct SidebarNavigationState: Equatable {
    var visible: Bool = true
    var autoCollapsed: Bool = false

    mutating func move(from oldRoute: Route, to newRoute: Route) {
        if newRoute.isWatchRoute {
            if visible {
                visible = false
                autoCollapsed = true
            }
        } else if oldRoute.isWatchRoute, autoCollapsed {
            visible = true
            autoCollapsed = false
        }
    }

    mutating func toggle() {
        autoCollapsed = false
        visible.toggle()
    }
}

/// Long-lived services shared by every SwifTube window. Settings, the local
/// library and downloads stay in step across windows; each window owns its
/// own tabs, navigation and player.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let settings: AppSettings
    let library: LibraryStore
    let downloads: DownloadManager

    private init() {
        let settings = AppSettings()
        let library = LibraryStore()
        self.settings = settings
        self.library = library
        self.downloads = DownloadManager(settings: settings, library: library)
    }
}

/// Tracks which SwifTube window is currently key so menu commands can
/// refresh their titles/enablement and act on that window instead of always
/// using the primary window's state.
@MainActor
@Observable
final class ActiveWindowTracker {
    static let shared = ActiveWindowTracker()

    private(set) var target: AppState?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            observers.append(token)
        }
        refresh()
    }

    func refresh() {
        let resolved = AppState.resolvedCommandState()
        if target !== resolved { target = resolved }
    }
}

@MainActor
@Observable
final class AppState {
    let settings: AppSettings
    let library: LibraryStore
    let client: InnerTubeClient
    let player: PlayerController
    let downloads: DownloadManager

    @ObservationIgnored weak var hostWindow: NSWindow?
    @ObservationIgnored private static weak var primaryWindowState: AppState?
    @ObservationIgnored private static var windowStates: [ObjectIdentifier: WeakWindowState] = [:]
    @ObservationIgnored private static var lastIncomingURL: URL?
    @ObservationIgnored private static var lastIncomingURLAt = Date.distantPast

    private final class WeakWindowState {
        weak var value: AppState?

        init(_ value: AppState) {
            self.value = value
        }
    }

    var tabs: [BrowserTab] = []
    var activeTabID = UUID()
    var searchText = ""
    var sidebarVisible = true
    var isFullscreenPlayer = false
    var isWatchTheater = false
    var isMiniPlayerActive = false
    var refreshID = 0
    /// Bumped by the manual refresh button on the Home screen so it fetches a
    /// fresh batch of recommendations instead of re-reading the same first page.
    var homeRecommendationsRefreshID = 0
    /// Bumped when DeArrow data is cleared so visible cards re-run lookups
    /// without reloading whole feeds.
    var deArrowRefreshID = 0
    var toast: ToastMessage?
    var saveSheetVideo: VideoItem?
    var isSignInPresented = false
    private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptionChangesInFlight: Set<String> = []
    @ObservationIgnored private var sidebarAutoCollapsed = false

    var account: AccountManager { AccountManager.shared }

    private var activeTabIndex: Int {
        tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
    }

    private var activeTab: BrowserTab? {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs.first
    }

    var route: Route { activeTab?.route ?? .home }
    var canGoBack: Bool { activeTab?.canGoBack ?? false }
    var canGoForward: Bool { activeTab?.canGoForward ?? false }

    init(services: AppServices? = nil, initialRoute: Route? = nil, isPrimaryWindow: Bool = true) {
        let services = services ?? .shared
        let settings = services.settings
        let library = services.library
        self.settings = settings
        self.library = library
        self.client = InnerTubeClient.shared
        self.player = PlayerController(settings: settings, library: library)
        self.downloads = services.downloads

        client.updateLocale(language: settings.data.language, region: settings.data.region)
        StreamResolver.shared.updateLocale(language: settings.data.language, region: settings.data.region)

        let startRoute: Route
        if let initialRoute {
            startRoute = initialRoute
        } else {
            switch settings.data.startPage {
            case "subscriptions": startRoute = .subscriptions
            case "history": startRoute = .history
            case "playlists": startRoute = .playlists
            default: startRoute = .home
            }
        }
        let firstTab = BrowserTab(path: [startRoute])
        tabs = [firstTab]
        activeTabID = firstTab.id
        if startRoute.isWatchRoute || startRoute == .shorts {
            sidebarVisible = false
            sidebarAutoCollapsed = true
        }

        player.onAutoplayEnd = { [weak self] in self?.advanceAfterEnd() }
        player.onRemoteNext = { [weak self] in self?.playNext() }
        player.onRemotePrevious = { [weak self] in self?.playPrevious() }
        player.onToast = { [weak self] message in self?.showToast(message) }
        player.onRequestRestorePlayerUI = { [weak self] in self?.restorePlayerFromPictureInPicture() ?? false }
        if isPrimaryWindow {
            Self.primaryWindowState = self
            AccountManager.shared.onAccountActivated = { [weak self] in self?.handleAccountActivated() }
            AccountManager.shared.onSessionExpired = { [weak self] in self?.handleSessionExpired() }
        }
    }

    // MARK: - Window state

    /// Binds this state to the window hosting its root view so the player,
    /// PiP restore and menu commands can target the right window.
    func attachWindow(_ window: NSWindow?) {
        if let old = hostWindow, old !== window {
            Self.windowStates.removeValue(forKey: ObjectIdentifier(old))
        }
        hostWindow = window
        player.hostWindow = window
        if let window {
            Self.windowStates[ObjectIdentifier(window)] = WeakWindowState(self)
            if window.isKeyWindow {
                player.activate()
            }
        }
    }

    static func resolvedCommandState() -> AppState? {
        if let key = NSApp.keyWindow {
            if let state = state(for: key) { return state }
            if let parent = key.sheetParent, let state = state(for: parent) { return state }
        }
        if let main = NSApp.mainWindow, let state = state(for: main) { return state }
        return primaryWindowState
    }

    static func commandTarget(fallback: AppState) -> AppState {
        resolvedCommandState() ?? fallback
    }

    private static func state(for window: NSWindow) -> AppState? {
        windowStates[ObjectIdentifier(window)]?.value
    }

    /// Called when a secondary window closes: stop its player and release the
    /// observer it owns without touching the primary window.
    func windowWillClose() {
        if let window = hostWindow {
            Self.windowStates.removeValue(forKey: ObjectIdentifier(window))
        }
        hostWindow = nil
        player.tearDown()
        isMiniPlayerActive = false
        isFullscreenPlayer = false
    }

    // MARK: - Account

    func presentSignIn() {
        account.isSignInPresented = true
        isSignInPresented = true
    }

    func dismissSignIn() {
        isSignInPresented = false
        account.dismissSignIn()
    }

    private func handleAccountActivated() {
        guard let info = account.account else { return }
        showToast("Signed in as \(info.name)", style: .success)
        syncAccount(announce: true)
    }

    private func handleSessionExpired() {
        refreshID += 1
        showToast("Your YouTube sign-in expired. Sign in again to keep syncing.", style: .error)
    }

    /// Pulls the account's subscriptions, recent searches and watch history
    /// into the local library and refreshes the feeds. Concurrent calls are
    /// coalesced by `AccountManager.syncEverything`.
    func syncAccount(announce: Bool = false) {
        guard account.isSignedIn, !account.isImportingHistory else { return }
        let library = self.library
        let settings = self.settings.data
        Task { [weak self] in
            await AccountManager.shared.syncEverything(into: library, settings: settings)
            guard let self, self.account.isSignedIn else { return }
            self.refreshID += 1
            if announce, let summary = AccountManager.shared.lastSyncSummary, !summary.isEmpty {
                self.showToast(summary, style: .success)
            }
        }
    }

    func signOutAccount() {
        account.signOut()
        Task { await BrowserLoginSupport.clearWebsiteData() }
        refreshID += 1
        showToast("Signed out of YouTube")
    }

    /// Subscribes or unsubscribes, on the YouTube account when signed in, and
    /// always in the local list. Returns whether the channel is now subscribed.
    @discardableResult
    func toggleSubscription(channelID: String, name: String, avatar: String?) async -> Bool {
        // Ignore overlapping taps while a change for this channel is in flight.
        guard !subscriptionChangesInFlight.contains(channelID) else { return library.isSubscribed(channelID) }
        subscriptionChangesInFlight.insert(channelID)
        defer { subscriptionChangesInFlight.remove(channelID) }
        let wasSubscribed = library.isSubscribed(channelID)
        let nowSubscribed = library.toggleSubscription(channelID: channelID, name: name, avatar: avatar)
        if account.isSignedIn {
            do {
                try await account.subscribe(channelID: channelID, on: nowSubscribed, library: library)
            } catch {
                // Keep the local list in step with the account.
                if library.isSubscribed(channelID) == nowSubscribed {
                    library.toggleSubscription(channelID: channelID, name: name, avatar: avatar)
                }
                showToast("YouTube did not accept the subscription change: \(error.localizedDescription)", style: .error)
                return wasSubscribed
            }
        }
        return nowSubscribed
    }

    /// The PiP window's "back to window" control was used: bring SwifTube and
    /// its window to the front (the window may be on another desktop Space or
    /// behind other apps) and show the watch page if the user navigated away.
    /// Returns false when there is no window to restore (for example closed).
    @discardableResult
    private func restorePlayerFromPictureInPicture() -> Bool {
        NSApp.activate()
        guard let window = hostWindow
            ?? NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain })
            ?? NSApp.mainWindow else { return false }
        window.makeKeyAndOrderFront(nil)
        if let videoID = player.videoID, !(route.isWatchRoute || route.isShortsRoute) {
            push(.watch(videoID: videoID, playlistID: player.playlistID))
        }
        return true
    }

    // MARK: - Locale

    func applyLocale() {
        client.updateLocale(language: settings.data.language, region: settings.data.region)
        StreamResolver.shared.updateLocale(language: settings.data.language, region: settings.data.region)
    }

    // MARK: - Navigation

    private func playerWillLeave(_ newRoute: Route) {
        let old = route
        let leavingWatch = old.isWatchRoute && !newRoute.isWatchRoute
        let leavingShorts = old.isShortsRoute && !newRoute.isShortsRoute
        if (leavingWatch || leavingShorts) && player.videoID != nil {
            // Like YouTube, a loaded watch-page video shrinks into the mini
            // player instead of stopping: paused videos stay paused and
            // continuable, playing videos keep playing in the corner.
            if leavingWatch, player.canContinueInMiniPlayer {
                isMiniPlayerActive = true
            } else if !isMiniPlayerActive {
                player.stop(keepPictureInPicture: player.isPiPActive)
            }
        }
        if newRoute.isWatchRoute || newRoute.isShortsRoute {
            isFullscreenPlayer = false
            // Opening the player page takes over from the floating mini player.
            isMiniPlayerActive = false
        }
    }

    // MARK: - Mini player

    /// Shrinks the current video into the floating mini player and leaves the
    /// watch page, like YouTube's miniplayer (I).
    func enterMiniPlayer() {
        guard player.videoID != nil, !isMiniPlayerActive else { return }
        isFullscreenPlayer = false
        isMiniPlayerActive = true
        if route.isWatchRoute || route.isShortsRoute {
            if let destination = activeTab?.miniPlayerLandingRoute {
                playerWillLeave(destination)
                updateSidebarForRouteChange(to: destination)
                mutateActiveTab { $0.popToMiniPlayerLandingRoute() }
            } else {
                goRoot(.home)
            }
        }
    }

    /// Opens the mini player's video back on the watch page.
    func expandMiniPlayer() {
        guard let videoID = player.videoID else {
            isMiniPlayerActive = false
            return
        }
        isMiniPlayerActive = false
        push(.watch(videoID: videoID, playlistID: player.playlistID))
    }

    /// Closes the mini player and stops its playback.
    func closeMiniPlayer() {
        isMiniPlayerActive = false
        player.stop()
    }

    private func mutateActiveTab(_ body: (inout BrowserTab) -> Void) {
        if tabs.isEmpty {
            let tab = BrowserTab()
            tabs = [tab]
            activeTabID = tab.id
        }
        guard let index = tabs.firstIndex(where: { $0.id == activeTabID }) else {
            activeTabID = tabs[0].id
            body(&tabs[0])
            return
        }
        body(&tabs[index])
    }

    func push(_ route: Route, title: String? = nil) {
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.push(route, title: title) }
    }

    func replaceTop(_ route: Route, title: String? = nil) {
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.replaceTop(route, title: title) }
    }

    func goRoot(_ route: Route) {
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.goRoot(route) }
        isFullscreenPlayer = false
    }

    func back() {
        guard let target = activeTab?.backTarget else { return }
        playerWillLeave(target)
        updateSidebarForRouteChange(to: target)
        mutateActiveTab { $0.goBack() }
        isFullscreenPlayer = false
    }

    func forward() {
        guard let next = activeTab?.forwardTarget else { return }
        playerWillLeave(next)
        updateSidebarForRouteChange(to: next)
        mutateActiveTab { $0.goForward() }
    }

    // MARK: - Tabs

    func newTab(route: Route = .home, title: String? = nil, select: Bool = true) {
        let tab = BrowserTab(path: [route], cachedTitle: title)
        let shouldSelect = select || tabs.isEmpty
        let insertIndex = tabs.isEmpty ? 0 : min(activeTabIndex + 1, tabs.count)
        if shouldSelect {
            playerWillLeave(route)
            updateSidebarForRouteChange(to: route)
        }
        tabs.insert(tab, at: insertIndex)
        if shouldSelect {
            activeTabID = tab.id
            isFullscreenPlayer = false
        }
    }

    func openVideoInNewTab(_ video: VideoItem, playlistID: String? = nil, start: Double? = nil,
                           select: Bool = true) {
        newTab(
            route: .watch(videoID: video.id, playlistID: playlistID ?? video.playlistID, start: start),
            title: DeArrowService.displayTitle(for: video, settings: settings.data),
            select: select
        )
    }

    /// Middle-clicking a video opens it in a new tab according to the
    /// "Middle-clicked videos" preference: focused or unfocused in background.
    func openVideoFromMiddleClick(_ video: VideoItem, playlistID: String? = nil, start: Double? = nil) {
        let select = settings.data.middleClickTabOpening.selectsNewTab(hasExistingTabs: !tabs.isEmpty)
        openVideoInNewTab(video, playlistID: playlistID, start: start, select: select)
    }

    func activateTab(_ id: UUID) {
        guard id != activeTabID, let target = tabs.first(where: { $0.id == id }) else { return }
        playerWillLeave(target.route)
        updateSidebarForRouteChange(to: target.route)
        activeTabID = id
        isFullscreenPlayer = false
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if id == activeTabID {
            let oldCount = tabs.count
            let nextOriginalIndex = index < oldCount - 1 ? index + 1 : index - 1
            let next = tabs[nextOriginalIndex]
            guard let nextSelection = TabClosePolicy.selectionAfterClosing(index: index, count: oldCount) else { return }
            playerWillLeave(next.route)
            updateSidebarForRouteChange(to: next.route)
            tabs.remove(at: index)
            activeTabID = tabs[nextSelection].id
            isFullscreenPlayer = false
        } else {
            tabs.remove(at: index)
        }
    }

    /// Sheets and panels keep their own close handling (for example
    /// dismissing the sheet) instead of letting ⌘W close a tab behind them.
    func isSheetOrPanelKeyWindow() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        return window.sheetParent != nil || window.attachedSheet != nil || window is NSPanel
    }

    func closeActiveTabOrWindow() {
        guard !isSheetOrPanelKeyWindow() else { return }
        if tabs.count > 1 {
            closeTab(activeTabID)
        } else {
            let window = hostWindow
                ?? NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain })
                ?? NSApp.keyWindow
            window?.performClose(nil)
        }
    }

    func cycleTab(by offset: Int) {
        guard tabs.count > 1 else { return }
        let count = tabs.count
        let current = tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
        let next = ((current + offset) % count + count) % count
        activateTab(tabs[next].id)
    }

    func selectTab(number: Int) {
        let index = number - 1
        guard tabs.indices.contains(index) else { return }
        activateTab(tabs[index].id)
    }

    func updateActiveWatchTitle(videoID: String, title: String) {
        guard case .watch(let activeVideoID, _, _) = route, activeVideoID == videoID else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = tabs.firstIndex(where: { $0.id == activeTabID }),
              tabs[index].cachedTitle != trimmed else { return }
        tabs[index].cachedTitle = trimmed
    }

    func closeOtherTabs(keeping id: UUID) {
        guard tabs.count > 1, let keep = tabs.first(where: { $0.id == id }) else { return }
        if activeTabID != id {
            playerWillLeave(keep.route)
            updateSidebarForRouteChange(to: keep.route)
            isFullscreenPlayer = false
        }
        tabs = [keep]
        activeTabID = id
    }

    /// Hides the sidebar while watching a video, restoring it on leaving the
    /// watch page unless the user changed the sidebar manually in the meantime.
    private func updateSidebarForRouteChange(to newRoute: Route) {
        var state = SidebarNavigationState(visible: sidebarVisible, autoCollapsed: sidebarAutoCollapsed)
        state.move(from: route, to: newRoute)
        sidebarVisible = state.visible
        sidebarAutoCollapsed = state.autoCollapsed
    }

    func toggleSidebar() {
        var state = SidebarNavigationState(visible: sidebarVisible, autoCollapsed: sidebarAutoCollapsed)
        state.toggle()
        sidebarVisible = state.visible
        sidebarAutoCollapsed = state.autoCollapsed
    }

    func reload() {
        if route == .home {
            homeRecommendationsRefreshID += 1
        } else {
            refreshID += 1
            if route.isWatchRoute {
                player.refreshRecommendations()
            }
        }
    }

    // MARK: - Opening things

    func openVideo(_ video: VideoItem, playlistID: String? = nil, start: Double? = nil) {
        push(
            .watch(videoID: video.id, playlistID: playlistID ?? video.playlistID, start: start),
            title: DeArrowService.displayTitle(for: video, settings: settings.data)
        )
    }

    func openChannel(_ channelID: String) {
        guard !channelID.isEmpty else { return }
        push(.channel(channelID: channelID))
    }

    func openPlaylist(_ playlistID: String) {
        guard !playlistID.isEmpty else { return }
        push(.remotePlaylist(playlistID: playlistID))
    }

    /// Handles Enter in the top bar. A YouTube URL or video id opens directly,
    /// anything else becomes a search. Returns true if a navigation happened.
    @discardableResult
    func handleSearchSubmit(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if let resolved = InnerTubeParser.parseYouTubeURL(text) {
            openResolved(resolved)
            return true
        }
        if text.lowercased().contains("youtu"), let url = URL(string: text), url.scheme?.hasPrefix("http") == true {
            Task {
                do {
                    let resolved = try await client.resolveURL(text)
                    openResolved(resolved)
                } catch {
                    showToast(error.localizedDescription, style: .error)
                }
            }
            return true
        }
        let query = text
        if settings.data.searchHistoryEnabled { library.addSearch(query) }
        push(.search(query: query))
        return true
    }

    private func route(for resolved: InnerTubeParser.ResolvedURL) -> Route {
        switch resolved {
        case .video(let id):
            return .watch(videoID: id)
        case .videoInPlaylist(let videoID, let playlistID):
            return .watch(videoID: videoID, playlistID: playlistID)
        case .channel(let id):
            return .channel(channelID: id)
        case .playlist(let id):
            return .remotePlaylist(playlistID: id)
        }
    }

    func openResolved(_ resolved: InnerTubeParser.ResolvedURL) {
        push(route(for: resolved))
    }

    private func openResolvedInNewWindow(_ resolved: InnerTubeParser.ResolvedURL) {
        AppWindowManager.shared.openWindow(for: route(for: resolved))
    }

    func handleIncomingURL(_ url: URL) {
        // SwiftUI may deliver a URL event to every open window; handle it once.
        let now = Date()
        if let last = Self.lastIncomingURL, last == url,
           now.timeIntervalSince(Self.lastIncomingURLAt) < 0.35 {
            return
        }
        Self.lastIncomingURL = url
        Self.lastIncomingURLAt = now
        guard url.scheme?.lowercased() == "swiftube" else {
            if let resolved = InnerTubeParser.parseYouTubeURL(url.absoluteString) { openResolved(resolved) }
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = url.host?.lowercased() ?? ""
        let queryItems = components?.queryItems ?? []
        switch host {
        case "account":
            if account.isSignedIn {
                goRoot(.settings(.general))
            } else {
                presentSignIn()
            }
            return
        case "shorts":
            goRoot(.shorts)
            return
        case "downloads":
            goRoot(.downloads)
            return
        case "history":
            goRoot(.history)
            return
        case "playlists":
            goRoot(.playlists)
            return
        case "subscriptions":
            goRoot(.subscriptions)
            return
        case "open":
            if let raw = queryItems.first(where: { $0.name == "url" })?.value {
                openYouTubeLink(raw)
            }
            return
        case "settings":
            let raw = queryItems.first(where: { $0.name == "section" })?.value ?? ""
            let section = SettingsSection(rawValue: raw)
                ?? (raw == "visual" ? .appearance : .general)
            goRoot(.settings(section))
            return
        case "search":
            let query = queryItems.first(where: { $0.name == "q" })?.value ?? ""
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchText = query
                handleSearchSubmit(query)
                NotificationCenter.default.post(name: .dismissSearchFocus, object: hostWindow)
            }
            return
        default:
            break
        }
        var converted = URLComponents()
        converted.scheme = "https"
        converted.host = "www.youtube.com"
        let path = url.path == "/" ? "" : url.path
        converted.path = "/\(host)\(path)"
        converted.query = url.query
        if let youtubeURL = converted.url, let resolved = InnerTubeParser.parseYouTubeURL(youtubeURL.absoluteString) {
            openResolved(resolved)
        } else if let youtubeURL = converted.url {
            handleSearchSubmit(youtubeURL.absoluteString)
        }
    }

    /// Returns a URL only when it is an http(s) link on a YouTube host.
    nonisolated static func validatedYouTubeLink(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
        else { return nil }
        return url
    }

    /// Opens a YouTube link forwarded by the Safari extension in its own
    /// window so the current SwifTube window is left untouched. Common URL
    /// shapes resolve locally; anything else asks YouTube's resolver.
    func openYouTubeLink(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validatedYouTubeLink(text) != nil else { return }
        if let resolved = InnerTubeParser.parseYouTubeURL(text) {
            openResolvedInNewWindow(resolved)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await self.client.resolveURL(text)
                self.openResolvedInNewWindow(resolved)
            } catch {
                self.showToast("That YouTube link could not be opened in SwifTube", style: .error)
            }
        }
    }

    func openInYouTube(_ video: VideoItem) {
        if let url = video.watchURL { NSWorkspace.shared.open(url) }
    }

    func copyLink(_ video: VideoItem, at time: Double? = nil) {
        var string = "https://www.youtube.com/watch?v=\(video.id)"
        if let time, time >= 1 { string += "&t=\(Int(time))s" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        showToast("Link copied", style: .success)
    }

    func copyText(_ text: String, confirmation: String = "Copied") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(confirmation, style: .success)
    }

    // MARK: - Saving & downloading

    func presentSaveSheet(_ video: VideoItem) {
        saveSheetVideo = video
    }

    func startDownload(video: VideoItem, quality: DownloadQuality) {
        guard downloads.ytDlpPath != nil else {
            showToast("Install yt-dlp first in Settings → Downloads", style: .error)
            goRoot(.settings(.downloads))
            return
        }
        downloads.enqueue(video: video, quality: quality)
        showToast("Download started: \(video.title)", style: .success)
    }

    // MARK: - Toasts

    func showToast(_ message: String, style: ToastMessage.Style = .info) {
        toastTask?.cancel()
        let newToast = ToastMessage(message: message, style: style)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.toast = newToast }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.toast?.id == newToast.id else { return }
                withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
            }
        }
    }

    // MARK: - Playback navigation

    private func adjacentVideo(offset: Int) -> (VideoItem, String?)? {
        guard let info = player.watchInfo else { return nil }
        if let playlist = info.playlist, let index = playlist.items.firstIndex(where: { $0.id == info.id }) {
            let target = index + offset
            if playlist.items.indices.contains(target) {
                return (playlist.items[target], playlist.id)
            }
        }
        if offset > 0 {
            let currentChannel = info.channel.id
            if let next = info.related.first(where: { $0.id != info.id && !$0.isShort }) {
                return (next, nil)
            }
            if !currentChannel.isEmpty { return nil }
        } else if offset < 0, let previous = library.history.first(where: { $0.video.id != info.id })?.video {
            return (previous, nil)
        }
        return nil
    }

    func playNext() {
        guard let (next, playlistID) = adjacentVideo(offset: 1) else {
            showToast("Nothing queued up next")
            return
        }
        push(.watch(videoID: next.id, playlistID: playlistID))
    }

    func playPrevious() {
        guard let (previous, playlistID) = adjacentVideo(offset: -1) else { return }
        push(.watch(videoID: previous.id, playlistID: playlistID))
    }

    private func advanceAfterEnd() {
        guard settings.data.autoplayNext, !player.isLooping, player.mode == .watch,
              route.isWatchRoute || isMiniPlayerActive else { return }
        guard let (next, playlistID) = adjacentVideo(offset: 1) else { return }
        showToast("Up next: \(next.title)")
        push(.watch(videoID: next.id, playlistID: playlistID))
    }
}

extension Route {
    var isWatchRoute: Bool {
        if case .watch = self { return true }
        return false
    }
    var isShortsRoute: Bool { self == .shorts }
}
