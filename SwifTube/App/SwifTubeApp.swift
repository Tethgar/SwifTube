import AppKit
import QuartzCore
import SwiftUI

/// Sendable box for Notifications already serialized onto the main queue.
fileprivate struct MainQueueNotificationBox: @unchecked Sendable {
    let note: Notification
}

private let forwardOpenURLNotification = Notification.Name("com.tethgar.swiftube.forward-open-url")
private let forwardOpenURLKey = "url"

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var appState = AppState()
    private var instanceLock: SingleInstanceLock?
    private var searchMenuController: SearchMenuController?
    private static var pendingLaunchLock: SingleInstanceLock?
    private static var hasPendingLaunch = false
    nonisolated(unsafe) private var menuObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    nonisolated(unsafe) private var forwardedURLsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var reinstallWorkItem: DispatchWorkItem?

    static func configureLaunch(lock: SingleInstanceLock?) {
        pendingLaunchLock = lock
        hasPendingLaunch = true
    }

    override init() {
        super.init()
        guard Self.hasPendingLaunch else { return }
        instanceLock = Self.pendingLaunchLock
        Self.pendingLaunchLock = nil
        Self.hasPendingLaunch = false
        observeForwardedURLs()
    }

    private func observeForwardedURLs() {
        guard forwardedURLsObserver == nil else { return }
        forwardedURLsObserver = DistributedNotificationCenter.default().addObserver(
            forName: forwardOpenURLNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let box = MainQueueNotificationBox(note: note)
            MainActor.assumeIsolated {
                guard let self,
                      let rawURL = box.note.userInfo?[forwardOpenURLKey] as? String,
                      let url = URL(string: rawURL) else { return }
                MainWindowRouter.shared.openMainWindow()
                self.appState.syncHistoryOnOpen()
                self.appState.handleIncomingURL(url)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainWindowRouter.shared.openMainWindow()
        appState.syncHistoryOnOpen()
        for url in urls {
            appState.handleIncomingURL(url)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainWindowRouter.shared.openMainWindow() }
        appState.syncHistoryOnOpen()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        searchMenuController = SearchMenuController(app: appState)
        observeMainMenuChanges()
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.appState.syncHistoryOnOpen()
                }
            }
        }
        appState.syncHistoryOnOpen()
        appState.updater.start(automaticallyChecks: appState.settings.data.autoCheckForUpdates)
        DispatchQueue.main.async { [weak self] in
            self?.installMenuBarItems(attemptsRemaining: 20)
        }
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        if let forwardedURLsObserver {
            DistributedNotificationCenter.default().removeObserver(forwardedURLsObserver)
        }
        menuObservers.forEach(NotificationCenter.default.removeObserver)
        reinstallWorkItem?.cancel()
    }

    private func observeMainMenuChanges() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSMenu.didAddItemNotification,
            NSMenu.didRemoveItemNotification,
            NSMenu.didChangeItemNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let box = MainQueueNotificationBox(note: note)
                let isMainMenu = MainActor.assumeIsolated {
                    (box.note.object as? NSMenu) === NSApp.mainMenu
                }
                guard isMainMenu else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.scheduleMenuBarRefresh()
                    }
                }
            }
            menuObservers.append(token)
        }
    }

    private func scheduleMenuBarRefresh() {
        reinstallWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reinstallWorkItem = nil
            self?.installMenuBarItems(attemptsRemaining: 20)
        }
        reinstallWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func installMenuBarItems(attemptsRemaining: Int) {
        guard let controller = searchMenuController else { return }
        guard let mainMenu = NSApp.mainMenu else {
            retryMenuBarInstall(attemptsRemaining: attemptsRemaining)
            return
        }
        // The Help menu is intentionally hidden from the menu bar.
        if let helpIndex = mainMenu.items.firstIndex(where: { $0.title == "Help" }) {
            mainMenu.removeItem(at: helpIndex)
        }
        if mainMenu.items.contains(where: { $0 === controller.menuItem }) { return }
        let titles = mainMenu.items.map(\.title)
        let hasAppMenus = titles.contains { ["Edit", "View", "Navigate", "Window"].contains($0) }
        guard hasAppMenus || attemptsRemaining <= 0 else {
            retryMenuBarInstall(attemptsRemaining: attemptsRemaining)
            return
        }
        let insertIndex: Int
        if let windowIndex = titles.firstIndex(of: "Window") {
            insertIndex = windowIndex + 1
        } else {
            insertIndex = titles.count
        }
        mainMenu.insertItem(controller.menuItem, at: insertIndex)
    }

    private func retryMenuBarInstall(attemptsRemaining: Int) {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.installMenuBarItems(attemptsRemaining: attemptsRemaining - 1)
        }
    }
}

/// Bridges SwiftUI's `openWindow` action so the AppKit menu-bar search can bring
/// the main window forward, even if it was closed.
@MainActor
final class MainWindowRouter {
    static let shared = MainWindowRouter()
    var open: (() -> Void)?

    func openMainWindow() {
        if let open {
            open()
        } else {
            bringMainWindowForward()
        }
    }

    func bringMainWindowForward() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

struct MenuBarWindowRegistrar: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                MainWindowRouter.shared.open = {
                    openWindow(id: "main")
                    DispatchQueue.main.async {
                        MainWindowRouter.shared.bringMainWindowForward()
                    }
                }
            }
    }
}

enum AppWindowMetrics {
    static let minWidth: CGFloat = 540
    static let minHeight: CGFloat = 360
    static let viewportCornerRadius: CGFloat = 17

    /// Windowed light mode clips the viewport to match the native window mask;
    /// windowed theater leaves corner rounding to the window itself. Native
    /// full screen has no window mask at the top edge below the menu bar, so
    /// theater mode needs rounded-black viewport corners there.
    static func resolvedViewportCornerRadius(isDark: Bool, isTheater: Bool, isWindowFullScreen: Bool) -> CGFloat {
        if isWindowFullScreen && isTheater { return viewportCornerRadius }
        return (isDark || isTheater) ? 0 : viewportCornerRadius
    }

