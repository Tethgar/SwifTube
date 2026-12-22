import SwiftUI

struct TopBarView: View {
    static let height: CGFloat = 52

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @Bindable private var boundApp: AppState
    @FocusState private var searchFocused: Bool
    @State private var showAccountPopover = false
    @State private var searchButtonHovering = false
    @State private var suggestions: [String] = []
    @State private var selectedIndex = -1
    @State private var interactionActive = false
    @State private var suggestTask: Task<Void, Never>?

    init(app: AppState) {
        self.boundApp = app
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                if !app.sidebarVisible { Spacer().frame(width: 80) }
                IconButton(symbol: "line.3.horizontal", help: "Toggle Sidebar") {
                    withAnimation(.easeInOut(duration: 0.2)) { app.sidebarVisible.toggle() }
                }
                if !app.sidebarVisible {
                    IconButton(symbol: "house", help: "Home", active: app.route == .home) {
                        app.goRoot(.home)
                    }
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                }
                IconButton(symbol: "arrow.left", help: "Back (⌘[)") { app.back() }
                    .disabled(!app.canGoBack)
                    .opacity(app.canGoBack ? 1 : 0.35)
                IconButton(symbol: "arrow.right", help: "Forward (⌘])") { app.forward() }
                    .disabled(!app.canGoForward)
                    .opacity(app.canGoForward ? 1 : 0.35)
                IconButton(symbol: "arrow.clockwise", help: "Reload (⌘R)") {
                    app.reload()
                }
                .accessibilityLabel("Reload")
            }

            Spacer(minLength: 8)

