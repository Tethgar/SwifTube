import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var searchMenuController: SearchMenuController?
    private var menuObservers: [NSObjectProtocol] = []
    private var reinstallWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        searchMenuController = SearchMenuController(app: appState)
        observeMainMenuChanges()
        DispatchQueue.main.async { [weak self] in
            self?.installSearchMenu(attemptsRemaining: 20)
        }
    }

    deinit {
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
                DispatchQueue.main.async {
                    self?.handleMainMenuChange(note)
                }
            }
            menuObservers.append(token)
        }
    }

    private func handleMainMenuChange(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menu === NSApp.mainMenu,
              let controller = searchMenuController else { return }
        if menu.items.contains(where: { $0 === controller.menuItem }) { return }
        scheduleSearchMenuReinstall()
    }

    private func scheduleSearchMenuReinstall() {
        reinstallWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reinstallWorkItem = nil
            self?.installSearchMenu(attemptsRemaining: 20)
        }
        reinstallWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func installSearchMenu(attemptsRemaining: Int) {
        guard let controller = searchMenuController else { return }
        guard let mainMenu = NSApp.mainMenu else {
            retryMenuInstall(attemptsRemaining: attemptsRemaining)
            return
        }
        if mainMenu.items.contains(where: { $0 === controller.menuItem }) { return }
        let titles = mainMenu.items.map(\.title)
        let hasAppMenus = titles.contains { ["Edit", "View", "Navigate", "Window", "Help"].contains($0) }
        let hasHelpMenu = titles.contains("Help")
        guard (hasAppMenus && hasHelpMenu) || attemptsRemaining <= 0 else {
            retryMenuInstall(attemptsRemaining: attemptsRemaining)
            return
        }
        let insertIndex: Int
        if let helpIndex = titles.firstIndex(of: "Help") {
            insertIndex = helpIndex
        } else if let windowIndex = titles.firstIndex(of: "Window") {
            insertIndex = windowIndex + 1
        } else {
            insertIndex = titles.count
        }
        mainMenu.insertItem(controller.menuItem, at: insertIndex)
    }

    private func retryMenuInstall(attemptsRemaining: Int) {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.installSearchMenu(attemptsRemaining: attemptsRemaining - 1)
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
            return
        }
        NSApp.activate()
        NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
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
                    NSApp.activate()
                    DispatchQueue.main.async {
                        NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
                    }
                }
            }
    }
}

enum AppWindowMetrics {
    static let minWidth: CGFloat = 540
    static let minHeight: CGFloat = 360
}

