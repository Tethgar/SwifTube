import AppKit
import Foundation
import Observation
import SwiftUI

extension Notification.Name {
    /// Posted when the floating mini player takes over a playing Watch video,
    /// so an active Dynamic Theater window restores its pre-shrunken frame
    /// immediately instead of leaving the collapsed video height behind.
    static let restoreDynamicTheaterWindow = Notification.Name("SwifTube.restoreDynamicTheaterWindow")
}

/// Sendable box for the willClose notification handled on the main queue.
fileprivate struct WindowCloseNotificationBox: @unchecked Sendable {
    let note: Notification
}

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

extension AccountPlaylistShortcut {
    /// Watch later follows the signed-in account's YouTube playlist; local
    /// Watch Later is used only when signed out.
    static func watchLaterRoute(signedIn: Bool, localPlaylistID: Int64?) -> Route? {
        if signedIn {
            return .remotePlaylist(playlistID: watchLaterID)
        }
        return localPlaylistID.map { .localPlaylist($0) }
    }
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

/// Coalesces launch/activation events into at most one automatic history
/// refresh in a short window. Manual syncs and history tab openings later than
/// the window still refresh immediately.
struct HistoryAutoSyncPolicy: Equatable {
    static let minimumInterval: TimeInterval = 5
    private var lastAttemptAt: Date?

    mutating func consumeAttempt(now: Date = Date()) -> Bool {
        if let lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < Self.minimumInterval {
            return false
        }
        lastAttemptAt = now
        return true
    }
}

/// Route-driven sidebar visibility: collapses on entering a watch page and
/// restores only when that collapse was automatic.
struct SidebarNavigationState: Equatable {
    var visible: Bool = true
    var autoCollapsed: Bool = false

    mutating func move(from oldRoute: Route, to newRoute: Route) {
        if newRoute.isWatchRoute {
            // Only auto-collapse on entering Watch from another page. Moving
            // between Watch pages must preserve a manually opened sidebar.
            if !oldRoute.isWatchRoute, visible {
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
    let updater: AppUpdater

    private init() {
        let settings = AppSettings()
        let library = LibraryStore()
        self.settings = settings
        self.library = library
        self.downloads = DownloadManager(settings: settings, library: library)
        self.updater = AppUpdater()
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
    let updater: AppUpdater

    @ObservationIgnored weak var hostWindow: NSWindow?
    @ObservationIgnored private var windowCloseObserver: NSObjectProtocol?
    @ObservationIgnored private let isPrimaryWindow: Bool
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
    /// Live theater-mode toggle of the watch page currently on screen.
    var watchTheaterActive = false
    /// Theater mode to restore when the mini player returns to the Watch page.
    private var pendingMiniPlayerTheater = false
    /// Theater state captured for the WatchView a mini-player restore
    /// recreates; `nil` lets a newly created Watch page seed from
    /// `rememberedTheaterEnabled` instead.
    private(set) var pendingWatchInitialTheater: Bool?
    /// The user's last theater-mode choice, persisted across launches so a
    /// Watch page opened after a relaunch starts in the same mode.
    private(set) var rememberedTheaterEnabled = WatchTheaterMemory.rememberedEnabled()
    var isMiniPlayerActive = false
    /// Owns the single AVPlayerLayer-backed surface shared by the watch page,
    /// fullscreen stage, and floating mini player.
    @ObservationIgnored let playerSurfaceOwner: PlayerSurfaceOwner
    /// Drives the measured mini-player morph, gestures, and spring transitions.
    @ObservationIgnored let playerPresentation: PlayerPresentationCoordinator
    @ObservationIgnored private var isRestoringMiniPlayer = false
    @ObservationIgnored private var localPlaylistQueue: (playlistID: Int64, videos: [VideoItem])?
    @ObservationIgnored private var pendingSearchFocus = false
    /// Tab that was playing when the video entered the mini player. Expanding
    /// the mini player returns there instead of taking over the tab currently
    /// being browsed.
    private(set) var miniPlayerOriginTabID: UUID?
    /// Vertical scroll offsets remembered per tab and route across tab switches.
    @ObservationIgnored let tabScrollMemory = TabScrollMemory()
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
    @ObservationIgnored private var historyAutoSyncPolicy = HistoryAutoSyncPolicy()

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
        self.isPrimaryWindow = isPrimaryWindow
        self.client = InnerTubeClient.shared
        self.player = PlayerController(settings: settings, library: library)
        self.downloads = services.downloads
        self.updater = services.updater
        let surfaceOwner = PlayerSurfaceOwner(player: self.player)
        let presentation = PlayerPresentationCoordinator()
        self.playerSurfaceOwner = surfaceOwner
        self.playerPresentation = presentation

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
        presentation.bind(app: self, owner: surfaceOwner)
    }

    // MARK: - Window state

    /// Binds this state to the window hosting its root view so the player,
    /// PiP restore and menu commands can target the right window.
    func attachWindow(_ window: NSWindow?) {
        guard let window else {
            if hostWindow != nil { windowWillClose() }
            return
        }
        if hostWindow === window {
            player.hostWindow = window
            consumePendingSearchFocus(for: window)
            if window.isKeyWindow { player.activate() }
            return
        }
        if hostWindow != nil { windowWillClose() }
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        hostWindow = window
        player.hostWindow = window
        Self.windowStates[ObjectIdentifier(window)] = WeakWindowState(self)
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] note in
            let box = WindowCloseNotificationBox(note: note)
            MainActor.assumeIsolated {
                let closingNumber = (box.note.object as? NSWindow)?.windowNumber
                guard let self,
                      let host = self.hostWindow,
                      host.windowNumber == closingNumber else { return }
                // Reopening the app through a URL can post a transient
                // willClose notification while the same window stays on
                // screen. Only clean up if the window is still gone once the
                // current event finishes; otherwise leave the shared player
                // and window binding intact.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let closing = self.hostWindow,
                          closing.windowNumber == closingNumber,
                          !closing.isVisible else { return }
                    self.windowWillClose()
                }
            }
        }
        consumePendingSearchFocus(for: window)
        if window.isKeyWindow {
            player.activate()
        }
    }

