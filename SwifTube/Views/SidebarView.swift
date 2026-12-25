import SwiftUI

enum SidebarLayout {
    static let iconsOnlyWidth: CGFloat = 80
    static let iconButtonSize: CGFloat = 40
    /// Top of the scrollable row stack. Putting the 40pt first icon row's
    /// center at 62pt matches the Home category pills (44pt content inset +
    /// 36pt chip bar) so the Home icon and the chip labels share a center line.
    static let rowsTop: CGFloat = 42
    static let iconsOnlyHorizontalPadding: CGFloat = 10
    static let iconsOnlyRowWidth = iconsOnlyWidth - iconsOnlyHorizontalPadding * 2
    static let minimalWidth: CGFloat = 204

    static func width(for data: AppSettingsData) -> CGFloat {
        data.sidebarIconsOnly ? iconsOnlyWidth : minimalWidth
    }

    /// Leading/trailing padding for icons-only rows. Their 40pt icon button is
    /// centered inside an `iconsOnlyRowWidth` row; shifting the row's padding
    /// centers that icon column vertically beneath the yellow traffic light
    /// instead of merely centering it in the 80pt sidebar.
    static func iconsOnlyRowPadding(isWindowFullScreen: Bool = false) -> (leading: CGFloat, trailing: CGFloat) {
        let centerX = AppWindowMetrics.trafficLightCenterX(isWindowFullScreen: isWindowFullScreen)
        let total = iconsOnlyHorizontalPadding * 2
        let leading = min(total, max(0, centerX - iconsOnlyRowWidth / 2))
        return (leading, total - leading)
    }
}

private struct SidebarHoverLabelState: Equatable {
    let title: String
    let selected: Bool
    let frame: CGRect
}

private struct SidebarHoverLabelPreferenceKey: PreferenceKey {
    static let defaultValue: SidebarHoverLabelState? = nil

    static func reduce(value: inout SidebarHoverLabelState?, nextValue: () -> SidebarHoverLabelState?) {
        value = nextValue() ?? value
    }
}

struct SidebarView: View {
    var isWindowFullScreen = false
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hoveredLabel: SidebarHoverLabelState?

    private var iconsOnly: Bool {
        app.settings.data.sidebarIconsOnly
    }

    private var sidebarWidth: CGFloat {
        SidebarLayout.width(for: app.settings.data)
    }

    private var rowLeadingPadding: CGFloat {
        iconsOnly
            ? SidebarLayout.iconsOnlyRowPadding(isWindowFullScreen: isWindowFullScreen).leading
            : 10
    }

    private var rowTrailingPadding: CGFloat {
        iconsOnly
            ? SidebarLayout.iconsOnlyRowPadding(isWindowFullScreen: isWindowFullScreen).trailing
            : 10
    }

    private var watchLaterRoute: Route? {
        AccountPlaylistShortcut.watchLaterRoute(
            signedIn: app.account.isSignedIn,
            localPlaylistID: app.library.watchLaterID
        )
    }

    private var isWatchLaterSelected: Bool {
        if app.route == watchLaterRoute { return true }
        guard app.account.isSignedIn,
              let local = app.library.watchLaterID else { return false }
        return app.route == .localPlaylist(local)
    }

    private var favoritesRoute: Route? {
        if app.account.isSignedIn,
           let id = AccountPlaylistShortcut.favoritesID(in: app.account.cachedAccountPlaylists) {
            return .remotePlaylist(playlistID: id)
        }
        return app.library.favoritesID.map { .localPlaylist($0) }
    }

    private func openFavorites() {
        if app.account.isSignedIn,
           app.account.cachedAccountPlaylists.isEmpty,
           AccountPlaylistShortcut.favoritesID(in: app.account.cachedAccountPlaylists) == nil {
            let localID = app.library.favoritesID
            if let localID {
                app.goRoot(.localPlaylist(localID))
            }
            Task { @MainActor in
                await app.account.refreshAccountPlaylistsIfNeeded()
                guard app.account.isSignedIn,
                      let localID,
                      app.route == .localPlaylist(localID),
                      let remoteID = AccountPlaylistShortcut.favoritesID(in: app.account.cachedAccountPlaylists)
                else { return }
                app.goRoot(.remotePlaylist(playlistID: remoteID))
            }
            return
        }
        openFavoritesRoute()
    }

