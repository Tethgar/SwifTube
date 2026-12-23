import SwiftUI

enum SidebarLayout {
    static let iconsOnlyWidth: CGFloat = 80
    static let iconButtonSize: CGFloat = 40
    static let iconsOnlyHorizontalPadding: CGFloat = 10
    static let iconsOnlyRowWidth = iconsOnlyWidth - iconsOnlyHorizontalPadding * 2
    static let minimalWidth: CGFloat = 204
    static let regularWidth: CGFloat = 226

    static func width(for data: AppSettingsData) -> CGFloat {
        if data.sidebarIconsOnly { return iconsOnlyWidth }
        return data.isMinimalTitleBar ? minimalWidth : regularWidth
    }

    /// Leading/trailing padding for icons-only rows. Their 40pt icon button is
    /// centered inside an `iconsOnlyRowWidth` row; shifting the row's padding
    /// centers that icon column vertically beneath the yellow traffic light
    /// instead of merely centering it in the 80pt sidebar.
    static func iconsOnlyRowPadding(for data: AppSettingsData,
                                    isWindowFullScreen: Bool = false) -> (leading: CGFloat, trailing: CGFloat) {
        let centerX = AppWindowMetrics.trafficLightCenterX(for: data, isWindowFullScreen: isWindowFullScreen)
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
    static var defaultValue: SidebarHoverLabelState?

    static func reduce(value: inout SidebarHoverLabelState?, nextValue: () -> SidebarHoverLabelState?) {
        value = nextValue() ?? value
    }
}

struct SidebarView: View {
    var isWindowFullScreen = false
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hoveredLabel: SidebarHoverLabelState?

    private var compactHeader: Bool {
        app.settings.data.compactTitleBarHeight
    }

    private var iconsOnly: Bool {
        app.settings.data.sidebarIconsOnly
    }

    private var sidebarWidth: CGFloat {
        SidebarLayout.width(for: app.settings.data)
    }

    private var rowLeadingPadding: CGFloat {
        iconsOnly
            ? SidebarLayout.iconsOnlyRowPadding(for: app.settings.data, isWindowFullScreen: isWindowFullScreen).leading
            : 10
    }

    private var rowTrailingPadding: CGFloat {
        iconsOnly
            ? SidebarLayout.iconsOnlyRowPadding(for: app.settings.data, isWindowFullScreen: isWindowFullScreen).trailing
            : 10
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sits beside the titlebar traffic lights (revealed on hover in
            // minimal mode), aligned with the top-bar buttons.
            if app.settings.data.isMinimalTitleBar {
                // Keep the first sidebar row aligned with the Home category
                // pills below the always-visible tab strip.
                Color.clear.frame(height: 40)
            } else {
                Group {
                    if app.settings.data.hideBranding || iconsOnly {
                        Color.clear.frame(height: 32)
                    } else {
                        BrandHomeButton(iconSize: 16)
                            .fixedSize()
                            .frame(height: 32)
                            .padding(.leading, 92)
                            .padding(.trailing, 8)
                    }
                }
                .padding(.top, compactHeader ? 2 : 10)
                .padding(.bottom, compactHeader ? 12 : 20)
            }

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
                    if let watchLater = app.library.watchLaterID {
                        SidebarRow(symbol: "clock", title: "Watch later", selected: app.route == .localPlaylist(watchLater), iconsOnly: iconsOnly) {
                            app.goRoot(.localPlaylist(watchLater))
                        }
                    }
                    if let favorites = app.library.favoritesID {
                        SidebarRow(symbol: "hand.thumbsup", title: "Favorites", selected: app.route == .localPlaylist(favorites), iconsOnly: iconsOnly) {
                            app.goRoot(.localPlaylist(favorites))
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