    /// Windowed mode keeps the traffic lights visible on the left side on
    /// every tab while the sidebar is on screen. When the sidebar collapses
    /// for video playback they hide, then reveal again while the pointer is
    /// in the top title-bar band. In native full screen they stay visible on
    /// Home with the sidebar and reveal on top-band hover elsewhere.
    static func showsTitleBarControls(
        isWindowFullScreen: Bool,
        isTopAreaHovering: Bool,
        isHomePage: Bool,
        isSidebarVisible: Bool = true
    ) -> Bool {
        if isTopAreaHovering { return true }
        if isWindowFullScreen { return isHomePage && isSidebarVisible }
        return isSidebarVisible
    }

    /// In dark mode the gray traffic-light capsule is shown only while the
    /// top tab-bar dropdown is hovered; on sidebar pages it stays clear.
    /// Light mode keeps its white capsule in every state.
    static func showsTrafficLightBackdrop(isDark: Bool, isTopAreaHovering: Bool) -> Bool {
        !isDark || isTopAreaHovering
    }

    /// The root viewport uses the theme/page background while the player is
    /// morphing between normal and theater mode so the transparent inline
    /// shell never reveals a black backdrop during the transition. Once
    /// full-screen theater settles, the root viewport must use black instead:
    /// a light background inside the rounded root clip bleeds through its
    /// antialiased corners as white lines around the black video.
    static func usesBlackViewportBackground(isDark: Bool,
                                            isTheater: Bool,
                                            isWindowFullScreen: Bool,
                                            isTheaterSettled: Bool) -> Bool {
        isDark || (isWindowFullScreen && isTheater && isTheaterSettled)
    }

    /// Full-stage backing color rule used by RootView: black for dark mode,
    /// settled theater (windowed or full screen), and the fullscreen player.
    static func usesBlackStageBacking(isDark: Bool,
                                      isTheater: Bool,
                                      isWindowFullScreen: Bool,
                                      isTheaterSettled: Bool,
                                      isFullscreenPlayer: Bool) -> Bool {
        isFullscreenPlayer
            || (isTheater && isTheaterSettled)
            || usesBlackViewportBackground(
                isDark: isDark,
                isTheater: isTheater,
                isWindowFullScreen: isWindowFullScreen,
                isTheaterSettled: isTheaterSettled
            )
    }

    /// Effective root corner radius after suppressing the rounded clip on
    /// black full-stage presentations to avoid SwiftUI's antialias fringe.
    static func effectiveViewportCornerRadius(isDark: Bool,
                                              isTheater: Bool,
                                              isWindowFullScreen: Bool,
                                              isTheaterSettled: Bool,
                                              isFullscreenPlayer: Bool) -> CGFloat {
        guard !usesBlackStageBacking(
            isDark: isDark,
            isTheater: isTheater,
            isWindowFullScreen: isWindowFullScreen,
            isTheaterSettled: isTheaterSettled,
            isFullscreenPlayer: isFullscreenPlayer
        ) else { return 0 }
        return resolvedViewportCornerRadius(
            isDark: isDark,
            isTheater: isTheater,
            isWindowFullScreen: isWindowFullScreen
        )
    }

    // MARK: Traffic-light alignment

    /// Width of the native titlebar controls container. The yellow
    /// (miniaturize) button sits centered in a standard 32pt container at
    /// x = 39 before the container is inset to match the traffic-light pill.
    static let nativeTitlebarControlHeight: CGFloat = 32
    static let nativeMiniaturizeButtonCenterX: CGFloat = 39
    /// Yellow button x in the custom in-content full-screen traffic lights.
    static let fullScreenMiniaturizeButtonCenterX: CGFloat = 44

    /// Horizontal (and vertical) inset that moves the native titlebar
    /// container from the default window edge so the traffic-light pill has
    /// equal top and side padding.
    static func titlebarControlInset(topBarHeight: CGFloat,
                                     containerHeight: CGFloat = nativeTitlebarControlHeight) -> CGFloat {
        max(0, topBarHeight / 2 - containerHeight / 2)
    }

    /// X center of the native/custom yellow traffic light in window
    /// coordinates. The icons-only sidebar centers its icon column on this
    /// axis so it sits vertically beneath the yellow traffic light.
    static func trafficLightCenterX(isWindowFullScreen: Bool) -> CGFloat {
        if isWindowFullScreen { return fullScreenMiniaturizeButtonCenterX }
        return nativeMiniaturizeButtonCenterX
            + titlebarControlInset(topBarHeight: TopBarView.minimalChromeAnchorHeight)
    }
}

/// Minimal AppKit host used when a secondary launch is handing open-URL events
/// to the already-running instance. It never initializes the SwiftUI app,
/// AppState, database, or Keychain.
@MainActor
private final class DeferredInstanceDelegate: NSObject, NSApplicationDelegate {
    private var exitWorkItem: DispatchWorkItem?

    private func scheduleExit(after delay: TimeInterval) {
        exitWorkItem?.cancel()
        let work = DispatchWorkItem {
            exit(EXIT_SUCCESS)
        }
        exitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let center = DistributedNotificationCenter.default()
        for url in urls {
            center.postNotificationName(
                forwardOpenURLNotification,
                object: nil,
                userInfo: [forwardOpenURLKey: url.absoluteString],
                deliverImmediately: true
            )
        }
        scheduleExit(after: 0.1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Give Launch Services a short window to deliver open-URL events to
        // this secondary process, then exit.
        scheduleExit(after: 0.35)
    }
}

@MainActor
private enum DeferredInstanceForwarder {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = DeferredInstanceDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
        exit(EXIT_SUCCESS)
    }
}

@main
struct SwifTubeLauncher {
    @MainActor
    static func main() {
        guard SingleInstanceGuard.shouldEnforce else {
            SwifTubeApp.main()
            return
        }
        switch SingleInstanceGuard.claimInstance() {
        case .acquired(let lock):
            AppDelegate.configureLaunch(lock: lock)
            SwifTubeApp.main()
        case .deferToExisting:
            DeferredInstanceForwarder.run()
        case .unavailable:
            AppDelegate.configureLaunch(lock: nil)
            SwifTubeApp.main()
        }
    }
}