    private func openFavoritesRoute() {
        if let id = AccountPlaylistShortcut.favoritesID(in: app.account.cachedAccountPlaylists) {
            app.goRoot(.remotePlaylist(playlistID: id))
        } else if let local = app.library.favoritesID {
            app.goRoot(.localPlaylist(local))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sits beside the titlebar traffic lights, aligned with the Home
            // category pills below the always-visible tab strip.
            Color.clear.frame(height: SidebarLayout.rowsTop)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    SidebarRow(symbol: "house", title: "Home", selected: app.route == .home, iconsOnly: iconsOnly) {
                        app.goRoot(.home)
                    }
                    if !app.settings.data.hideShorts {
                        SidebarRow(symbol: "bolt.fill", title: "Shorts", selected: app.route == .shorts, iconsOnly: iconsOnly) {
                            app.goRoot(.shorts)
                        }
                    }
                    SidebarRow(symbol: "play.rectangle.on.rectangle", title: "Subscriptions", selected: app.route == .subscriptions, iconsOnly: iconsOnly) {
                        app.goRoot(.subscriptions)
                    }

                    if !iconsOnly { SidebarSectionLabel(title: "You") }
                    SidebarRow(symbol: "clock.arrow.circlepath", title: "History", selected: app.route == .history, iconsOnly: iconsOnly) {
                        app.goRoot(.history)
                    }
                    SidebarRow(symbol: "list.bullet.rectangle", title: "Playlists", selected: app.route == .playlists, iconsOnly: iconsOnly) {
                        app.goRoot(.playlists)
                    }
                    if let watchLater = watchLaterRoute {
                        SidebarRow(symbol: "clock", title: "Watch later", selected: isWatchLaterSelected, iconsOnly: iconsOnly) {
                            app.goRoot(watchLater)
                        }
                    }
                    if let favorites = favoritesRoute {
                        SidebarRow(symbol: "hand.thumbsup", title: "Favorites", selected: app.route == favorites, iconsOnly: iconsOnly) {
                            openFavorites()
                        }
                    }
                    SidebarRow(symbol: "arrow.down.circle", title: "Downloads", selected: app.route == .downloads, iconsOnly: iconsOnly) {
                        app.goRoot(.downloads)
                    }

                    if !iconsOnly { SidebarSectionLabel(title: "Explore") }
                    ForEach(ExploreCategory.all) { category in
                        SidebarRow(symbol: category.symbol, title: category.name, selected: app.route == .explore(category), iconsOnly: iconsOnly) {
                            app.goRoot(.explore(category))
                        }
                    }
                }
                .padding(.leading, rowLeadingPadding)
                .padding(.trailing, rowTrailingPadding)
                .padding(.bottom, 12)
            }
            .softVerticalScrollEdges()
            .scrollBounceBehavior(.basedOnSize)

            SidebarRow(symbol: "gearshape", title: "Settings", selected: app.route.isSettings, iconsOnly: iconsOnly) {
                if case .settings(let section) = app.route {
                    app.goRoot(.settings(section))
                } else {
                    app.goRoot(.settings(.general))
                }
            }
            .padding(.leading, rowLeadingPadding)
            .padding(.trailing, rowTrailingPadding)
            .padding(.vertical, 10)
        }
        .frame(width: sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.sidebar)
        .coordinateSpace(name: "sidebarRoot")
        .onPreferenceChange(SidebarHoverLabelPreferenceKey.self) { state in
            guard state != hoveredLabel else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                hoveredLabel = state
            }
        }
        .overlay(alignment: .topLeading) {
            if iconsOnly, let label = hoveredLabel {
                SidebarHoverPopout(title: label.title, selected: label.selected, theme: theme)
                    .id(label.title)
                    .offset(
                        x: label.frame.maxX + 6,
                        y: label.frame.midY - SidebarHoverPopout.height / 2
                    )
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .opacity
                        )
                    )
                    .allowsHitTesting(false)
                    .zIndex(100)
            }
        }
        .ignoresSafeArea()
        .task(id: app.account.isSignedIn ? (app.account.accountKey ?? "account") : "guest") {
            await app.account.refreshAccountPlaylistsIfNeeded()
        }
    }
}

private extension Route {
    var isSettings: Bool {
        if case .settings = self { return true }
        return false
    }
}

struct SidebarSectionLabel: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(theme.textSecondary)
            .padding(.leading, 12)
            .padding(.top, 16)
            .padding(.bottom, 5)
    }
}

struct SidebarRow: View {
    let symbol: String
    let title: String
    var selected = false
    var iconsOnly = false
    var action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if iconsOnly {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                        .frame(width: SidebarLayout.iconButtonSize, height: SidebarLayout.iconButtonSize)
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                            .frame(width: 22)
                        Text(title)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.clear : (hovering ? theme.hover : Color.clear))
            )
            .glassSurface(
                in: RoundedRectangle(cornerRadius: 9, style: .continuous),
                tint: selected ? theme.neutralGlassTint : nil,
                interactive: selected,
                active: selected,
                fallbackFill: theme.selected
            )
            .frame(maxWidth: iconsOnly ? .infinity : nil)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: SidebarHoverLabelPreferenceKey.self,
                    value: iconsOnly && hovering
                        ? SidebarHoverLabelState(
                            title: title,
                            selected: selected,
                            frame: proxy.frame(in: .named("sidebarRoot"))
                        )
                        : nil
                )
            }
        )
        .onHover { hovering = $0 }
        .modifier(SidebarRowHelp(title: iconsOnly ? nil : title))
        .accessibilityLabel(title)
    }
}

private struct SidebarRowHelp: ViewModifier {
    let title: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let title {
            content.help(title)
        } else {
            content
        }
    }
}

private struct SidebarHoverPopout: View {
    static let height: CGFloat = 26

    let title: String
    let selected: Bool
    let theme: Theme

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(height: Self.height)
            .glassSurface(
                in: Capsule(style: .continuous),
                interactive: false,
                fallbackFill: theme.elevated,
                fallbackStroke: theme.border,
                fallbackShadow: theme.shadow,
                fallbackShadowRadius: 12,
                fallbackShadowY: 4
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(selected ? theme.accent.opacity(0.4) : Color.clear, lineWidth: 1)
            )
    }
}
