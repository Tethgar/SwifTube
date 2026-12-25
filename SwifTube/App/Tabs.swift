import Foundation
import SwiftUI

/// One browser-style tab: its own navigation history and cached page title.
/// Everything else (settings, sidebar, player) is shared app state.
struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    var path: [Route]
    var forwardStack: [Route]
    var cachedTitle: String?

    init(
        id: UUID = UUID(),
        path: [Route] = [.home],
        forwardStack: [Route] = [],
        cachedTitle: String? = nil
    ) {
        self.id = id
        self.path = path
        self.forwardStack = forwardStack
        self.cachedTitle = cachedTitle
    }

    var route: Route { path.last ?? .home }
    var canGoBack: Bool { !path.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var displayTitle: String { TabTitleFormatter.title(for: route, cached: cachedTitle) }

    var backTarget: Route? {
        guard path.last != nil else { return nil }
        return path.count >= 2 ? path[path.count - 2] : .home
    }

    var forwardTarget: Route? { forwardStack.last }

    /// Last route in this tab's history that can show the floating mini
    /// player. Watch-to-watch navigation (related videos) can leave several
    /// trailing player routes; minimizing must skip all of them.
    var miniPlayerLandingRoute: Route? {
        path.last { !$0.isWatchRoute && !$0.isShortsRoute }
    }

    mutating func popToMiniPlayerLandingRoute() {
        guard let index = path.lastIndex(where: { !$0.isWatchRoute && !$0.isShortsRoute }) else { return }
        let skipped = Array(path[(index + 1)...])
        path = Array(path.prefix(index + 1))
        // Preserve browser-style Forward history through the skipped player
        // routes (Forward first returns to the nearest skipped page).
        forwardStack.append(contentsOf: skipped.reversed())
        cachedTitle = nil
    }

    mutating func push(_ route: Route, title: String? = nil) {
        forwardStack.removeAll()
        if path.count > 100 { path.removeFirst(path.count - 100) }
        path.append(route)
        cachedTitle = title
    }

    mutating func replaceTop(_ route: Route, title: String? = nil) {
        if path.isEmpty { path = [route] } else { path[path.count - 1] = route }
        cachedTitle = title
    }

    mutating func goRoot(_ route: Route) {
        forwardStack.removeAll()
        path = [route]
        cachedTitle = nil
    }

    mutating func goBack() {
        guard let current = path.last else { return }
        path.removeLast()
        forwardStack.append(current)
        cachedTitle = nil
    }

    mutating func goForward() {
        guard let next = forwardStack.popLast() else { return }
        path.append(next)
        cachedTitle = nil
    }
}

enum TabClosePolicy {
    /// Index in the remaining array that should become active after closing
    /// the tab at `index` in an array of `count` tabs; nil when it is the last tab.
    static func selectionAfterClosing(index: Int, count: Int) -> Int? {
        guard count > 1, index >= 0, index < count else { return nil }
        return min(index, count - 2)
    }
}