struct SwifTubeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("SwifTube", id: "main") {
            RootView()
                .environment(appDelegate.appState)
                .background(MenuBarWindowRegistrar())
                .frame(minWidth: AppWindowMetrics.minWidth, minHeight: AppWindowMetrics.minHeight)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(app: appDelegate.appState, tracker: .shared) }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var isWindowFullScreen = false
    @State private var isTopAreaHovering = false
    @State private var isMinimalSearchActive = false
    @State private var minimalSearchFocusRequest = 0
    @State private var didAttemptDynamicTheaterRecovery = false

    private var theme: Theme {
        Theme(colorScheme: colorScheme, accent: Color(hex: app.settings.data.accentHex), accentHex: app.settings.data.accentHex)
    }

    var body: some View {
        @Bindable var bindableApp = app
        let theme = theme
        let topBarHeight = TopBarView.minimalChromeAnchorHeight
        let restBand = TopBarView.compactHeight
        let searchKeepsTabStripVisible = isMinimalSearchActive
            && !app.isFullscreenPlayer && !app.tabs.isEmpty
        let revealedBand = TabStripVisibility.hoverRevealedBand(
            restBand: restBand,
            topBarHeight: 0
        ) + (searchKeepsTabStripVisible ? TopBarSearchControl.compactDropdownRevealHeight : 0)
        let isHomePage = app.route == .home
        let isDarkChrome = (app.settings.resolvedColorScheme ?? colorScheme) == .dark
        let showsTrafficLightBackdrop = AppWindowMetrics.showsTrafficLightBackdrop(
            isDark: isDarkChrome,
            isTopAreaHovering: isTopAreaHovering
        )
        let showsTitleBarControls = !app.isFullscreenPlayer && AppWindowMetrics.showsTitleBarControls(
            isWindowFullScreen: isWindowFullScreen,
            isTopAreaHovering: isTopAreaHovering,
            isHomePage: isHomePage,
            isSidebarVisible: app.sidebarVisible
        )
        let showsTabStrip = TabStripVisibility.isVisible(
            tabCount: app.tabs.count,
            isFullScreen: app.isFullscreenPlayer,
            isPointerInTopBand: isTopAreaHovering,
            isHomePage: isHomePage
        ) || searchKeepsTabStripVisible
        let tabStripLeadingInset = TabStripVisibility.leadingInset(
            sidebarWidth: SidebarLayout.width(for: app.settings.data)
        )
        // In light mode the white viewport rounds its corners over black in
        // full screen so it blends into a black menu bar; when windowed, the
        // corner backing matches the white window so no black wedges show.
        // Windowed theater lets the native window mask round the full-bleed
        // video directly, avoiding a light antialias hairline at the top
        // corners. In full-screen theater the root viewport keeps its rounded
        // clip with the black corner backing outside it. During the normal →
        // theater morph the viewport stays on the theme background so the
        // transparent inline shell never exposes a black backdrop; once the
        // inline player settles, the viewport switches to black so light mode
        // has no white antialias rim around the video corners.
        let isFullScreenTheater = isWindowFullScreen && app.isWatchTheater
        let isTheaterSettled = app.playerPresentation.phase == .inline
        // The fullscreen-player stage paints a black backdrop across the whole
        // window; keep both the viewport backing and outside corner backing
        // black so light mode can't leak a white rim around the rounded root
        // clip corners.
        let usesBlackViewport = AppWindowMetrics.usesBlackStageBacking(
            isDark: theme.isDark,
            isTheater: app.isWatchTheater,
            isWindowFullScreen: isWindowFullScreen,
            isTheaterSettled: isTheaterSettled,
            isFullscreenPlayer: app.isFullscreenPlayer
        )
        let viewportBackground: Color = usesBlackViewport ? .black : theme.background
        // SwiftUI's rounded clip leaves a light antialiased hairline where
        // the clip edge meets black full-screen stage content. Full-screen
        // theater/player stages already have rounded black player surfaces
        // and black backing, so keep the root square there and avoid the
        // curved clip edge entirely.
        let cornerRadius = AppWindowMetrics.effectiveViewportCornerRadius(
            isDark: theme.isDark,
            isTheater: app.isWatchTheater,
            isWindowFullScreen: isWindowFullScreen,
            isTheaterSettled: isTheaterSettled,
            isFullscreenPlayer: app.isFullscreenPlayer
        )
        let cornerBacking: Color = usesBlackViewport ? .black : .white
        let sidebarAnimation: Animation? = app.playerPresentation.isRestoringFromMini
            ? nil
            : .easeInOut(duration: 0.2)
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                if app.sidebarVisible {
                    SidebarView(isWindowFullScreen: isWindowFullScreen)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        .zIndex(2)
                }
                routeContent(isFullScreenTheater: isFullScreenTheater, isWindowFullScreen: isWindowFullScreen)
                    .environment(\.tabScrollTabID, app.activeTabID)
                    .id(app.activeTabID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(viewportBackground)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let toast = app.toast {
                ToastView(toast: toast, theme: theme)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(40)
            }
        }
        // The strip lives outside the sidebar/content HStack so the sidebar's
        // auto-collapse animation on video tabs cannot slide the tabs around.
        .overlay(alignment: .topLeading) {
            if showsTabStrip {
                TabStripView(searchFocusRequest: minimalSearchFocusRequest, onSearchActivityChange: { active in
                    if isMinimalSearchActive != active { isMinimalSearchActive = active }
                    if !active, minimalSearchFocusRequest != 0 { minimalSearchFocusRequest = 0 }
                })
                    .padding(.leading, tabStripLeadingInset)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        // In native full screen the system title-bar helper is kept out of the
        // way and traffic lights are drawn in the content layer instead, so
        // they never intercept the tab strip and follow the same Home/hover
        // visibility as the tabs.
        .overlay(alignment: .topLeading) {
            if isWindowFullScreen, !app.isFullscreenPlayer, showsTitleBarControls {
                FullScreenTrafficLights(showsBackdrop: showsTrafficLightBackdrop)
                    .environment(app)
                    .transition(.opacity)
                    .zIndex(25)
            }
        }
        .background(viewportBackground)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: cornerRadius,
                bottomLeadingRadius: cornerRadius,
                bottomTrailingRadius: cornerRadius,
                topTrailingRadius: cornerRadius,
                style: .continuous
            )
        )
        .background(cornerBacking, ignoresSafeAreaEdges: [])
        // This has to sit outside the clip/background stack: SwiftUI only
        // expands into the titlebar safe area when `.ignoresSafeArea` is the
        // outermost layout modifier, otherwise the top bar gets clipped.
        .ignoresSafeArea(edges: .top)
        .environment(\.theme, theme)
        .tint(theme.accent)
        .preferredColorScheme(app.settings.resolvedColorScheme)
        .background(
            TopAreaHoverMonitor(
                restBand: restBand,
                revealedBand: revealedBand,
                isEnabled: !app.isFullscreenPlayer && !app.tabs.isEmpty,
                hovering: $isTopAreaHovering
            )
        )
        .background(KeyMonitorView { handleRootKey($0) })
        .background(
            SwipeNavigationMonitor(isEnabled: !app.isFullscreenPlayer) { direction in
                switch direction {
                case .back: app.back()
                case .forward: app.forward()
                }
            }
        )
        .background(WindowConfigurator(windowTitle: Branding.displayName(for: app.settings.data),
                                       isDark: isDarkChrome,
                                       topBarHeight: topBarHeight,
                                       showsTitleBarControls: showsTitleBarControls,
                                       showsTrafficLightBackdrop: showsTrafficLightBackdrop,
                                       blackWindowBacking: usesBlackViewport))
        .background(WindowAccessor { window in
            app.attachWindow(window)
            if let window {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        WindowContentViewContainer.installIfNeeded(on: window)
                    }
                }
                let fullScreen = window.styleMask.contains(.fullScreen)
                if fullScreen != isWindowFullScreen {
                    DispatchQueue.main.async {
                        isWindowFullScreen = fullScreen
                    }
                }
            }
        })
        .animation(sidebarAnimation, value: app.sidebarVisible)
        .onAppear {
            Branding.apply(app.settings.data)
            app.syncHistoryOnOpen()
            isWindowFullScreen = app.hostWindow?.styleMask.contains(.fullScreen) ?? false
            if let window = app.hostWindow {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !didAttemptDynamicTheaterRecovery else { return }
                        didAttemptDynamicTheaterRecovery = true
                        DynamicTheaterWindowRecovery.restorePendingExpandedFrameIfNeeded(on: window)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === app.hostWindow else { return }
            isWindowFullScreen = true
            isTopAreaHovering = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow, window === app.hostWindow else { return }
            isWindowFullScreen = false
            isTopAreaHovering = false
        }
        .onChange(of: app.isFullscreenPlayer) { _, fullscreen in
            isMinimalSearchActive = false
            minimalSearchFocusRequest = 0
            app.fullscreenPlayerDidChange(fullscreen)
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { note in
            guard let window = note.object as? NSWindow,
                  window === app.hostWindow else { return }
            // Keyboard focus search must work even while the minimal tab strip
            // is hidden; mount it first and forward a one-shot open request.
            isMinimalSearchActive = true
            minimalSearchFocusRequest &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isTopAreaHovering = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === app.hostWindow else { return }
            let fullScreen = window.styleMask.contains(.fullScreen)
            if fullScreen != isWindowFullScreen { isWindowFullScreen = fullScreen }
            app.player.activate()
            app.consumePendingSearchFocus(for: window)
            if !didAttemptDynamicTheaterRecovery {
                didAttemptDynamicTheaterRecovery = true
                DynamicTheaterWindowRecovery.restorePendingExpandedFrameIfNeeded(on: window)
            }
        }
        .onChange(of: app.settings.data.brandingMode) { _, _ in Branding.apply(app.settings.data) }
        .onChange(of: app.settings.data.appIcon) { _, _ in Branding.apply(app.settings.data) }
        .onChange(of: app.settings.data.preferHDR) { _, _ in app.player.refreshHDRPlaybackMode() }
        .sheet(item: $bindableApp.saveSheetVideo) { video in
            SaveToPlaylistSheet(video: video)
                .environment(app)
                .environment(\.theme, theme)
                .tint(theme.accent)
                .preferredColorScheme(app.settings.resolvedColorScheme)
        }
        .sheet(isPresented: Binding(
            get: { app.isSignInPresented },
            set: { presented in if !presented { app.dismissSignIn() } }
        )) {
            SignInSheet()
                .environment(app)
                .environment(\.theme, theme)
                .tint(theme.accent)
                .preferredColorScheme(app.settings.resolvedColorScheme)
        }
        .onChange(of: app.account.isSignInPresented) { _, presented in
            if !presented, app.isSignInPresented { app.isSignInPresented = false }
        }
        .overlay {
            PlayerStageOverlay()
                .environment(app)
                .environment(\.theme, theme)
                .zIndex(55)
        }
    }

    /// Window-level key routing: ⌘W tab handling plus playback shortcuts while
    /// the video is docked in the mini player outside Watch/Shorts (where no
    /// page-local key monitor is mounted).
    private func handleRootKey(_ event: NSEvent) -> Bool {
        if WindowFullScreenShortcut.isFnF(keyCode: event.keyCode, modifiers: event.modifierFlags) {
            if event.isARepeat { return true }
            guard !app.isSheetOrPanelKeyWindow() else { return false }
            app.hostWindow?.toggleFullScreen(nil)
            return true
        }
        if handleTabShortcut(event) { return true }
        guard app.isMiniPlayerActive,
              !app.route.isWatchRoute,
              !app.route.isShortsRoute,
              !app.isFullscreenPlayer,
              !app.isSheetOrPanelKeyWindow() else { return false }
        return handleWatchKey(event, app: app, isOverlay: false)
    }

    /// Close the active tab with ⌘W while multiple tabs exist. With one tab
    /// the event passes through to the standard window close command, and
    /// sheets/browser panels keep their own handling.
    private func handleTabShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else { return false }
        guard app.tabs.count > 1, !app.isSheetOrPanelKeyWindow() else { return false }
        app.closeTab(app.activeTabID)
        return true
    }

    @ViewBuilder
    private func routeContent(isFullScreenTheater: Bool, isWindowFullScreen: Bool) -> some View {
        switch app.route {
        case .home:
            HomeView()
        case .explore(let category):
            ExploreFeedView(category: category)
        case .shorts:
            ShortsView()
        case .subscriptions:
            SubscriptionsView()
        case .history:
            HistoryView()
        case .playlists:
            PlaylistsView()
        case .localPlaylist(let id):
            if app.account.isSignedIn, id == app.library.watchLaterID {
                RemotePlaylistView(playlistID: AccountPlaylistShortcut.watchLaterID)
            } else {
                LocalPlaylistDetailView(playlistID: id)
            }
        case .downloads:
            DownloadsView()
        case .settings(let section):
            SettingsView(initialSection: section)
        case .watch(let videoID, let playlistID, let start):
            WatchView(
                videoID: videoID,
                playlistID: playlistID,
                startAt: start,
                isFullScreenTheater: isFullScreenTheater,
                isWindowFullScreen: isWindowFullScreen,
                initialTheater: app.pendingWatchInitialTheater ?? app.rememberedTheaterEnabled
            )
        case .channel(let channelID):
            ChannelView(channelID: channelID)
        case .remotePlaylist(let playlistID):
            RemotePlaylistView(playlistID: playlistID)
        case .search(let query):
            SearchResultsView(query: query)
        }
    }
}

