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

    static func isAvailable(tabCount: Int, isFullScreen: Bool) -> Bool {
        tabCount > 0 && !isFullScreen
    }

    static func isVisible(
        tabCount: Int,
        isFullScreen: Bool,
        isPointerInTopBand: Bool,
        isHomePage: Bool = false
    ) -> Bool {
        isAvailable(tabCount: tabCount, isFullScreen: isFullScreen) && (isPointerInTopBand || isHomePage)
    }

    /// The Home page keeps the tab strip visible at all times, so its content
    /// reserves the strip height instead of sitting underneath it.
    static func reservesContentSpace(isHomePage: Bool, isFullScreen: Bool) -> Bool {
        isHomePage && !isFullScreen
    }

    /// Hover band that keeps the strip revealed while the pointer travels from
    /// the title bar down onto the strip itself.
    static func hoverRevealedBand(restBand: CGFloat, topBarHeight: CGFloat, stripHeight: CGFloat = height) -> CGFloat {
        max(restBand, topBarHeight + stripHeight)
    }

    /// Fixed leading inset for the tab strip overlay. It reserves the sidebar's
    /// width regardless of whether the sidebar is currently shown, so switching
    /// between a page tab and a video tab (which auto-collapses the sidebar)
    /// never moves the pills.
    static func leadingInset(sidebarWidth: CGFloat) -> CGFloat {
        sidebarWidth
    }

    /// Leading offset of the pill content within the window.
    static func contentLeadingOffset(sidebarWidth: CGFloat) -> CGFloat {
        leadingInset(sidebarWidth: sidebarWidth) + horizontalPadding
    }
}