enum TabTitleFormatter {
    static func title(for route: Route, cached: String?) -> String {
        if let cached {
            let trimmed = cached.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        switch route {
        case .home:
            return "Home"
        case .explore(let category):
            return category.name
        case .shorts:
            return "Shorts"
        case .subscriptions:
            return "Subscriptions"
        case .history:
            return "History"
        case .playlists:
            return "Playlists"
        case .localPlaylist:
            return "Playlist"
        case .downloads:
            return "Downloads"
        case .settings(let section):
            return section.title
        case .watch:
            return "Watch"
        case .channel:
            return "Channel"
        case .remotePlaylist:
            return "Playlist"
        case .search(let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Search" : "Search: \(trimmed)"
        }
    }
}

enum TabStripVisibility {
    static let height: CGFloat = 36
    static let horizontalPadding: CGFloat = 8
    static let topPadding: CGFloat = 8
    static let itemSpacing: CGFloat = 4

    static func isAvailable(tabCount: Int, isFullScreen: Bool) -> Bool {
        tabCount > 0 && !isFullScreen
    }

    static func isVisible(
        tabCount: Int,
        isFullScreen: Bool,
        isPointerInTopBand: Bool,
        isHomePage: Bool = false
    ) -> Bool {
        guard isAvailable(tabCount: tabCount, isFullScreen: isFullScreen) else { return false }
        if isPointerInTopBand { return true }
        // Home reveals the full tab strip permanently only when there are
        // tabs to show. A lone tab's bubble is hidden, so its new-tab button
        // waits for the top-band hover like every other single-tab page.
        return isHomePage && tabCount > 1
    }

    /// With only one tab open (on any page), hide its bubble; the new-tab
    /// button takes its leading slot beside the traffic lights instead.
    static func hidesSingleTab(tabCount: Int) -> Bool {
        tabCount == 1
    }

    /// Hover band that keeps the strip revealed while the pointer travels from
    /// the title bar down onto the strip itself.
    static func hoverRevealedBand(restBand: CGFloat, topBarHeight: CGFloat, stripHeight: CGFloat = height) -> CGFloat {
        max(restBand, topBarHeight + stripHeight)
    }

    /// Fixed inset that starts the tab bubbles just to the right of the
    /// traffic lights, independent of sidebar width or visibility. Switching
    /// pages, sidebar modes or full-screen state never moves the pills.
    static let trafficLightLeadingInset: CGFloat = 80

    static func leadingInset(sidebarWidth: CGFloat) -> CGFloat {
        trafficLightLeadingInset
    }

    /// Leading offset of the pill content within the window.
    static func contentLeadingOffset(sidebarWidth: CGFloat) -> CGFloat {
        trafficLightLeadingInset + horizontalPadding
    }
}

// MARK: - Per-tab scroll position

/// Identifies a saved scroll offset within one tab and one route of its
/// navigation stack.
struct TabScrollKey: Hashable {
    let tabID: UUID
    let route: Route
}

/// In-memory scroll offsets remembered for each tab and route. Not observable:
/// updates happen on every scroll tick and should not invalidate SwiftUI views.
@MainActor
final class TabScrollMemory {
    private var offsets: [TabScrollKey: CGFloat] = [:]

    func offset(for key: TabScrollKey) -> CGFloat {
        offsets[key] ?? 0
    }

    func setOffset(_ offset: CGFloat, for key: TabScrollKey) {
        guard offset.isFinite else { return }
        offsets[key] = max(0, offset)
    }

    func removeTab(_ id: UUID) {
        offsets = offsets.filter { $0.key.tabID != id }
    }

    func removeOffsets(for route: Route) {
        offsets = offsets.filter { $0.key.route != route }
    }
}

private struct TabScrollTabIDKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var tabScrollTabID: UUID? {
        get { self[TabScrollTabIDKey.self] }
        set { self[TabScrollTabIDKey.self] = newValue }
    }
}

extension View {
    /// Remembers the vertical scroll offset of a route for the active tab and
    /// restores it when that tab's view is recreated after a tab switch.
    /// Apply to the top-level content inside a vertical `ScrollView`.
    func preserveTabScrollPosition(_ route: Route) -> some View {
        modifier(TabScrollPositionModifier(route: route))
    }
}

private struct TabScrollPositionModifier: ViewModifier {
    @Environment(AppState.self) private var app
    @Environment(\.tabScrollTabID) private var tabID
    let route: Route

    func body(content: Content) -> some View {
        content.background(
            TabScrollKeeper(
                key: tabID.map { TabScrollKey(tabID: $0, route: route) },
                memory: app.tabScrollMemory
            )
        )
    }
}

/// Bounds of a vertical `NSScrollView` expressed in both raw clip-origin
/// coordinates and normalized (top = 0) scroll offsets.
struct TabScrollRange: Equatable {
    let minimumRawY: CGFloat
    let maximumRawY: CGFloat

    init(documentHeight: CGFloat, viewportHeight: CGFloat,
         topInset: CGFloat = 0, bottomInset: CGFloat = 0) {
        let top = max(0, topInset.isFinite ? topInset : 0)
        let bottom = max(0, bottomInset.isFinite ? bottomInset : 0)
        let minY = -top
        let maxY = max(minY, documentHeight - viewportHeight + bottom)
        self.minimumRawY = minY
        self.maximumRawY = maxY
    }

