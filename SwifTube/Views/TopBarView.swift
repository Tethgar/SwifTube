import SwiftUI

/// Layout constants for the minimal macOS chrome. The app always uses the
/// minimal title bar: the top row is the floating tab strip, page content
/// extends underneath it, and the traffic lights align with the tab row.
enum TopBarView {
    static let compactHeight: CGFloat = 36
    /// Axis height that centers the title-bar controls on the tab strip row
    /// in minimal mode (8pt top padding + 26pt pills => 21pt center).
    static let minimalChromeAnchorHeight: CGFloat = 42
    /// Top inset for page content when the minimal title bar floats
    /// transparently over it (8pt strip padding + 36pt tab strip row).
    static let minimalContentTopInset: CGFloat = TabStripVisibility.height + TabStripVisibility.topPadding
}

/// Search button / expandable search field in the minimal-mode tab strip
/// overlay. `compact` matches the 26pt tab pills.
struct TopBarSearchControl: View {
    /// Extra top-hover reveal distance while the compact minimal-mode search is
    /// open so the pointer can travel from the field onto its suggestions.
    static let compactDropdownRevealHeight: CGFloat = 460

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @Bindable private var boundApp: AppState
    let compact: Bool
    let expandedMaxWidth: CGFloat
    var focusRequest: Int
    var onActivityChange: ((Bool) -> Void)?
    @FocusState private var searchFocused: Bool
    @State private var searchExpanded = false
    @State private var searchButtonHovering = false
    @State private var suggestions: [String] = []
    @State private var selectedIndex = -1
    @State private var interactionActive = false
    @State private var suggestTask: Task<Void, Never>?
    @State private var overlayGateID = UUID()
    @State private var scrollSelectedRow = false

    init(app: AppState, compact: Bool = false, expandedMaxWidth: CGFloat = 640,
         focusRequest: Int = 0,
         onActivityChange: ((Bool) -> Void)? = nil) {
        self.boundApp = app
        self.compact = compact
        self.expandedMaxWidth = expandedMaxWidth
        self.focusRequest = focusRequest
        self.onActivityChange = onActivityChange
    }

    var body: some View {
        searchControl
    }

    private var searchButton: some View {
        Button {
            if searchExpanded {
                submit()
            } else {
                openSearch()
            }
        } label: {
            if #available(macOS 26.0, *) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(searchButtonHovering ? theme.accent : theme.textPrimary)
                    .frame(width: compact ? 26 : 32, height: compact ? 26 : 32)
                    .contentShape(Circle())
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: compact ? 26 : 32, height: compact ? 26 : 32)
                    .background(Circle().fill(searchButtonHovering ? theme.accent : Color.black))
                    .overlay(
                        Circle().strokeBorder(
                            theme.isDark && !searchButtonHovering ? Color.white.opacity(0.12) : Color.clear,
                            lineWidth: 1
                        )
                    )
                    .contentShape(Circle())
            }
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