            searchField

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                IconButton(symbol: "arrow.down.circle", help: "Downloads") {
                    app.goRoot(.downloads)
                }
                IconButton(symbol: "gearshape", help: "Settings (⌘,)", active: app.route.isSettingsRoute) {
                    app.goRoot(.settings(.general))
                }
                accountControl
            }
        }
        .padding(.horizontal, 9)
        .frame(height: Self.height)
        .background(theme.topBar)
        .zIndex(30)
    }

    @ViewBuilder
    private var accountControl: some View {
        if let account = app.account.account {
            // A plain button with a popover rather than a Menu: macOS Menu
            // labels rasterize their content, which drew the remote avatar at
            // the image's natural size instead of this compact icon.
            Button {
                showAccountPopover.toggle()
            } label: {
                CompactAvatarView(url: account.avatar, size: 26)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("YouTube account")
            .accessibilityLabel(account.name.isEmpty ? "YouTube account" : account.name)
            .popover(isPresented: $showAccountPopover, arrowEdge: .bottom) {
                AccountPopover(isPresented: $showAccountPopover)
                    .environment(app)
                    .environment(\.theme, theme)
            }
        } else if app.account.otherAccounts.isEmpty {
            IconButton(symbol: "person.crop.circle", help: "Sign in with your Google account") {
                app.account.presentSignIn()
            }
            .accessibilityLabel("Sign in")
        } else {
            // Signed out but accounts are still saved on this Mac (for example
            // after the active grant was revoked): keep them switchable.
            Menu {
                Button {
                    app.account.presentSignIn()
                } label: {
                    Label("Sign in to YouTube…", systemImage: "person.crop.circle")
                }
                Divider()
                Section("Saved accounts") {
                    ForEach(Array(app.account.otherAccounts.enumerated()), id: \.offset) { index, other in
                        Button(other.name) { app.account.switchAccount(to: index) }
                    }
                }
            } label: {
                profileIcon
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sign in or switch to a saved account")
            .accessibilityLabel("Account and sign-in options")
        }
    }

    private var profileIcon: some View {
        Image(systemName: "person.crop.circle")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
    }

    private var searchButton: some View {
        Button {
            submit()
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(searchButtonHovering ? theme.accent : Color.black))
                .overlay(
                    Circle().strokeBorder(
                        theme.isDark && !searchButtonHovering ? Color.white.opacity(0.12) : Color.clear,
                        lineWidth: 1
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                searchButtonHovering = hovering
            }
        }
        .help("Search")
        .accessibilityLabel("Search")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.textTertiary)
                .frame(width: 16, height: 16)
            TextField("Search or paste a YouTube link", text: $boundApp.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(theme.textPrimary)
                .focused($searchFocused)
                .simultaneousGesture(TapGesture().onEnded {
                    interactionActive = true
                    searchFocused = true
                    scheduleSuggestions(app.searchText)
                })
                .onSubmit { submit() }
                .onKeyPress(.downArrow) {
                    let count = dropdownEntries.count
                    if count > 0 { selectedIndex = min(count - 1, selectedIndex + 1) }
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selectedIndex = max(-1, selectedIndex - 1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismissSuggestions()
                    return .handled
                }
            if !app.searchText.isEmpty {
                Button {
                    boundApp.searchText = ""
                    suggestions = []
                    selectedIndex = -1
                    searchFocused = true
                    interactionActive = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
            searchButton
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(height: 36)
        .frame(maxWidth: 640)
        .background(theme.field, in: Capsule(style: .continuous))
        .overlay(alignment: .top) {
            if searchFocused, interactionActive, !dropdownEntries.isEmpty {
                suggestionPanel
                    .offset(y: 46)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // Clicking anywhere outside the field (or its suggestions panel)
        // dismisses the suggestions, like a native popup menu.
        .background(
            OutsideClickMonitor(
                isActive: searchFocused && interactionActive && !dropdownEntries.isEmpty,
                extraBottomInset: dropdownEntries.isEmpty ? 0 : 420
            ) {
                dismissSuggestions()
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if searchFocused { dismissSuggestions() }
        }
        .onChange(of: app.searchText) { _, newValue in
            selectedIndex = -1
            if searchFocused { interactionActive = true }
            scheduleSuggestions(newValue)
        }
        .onChange(of: searchFocused) { _, focused in
            if !focused {
                suggestTask?.cancel()
                suggestions = []
                selectedIndex = -1
                interactionActive = false
            } else if interactionActive {
                scheduleSuggestions(app.searchText)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            searchFocused = true
            interactionActive = true
            scheduleSuggestions(app.searchText)
        }
        .onReceive(NotificationCenter.default.publisher(for: .dismissSearchFocus)) { _ in
            dismissSuggestions()
        }
        .onChange(of: app.route) { _, _ in
            dismissSuggestions()
        }
    }

    private func dismissSuggestions() {
        suggestTask?.cancel()
        searchFocused = false
        interactionActive = false
        suggestions = []
        selectedIndex = -1
    }

    private var dropdownEntries: [String] {
        let query = app.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return app.settings.data.searchHistoryEnabled ? app.library.searchHistory : []
        }
        if !suggestions.isEmpty { return suggestions }
        return []
    }

    private var isRecentMode: Bool {
        app.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var suggestionPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isRecentMode ? "Recent searches" : "Suggestions")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 5)
            ForEach(Array(dropdownEntries.enumerated()), id: \.offset) { index, entry in
                Button {
                    submit(entry)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isRecentMode ? "clock" : "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 16)
                        Text(entry)
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(index == selectedIndex ? theme.hover : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in if hovering { selectedIndex = index } }
            }
            if !isRecentMode, let first = dropdownEntries.first {
                DividerLine().padding(.vertical, 4)
                Button {
                    submit(first)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 16)
                        Text("Search for “\(app.searchText.trimmingCharacters(in: .whitespacesAndNewlines))”")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .shadow(color: theme.shadow, radius: 22, y: 10)
    }

    private func scheduleSuggestions(_ raw: String) {
        suggestTask?.cancel()
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchFocused, interactionActive, !query.isEmpty, InnerTubeParser.parseYouTubeURL(query) == nil else {
            if InnerTubeParser.parseYouTubeURL(query) != nil { suggestions = [] }
            return
        }
        suggestTask = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let fetched = (try? await app.client.suggestions(query)) ?? []
            guard !Task.isCancelled, searchFocused, interactionActive, app.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            suggestions = fetched
        }
    }

    private func submit(_ text: String? = nil) {
        var resolved = text ?? app.searchText
        if text == nil, interactionActive, searchFocused, dropdownEntries.indices.contains(selectedIndex) {
            resolved = dropdownEntries[selectedIndex]
        }
        if resolved != app.searchText { boundApp.searchText = resolved }
        suggestTask?.cancel()
        suggestions = []
        selectedIndex = -1
        searchFocused = false
        interactionActive = false
        app.handleSearchSubmit(resolved)
    }
}

extension Route {
    var isSettingsRoute: Bool {
        if case .settings = self { return true }
        return false
    }
}

/// Account panel opened from the top-bar avatar button.
struct AccountPopover: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let account = app.account.account {
                HStack(spacing: 10) {
                    CompactAvatarView(url: account.avatar, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        if let handle = account.handle, !handle.isEmpty {
                            Text(handle)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                DividerLine()
            }
            VStack(spacing: 2) {
                if app.account.isSignedIn {
                    row(symbol: "arrow.triangle.2.circlepath", title: app.account.isSyncing ? "Syncing…" : "Sync now") {
                        isPresented = false
                        app.syncAccount(announce: true)
                    }
                    .disabled(app.account.isSyncing)
                }
                row(symbol: "person.badge.plus", title: app.account.isSignedIn ? "Add account" : "Sign in to YouTube") {
                    isPresented = false
                    // Let the popover dismiss before the sign-in sheet opens.
                    DispatchQueue.main.async { app.account.presentSignIn() }
                }
                if !app.account.otherAccounts.isEmpty {
                    Text(app.account.isSignedIn ? "Switch account" : "Saved accounts")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 3)
                    ForEach(Array(app.account.otherAccounts.enumerated()), id: \.offset) { index, other in
                        Button {
                            isPresented = false
                            app.account.switchAccount(to: index)
                        } label: {
                            HStack(spacing: 9) {
                                CompactAvatarView(url: other.avatar, size: 24)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(other.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                    if let handle = other.handle, !handle.isEmpty {
                                        Text(handle)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.textTertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                Text("Switch")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 0, verticalPadding: 0))
                        .help("Switch to \(other.name)")
                    }
                }
            }
            .padding(8)
            if app.account.isSignedIn {
                DividerLine()
                row(symbol: "rectangle.portrait.and.arrow.right", title: "Sign out", tint: theme.danger) {
                    isPresented = false
                    app.signOutAccount()
                }
                .padding(8)
            }
        }
        .frame(width: 280)
        .background(theme.card)
    }

    private func row(symbol: String, title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(tint ?? theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 0, verticalPadding: 0))
    }
}

/// Calls `onOutsideClick` when the user clicks with the mouse anywhere outside
/// this view (plus an optional band below it, used for the suggestions panel)
/// while `isActive` is true. Lets transient overlays close like native menus.
struct OutsideClickMonitor: NSViewRepresentable {
    var isActive: Bool
    var extraBottomInset: CGFloat = 0
    var onOutsideClick: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        MonitorView()
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.extraBottomInset = extraBottomInset
        nsView.onOutsideClick = onOutsideClick
        nsView.setActive(isActive)
    }

    final class MonitorView: NSView {
        var onOutsideClick: (() -> Void)?
        var extraBottomInset: CGFloat = 0
        private var monitor: Any?
        private var active = false

        func setActive(_ newValue: Bool) {
            guard newValue != active else { return }
            active = newValue
            if active {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    // Window coordinates start at the bottom-left, so the band
                    // below the view extends downward by lowering the origin.
                    var hit = self.convert(self.bounds, to: nil)
                    hit.origin.y -= self.extraBottomInset
                    hit.size.height += self.extraBottomInset
                    if !hit.contains(event.locationInWindow) {
                        let callback = self.onOutsideClick
                        // Let the click reach whatever was clicked, then close.
                        DispatchQueue.main.async { callback?() }
                    }
                    return event
                }
            } else if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { setActive(false) }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