    var maxOffset: CGFloat { max(0, maximumRawY - minimumRawY) }

    func normalizedOffset(forRawY rawY: CGFloat) -> CGFloat {
        let value = rawY.isFinite ? rawY : minimumRawY
        return min(max(0, value - minimumRawY), maxOffset)
    }

    func rawOffset(forNormalized offset: CGFloat) -> CGFloat {
        let value = offset.isFinite ? offset : 0
        return minimumRawY + min(max(0, value), maxOffset)
    }

    func canReach(_ target: CGFloat) -> Bool {
        target.isFinite && target <= maxOffset + 1.0
    }

    func isReached(_ target: CGFloat, rawY: CGFloat) -> Bool {
        canReach(target) && abs(rawY - rawOffset(forNormalized: target)) <= 1.5
    }
}

/// Bridges SwiftUI's `ScrollView` to its underlying `NSScrollView` so the
/// vertical offset can be saved while browsing and restored after the route
/// view is recreated. The view is hit-test transparent and never changes layout.
private struct TabScrollKeeper: NSViewRepresentable {
    let key: TabScrollKey?
    let memory: TabScrollMemory

    func makeCoordinator() -> Coordinator {
        Coordinator(key: key, memory: memory)
    }

    func makeNSView(context: Context) -> KeeperView {
        let view = KeeperView()
        context.coordinator.connect(to: view)
        return view
    }

    func updateNSView(_ nsView: KeeperView, context: Context) {
        context.coordinator.update(key: key, memory: memory)
    }

    static func dismantleNSView(_ nsView: KeeperView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class KeeperView: NSView {
        var onWindowChange: (() -> Void)?
        var onWindowWillClose: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { onWindowWillClose?() }
        }
    }

    @MainActor
    final class Coordinator {
        private weak var view: KeeperView?
        private weak var scrollView: NSScrollView?
        private weak var clipView: NSClipView?
        private weak var documentView: NSView?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var key: TabScrollKey?
        private weak var memory: TabScrollMemory?

        /// Non-nil while a saved offset is still being restored. Kept until
        /// the content grows tall enough to reach it, or until the user takes
        /// over scrolling. Never overwritten by partial loading positions.
        private var pendingRestoreTarget: CGFloat?
        private var isApplyingRestore = false
        private var isDetached = false
        private var savedOffset: CGFloat = 0
        private var pendingReapplyScheduled = false
        private var connectRetries = 0
        private var lastRestoreRawY: CGFloat?
        private var lastRestoreDocumentHeight: CGFloat = 0
        private var layoutChangedSinceApply = false
        private var isConfirmingReached = false
        private var restoreGeneration = 0

        init(key: TabScrollKey?, memory: TabScrollMemory) {
            self.key = key
            self.memory = memory
        }

        func connect(to view: KeeperView) {
            self.view = view
            view.onWindowChange = { [weak self] in
                MainActor.assumeIsolated { self?.viewDidMoveToWindow() }
            }
            view.onWindowWillClose = { [weak self] in
                MainActor.assumeIsolated { self?.viewWillLeaveWindow() }
            }
            viewDidMoveToWindow()
        }

        func update(key: TabScrollKey?, memory: TabScrollMemory) {
            self.memory = memory
            if key != self.key {
                // `routeContent` is keyed by `activeTabID`. During a tab switch
                // SwiftUI can deliver the new environment tab ID to the old
                // view just before dismantling it; never rebind that keeper to
                // the incoming tab (which would corrupt its saved offset).
                let tabChanged = self.key != nil && key != nil && self.key?.tabID != key?.tabID
                if !tabChanged {
                    // Leave the old route's saved target intact if it is still
                    // pending; a partial loading offset must not replace it.
                    if pendingRestoreTarget == nil { saveCurrentOffset() }
                    cancelPendingRestore()
                    self.key = key
                    beginRestoreIfConnected()
                }
            } else if pendingRestoreTarget != nil {
                applyPendingRestoreIfNeeded()
            }
            if view?.window != nil,
               scrollView == nil || scrollView?.window == nil || observers.isEmpty {
                connectToScrollViewIfNeeded()
            } else if let scrollView, view?.window != nil {
                if scrollView.documentView !== documentView
                    || scrollView.contentView !== clipView {
                    connectToScrollViewIfNeeded()
                }
            }
        }