struct ToastView: View {
    let toast: ToastMessage
    let theme: Theme

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .glassSurface(
            in: Capsule(style: .continuous),
            interactive: false,
            fallbackFill: theme.card,
            fallbackStroke: theme.border,
            fallbackShadow: theme.shadow,
            fallbackShadowRadius: 18,
            fallbackShadowY: 6
        )
        .allowsHitTesting(false)
    }

    private var symbol: String {
        switch toast.style {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch toast.style {
        case .info: return theme.accent
        case .success: return theme.success
        case .error: return theme.danger
        }
    }
}

/// Applies native window chrome settings that SwiftUI does not expose directly.
/// The native traffic lights stay visible in a transparent titlebar with a
/// compact backdrop pill drawn behind them.
struct WindowConfigurator: NSViewRepresentable {
    var windowTitle = "SwifTube"
    var isDark = true
    var topBarHeight: CGFloat = TopBarView.minimalChromeAnchorHeight
    var showsTitleBarControls = true
    var showsTrafficLightBackdrop = true
    var blackWindowBacking = false

    func makeNSView(context: Context) -> NSView {
        let view = WindowConfiguratorView(
            title: windowTitle,
            isDark: isDark,
            topBarHeight: topBarHeight,
            showsTitleBarControls: showsTitleBarControls,
            showsTrafficLightBackdrop: showsTrafficLightBackdrop,
            blackWindowBacking: blackWindowBacking
        )
        DispatchQueue.main.async { view.configureWindow(animated: false) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? WindowConfiguratorView else { return }
        view.update(
            title: windowTitle,
            isDark: isDark,
            topBarHeight: topBarHeight,
            showsTitleBarControls: showsTitleBarControls,
            showsTrafficLightBackdrop: showsTrafficLightBackdrop,
            blackWindowBacking: blackWindowBacking
        )
    }

    final class WindowConfiguratorView: NSView {
        private var title: String
        private var isDark: Bool
        private var topBarHeight: CGFloat
        private var showsTitleBarControls: Bool
        private var showsTrafficLightBackdrop: Bool
        private var blackWindowBacking: Bool
        private var appliedChromeVisibility: Bool?
        private weak var minSizeConfiguredWindow: NSWindow?
        private var hideWorkItem: DispatchWorkItem?
        private var chromeAnimationGeneration = 0
        private weak var capsuleView: TitlebarCapsuleView?
        nonisolated(unsafe) private var layoutObservers: [NSObjectProtocol] = []

        init(title: String, isDark: Bool, topBarHeight: CGFloat, showsTitleBarControls: Bool,
             showsTrafficLightBackdrop: Bool, blackWindowBacking: Bool) {
            self.title = title
            self.isDark = isDark
            self.topBarHeight = topBarHeight
            self.showsTitleBarControls = showsTitleBarControls
            self.showsTrafficLightBackdrop = showsTrafficLightBackdrop
            self.blackWindowBacking = blackWindowBacking
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeWindowLayout()
            configureWindow(animated: false)
        }

        deinit {
            layoutObservers.forEach(NotificationCenter.default.removeObserver)
        }

        func update(title: String, isDark: Bool, topBarHeight: CGFloat, showsTitleBarControls: Bool,
                    showsTrafficLightBackdrop: Bool, blackWindowBacking: Bool) {
            let changed = self.title != title
                || self.isDark != isDark
                || abs(self.topBarHeight - topBarHeight) > 0.5
                || self.showsTitleBarControls != showsTitleBarControls
                || self.showsTrafficLightBackdrop != showsTrafficLightBackdrop
                || self.blackWindowBacking != blackWindowBacking
            guard changed else { return }
            self.title = title
            self.isDark = isDark
            self.topBarHeight = topBarHeight
            self.showsTitleBarControls = showsTitleBarControls
            self.showsTrafficLightBackdrop = showsTrafficLightBackdrop
            self.blackWindowBacking = blackWindowBacking
            configureWindow(animated: true)
        }

        func configureWindow(animated: Bool) {
            guard let window else { return }
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            // Dynamic Theater temporarily lowers minSize while its window is
            // collapsed. Only seed the baseline once per window so a SwiftUI
            // re-render cannot overwrite that temporary constraint mid-flight.
            if minSizeConfiguredWindow !== window {
                window.minSize = NSSize(width: AppWindowMetrics.minWidth, height: AppWindowMetrics.minHeight)
                minSizeConfiguredWindow = window
            }
            // Keep native window chrome and the transparent title bar in step
            // with the app's color mode instead of the system appearance.
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            // The window backing shows through the antialiased edge of the
            // rounded root viewport clip. Use black for dark/full-screen stages
            // so a light theme can't leak a white hairline at the corners.
            window.backgroundColor = (isDark || blackWindowBacking) ? .black : .white
            window.tabbingMode = .disallowed

            let nativeChromeVisible = showsTitleBarControls && !window.styleMask.contains(.fullScreen)
            applyTitlebarHelperVisibility(nativeChromeVisible)

            guard let titlebarView = titlebarView(in: window) else { return }
            installCapsule(in: titlebarView, window: window, showsBackdrop: showsTrafficLightBackdrop)
            positionTitlebarControls()

            if appliedChromeVisibility != nativeChromeVisible {
                let hadState = appliedChromeVisibility != nil
                appliedChromeVisibility = nativeChromeVisible
                setChromeVisible(nativeChromeVisible, animated: animated && hadState)
            } else {
                reassertChromeVisibility()
            }
        }

        /// In native full screen AppKit hosts the native traffic lights in a
        /// separate toolbar window. Keep that title-bar helper fully invisible
        /// and click-through there: the content layer draws its own traffic
        /// lights so they cannot cover or intercept the tab strip.
        private func applyTitlebarHelperVisibility(_ visible: Bool) {
            guard let window,
                  let buttonWindow = window.standardWindowButton(.closeButton)?.window,
                  buttonWindow !== window else { return }
            let alpha: CGFloat = visible ? 1 : 0
            if abs(buttonWindow.alphaValue - alpha) > 0.001 {
                buttonWindow.alphaValue = alpha
            }
            if buttonWindow.ignoresMouseEvents != !visible {
                buttonWindow.ignoresMouseEvents = !visible
            }
        }

        private func reassertChromeVisibility() {
            guard let window,
                  let titlebarView = titlebarView(in: window),
                  let container = titlebarView.superview else { return }
            let nativeChromeVisible = showsTitleBarControls && !window.styleMask.contains(.fullScreen)
            // AppKit moves the controls into a helper window while full screen.
            // Exiting full screen must restore that helper *and* reset the
            // titlebar container's layer state even when SwiftUI sees unchanged
            // window-configuration props and does not call updateNSView.
            applyTitlebarHelperVisibility(nativeChromeVisible)
            appliedChromeVisibility = nativeChromeVisible
            if nativeChromeVisible {
                setChromeVisible(true, animated: false)
            } else if hideWorkItem == nil, !container.isHidden {
                setChromeVisible(false, animated: false)
            }
        }

        private var chromeReassertScheduled = false

        private func scheduleChromeReassert() {
            guard !chromeReassertScheduled else { return }
            chromeReassertScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.chromeReassertScheduled = false
                    self.positionTitlebarControls()
                    self.reassertChromeVisibility()
                }
            }
        }

