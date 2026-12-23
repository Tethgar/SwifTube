import SwiftUI

enum SidebarLayout {
    static let iconsOnlyWidth: CGFloat = 80
    static let iconButtonSize: CGFloat = 40
    static let minimalWidth: CGFloat = 204
    static let regularWidth: CGFloat = 226

    static func width(for data: AppSettingsData) -> CGFloat {
        if data.sidebarIconsOnly { return iconsOnlyWidth }
        return data.isMinimalTitleBar ? minimalWidth : regularWidth
    }
}

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    private var compactHeader: Bool {
        app.settings.data.compactTitleBarHeight
    }

    private var iconsOnly: Bool {
        app.settings.data.sidebarIconsOnly
    }

    private var sidebarWidth: CGFloat {
        SidebarLayout.width(for: app.settings.data)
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
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            if !iconsOnly {
                DividerLine().padding(.horizontal, 14)
            }
            SidebarRow(symbol: "gearshape", title: "Settings", selected: app.route.isSettings, iconsOnly: iconsOnly) {
                if case .settings(let section) = app.route {
                    app.goRoot(.settings(section))
                } else {
                    app.goRoot(.settings(.general))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .frame(width: sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.sidebar)
        .overlay(alignment: .trailing) {
            if !iconsOnly {
                Rectangle().fill(theme.hairline).frame(width: 1)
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
                    .fill(selected ? theme.selected : (hovering ? theme.hover : Color.clear))
            )
            .frame(maxWidth: iconsOnly ? .infinity : nil)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