        func detach() {
            if pendingRestoreTarget == nil { saveCurrentOffset() }
            cancelPendingRestore()
            isDetached = true
            removeObservers()
            scrollView = nil
            clipView = nil
            documentView = nil
        }

        private func viewDidMoveToWindow() {
            guard let view, view.window != nil else { return }
            isDetached = false
            connectRetries = 0
            connectToScrollViewIfNeeded()
        }

        private func viewWillLeaveWindow() {
            if pendingRestoreTarget == nil { saveCurrentOffset() }
            cancelPendingRestore()
            isDetached = true
            removeObservers()
            scrollView = nil
            clipView = nil
            documentView = nil
        }

        private func connectToScrollViewIfNeeded() {
            guard !isDetached, let view, view.window != nil else { return }
            guard let newScrollView = view.enclosingScrollView else {
                // SwiftUI may insert the background before the enclosing scroll
                // view is attached; retry briefly on the next run loop.
                if connectRetries < 3 {
                    connectRetries += 1
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated { self?.connectToScrollViewIfNeeded() }
                    }
                }
                return
            }
            let newClip = newScrollView.contentView
            let newDocument = newScrollView.documentView
            if newScrollView !== scrollView
                || newClip !== clipView
                || newDocument !== documentView
                || observers.isEmpty {
                attach(to: newScrollView, clip: newClip, document: newDocument)
            }
        }