    private var searchControl: some View {
        HStack(spacing: compact ? 6 : 8) {
            if searchExpanded {
                searchInputContent
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            searchButton
        }
        .padding(.leading, searchExpanded ? (compact ? 10 : 12) : 0)
        .padding(.trailing, compact ? 0 : 2)
        .frame(height: compact ? 26 : 36)
        .frame(maxWidth: searchExpanded ? expandedMaxWidth : (compact ? 26 : 34))
        .animation(.easeInOut(duration: 0.2), value: searchExpanded)
        .glassSurface(in: Capsule(style: .continuous), interactive: false, fallbackFill: theme.field)
        .clipShape(Capsule(style: .continuous))
        .overlay(alignment: .top) {
            if isSuggestionPanelPresented {
                suggestionPanel
                    .offset(y: compact ? 36 : 46)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onChange(of: isSuggestionPanelPresented, initial: true) { _, presented in
            SearchOverlayScrollGate.setActive(presented, id: overlayGateID)
        }
        // Clicking anywhere outside the field (or its suggestions panel)
        // dismisses the suggestions and closes the search box.
        .background(
            OutsideClickMonitor(
                isActive: searchExpanded,
                extraBottomInset: dropdownEntries.isEmpty ? 0 : 420
            ) {
                closeSearch()
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === app.hostWindow else { return }
            if searchExpanded { closeSearch() }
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
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { note in
            // In minimal mode RootView owns the notification so it can first
            // reveal/mount the tab strip even when it is currently hidden.
            guard !compact, let window = note.object as? NSWindow, window === app.hostWindow else { return }
            openSearch()
        }
        .onChange(of: focusRequest) { _, newValue in
            // Request tokens increment upward; the reset back to zero after
            // closing must not immediately reopen the field.
            if compact, newValue > 0 { openSearch() }
        }
        .onAppear {
            if compact, focusRequest > 0 { openSearch() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dismissSearchFocus)) { note in
            guard let window = note.object as? NSWindow, window === app.hostWindow else { return }
            closeSearch()
        }
        .onChange(of: searchExpanded) { _, expanded in
            onActivityChange?(expanded)
        }
        .onChange(of: app.route) { _, _ in
            closeSearch()
        }
        .onChange(of: app.activeTabID) { _, _ in
            // Unsubmitted search text belongs to the tab where it was typed.
            if !boundApp.searchText.isEmpty { boundApp.searchText = "" }
            closeSearch()
        }
        .onDisappear {
            SearchOverlayScrollGate.setActive(false, id: overlayGateID)
            onActivityChange?(false)
        }
    }

    private var isSuggestionPanelPresented: Bool {
        searchFocused && interactionActive && !dropdownEntries.isEmpty
    }

    private var searchInputContent: some View {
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
                    if count > 0 {
                        let next = min(count - 1, selectedIndex + 1)
                        if next != selectedIndex {
                            scrollSelectedRow = true
                            selectedIndex = next
                        }
                    }
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    let next = max(-1, selectedIndex - 1)
                    if next != selectedIndex {
                        scrollSelectedRow = true
                        selectedIndex = next
                    }
                    return .handled
                }
                .onKeyPress(.escape) {
                    closeSearch()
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
        }
    }

    private func openSearch() {
        if !searchExpanded {
            withAnimation(.easeOut(duration: 0.2)) {
                searchExpanded = true
            }
        }
        interactionActive = true
        DispatchQueue.main.async {
            searchFocused = true
            scheduleSuggestions(app.searchText)
        }
    }

    private func closeSearch() {
        dismissSuggestions()
        guard searchExpanded else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            searchExpanded = false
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

    private var suggestionListHeight: CGFloat {
        let rowHeight: CGFloat = 33
        let footerHeight: CGFloat = (!isRecentMode && !dropdownEntries.isEmpty) ? 43 : 0
        let contentHeight = CGFloat(dropdownEntries.count) * rowHeight + footerHeight
        return min(max(33, contentHeight), 256)
    }

    private var suggestionPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isRecentMode ? "Recent searches" : "Suggestions")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 5)
            // Cap the panel to a scrollable list so long search histories stay
            // inside the hover/outside-click region and fit the minimum window.
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: dropdownEntries.count > 7) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(dropdownEntries.enumerated()), id: \.offset) { index, entry in
                        Button {
                            submit(entry)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isRecentMode ? "clock" : "magnifyingglass")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(index == selectedIndex ? theme.accent : theme.textTertiary)
                                    .frame(width: 16)
                                Text(entry)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(index == selectedIndex ? theme.accent.opacity(0.16) : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .onHover { hovering in
                            if hovering {
                                // Hover selection should never scroll rows under
                                // a stationary pointer; only keyboard arrows do.
                                scrollSelectedRow = false
                                selectedIndex = index
                            }
                        }
                    }
                    if !isRecentMode, !dropdownEntries.isEmpty {
                        DividerLine().padding(.vertical, 4)
                        Button {
                            // Run the query the user actually typed, not the
                            // first autocomplete suggestion.
                            submit(app.searchText)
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: suggestionListHeight)
                .onChange(of: selectedIndex) { _, index in
                    guard scrollSelectedRow else { return }
                    scrollSelectedRow = false
                    guard index >= 0 else { return }
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .glassSurface(
            in: RoundedRectangle(cornerRadius: 13, style: .continuous),
            interactive: false,
            fallbackFill: theme.card,
            fallbackStroke: theme.border,
            fallbackShadow: theme.shadow,
            fallbackShadowRadius: 22,
            fallbackShadowY: 10
        )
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
        if searchFocused { searchFocused = false }
        interactionActive = false
        withAnimation(.easeOut(duration: 0.2)) {
            searchExpanded = false
        }
        app.handleSearchSubmit(resolved)
    }
}

extension Route {
    var isSettingsRoute: Bool {
        if case .settings = self { return true }
        return false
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
        nonisolated(unsafe) private var monitor: Any?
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

/// Top-level application menu with a search field, recent searches, and live
/// YouTube suggestions (similar to the Help menu's search field).
@MainActor
final class SearchMenuController: NSObject, NSMenuDelegate, NSSearchFieldDelegate {
    private let app: AppState
    let menuItem = NSMenuItem(title: "Search", action: nil, keyEquivalent: "")
    private let menu = NSMenu(title: "Search")
    private let searchField = NSSearchField(frame: .zero)
    private let searchItem = NSMenuItem()
    private let separatorItem = NSMenuItem.separator()
    private var suggestionTask: Task<Void, Never>?
    private var suggestionGeneration = 0
    private var query = ""
    private var suggestions: [String] = []

    init(app: AppState) {
        self.app = app
        super.init()
        configureMenu()
    }

    deinit {
        suggestionTask?.cancel()
    }

    private func configureMenu() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 40))
        searchField.frame = NSRect(x: 10, y: 8, width: 300, height: 24)
        searchField.autoresizingMask = [.width]
        searchField.placeholderString = "Search YouTube"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        container.addSubview(searchField)

        searchItem.title = "Search"
        searchItem.view = container
        menu.addItem(searchItem)
        menu.addItem(separatorItem)
        menu.delegate = self
        menu.autoenablesItems = false
        rebuildMenu()
        menuItem.submenu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    func menuDidOpen(_ menu: NSMenu) {
        focusSearchField()
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.focusSearchField()
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        suggestionTask?.cancel()
        suggestionGeneration += 1
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.query = ""
            self.suggestions = []
            if !self.searchField.stringValue.isEmpty {
                self.searchField.stringValue = ""
            }
            self.rebuildMenu()
        }
    }

    private func focusSearchField() {
        guard let window = searchField.window else { return }
        window.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectedRange = NSRange(location: searchField.stringValue.utf16.count, length: 0)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        query = searchField.stringValue
        suggestions = []
        rebuildMenu()
        scheduleSuggestions(query)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitCurrent()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            menu.cancelTracking()
            return true
        }
        return false
    }

    private func scheduleSuggestions(_ raw: String) {
        suggestionTask?.cancel()
        suggestionGeneration += 1
        let generation = suggestionGeneration
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, InnerTubeParser.parseYouTubeURL(trimmed) == nil else {
            suggestionTask = nil
            return
        }
        // Menu tracking runs in a modal run-loop mode, so fetch off the main
        // actor and apply results through common run-loop modes.
        suggestionTask = Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let fetched = (try? await InnerTubeClient.shared.suggestions(trimmed)) ?? []
            guard !Task.isCancelled else { return }
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.suggestionGeneration == generation else { return }
                    self.suggestions = fetched
                    self.rebuildMenu()
                }
            }
        }
    }

    private func rebuildMenu() {
        while menu.items.count > 2 {
            menu.removeItem(at: menu.items.count - 1)
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let history = app.settings.data.searchHistoryEnabled
                ? Array(app.library.searchHistory.prefix(12))
                : []
            if history.isEmpty {
                addMessage(app.settings.data.searchHistoryEnabled ? "No recent searches" : "Search YouTube")
            } else {
                addHeader("Recent searches")
                for entry in history {
                    addAction(title: displayTitle(entry), fullTitle: entry, query: entry, symbol: "clock")
                }
            }
        } else {
            let usableSuggestions = suggestions.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !usableSuggestions.isEmpty {
                addHeader("Suggestions")
                for entry in usableSuggestions.prefix(10) {
                    addAction(title: displayTitle(entry), fullTitle: entry, query: entry, symbol: "magnifyingglass")
                }
                menu.addItem(.separator())
            }
            addAction(
                title: "Search for “\(displayTitle(trimmed))”",
                fullTitle: "Search for “\(trimmed)”",
                query: trimmed,
                symbol: "magnifyingglass"
            )
        }
        menu.update()
    }

    private func displayTitle(_ title: String, limit: Int = 42) -> String {
        let singleLine = title
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > limit else { return singleLine }
        let prefix = String(singleLine.prefix(limit - 1)).trimmingCharacters(in: .whitespaces)
        return prefix + "…"
    }

    private func addHeader(_ title: String) {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        item.isEnabled = false
        menu.addItem(item)
    }

    private func addMessage(_ title: String) {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ])
        item.isEnabled = false
        menu.addItem(item)
    }

    private func addAction(title: String, fullTitle: String, query: String, symbol: String) {
        let item = NSMenuItem(title: title, action: #selector(selectResult(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = query as NSString
        item.toolTip = fullTitle
        item.isEnabled = true
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            item.image = image
        }
        menu.addItem(item)
    }

    @objc private func selectResult(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSString else { return }
        submit(String(raw))
    }

    private func submitCurrent() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Return searches what the user typed; suggestions are chosen by
        // explicitly clicking one of the menu items below the field.
        submit(trimmed)
    }

    private func submit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        suggestionTask?.cancel()
        suggestionGeneration += 1
        menu.cancelTracking()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.query = ""
            self.suggestions = []
            self.searchField.stringValue = ""
            self.rebuildMenu()
            self.app.searchText = text
            self.app.handleSearchSubmit(text)
            MainWindowRouter.shared.openMainWindow()
        }
    }
}