    func consumePendingSearchFocus(for window: NSWindow) {
        guard pendingSearchFocus else { return }
        pendingSearchFocus = false
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .focusSearch, object: window)
        }
    }

    /// Opens/reveals the main window and asks the search field to focus. Works
    /// after the only window was closed and for a minimized/non-key window.
    func requestSearchFocus() {
        MainWindowRouter.shared.openMainWindow()
        pendingSearchFocus = true
        if let window = hostWindow, window.isVisible, window.isKeyWindow {
            consumePendingSearchFocus(for: window)
        } else if let window = hostWindow {
            // bringMainWindowForward deminiaturizes asynchronously; the
            // didBecomeKey hook consumes immediately when it becomes key, and
            // this fallback covers an already-front but non-key window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak window] in
                guard let self, let window, self.hostWindow === window,
                      window.isVisible, window.isKeyWindow else { return }
                self.consumePendingSearchFocus(for: window)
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

    /// Called when a window closes or detaches. The primary window shares the
    /// app-lifetime player: stop playback but keep its AVPlayer time and status
    /// observers installed so reopening the window keeps playback UI and
    /// history ticking. Secondary windows own a disposable player and release
    /// its observers on close.
    func windowWillClose() {
        if let window = hostWindow {
            Self.windowStates.removeValue(forKey: ObjectIdentifier(window))
        }
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        hostWindow = nil
        playerPresentation.windowWillClose()
        if isPrimaryWindow {
            player.stop()
        } else {
            player.tearDown()
        }
        SearchOverlayScrollGate.reset()
        isRestoringMiniPlayer = false
        localPlaylistQueue = nil
        // pendingSearchFocus is intentionally preserved: a ⌘F issued just
        // before the window closes should focus search when it reopens.
        isMiniPlayerActive = false
        miniPlayerOriginTabID = nil
        pendingMiniPlayerTheater = false
        pendingWatchInitialTheater = nil
        watchTheaterActive = false
        isWatchTheater = false
        isFullscreenPlayer = false
        saveSheetVideo = nil
        if isSignInPresented { dismissSignIn() }
        toastTask?.cancel()
        toastTask = nil
        toast = nil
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
        player.cancelWatchHistoryReporting()
        Task { await StreamResolver.shared.clearCache() }
        refreshID += 1
        showToast("Your YouTube sign-in expired. Sign in again to keep syncing.", style: .error)
    }

    /// Refreshes watch history when the app or main window opens. The sync is
    /// silent (no toast) and coalesced/throttled so repeated activation events
    /// cannot hammer YouTube; the History view observes `isImportingHistory`
    /// and `historyRevision` to update as soon as the merge finishes.
    func syncHistoryOnOpen(now: Date = Date()) {
        guard isPrimaryWindow, !SingleInstanceGuard.isAutomatedTestOrPreview, account.isSignedIn else { return }
        guard historyAutoSyncPolicy.consumeAttempt(now: now) else { return }
        let library = self.library
        Task {
            _ = await AccountManager.shared.importWatchHistory(into: library)
        }
    }

    /// Pulls the account's subscriptions, recent searches and watch history
    /// into the local library and refreshes the feeds. Concurrent calls are
    /// coalesced by `AccountManager.syncEverything`.
    func syncAccount(announce: Bool = false) {
        guard account.isSignedIn else { return }
        let library = self.library
        let settings = self.settings.data
        let identity = account.activeIdentity
        Task { [weak self] in
            await AccountManager.shared.syncEverything(into: library, settings: settings)
            guard let self, self.account.isSignedIn, self.account.activeIdentity == identity else { return }
            self.refreshID += 1
            if announce, let summary = AccountManager.shared.lastSyncSummary, !summary.isEmpty {
                self.showToast(summary, style: .success)
            }
        }
    }

    func signOutAccount() {
        player.cancelWatchHistoryReporting()
        account.signOut()
        Task {
            await StreamResolver.shared.clearCache()
            await BrowserLoginSupport.clearWebsiteData()
        }
        refreshID += 1
        showToast("Signed out of YouTube")
    }

    struct SubscriptionChange {
        let didChange: Bool
        let isSubscribed: Bool
    }

    /// Subscribes or unsubscribes, on the YouTube account when signed in, and
    /// always in the local list. `didChange` is false when the tap was ignored
    /// as a duplicate or rolled back after an account error, so callers only
    /// show a success toast when the state actually changed.
    @discardableResult
    func toggleSubscription(channelID: String, name: String, avatar: String?) async -> SubscriptionChange {
        // Ignore overlapping taps while a change for this channel is in flight.
        guard !subscriptionChangesInFlight.contains(channelID) else {
            return SubscriptionChange(didChange: false, isSubscribed: library.isSubscribed(channelID))
        }
        subscriptionChangesInFlight.insert(channelID)
        defer { subscriptionChangesInFlight.remove(channelID) }
        let previousSubscription = library.subscriptions.first { $0.channelID == channelID }
        let wasSubscribed = previousSubscription != nil
        let nowSubscribed = library.toggleSubscription(channelID: channelID, name: name, avatar: avatar)
        if account.isSignedIn {
            do {
                try await account.subscribe(channelID: channelID, on: nowSubscribed, library: library)
            } catch {
                // Keep the local list (and custom metadata) in step with the account.
                if library.isSubscribed(channelID) == nowSubscribed {
                    if let previousSubscription {
                        library.restoreSubscription(previousSubscription)
                    } else {
                        library.removeSubscription(channelID: channelID)
                    }
                }
                showToast("YouTube did not accept the subscription change: \(error.localizedDescription)", style: .error)
                return SubscriptionChange(didChange: false, isSubscribed: wasSubscribed)
            }
        }
        return SubscriptionChange(didChange: true, isSubscribed: nowSubscribed)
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
        let wasWatchTheater = watchTheaterActive
        let landingOnWatch = newRoute.isWatchRoute
        let landingOnShorts = newRoute.isShortsRoute

        if leavingWatch, landingOnShorts {
            // Hand-off to Shorts: no mini player. Stop the Watch video
            // immediately so it can't keep playing behind a slow/failed/empty
            // Shorts feed that never calls player.load.
            if !isMiniPlayerActive {
                player.stop(keepPictureInPicture: player.isPiPPresentationActive)
            }
            pendingMiniPlayerTheater = false
            pendingWatchInitialTheater = nil
            isFullscreenPlayer = false
            playerPresentation.leaveForShorts()
        } else if leavingWatch, player.canContinueInMiniPlayer, !landingOnWatch {
            // Turning back to a normal page shrinks the loaded video into the
            // floating mini player, like YouTube.
            let alreadyMini = isMiniPlayerActive
            let canPresentMini: Bool
            if alreadyMini {
                canPresentMini = true
            } else {
                canPresentMini = playerPresentation.beginProgrammaticMinimize(trigger: .navigation)
            }
            if canPresentMini {
                miniPlayerOriginTabID = activeTab?.id ?? activeTabID
                pendingMiniPlayerTheater = wasWatchTheater
                isMiniPlayerActive = true
                if !alreadyMini {
                    NotificationCenter.default.post(name: .restoreDynamicTheaterWindow, object: nil)
                }
            } else if player.isPiPPresentationActive {
                // A PiP session took over before the mini player could be
                // presented; keep the floating video instead of stranding a
                // stale mini-player flag.
                player.stop(keepPictureInPicture: true)
                pendingMiniPlayerTheater = false
                pendingWatchInitialTheater = nil
                playerPresentation.leaveWatchWithoutMini()
            } else {
                player.stop(keepPictureInPicture: false)
                pendingMiniPlayerTheater = false
                pendingWatchInitialTheater = nil
                playerPresentation.leaveWatchWithoutMini()
            }
            isFullscreenPlayer = false
        } else if (leavingWatch || leavingShorts), !isMiniPlayerActive, !landingOnWatch, !landingOnShorts {
            player.stop(keepPictureInPicture: player.isPiPPresentationActive)
            pendingMiniPlayerTheater = false
            pendingWatchInitialTheater = nil
            isFullscreenPlayer = false
            playerPresentation.leaveWatchWithoutMini()
        } else if leavingShorts, landingOnWatch, !isMiniPlayerActive {
            player.stop(keepPictureInPicture: player.isPiPPresentationActive)
            pendingMiniPlayerTheater = false
            pendingWatchInitialTheater = nil
            isFullscreenPlayer = false
            playerPresentation.leaveForShorts()
        } else if leavingShorts {
            if !isMiniPlayerActive {
                player.stop(keepPictureInPicture: player.isPiPPresentationActive)
            }
            if !isMiniPlayerActive, !landingOnWatch {
                playerPresentation.leaveForShorts()
            }
            isFullscreenPlayer = false
        } else if leavingWatch {
            isFullscreenPlayer = false
        }

        if leavingWatch { watchTheaterActive = false }

        if landingOnWatch {
            if isMiniPlayerActive {
                let alreadyRestoring = isRestoringMiniPlayer
                pendingWatchInitialTheater = pendingMiniPlayerTheater
                pendingMiniPlayerTheater = false
                isMiniPlayerActive = false
                miniPlayerOriginTabID = nil
                isFullscreenPlayer = false
                if !alreadyRestoring {
                    if newRoute.watchVideoID == player.videoID, player.videoID != nil {
                        tabScrollMemory.removeOffsets(for: newRoute)
                        playerPresentation.beginProgrammaticRestore(trigger: .navigation)
                    } else {
                        playerPresentation.leaveForDifferentWatch()
                    }
                }
            } else if !isRestoringMiniPlayer {
                pendingWatchInitialTheater = nil
                isFullscreenPlayer = false
            }
        } else if landingOnShorts {
            if isMiniPlayerActive {
                isMiniPlayerActive = false
                miniPlayerOriginTabID = nil
                pendingMiniPlayerTheater = false
                pendingWatchInitialTheater = nil
                playerPresentation.leaveForShorts()
            } else if !leavingWatch {
                pendingWatchInitialTheater = nil
            }
            isFullscreenPlayer = false
        }
    }

    // MARK: - Mini player

    /// Clears the one-shot initial theater state once the restored WatchView
    /// has been created.
    func consumePendingWatchTheater() {
        if pendingWatchInitialTheater != nil { pendingWatchInitialTheater = nil }
    }

    /// Records the user's theater choice for Watch pages created after a
    /// relaunch. Mini-player restores re-apply the captured page state
    /// instead of this memory.
    func rememberTheaterMode(_ enabled: Bool) {
        guard enabled != rememberedTheaterEnabled else { return }
        rememberedTheaterEnabled = enabled
        WatchTheaterMemory.remember(enabled)
    }

    /// Shrinks the current video into the floating mini player and leaves the
    /// watch page, like YouTube's miniplayer (I). A video at its end closes
    /// instead: the mini dock would only show the final frame.
    func enterMiniPlayer() {
        guard player.videoID != nil, !isMiniPlayerActive, !playerPresentation.isClosing else { return }
        if player.isPlaybackAtEnd {
            navigateToMiniPlayerLanding()
            return
        }
        guard playerPresentation.beginProgrammaticMinimize(trigger: .programmatic) else { return }
        activateMiniPlayerNavigation()
    }

    private func activateMiniPlayerNavigation() {
        guard player.videoID != nil, !isMiniPlayerActive else { return }
        pendingMiniPlayerTheater = route.isWatchRoute && watchTheaterActive
        pendingWatchInitialTheater = nil
        isFullscreenPlayer = false
        miniPlayerOriginTabID = activeTab?.id ?? activeTabID
        isMiniPlayerActive = true
        NotificationCenter.default.post(name: .restoreDynamicTheaterWindow, object: nil)
        navigateToMiniPlayerLanding()
    }

    /// Navigates to this tab's mini-player landing route: the last
    /// non-player route in its history, or home. Mini-player activation and
    /// the ended-video close path share this landing; on the close path
    /// `playerWillLeave`'s non-continuable branch stops the video and leaves
    /// the watch page without a mini player along the way.
    private func navigateToMiniPlayerLanding() {
        guard route.isWatchRoute || route.isShortsRoute else { return }
        if let destination = activeTab?.miniPlayerLandingRoute {
            playerWillLeave(destination)
            updateSidebarForRouteChange(to: destination)
            mutateActiveTab { $0.popToMiniPlayerLandingRoute() }
        } else {
            goRoot(.home)
        }
    }

    /// Called by the presentation coordinator when a minimize gesture commits.
    func commitMinimizeFromGestureNavigation() {
        guard !isMiniPlayerActive, player.videoID != nil else { return }
        if player.isPlaybackAtEnd {
            // An ended video closes instead of docking; the leave-watch reset
            // inside playerWillLeave interrupts the committed minimize spring.
            navigateToMiniPlayerLanding()
            return
        }
        activateMiniPlayerNavigation()
    }

    /// Opens the mini player's video back in the tab it originally came from,
    /// leaving whichever tab is currently being browsed untouched. If that
    /// original tab was closed, opens the video in a new tab instead.
    func expandMiniPlayer() {
        guard isMiniPlayerActive, !playerPresentation.isClosing else { return }
        guard let videoID = player.videoID else {
            playerPresentation.leaveWatchWithoutMini()
            isMiniPlayerActive = false
            miniPlayerOriginTabID = nil
            pendingMiniPlayerTheater = false
            pendingWatchInitialTheater = nil
            return
        }
        guard playerPresentation.beginProgrammaticRestore(trigger: .programmatic) else { return }
        performExpandMiniPlayerNavigation(videoID: videoID)
    }

    /// Called by the presentation coordinator when a restore gesture commits.
    /// The coordinator is already awaiting the inline anchor from the peek.
    func commitRestoreFromGestureNavigation() {
        guard isMiniPlayerActive, !playerPresentation.isClosing,
              let videoID = player.videoID else { return }
        performExpandMiniPlayerNavigation(videoID: videoID)
    }

    private func performExpandMiniPlayerNavigation(videoID: String) {
        let watchRoute = Route.watch(videoID: videoID, playlistID: player.playlistID)
        let originID = miniPlayerOriginTabID
        // Dock a floating PiP session before moving the shared surface back to
        // the watch page; stopping PiP keeps the layer in the same window.
        if player.isPiPPresentationActive {
            player.load(videoID: videoID, playlistID: player.playlistID, mode: .watch)
        }
        isRestoringMiniPlayer = true
        defer { isRestoringMiniPlayer = false }

        guard let originID, tabs.contains(where: { $0.id == originID }) else {
            // newTab calls playerWillLeave(watchRoute), which carries the pending
            // theater state and clears the mini-player flags.
            newTab(route: watchRoute)
            return
        }

        // Reveal the player at the top of the restored watch page instead of
        // reviving an old scroll position that could leave the player offscreen.
        tabScrollMemory.removeOffsets(for: watchRoute)

        if originID != activeTabID {
            activateTab(originID)
        }
        // When the mini player started by switching tabs, the original tab
        // still shows this video's watch page. Reuse it instead of pushing a
        // duplicate route.
        if case .watch(let activeVideoID, _, _) = route, activeVideoID == videoID {
            if isMiniPlayerActive {
                pendingWatchInitialTheater = pendingMiniPlayerTheater
                pendingMiniPlayerTheater = false
                isMiniPlayerActive = false
                miniPlayerOriginTabID = nil
            }
            isFullscreenPlayer = false
            playerPresentation.notifyInlinePortalReady()
        } else {
            push(watchRoute)
        }
    }

    /// Closes the mini player and stops its playback.
    func closeMiniPlayer() {
        guard isMiniPlayerActive, !playerPresentation.isClosing,
              playerPresentation.isMiniSettled else { return }
        playerPresentation.beginCloseMini { [weak self] in
            guard let self else { return }
            let routeAtCompletion = self.route
            self.isMiniPlayerActive = false
            self.miniPlayerOriginTabID = nil
            self.pendingMiniPlayerTheater = false
            self.pendingWatchInitialTheater = nil
            if routeAtCompletion.isWatchRoute {
                // A Watch page opened during the close animation: stop the
                // fade from leaving a hidden surface behind.
                self.playerPresentation.notifyInlinePortalReady()
            } else {
                self.localPlaylistQueue = nil
                if routeAtCompletion.isShortsRoute {
                    self.playerPresentation.notifyShortsPortalReady()
                } else {
                    self.player.stop()
                }
            }
        }
    }

    /// Applies the watch/Shorts player fullscreen state to the shared stage.
    func fullscreenPlayerDidChange(_ fullscreen: Bool) {
        if fullscreen {
            if route.isWatchRoute || route.isShortsRoute,
               playerPresentation.enterFullscreen() {
                return
            }
            // If a transition is in flight, don't strand the window with
            // hidden title bars and no fullscreen chrome.
            if isFullscreenPlayer { isFullscreenPlayer = false }
        } else {
            playerPresentation.exitFullscreen()
        }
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
        // Any watch route whose video isn't part of the active local-playlist
        // queue takes over playback and invalidates that queue.
        clearLocalPlaylistQueueIfNeeded(for: route)
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.push(route, title: title) }
    }

    func replaceTop(_ route: Route, title: String? = nil) {
        clearLocalPlaylistQueueIfNeeded(for: route)
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.replaceTop(route, title: title) }
    }

    func goRoot(_ route: Route) {
        clearLocalPlaylistQueueIfNeeded(for: route)
        playerWillLeave(route)
        updateSidebarForRouteChange(to: route)
        mutateActiveTab { $0.goRoot(route) }
        isFullscreenPlayer = false
    }

    func back() {
        guard let target = activeTab?.backTarget else { return }
        clearLocalPlaylistQueueIfNeeded(for: target)
        playerWillLeave(target)
        updateSidebarForRouteChange(to: target)
        mutateActiveTab { $0.goBack() }
        isFullscreenPlayer = false
    }

    func forward() {
        guard let next = activeTab?.forwardTarget else { return }
        clearLocalPlaylistQueueIfNeeded(for: next)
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
            clearLocalPlaylistQueueIfNeeded(for: route)
            activeTabID = tab.id
            isFullscreenPlayer = false
        }
    }

    func openVideoInNewTab(_ video: VideoItem, playlistID: String? = nil, start: Double? = nil,
                           select: Bool = true) {
        let willSelect = select || tabs.isEmpty
        newTab(
            route: .watch(videoID: video.id, playlistID: playlistID ?? video.playlistID, start: start),
            title: DeArrowService.displayTitle(for: video, settings: settings.data),
            select: select
        )
        if willSelect { localPlaylistQueue = nil }
    }

    /// Middle-clicking a video opens it in a new tab according to the
    /// "Middle-clicked videos" preference: focused or unfocused in background.
    func openVideoFromMiddleClick(_ video: VideoItem, playlistID: String? = nil, start: Double? = nil) {
        let select = settings.data.middleClickTabOpening.selectsNewTab(hasExistingTabs: !tabs.isEmpty)
        openVideoInNewTab(video, playlistID: playlistID, start: start, select: select)
    }

    func activateTab(_ id: UUID) {
        guard id != activeTabID, let target = tabs.first(where: { $0.id == id }) else { return }
        clearLocalPlaylistQueueIfNeeded(for: target.route)
        playerWillLeave(target.route)
        updateSidebarForRouteChange(to: target.route)
        activeTabID = id
        isFullscreenPlayer = false
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabScrollMemory.removeTab(id)
        if miniPlayerOriginTabID == id { miniPlayerOriginTabID = nil }
        if id == activeTabID {
            let oldCount = tabs.count
            let nextOriginalIndex = index < oldCount - 1 ? index + 1 : index - 1
            let next = tabs[nextOriginalIndex]
            guard let nextSelection = TabClosePolicy.selectionAfterClosing(index: index, count: oldCount) else { return }
            playerWillLeave(next.route)
            updateSidebarForRouteChange(to: next.route)
            tabs.remove(at: index)
            activeTabID = tabs[nextSelection].id
            clearLocalPlaylistQueueIfNeeded(for: next.route)
            isFullscreenPlayer = false
        } else {
            tabs.remove(at: index)
        }
        if miniPlayerOriginTabID == id { miniPlayerOriginTabID = nil }
    }

    /// Sheets and panels keep their own close handling (for example
    /// dismissing the sheet) instead of letting ⌘W close a tab behind them.
    func isSheetOrPanelKeyWindow() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        return window.sheetParent != nil || window.attachedSheet != nil || window is NSPanel
    }

    func closeActiveTabOrWindow() {
        if let key = NSApp.keyWindow, key.sheetParent != nil || key.attachedSheet != nil {
            dismissActiveSheet()
            return
        }
        guard !(NSApp.keyWindow is NSPanel) else { return }
        if tabs.count > 1 {
            closeTab(activeTabID)
        } else {
            let window = hostWindow
                ?? NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain })
                ?? NSApp.keyWindow
            window?.performClose(nil)
        }
    }

    private func dismissActiveSheet() {
        if saveSheetVideo != nil {
            saveSheetVideo = nil
            return
        }
        if isSignInPresented {
            dismissSignIn()
            return
        }
        if let key = NSApp.keyWindow {
            if key.isSheet {
                key.sheetParent?.endSheet(key)
            } else if let sheet = key.attachedSheet {
                key.endSheet(sheet)
            }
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
        for tab in tabs where tab.id != id { tabScrollMemory.removeTab(tab.id) }
        tabs = [keep]
        if miniPlayerOriginTabID != id { miniPlayerOriginTabID = nil }
        activeTabID = id
        clearLocalPlaylistQueueIfNeeded(for: keep.route)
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
        localPlaylistQueue = nil
        push(
            .watch(videoID: video.id, playlistID: playlistID ?? video.playlistID, start: start),
            title: DeArrowService.displayTitle(for: video, settings: settings.data)
        )
    }

    /// Starts a local playlist in its stored order (or a shuffled order),
    /// keeping the whole queue available to Next/Previous and Autoplay.
    func playLocalPlaylist(_ playlistID: Int64, shuffled: Bool = false) {
        guard let playlist = library.playlists.first(where: { $0.id == playlistID }),
              !playlist.items.isEmpty else { return }
        var ordered = playlist.items
        if shuffled { ordered.shuffle() }
        guard let first = ordered.first else { return }
        localPlaylistQueue = (playlistID, ordered)
        push(
            .watch(videoID: first.id),
            title: DeArrowService.displayTitle(for: first, settings: settings.data)
        )
    }

    func openLocalPlaylistVideo(_ video: VideoItem, playlistID: Int64) {
        guard let playlist = library.playlists.first(where: { $0.id == playlistID }) else { return }
        localPlaylistQueue = (playlistID, playlist.items)
        push(
            .watch(videoID: video.id),
            title: DeArrowService.displayTitle(for: video, settings: settings.data)
        )
    }

    /// Opens a local playlist row in a new tab while keeping its playlist queue
    /// when the new tab becomes the active player tab.
    func openLocalPlaylistVideoInNewTab(_ video: VideoItem, playlistID: Int64) {
        guard let playlist = library.playlists.first(where: { $0.id == playlistID }) else { return }
        let select = settings.data.middleClickTabOpening.selectsNewTab(hasExistingTabs: !tabs.isEmpty)
        let willSelect = select || tabs.isEmpty
        newTab(
            route: .watch(videoID: video.id),
            title: DeArrowService.displayTitle(for: video, settings: settings.data),
            select: select
        )
        if willSelect {
            localPlaylistQueue = (playlistID, playlist.items)
        }
    }

    func openChannel(_ channelID: String) {
        guard !channelID.isEmpty else { return }
        push(.channel(channelID: channelID))
    }

    func openPlaylist(_ playlistID: String) {
        guard !playlistID.isEmpty else { return }
        push(.remotePlaylist(playlistID: playlistID))
    }

    private func clearLocalPlaylistQueueIfNeeded(for route: Route) {
        guard route.isWatchRoute, let queue = localPlaylistQueue,
              let videoID = route.watchVideoID else { return }
        if !queue.videos.contains(where: { $0.id == videoID }) {
            localPlaylistQueue = nil
        }
    }

    @ObservationIgnored private var resolveSearchTask: Task<Void, Never>?

    /// Handles Enter in the top bar. A YouTube URL or video id opens directly,
    /// anything else becomes a search. Returns true if a navigation happened.
    @discardableResult
    func handleSearchSubmit(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if let resolved = InnerTubeParser.parseYouTubeURL(text) {
            resolveSearchTask?.cancel()
            openResolved(resolved)
            return true
        }
        if Self.validatedYouTubeLink(text) != nil {
            let sourceTabID = activeTabID
            resolveSearchTask?.cancel()
            resolveSearchTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let resolved = try await self.client.resolveURL(text)
                    guard !Task.isCancelled else { return }
                    self.openResolved(resolved, fromTabID: sourceTabID)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.showToast(error.localizedDescription, style: .error)
                }
            }
            return true
        }
        resolveSearchTask?.cancel()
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
        openResolved(resolved, fromTabID: nil)
    }

    private func openResolved(_ resolved: InnerTubeParser.ResolvedURL, fromTabID: UUID?) {
        let targetRoute = route(for: resolved)
        if let fromTabID, fromTabID != activeTabID,
           let index = tabs.firstIndex(where: { $0.id == fromTabID }) {
            // The search was submitted in a tab the user has since switched
            // away from; keep the result in that tab instead of hijacking the
            // currently visible one.
            tabs[index].push(targetRoute)
            return
        }
        if targetRoute.isWatchRoute { localPlaylistQueue = nil }
        push(targetRoute)
    }

    private func openResolvedInNewTab(_ resolved: InnerTubeParser.ResolvedURL) {
        newTab(route: route(for: resolved))
        MainWindowRouter.shared.openMainWindow()
    }

    func handleIncomingURL(_ url: URL) {
        // Coalesce duplicate delivery of the same URL event.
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
        guard !host.isEmpty else { return }
        let knownHosts: Set<String> = ["watch", "shorts", "live", "embed", "playlist", "channel", "c", "user"]
        guard knownHosts.contains(host) || host.hasPrefix("@") else { return }
        var converted = URLComponents()
        converted.scheme = "https"
        converted.host = "www.youtube.com"
        let path = url.path == "/" ? "" : url.path
        converted.path = "/\(host)\(path)"
        converted.percentEncodedQuery = url.query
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

    /// Opens a YouTube link forwarded by the Safari extension in a new tab of
    /// the existing SwifTube window. Common URL shapes resolve locally;
    /// anything else asks YouTube's resolver.
    func openYouTubeLink(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validatedYouTubeLink(text) != nil else { return }
        if let resolved = InnerTubeParser.parseYouTubeURL(text) {
            openResolvedInNewTab(resolved)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await self.client.resolveURL(text)
                self.openResolvedInNewTab(resolved)
            } catch {
                self.showToast("That YouTube link could not be opened in SwifTube", style: .error)
            }
        }
    }

    func openInYouTube(_ video: VideoItem) {
        if let url = video.watchURL { NSWorkspace.shared.open(url) }
    }

    func copyLink(_ video: VideoItem, at time: Double? = nil) {
        var components = URLComponents(string: "https://www.youtube.com/watch")
        var items = [URLQueryItem(name: "v", value: video.id)]
        if let time, time.isFinite, time >= 1, time < Double(Int.max) {
            items.append(URLQueryItem(name: "t", value: "\(Int(time))s"))
        }
        components?.queryItems = items
        let string = components?.url?.absoluteString ?? "https://www.youtube.com/watch?v=\(video.id)"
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
        if let queue = localPlaylistQueue,
           let currentID = player.videoID ?? player.watchInfo?.id,
           let index = queue.videos.firstIndex(where: { $0.id == currentID }) {
            let target = index + offset
            if queue.videos.indices.contains(target) {
                return (queue.videos[target], nil)
            }
            return nil
        }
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

    private func openAdjacentVideo(videoID: String, playlistID: String?) {
        if isMiniPlayerActive,
           let originID = miniPlayerOriginTabID,
           let originIndex = tabs.firstIndex(where: { $0.id == originID }) {
            let nextRoute: Route = .watch(videoID: videoID, playlistID: playlistID)
            if tabs[originIndex].route.isWatchRoute {
                tabs[originIndex].replaceTop(nextRoute)
            } else {
                tabs[originIndex].push(nextRoute)
            }
            player.load(videoID: videoID, playlistID: playlistID, mode: .watch)
        } else {
            push(.watch(videoID: videoID, playlistID: playlistID))
        }
    }

    func playNext() {
        guard let (next, playlistID) = adjacentVideo(offset: 1) else {
            showToast("Nothing queued up next")
            return
        }
        openAdjacentVideo(videoID: next.id, playlistID: playlistID)
    }

    func playPrevious() {
        guard let (previous, playlistID) = adjacentVideo(offset: -1) else { return }
        openAdjacentVideo(videoID: previous.id, playlistID: playlistID)
    }

    private func advanceAfterEnd() {
        guard settings.data.autoplayNext, !player.isLooping, player.mode == .watch,
              route.isWatchRoute || isMiniPlayerActive else { return }
        guard let (next, playlistID) = adjacentVideo(offset: 1) else { return }
        showToast("Up next: \(next.title)")
        openAdjacentVideo(videoID: next.id, playlistID: playlistID)
    }
}

extension Route {
    var isWatchRoute: Bool {
        if case .watch = self { return true }
        return false
    }
    var isShortsRoute: Bool { self == .shorts }
    var watchVideoID: String? {
        if case .watch(let videoID, _, _) = self { return videoID }
        return nil
    }
}