        private func attach(to scrollView: NSScrollView, clip: NSClipView, document: NSView?) {
            removeObservers()
            cancelPendingRestore()
            self.scrollView = scrollView
            self.clipView = clip
            self.documentView = document

            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            document?.postsFrameChangedNotifications = true
            scrollView.postsFrameChangedNotifications = true

            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.clipBoundsDidChange() }
            })
            for name in [NSScrollView.willStartLiveScrollNotification,
                         NSScrollView.didLiveScrollNotification] {
                observers.append(center.addObserver(
                    forName: name,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.userDidScroll() }
                })
            }
            for target in [clip, document, scrollView].compactMap({ $0 }) {
                observers.append(center.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: target,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.layoutDidChange() }
                })
            }
            beginRestoreIfConnected()
        }

        private func removeObservers() {
            let center = NotificationCenter.default
            observers.forEach(center.removeObserver)
            observers.removeAll()
        }

        private var scrollRange: TabScrollRange? {
            guard let scrollView, let clipView else { return nil }
            let documentHeight = scrollView.documentView?.frame.height ?? 0
            let clipInsets = clipView.contentInsets
            let scrollInsets = scrollView.contentInsets
            return TabScrollRange(
                documentHeight: documentHeight,
                viewportHeight: clipView.bounds.height,
                topInset: max(clipInsets.top, scrollInsets.top),
                bottomInset: max(clipInsets.bottom, scrollInsets.bottom)
            )
        }

        private static let restoreTimeout: TimeInterval = 2.0

        private func beginRestoreIfConnected() {
            guard let key, let memory, clipView != nil, scrollView != nil else { return }
            cancelPendingRestore()
            let saved = max(0, memory.offset(for: key))
            savedOffset = saved
            pendingRestoreTarget = saved
            let generation = restoreGeneration
            // Never let a restore target that cannot be reached (for example
            // because the new feed is still growing) hold the page hostage and
            // snap back every layout change. Release it after a short timeout.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreTimeout) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isDetached,
                          self.restoreGeneration == generation,
                          self.pendingRestoreTarget != nil else { return }
                    self.cancelPendingRestore()
                }
            }
            applyPendingRestoreIfNeeded()
        }

        private func cancelPendingRestore() {
            restoreGeneration += 1
            pendingRestoreTarget = nil
            isConfirmingReached = false
            lastRestoreRawY = nil
            lastRestoreDocumentHeight = 0
            layoutChangedSinceApply = false
        }

        private func finishPendingRestore(target: CGFloat) {
            restoreGeneration += 1
            pendingRestoreTarget = nil
            isConfirmingReached = false
            lastRestoreRawY = nil
            layoutChangedSinceApply = false
            savedOffset = target
        }

        private func applyPendingRestoreIfNeeded() {
            guard let target = pendingRestoreTarget, !isApplyingRestore,
                  let clipView, let scrollView, let view, view.window != nil,
                  let range = scrollRange else { return }

            isApplyingRestore = true
            defer { isApplyingRestore = false }

            let desiredRawY = range.rawOffset(forNormalized: target)
            if abs(clipView.bounds.origin.y - desiredRawY) > 0.5 {
                clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: desiredRawY))
                scrollView.reflectScrolledClipView(clipView)
            }
            let reachedRawY = clipView.bounds.origin.y
            lastRestoreRawY = reachedRawY
            lastRestoreDocumentHeight = scrollView.documentView?.frame.height ?? 0
            layoutChangedSinceApply = false

            if range.isReached(target, rawY: reachedRawY) {
                // Confirm on the next run-loop turn so a first-layout reset by
                // SwiftUI can still be repaired before we commit.
                isConfirmingReached = true
                let generation = restoreGeneration
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.restoreGeneration == generation,
                              self.pendingRestoreTarget == target,
                              !self.isDetached else { return }
                        self.isConfirmingReached = false
                        guard let clip = self.clipView, let range = self.scrollRange,
                              range.isReached(target, rawY: clip.bounds.origin.y) else {
                            self.applyPendingRestoreIfNeeded()
                            return
                        }
                        self.finishPendingRestore(target: target)
                    }
                }
            } else {
                isConfirmingReached = false
            }
        }

        private func userDidScroll() {
            guard pendingRestoreTarget != nil else { return }
            cancelPendingRestore()
            saveCurrentOffset()
        }

        private func clipBoundsDidChange() {
            guard !isDetached, let view, view.window != nil, !isApplyingRestore else { return }
            guard pendingRestoreTarget != nil else {
                saveCurrentOffset()
                return
            }
            if isConfirmingReached {
                schedulePendingReapply()
                return
            }
            let currentRawY = clipView?.bounds.origin.y ?? 0
            let currentDocumentHeight = documentView?.frame.height ?? 0
            let layoutChanged = layoutChangedSinceApply
                || abs(currentDocumentHeight - lastRestoreDocumentHeight) > 0.5
            let moved = lastRestoreRawY.map { abs(currentRawY - $0) > 1.5 } ?? false
            if layoutChanged {
                schedulePendingReapply()
            } else if moved {
                // A non-layout bounds change while a target is pending is an
                // external scroll (keyboard, accessibility, ScrollViewReader):
                // let the user's position win instead of snapping back.
                cancelPendingRestore()
                saveCurrentOffset()
            }
        }

        private func schedulePendingReapply() {
            guard !pendingReapplyScheduled else { return }
            pendingReapplyScheduled = true
            let generation = restoreGeneration
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingReapplyScheduled = false
                    guard self.pendingRestoreTarget != nil, !self.isDetached,
                          self.restoreGeneration == generation else { return }
                    self.applyPendingRestoreIfNeeded()
                }
            }
        }

        private func layoutDidChange() {
            guard pendingRestoreTarget != nil, !isDetached else { return }
            layoutChangedSinceApply = true
            applyPendingRestoreIfNeeded()
        }

        private func saveCurrentOffset() {
            guard !isDetached, pendingRestoreTarget == nil, let key, let memory,
                  let clipView, let scrollView, scrollView.window != nil,
                  let range = scrollRange else { return }
            let offset = range.normalizedOffset(forRawY: clipView.bounds.origin.y)
            if abs(offset - savedOffset) > 0.5 {
                savedOffset = offset
                memory.setOffset(offset, for: key)
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
