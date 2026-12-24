import SwiftUI

/// Contextual tab strip overlaid at the top of the detail column. RootView
/// only mounts it when multiple tabs exist and the pointer is near the title
/// bar, so it never occupies permanent layout space.
struct TabStripView: View {
    @Environment(AppState.self) private var app
    var searchFocusRequest: Int = 0
    var onSearchActivityChange: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            HStack(alignment: .top, spacing: TabStripVisibility.itemSpacing) {
                if app.route != .home {
                    TabHomeButton()
                }

                Group {
                    if TabStripVisibility.hidesSingleTab(tabCount: app.tabs.count) {
                        // The new-tab button sits in the first tab's slot until
                        // another tab opens and the bubble appears beside Home.
                        TabNewButton()
                    } else {
                        tabStripContent
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, TabStripVisibility.topPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs and Home")

            TopBarSearchControl(app: app, compact: true, expandedMaxWidth: 360,
                                focusRequest: searchFocusRequest,
                                onActivityChange: onSearchActivityChange)
                .padding(.top, TabStripVisibility.topPadding)
        }
        .padding(.horizontal, TabStripVisibility.horizontalPadding)
        .frame(height: TabStripVisibility.height, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var tabStripContent: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 2) {
                stripRow
            }
        } else {
            stripRow
        }
    }

    private var stripRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TabStripVisibility.itemSpacing) {
                    ForEach(app.tabs) { tab in
                        TabItemView(tab: tab, isActive: tab.id == app.activeTabID)
                            .id(tab.id)
                    }
                    TabNewButton()
                }
            }
            .onChange(of: app.activeTabID) { _, id in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onAppear {
                proxy.scrollTo(app.activeTabID, anchor: .center)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TabItemView: View {
    let tab: BrowserTab
    let isActive: Bool
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                app.activateTab(tab.id)
            } label: {
                Text(tab.displayTitle)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? theme.textPrimary : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 72, maxWidth: 180, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab.displayTitle)
            .accessibilityLabel(tab.displayTitle)

            Button {
                if app.tabs.count > 1 {
                    app.closeTab(tab.id)
                } else {
                    app.closeActiveTabOrWindow()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle().fill(hovering ? theme.textPrimary.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isActive ? 1 : 0)
            .allowsHitTesting(hovering || isActive)
            .help(app.tabs.count > 1 ? "Close Tab (⌘W)" : "Close Window (⌘W)")
            .accessibilityLabel(app.tabs.count > 1 ? "Close tab" : "Close window")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 26)
        .tabGlassPill(prominent: isActive, theme: theme)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onMiddleClick {
            if app.tabs.count > 1 {
                app.closeTab(tab.id)
            } else {
                app.closeActiveTabOrWindow()
            }
        }
        .contextMenu {
            Button("Close Tab") { app.closeTab(tab.id) }
                .disabled(app.tabs.count <= 1)
            Button("Close Other Tabs") { app.closeOtherTabs(keeping: tab.id) }
                .disabled(app.tabs.count <= 1)
        }
    }
}

private struct TabHomeButton: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    private var isHome: Bool { app.route == .home }

    var body: some View {
        Button {
            app.goRoot(.home)
        } label: {
            Image(systemName: isHome ? "house.fill" : "house")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isHome ? theme.accent : (hovering ? theme.textPrimary : theme.textSecondary))
                .frame(width: 26, height: 26)
                .tabGlassPill(prominent: hovering || isHome, theme: theme)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Home")
        .accessibilityLabel("Home")
    }
}

private struct TabNewButton: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            app.newTab()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovering ? theme.textPrimary : theme.textSecondary)
                .frame(width: 26, height: 26)
                .tabGlassPill(prominent: hovering, theme: theme)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("New Tab (⌘T)")
        .accessibilityLabel("New tab")
    }
}

private extension View {
    /// Liquid Glass pill on macOS 26+, with a translucent capsule fallback on
    /// earlier systems. Prominent pills get a neutral lift instead of a tinted
    /// accent so the tab strip stays colorless.
    @ViewBuilder
    func tabGlassPill(prominent: Bool, theme: Theme) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = prominent
                ? .regular.tint(theme.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)).interactive()
                : .regular.interactive()
            glassEffect(glass, in: Capsule())
        } else {
            background(Capsule().fill(prominent ? theme.selected : theme.topBar.opacity(0.84)))
                .overlay(Capsule().strokeBorder(theme.border.opacity(prominent ? 1 : 0.7), lineWidth: 1))
                .shadow(color: theme.shadow.opacity(0.6), radius: 4, y: 1)
        }
    }
}