        private func observeWindowLayout() {
            let center = NotificationCenter.default
            layoutObservers.forEach(center.removeObserver)
            layoutObservers.removeAll()
            guard let window else { return }

            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didChangeScreenNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification
            ]
            for name in names {
                let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.positionTitlebarControls()
                        self?.reassertChromeVisibility()
                        self?.scheduleChromeReassert()
                        if name == NSWindow.didExitFullScreenNotification || name == NSWindow.didEnterFullScreenNotification {
                            // AppKit finishes moving the titlebar controls between
                            // windows slightly after the transition notification;
                            // re-check once the animation has settled.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                                self?.positionTitlebarControls()
                                self?.reassertChromeVisibility()
                            }
                        }
                    }
                }
                layoutObservers.append(token)
            }
        }

        private func positionTitlebarControls() {
            guard let window,
                  let titlebarView = titlebarView(in: window),
                  let container = titlebarView.superview else { return }
            let containerHeight = container.frame.height > 0 ? container.frame.height : 32
            let helperWindow = container.window
            let isFullScreenHelper = helperWindow != nil && helperWindow !== window
            let targetX: CGFloat
            let targetY: CGFloat
            if isFullScreenHelper, let helperWindow {
                // In native full screen AppKit moves the titlebar controls to
                // a separate 32pt helper window. Its coordinate space starts
                // at zero, so positioning against the main window's height
                // would push the traffic lights far above the visible helper.
                targetX = 0
                targetY = max(0, helperWindow.frame.height - containerHeight)
            } else {
                // Center the native traffic lights on the same axis as the
                // top-bar buttons instead of leaving them in the shallow
                // native titlebar.
                let topInset = AppWindowMetrics.titlebarControlInset(
                    topBarHeight: topBarHeight,
                    containerHeight: containerHeight
                )
                targetX = topInset
                targetY = window.frame.height - topInset - containerHeight
            }
            if abs(container.frame.origin.y - targetY) > 0.5 {
                container.frame.origin.y = targetY
            }
            // Match the left margin to the vertical inset so the traffic-light
            // pill has equal top and side padding.
            if abs(container.frame.origin.x - targetX) > 0.5 {
                container.frame.origin.x = targetX
            }
        }

        private func setChromeVisible(_ visible: Bool, animated: Bool) {
            guard let window,
                  let titlebarView = titlebarView(in: window),
                  let container = titlebarView.superview else { return }
            hideWorkItem?.cancel()
            hideWorkItem = nil
            chromeAnimationGeneration += 1
            let generation = chromeAnimationGeneration
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            container.wantsLayer = true
            guard let layer = container.layer else {
                container.isHidden = !visible
                return
            }

            let offset = max(container.bounds.height, 32) + 4
            let dy = (container.isFlipped || layer.isGeometryFlipped) ? -offset : offset
            let hiddenTransform = CATransform3DMakeTranslation(0, dy, 0)

            if visible {
                let wasHidden = container.isHidden
                let startTransform: CATransform3D
                let startOpacity: Float
                if wasHidden {
                    startTransform = hiddenTransform
                    startOpacity = 0
                } else {
                    let presentation = layer.presentation()
                    startTransform = presentation?.transform ?? CATransform3DIdentity
                    startOpacity = presentation?.opacity ?? 1
                }
                container.isHidden = false
                container.alphaValue = 1
                for button in buttons {
                    button.isHidden = false
                    button.isEnabled = true
                    button.alphaValue = 1
                }
                layer.transform = CATransform3DIdentity
                layer.opacity = 1
                guard animated else { return }

                let slide = CABasicAnimation(keyPath: "transform")
                slide.fromValue = NSValue(caTransform3D: startTransform)
                slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                slide.duration = 0.18
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(slide, forKey: "swiftube.chrome.slide")

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = startOpacity
                fade.toValue = 1
                fade.duration = 0.18
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(fade, forKey: "swiftube.chrome.fade")
            } else {
                for button in buttons {
                    button.isEnabled = false
                }
                let presentation = layer.presentation()
                let startTransform = presentation?.transform
                    ?? (container.isHidden ? hiddenTransform : CATransform3DIdentity)
                let startOpacity = presentation?.opacity ?? (container.isHidden ? 0 : 1)
                layer.transform = hiddenTransform
                layer.opacity = 0
                guard animated else {
                    container.isHidden = true
                    return
                }

                let slide = CABasicAnimation(keyPath: "transform")
                slide.fromValue = NSValue(caTransform3D: startTransform)
                slide.toValue = NSValue(caTransform3D: hiddenTransform)
                slide.duration = 0.18
                slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
                layer.add(slide, forKey: "swiftube.chrome.slide")

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = startOpacity
                fade.toValue = 0
                fade.duration = 0.18
                fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
                layer.add(fade, forKey: "swiftube.chrome.fade")

                let work = DispatchWorkItem { [weak self, weak container] in
                    guard let self, self.chromeAnimationGeneration == generation else { return }
                    container?.isHidden = true
                    self.hideWorkItem = nil
                }
                hideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
            }
        }

        private func titlebarView(in window: NSWindow) -> NSView? {
            window.standardWindowButton(.closeButton)?.superview
        }

        private func installCapsule(in titlebarView: NSView, window: NSWindow, showsBackdrop: Bool) {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            let union = buttons.reduce(NSRect.null) { $0.union($1.frame) }
            let frame = union.isNull ? NSRect(x: 5, y: 5, width: 68, height: 22) : union.insetBy(dx: -4, dy: -4)

            if let capsule = capsuleView, capsule.superview === titlebarView {
                capsule.frame = frame
                capsule.apply(isDark: isDark, showsBackdrop: showsBackdrop)
                return
            }

            let capsule = TitlebarCapsuleView(frame: frame)
            capsule.apply(isDark: isDark, showsBackdrop: showsBackdrop)
            if let closeButton = buttons.first {
                titlebarView.addSubview(capsule, positioned: .below, relativeTo: closeButton)
            } else {
                titlebarView.addSubview(capsule, positioned: .below, relativeTo: nil)
            }
            capsuleView = capsule
        }
    }
}

