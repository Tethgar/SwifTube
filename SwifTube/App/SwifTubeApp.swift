import AppKit
import QuartzCore
import SwiftUI

@main
struct SwifTubeApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        Window("SwifTube", id: "main") {
            RootView()
                .environment(appState)
                .frame(minWidth: 1060, minHeight: 680)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(app: appState) }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var isWindowFullScreen = false

    private var theme: Theme {
        Theme(colorScheme: colorScheme, accent: Color(hex: app.settings.data.accentHex), accentHex: app.settings.data.accentHex)
    }

    var body: some View {
        @Bindable var bindableApp = app
        let theme = theme
        // In light mode the white viewport rounds its corners over black in
        // full screen so it blends into a black menu bar; when windowed, the
        // corner backing matches the white window so no black wedges show.
        let cornerRadius: CGFloat = theme.isDark ? 0 : 17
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
        .background(WindowConfigurator(windowTitle: Branding.displayName(for: app.settings.data),
                                       isDark: (app.settings.resolvedColorScheme ?? colorScheme) == .dark))
        .animation(.easeInOut(duration: 0.2), value: app.sidebarVisible)
        .animation(.easeInOut(duration: 0.2), value: app.isMiniPlayerActive)
        .onAppear {
            Branding.apply(app.settings.data)
            let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }
            isWindowFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isWindowFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isWindowFullScreen = false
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

    func makeNSView(context: Context) -> NSView {
        let view = WindowConfiguratorView(title: windowTitle, isDark: isDark)
        DispatchQueue.main.async { view.configureWindow() }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? WindowConfiguratorView else { return }
        view.update(title: windowTitle, isDark: isDark)
    }

    final class WindowConfiguratorView: NSView {
        private var title: String
        private var isDark: Bool
        private weak var capsuleView: TitlebarCapsuleView?
        private var layoutObservers: [NSObjectProtocol] = []

        init(title: String, isDark: Bool) {
            self.title = title
            self.isDark = isDark
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeWindowLayout()
            configureWindow()
        }

        deinit {
            layoutObservers.forEach(NotificationCenter.default.removeObserver)
        }

        func update(title: String, isDark: Bool) {
            self.title = title
            self.isDark = isDark
            configureWindow()
        }

        func configureWindow() {
            guard let window else { return }
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.minSize = NSSize(width: 1060, height: 680)
            // Keep native window chrome and the transparent title bar in step
            // with the app's color mode instead of the system appearance.
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            window.backgroundColor = isDark ? .black : .white
            window.tabbingMode = .disallowed

            guard let titlebarView = titlebarView(in: window) else { return }
            if let container = titlebarView.superview {
                container.isHidden = false
            }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(type)?.isHidden = false
                window.standardWindowButton(type)?.isEnabled = true
            }
            installCapsule(in: titlebarView, window: window)
            positionTitlebarControls()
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
                    DispatchQueue.main.async { [weak self] in
                        self?.positionTitlebarControls()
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
            let topInset = max(0, TopBarView.height / 2 - containerHeight / 2)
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

struct AppCommands: Commands {
    let app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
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
        CommandGroup(replacing: .help) {
            Button("\(Branding.displayName(for: app.settings.data)) Help") {
                if let url = URL(string: "https://github.com/Tethgar/Stream-Tube-Desktop") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
