import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sits beside the always-visible traffic lights in the titlebar,
            // centered vertically with the top-bar buttons.
            BrandHomeButton(iconSize: 16)
                .fixedSize()
                .frame(height: 32)
                .padding(.top, 10)
                .padding(.leading, 92)
                .padding(.trailing, 8)
                .padding(.bottom, 20)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    SidebarRow(symbol: "house", title: "Home", selected: app.route == .home) {
                        app.goRoot(.home)
                    }
                    if !app.settings.data.hideShorts {
                        SidebarRow(symbol: "bolt.fill", title: "Shorts", selected: app.route == .shorts) {
                            app.goRoot(.shorts)
                        }
                    }
                    SidebarRow(symbol: "play.rectangle.on.rectangle", title: "Subscriptions", selected: app.route == .subscriptions) {
                        app.goRoot(.subscriptions)
                    }

                    SidebarSectionLabel(title: "You")
                    SidebarRow(symbol: "clock.arrow.circlepath", title: "History", selected: app.route == .history) {
                        app.goRoot(.history)
                    }
                    SidebarRow(symbol: "list.bullet.rectangle", title: "Playlists", selected: app.route == .playlists) {
                        app.goRoot(.playlists)
                    }
                    if let watchLater = app.library.watchLaterID {
                        SidebarRow(symbol: "clock", title: "Watch later", selected: app.route == .localPlaylist(watchLater)) {
                            app.goRoot(.localPlaylist(watchLater))
                        }
                    }
                    if let favorites = app.library.favoritesID {
                        SidebarRow(symbol: "hand.thumbsup", title: "Favorites", selected: app.route == .localPlaylist(favorites)) {
                            app.goRoot(.localPlaylist(favorites))
                        }
                    }
                    SidebarRow(symbol: "arrow.down.circle", title: "Downloads", selected: app.route == .downloads) {
                        app.goRoot(.downloads)
                    }

                    SidebarSectionLabel(title: "Explore")
                    ForEach(ExploreCategory.all) { category in
                        SidebarRow(symbol: category.symbol, title: category.name, selected: app.route == .explore(category)) {
                            app.goRoot(.explore(category))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            DividerLine().padding(.horizontal, 14)
            SidebarRow(symbol: "gearshape", title: "Settings", selected: app.route.isSettings) {
                if case .settings(let section) = app.route {
                    app.goRoot(.settings(section))
                } else {
                    app.goRoot(.settings(.general))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .frame(width: 226)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(theme.hairline).frame(width: 1)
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
    var action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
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
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? theme.selected : (hovering ? theme.hover : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