/// Tracks when the pointer enters the top strip of the window so minimal mode
/// can reveal the hidden title bar and traffic lights and multiple tabs can
/// reveal the tab strip. Once revealed, a taller band keeps it visible while
/// the pointer travels down onto the strip itself.
struct TopAreaHoverMonitor: NSViewRepresentable {
    /// Grace period for the pointer to move from the top strip down onto a
    /// search suggestion or other revealed chrome before it hides again.
    nonisolated static let hideDelay: TimeInterval = 0.35

    let restBand: CGFloat
    let revealedBand: CGFloat
    let isEnabled: Bool
    @Binding var hovering: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onExit = { [weak coordinator = context.coordinator] in
            MainActor.assumeIsolated {
                coordinator?.pointerExited()
            }
        }
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        let wasEnabled = context.coordinator.parent.isEnabled
        context.coordinator.parent = self
        if !isEnabled {
            context.coordinator.hideImmediately()
        } else if !wasEnabled {
            context.coordinator.recheckPointer()
        }
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
        MainActor.assumeIsolated { nsView.releaseObservation() }
    }

    final class MonitorView: NSView {
        var onExit: (() -> Void)?
        private var trackingArea: NSTrackingArea?
        private let mouseObservation = WindowMouseMovedObservation()

        func releaseObservation() {
            mouseObservation.detach()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            mouseObservation.attach(to: window)
        }

        deinit {
            let observation = mouseObservation
            if Thread.isMainThread {
                MainActor.assumeIsolated { observation.detach() }
            } else {
                Task { @MainActor in observation.detach() }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseExited(with event: NSEvent) {
            onExit?()
        }
    }

    @MainActor
    final class Coordinator {
        var parent: TopAreaHoverMonitor
        private var isRevealed = false
        private weak var view: MonitorView?
        nonisolated(unsafe) private var monitor: Any?
        private var hideWorkItem: DispatchWorkItem?

        init(parent: TopAreaHoverMonitor) {
            self.parent = parent
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handle(event)
                }
                return event
            }
        }

        func detach() {
            hideWorkItem?.cancel()
            hideWorkItem = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            guard let view, let window = view.window else { return }
            guard parent.isEnabled else {
                hideImmediately()
                return
            }
            if event.window === window {
                report(insideTopBand(event.locationInWindow, in: window))
                return
            }
            // In native full screen the system can route pointer events near
            // the top through its separate title-bar helper window instead of
            // the content window. Evaluate from the actual screen pointer.
            guard window.styleMask.contains(.fullScreen) else { return }
            evaluateFullScreenPointer(in: window)
        }

        /// A tracking-area exit can also fire when the pointer moves onto the
        /// full-screen title-bar window over the content. Check the real screen
        /// position before hiding the revealed chrome.
        func pointerExited() {
            guard let view, let window = view.window,
                  window.styleMask.contains(.fullScreen) else {
                report(false)
                return
            }
            evaluateFullScreenPointer(in: window)
        }

        private func evaluateFullScreenPointer(in window: NSWindow) {
            let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            guard location.x >= 0, location.y >= 0,
                  location.x <= window.frame.width, location.y <= window.frame.height else {
                report(false)
                return
            }
            report(insideTopBand(location, in: window))
        }

        /// Re-evaluates the pointer when hover tracking turns on (for example
        /// after exiting full screen) so the strip appears without waiting for
        /// the next mouse move.
        func recheckPointer() {
            guard parent.isEnabled, NSApp.isActive,
                  let view, let window = view.window,
                  window.isKeyWindow, window.attachedSheet == nil else {
                report(false)
                return
            }
            let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            report(insideTopBand(location, in: window))
        }

        private func insideTopBand(_ location: NSPoint, in window: NSWindow) -> Bool {
            let height = window.contentView?.bounds.height ?? window.frame.height
            let width = window.contentView?.bounds.width ?? window.frame.width
            let band = isRevealed ? parent.revealedBand : parent.restBand
            return location.x >= 0
                && location.x <= width
                && location.y >= height - band
                && location.y <= height
        }

        func report(_ reveal: Bool) {
            guard parent.isEnabled else {
                hideImmediately()
                return
            }
            if reveal {
                hideWorkItem?.cancel()
                hideWorkItem = nil
                isRevealed = true
                guard !parent.hovering else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    parent.hovering = true
                }
                return
            }
            guard isRevealed || parent.hovering else { return }
            guard hideWorkItem == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.hideAfterDelay()
                }
            }
            hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + TopAreaHoverMonitor.hideDelay, execute: work)
        }

        func hideImmediately() {
            hideWorkItem?.cancel()
            hideWorkItem = nil
            hideAfterDelay()
        }

        private func hideAfterDelay() {
            hideWorkItem = nil
            isRevealed = false
            guard parent.hovering else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                parent.hovering = false
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Compact translucent backdrop drawn behind the native traffic lights. Native
/// buttons stay above it and remain the only interactive part of the cluster.
private final class TitlebarCapsuleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    func apply(isDark: Bool, showsBackdrop: Bool) {
        layer?.cornerRadius = bounds.height / 2
        guard showsBackdrop else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.shadowColor = NSColor.clear.cgColor
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
            return
        }
        let fill = isDark
            ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 0.92)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92)
        layer?.backgroundColor = fill.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = isDark ? 0.55 : 0.18
        layer?.shadowRadius = 7
        layer?.shadowOffset = .zero
    }
}