@main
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
        .commands { AppCommands(app: appDelegate.appState) }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var isWindowFullScreen = false
    @State private var isTopAreaHovering = false

    private var theme: Theme {
        Theme(colorScheme: colorScheme, accent: Color(hex: app.settings.data.accentHex), accentHex: app.settings.data.accentHex)
    }

    var body: some View {
        @Bindable var bindableApp = app
        let theme = theme
        let topBarHeight = TopBarView.chromeAnchorHeight(for: app.settings.data)
        let resolvedTopBarHeight = TopBarView.resolvedHeight(for: app.settings.data)
        let isMinimalTitleBar = app.settings.data.isMinimalTitleBar
        let restBand = TopBarView.hoverRestBand(for: app.settings.data)
        let revealedBand = TabStripVisibility.hoverRevealedBand(
            restBand: restBand,
            topBarHeight: resolvedTopBarHeight
        )
        let isHomePage = app.route == .home
        let isFullScreen = isWindowFullScreen || app.isFullscreenPlayer
        let showsTitleBarControls = !isMinimalTitleBar
            || (!isWindowFullScreen && (isTopAreaHovering || isHomePage))
        let showsTabStrip = TabStripVisibility.isVisible(
            tabCount: app.tabs.count,
            isFullScreen: isFullScreen,
            isPointerInTopBand: isTopAreaHovering,
            isHomePage: isHomePage
        )
        let reservesTabStripSpace = TabStripVisibility.reservesContentSpace(
            isHomePage: isHomePage,
            isFullScreen: isFullScreen
        )
        let tabStripLeadingInset = TabStripVisibility.leadingInset(
            sidebarWidth: SidebarLayout.width(for: app.settings.data)
        )
        // In light mode the white viewport rounds its corners over black in
        // full screen so it blends into a black menu bar; when windowed, the
        // corner backing matches the white window so no black wedges show.
        // Theater mode lets the native window mask round the full-bleed video
        // directly, avoiding a light antialias hairline at the top corners.
        let cornerRadius: CGFloat = (theme.isDark || app.isWatchTheater) ? 0 : 17
        let cornerBacking: Color = theme.isDark || isWindowFullScreen ? .black : .white
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                if app.sidebarVisible {
                    SidebarView()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                VStack(spacing: 0) {
                    TopBarView(app: app)
                    routeContent
                        .id(app.activeTabID)
                        .padding(.top, reservesTabStripSpace ? TabStripVisibility.height : 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.background)
                }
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
                TabStripView()
                    .padding(.leading, tabStripLeadingInset)
                    .padding(.top, resolvedTopBarHeight)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        .background(theme.background)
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
        .preferredColorScheme(app.settings.resolvedColorScheme)
        .background(
            TopAreaHoverMonitor(
                restBand: restBand,
                revealedBand: revealedBand,
                isEnabled: !isWindowFullScreen && !app.tabs.isEmpty,
                hovering: $isTopAreaHovering
            )
        )
        .background(KeyMonitorView { handleTabShortcut($0) })
        .background(
            SwipeNavigationMonitor(isEnabled: !app.isFullscreenPlayer) { direction in
                switch direction {
                case .back: app.back()
                case .forward: app.forward()
                }
            }
        )
        .background(WindowConfigurator(windowTitle: Branding.displayName(for: app.settings.data),
                                       isDark: (app.settings.resolvedColorScheme ?? colorScheme) == .dark,
                                       topBarHeight: topBarHeight,
                                       showsTitleBarControls: showsTitleBarControls))
        .animation(.easeInOut(duration: 0.2), value: app.sidebarVisible)
        .animation(.easeInOut(duration: 0.2), value: app.isMiniPlayerActive)
        .onAppear {
            Branding.apply(app.settings.data)
            let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }
            isWindowFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isWindowFullScreen = true
            isTopAreaHovering = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isWindowFullScreen = false
            isTopAreaHovering = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isTopAreaHovering = false
        }
        .onChange(of: app.settings.data.isMinimalTitleBar) { _, _ in
            isTopAreaHovering = false
        }
        .onChange(of: app.settings.data.brandingMode) { _, _ in Branding.apply(app.settings.data) }
        .onChange(of: app.settings.data.appIcon) { _, _ in Branding.apply(app.settings.data) }
        .sheet(item: $bindableApp.saveSheetVideo) { video in
            SaveToPlaylistSheet(video: video)
                .environment(app)
                .environment(\.theme, theme)
                .preferredColorScheme(app.settings.resolvedColorScheme)
        }
        .sheet(isPresented: Binding(
            get: { app.account.isSignInPresented },
            set: { presented in if !presented { app.account.dismissSignIn() } }
        )) {
            SignInSheet()
                .environment(app)
                .environment(\.theme, theme)
                .preferredColorScheme(app.settings.resolvedColorScheme)
        }
        .overlay {
            if app.isFullscreenPlayer {
                FullscreenPlayerOverlay()
                    .environment(app)
                    .environment(\.theme, theme)
                    .transition(.opacity)
                    .zIndex(60)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if app.isMiniPlayerActive, !app.route.isWatchRoute, !app.route.isShortsRoute, app.player.videoID != nil {
                MiniPlayerView()
                    .environment(app)
                    .environment(\.theme, theme)
                    .padding(18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(55)
            }
        }
        .onOpenURL { url in
            app.handleIncomingURL(url)
        }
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
    private var routeContent: some View {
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
            LocalPlaylistDetailView(playlistID: id)
        case .downloads:
            DownloadsView()
        case .settings(let section):
            SettingsView(initialSection: section)
        case .watch(let videoID, let playlistID, let start):
            WatchView(videoID: videoID, playlistID: playlistID, startAt: start)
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
        .background(theme.card, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .shadow(color: theme.shadow, radius: 18, y: 6)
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
    var topBarHeight: CGFloat = TopBarView.height
    var showsTitleBarControls = true

    func makeNSView(context: Context) -> NSView {
        let view = WindowConfiguratorView(
            title: windowTitle,
            isDark: isDark,
            topBarHeight: topBarHeight,
            showsTitleBarControls: showsTitleBarControls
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
            showsTitleBarControls: showsTitleBarControls
        )
    }

    final class WindowConfiguratorView: NSView {
        private var title: String
        private var isDark: Bool
        private var topBarHeight: CGFloat
        private var showsTitleBarControls: Bool
        private var appliedChromeVisibility: Bool?
        private var hideWorkItem: DispatchWorkItem?
        private var chromeAnimationGeneration = 0
        private weak var capsuleView: TitlebarCapsuleView?
        private var layoutObservers: [NSObjectProtocol] = []

        init(title: String, isDark: Bool, topBarHeight: CGFloat, showsTitleBarControls: Bool) {
            self.title = title
            self.isDark = isDark
            self.topBarHeight = topBarHeight
            self.showsTitleBarControls = showsTitleBarControls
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

        func update(title: String, isDark: Bool, topBarHeight: CGFloat, showsTitleBarControls: Bool) {
            self.title = title
            self.isDark = isDark
            self.topBarHeight = topBarHeight
            self.showsTitleBarControls = showsTitleBarControls
            configureWindow(animated: true)
        }

        func configureWindow(animated: Bool) {
            guard let window else { return }
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.minSize = NSSize(width: AppWindowMetrics.minWidth, height: AppWindowMetrics.minHeight)
            // Keep native window chrome and the transparent title bar in step
            // with the app's color mode instead of the system appearance.
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            window.backgroundColor = isDark ? .black : .white
            window.tabbingMode = .disallowed

            guard let titlebarView = titlebarView(in: window) else { return }
            installCapsule(in: titlebarView, window: window)
            positionTitlebarControls()

            if appliedChromeVisibility != showsTitleBarControls {
                let hadState = appliedChromeVisibility != nil
                appliedChromeVisibility = showsTitleBarControls
                setChromeVisible(showsTitleBarControls, animated: animated && hadState)
            } else {
                reassertChromeVisibility()
            }
        }

        private func reassertChromeVisibility() {
            guard let window,
                  let titlebarView = titlebarView(in: window),
                  let container = titlebarView.superview else { return }
            if showsTitleBarControls {
                if container.isHidden { setChromeVisible(true, animated: false) }
            } else if hideWorkItem == nil, !container.isHidden {
                setChromeVisible(false, animated: false)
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
                    self?.positionTitlebarControls()
                    self?.reassertChromeVisibility()
                    DispatchQueue.main.async { [weak self] in
                        self?.positionTitlebarControls()
                        self?.reassertChromeVisibility()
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
            // Center the native traffic lights on the same axis as the top-bar
            // buttons instead of leaving them in the shallow native titlebar.
            let topInset = max(0, topBarHeight / 2 - containerHeight / 2)
            let targetY = window.frame.height - topInset - containerHeight
            if abs(container.frame.origin.y - targetY) > 0.5 {
                container.frame.origin.y = targetY
            }
            // Match the left margin to the vertical inset so the traffic-light
            // pill has equal top and side padding.
            if abs(container.frame.origin.x - topInset) > 0.5 {
                container.frame.origin.x = topInset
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
                for button in buttons {
                    button.isHidden = false
                    button.isEnabled = true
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

        private func installCapsule(in titlebarView: NSView, window: NSWindow) {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            let union = buttons.reduce(NSRect.null) { $0.union($1.frame) }
            let frame = union.isNull ? NSRect(x: 5, y: 5, width: 68, height: 22) : union.insetBy(dx: -4, dy: -4)

            if let capsule = capsuleView, capsule.superview === titlebarView {
                capsule.frame = frame
                capsule.apply(isDark: isDark)
                return
            }

            let capsule = TitlebarCapsuleView(frame: frame)
            capsule.apply(isDark: isDark)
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
    let restBand: CGFloat
    let revealedBand: CGFloat
    let isEnabled: Bool
    @Binding var hovering: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onExit = { [weak coordinator = context.coordinator] in
            coordinator?.report(false)
        }
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        let wasEnabled = context.coordinator.parent.isEnabled
        context.coordinator.parent = self
        if !isEnabled {
            context.coordinator.report(false)
        } else if !wasEnabled {
            context.coordinator.recheckPointer()
        }
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        var onExit: (() -> Void)?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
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

    final class Coordinator {
        var parent: TopAreaHoverMonitor
        private var isRevealed = false
        private weak var view: MonitorView?
        private var monitor: Any?

        init(parent: TopAreaHoverMonitor) {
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
            guard parent.isEnabled else {
                report(false)
                return
            }
            report(insideTopBand(event.locationInWindow, in: window))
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
            let value = parent.isEnabled && reveal
            isRevealed = value
            guard value != parent.hovering else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                parent.hovering = value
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

    func apply(isDark: Bool) {
        layer?.cornerRadius = bounds.height / 2
        if isDark {
            // Keep the traffic lights directly on the dark chrome without a
            // visible gray capsule/outline around them.
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.shadowColor = NSColor.clear.cgColor
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
        } else {
            let fill = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92)
            layer?.backgroundColor = fill.cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.18
            layer?.shadowRadius = 7
            layer?.shadowOffset = .zero
        }
    }
}

struct AppCommands: Commands {
    let app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { app.newTab() }
                .keyboardShortcut("t", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { app.goRoot(.settings(.general)) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("Navigate") {
            Button("Search YouTube") { NotificationCenter.default.post(name: .focusSearch, object: nil) }
                .keyboardShortcut("f", modifiers: .command)
            Divider()
            Button("Back") { app.back() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!app.canGoBack)
            Button("Forward") { app.forward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!app.canGoForward)
            Divider()
            Button("Home") { app.goRoot(.home) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Subscriptions") { app.goRoot(.subscriptions) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("History") { app.goRoot(.history) }
            Button("Playlists") { app.goRoot(.playlists) }
            Button("Downloads") { app.goRoot(.downloads) }
            Divider()
            Button("Reload") { app.reload() }
                .keyboardShortcut("r", modifiers: .command)
        }
        CommandMenu("Tabs") {
            Button(app.tabs.count > 1 ? "Close Tab" : "Close Window") { app.closeActiveTabOrWindow() }
                .keyboardShortcut("w", modifiers: .command)
            Divider()
            Button("Next Tab") { app.cycleTab(by: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(app.tabs.count < 2)
            Button("Previous Tab") { app.cycleTab(by: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(app.tabs.count < 2)
            Divider()
            ForEach(Array(app.tabs.prefix(9).enumerated()), id: \.element.id) { index, tab in
                Button("Show Tab \(index + 1)") { app.selectTab(number: index + 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        CommandGroup(replacing: .help) {
            Button("\(Branding.displayName(for: app.settings.data)) Help") {
                if let url = URL(string: "https://github.com/Tethgar/Stream-Tube-Desktop") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") { app.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Toggle("Minimal Title Bar", isOn: minimalTitleBarBinding)
            Divider()
            Toggle("Hide Navigation Buttons", isOn: settingBinding(\.hideNavigationButtons))
            Toggle("Hide Title Bar Icons", isOn: settingBinding(\.hideTitleBarIcons))
            Toggle("Hide Branding", isOn: settingBinding(\.hideBranding))
            Toggle("Decrease Title Bar Height", isOn: settingBinding(\.compactTitleBarHeight))
            Divider()
            Toggle("Sidebar Icons Only", isOn: settingBinding(\.sidebarIconsOnly))
        }
    }

    private var minimalTitleBarBinding: Binding<Bool> {
        Binding(
            get: { app.settings.data.isMinimalTitleBar },
            set: { enabled in app.settings.data.setMinimalTitleBar(enabled) }
        )
    }

    private func settingBinding(_ keyPath: WritableKeyPath<AppSettingsData, Bool>) -> Binding<Bool> {
        Binding(
            get: { app.settings.data[keyPath: keyPath] },
            set: { value in app.settings.data[keyPath: keyPath] = value }
        )
    }
}