/// Content-layer traffic lights used in native full screen. AppKit's
/// full-screen title-bar helper would sit over the tab strip, so these render
/// in the same layer as the rest of the chrome and act on the hosting window.
private struct FullScreenTrafficLights: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let showsBackdrop: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            FullScreenTrafficLightButton(
                color: Color(hex: 0xFF5F57),
                symbol: "xmark",
                help: "Close",
                showSymbol: hovering
            ) {
                app.hostWindow?.performClose(nil)
            }
            FullScreenTrafficLightButton(
                color: Color(hex: 0xFEBC2E),
                symbol: "minus",
                help: "Minimize",
                showSymbol: hovering
            ) {
                app.hostWindow?.miniaturize(nil)
            }
            FullScreenTrafficLightButton(
                color: Color(hex: 0x28C840),
                symbol: "plus",
                help: "Exit Full Screen",
                showSymbol: hovering
            ) {
                app.hostWindow?.toggleFullScreen(nil)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(showsBackdrop
                    ? (theme.isDark
                        ? Color(.sRGB, red: 0.13, green: 0.13, blue: 0.15, opacity: 0.92)
                        : Color.white.opacity(0.92))
                    : Color.clear)
                .shadow(color: showsBackdrop ? .black.opacity(theme.isDark ? 0.55 : 0.18) : .clear, radius: 7)
        )
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window controls")
    }
}

private struct FullScreenTrafficLightButton: View {
    let color: Color
    let symbol: String
    let help: String
    let showSymbol: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 13, height: 13)
                .overlay(
                    Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
                )
                .overlay {
                    if showSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: 7, weight: .black))
                            .foregroundStyle(Color.black.opacity(0.55))
                    }
                }
                .frame(width: 14, height: 14)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct AppCommands: Commands {
    let app: AppState
    let tracker: ActiveWindowTracker

    var body: some Commands {
        let target = tracker.target ?? app
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { runInWindow { $0.newTab() } }
                .keyboardShortcut("t", modifiers: .command)
            Divider()
            Button(target.tabs.count > 1 ? "Close Tab" : "Close Window") { commandApp.closeActiveTabOrWindow() }
                .keyboardShortcut("w", modifiers: .command)
            Divider()
            Button("Next Tab") { runInWindow { $0.cycleTab(by: 1) } }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(target.tabs.count < 2)
            Button("Previous Tab") { runInWindow { $0.cycleTab(by: -1) } }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(target.tabs.count < 2)
            Divider()
            ForEach(Array(target.tabs.prefix(9).enumerated()), id: \.element.id) { index, tab in
                Button("Show Tab \(index + 1)") { runInWindow { $0.selectTab(number: index + 1) } }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { app.updater.checkForUpdates() }
                .disabled(!app.updater.canCheckForUpdates)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { runInWindow { $0.goRoot(.settings(.general)) } }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("Navigate") {
            Button("Search YouTube") { commandApp.requestSearchFocus() }
                .keyboardShortcut("f", modifiers: .command)
            Divider()
            Button("Back") { runInWindow { $0.back() } }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!target.canGoBack)
            Button("Forward") { runInWindow { $0.forward() } }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!target.canGoForward)
            Divider()
            Button("Home") { runInWindow { $0.goRoot(.home) } }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Subscriptions") { runInWindow { $0.goRoot(.subscriptions) } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("History") { runInWindow { $0.goRoot(.history) } }
            Button("Playlists") { runInWindow { $0.goRoot(.playlists) } }
            Button("Downloads") { runInWindow { $0.goRoot(.downloads) } }
            Divider()
            Button("Reload") { runInWindow { $0.reload() } }
                .keyboardShortcut("r", modifiers: .command)
        }
        CommandGroup(replacing: .help) {}
        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") { runInWindow { $0.toggleSidebar() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Toggle("Sidebar Icons Only", isOn: settingBinding(\.sidebarIconsOnly))
        }
    }

    private var commandApp: AppState {
        AppState.commandTarget(fallback: app)
    }

    /// Menu commands can be invoked while no window is open; recreate/show the
    /// main window before applying the state change so the command has visible
    /// effect instead of silently mutating a hidden scene.
    private func runInWindow(_ action: @escaping @MainActor (AppState) -> Void) {
        MainWindowRouter.shared.openMainWindow()
        action(commandApp)
    }

    private func settingBinding(_ keyPath: WritableKeyPath<AppSettingsData, Bool>) -> Binding<Bool> {
        Binding(
            get: { app.settings.data[keyPath: keyPath] },
            set: { value in app.settings.data[keyPath: keyPath] = value }
        )
    }
}
