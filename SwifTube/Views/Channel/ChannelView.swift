import SwiftUI

struct ChannelView: View {
    let channelID: String
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    @State private var info = ChannelItem(id: "")
    @State private var banner: String?
    @State private var tabs: [ChannelTab] = []
    @State private var sortChips: [SortChip] = []
    @State private var activeTabKind = ""
    @State private var selectedSortTitle: String?
    @State private var items: [FeedItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var switchingTab = false
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?
    @State private var descriptionExpanded = false
    @State private var requestGeneration = 0

    private var visibleTabs: [ChannelTab] {
        tabs.filter { tab in
            if app.settings.data.hideShorts, tab.kind == "shorts" { return false }
            return true
        }
    }

    private var activeTab: ChannelTab? {
        tabs.first { $0.kind == activeTabKind } ?? visibleTabs.first
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                header
                if loading {
                    LoadingStateView(label: "Loading channel…")
                        .frame(minHeight: 360)
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await loadInitial() } }
                        .frame(minHeight: 360)
                } else {
                    tabBar
                    content
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.channel(channelID: channelID))
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .task(id: "\(channelID)|\(app.refreshID)") {
            await loadInitial()
        }
    }

    private func handleScrollMetrics(_ metrics: EndlessScrollMetrics) {
        if EndlessScroll.shouldResetFailure(distance: metrics.distance, overflow: metrics.overflow) {
            failedLoadMoreToken = nil
        }
        guard EndlessScroll.shouldTrigger(distance: metrics.distance),
              let token = continuation, !loading, !switchingTab, !loadingMore,
              token != failedLoadMoreToken else { return }
        Task { await loadMore(token: token) }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let banner, !banner.isEmpty {
                RemoteImage(url: banner)
                    .frame(maxWidth: .infinity)
                    .frame(height: 158)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        LinearGradient(colors: [.clear, theme.background.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    )
                    .padding(.bottom, 14)
            }
            HStack(alignment: .top, spacing: 18) {
                AvatarView(url: info.avatar, size: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.name.isEmpty ? "Channel" : info.name)
                        .font(.system(size: 24, weight: .heavy))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                    let details = [info.handle, info.subscribersText, info.videoCountText].compactMap { $0 }.filter { !$0.isEmpty }
                    if !details.isEmpty {
                        Text(details.joined(separator: "  ·  "))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                    if let description = info.description, !description.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(description)
                                .font(.system(size: 13))
                                .foregroundStyle(theme.textSecondary)
                                .lineSpacing(2.5)
                                .lineLimit(descriptionExpanded ? nil : 2)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if description.count > 170 || description.components(separatedBy: .newlines).count > 2 {
                                Button(descriptionExpanded ? "Show less" : "Show more") {
                                    withAnimation(.easeInOut(duration: 0.18)) { descriptionExpanded.toggle() }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(theme.accent)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 12)
                if !info.id.isEmpty {
                    let subscribed = app.library.isSubscribed(info.id)
                    Button {
                        Task {
                            let change = await app.toggleSubscription(channelID: info.id, name: info.name, avatar: info.avatar)
                            guard change.didChange else { return }
                            app.showToast(change.isSubscribed ? "Subscribed to \(info.name)" : "Unsubscribed from \(info.name)", style: .success)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: subscribed ? "checkmark" : "plus").font(.system(size: 11.5, weight: .bold))
                            Text(subscribed ? "Subscribed" : "Subscribe").font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(subscribed ? theme.textPrimary : Color.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 9)
                        .glassSurface(
                            in: Capsule(style: .continuous),
                            tint: subscribed ? theme.neutralGlassTint : theme.accent,
                            interactive: true,
                            fallbackFill: subscribed ? theme.elevated : theme.accent,
                            fallbackStroke: subscribed ? theme.border : nil
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Tabs & sort chips

    private var tabBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(visibleTabs, id: \.kind) { tab in
                        let selected = tab.kind == activeTab?.kind
                        Button {
                            guard !selected else { return }
                            Task { await selectTab(tab) }
                        } label: {
                            VStack(spacing: 7) {
                                Text(displayTitle(for: tab))
                                    .font(.system(size: 13.5, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                                Rectangle()
                                    .fill(selected ? theme.accent : Color.clear)
                                    .frame(height: 2.5)
                                    .clipShape(Capsule())
                            }
                            .padding(.horizontal, 13)
                            .padding(.top, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DividerLine()
        }
        .overlay(alignment: .trailing) {
            if switchingTab {
                ProgressView().controlSize(.small).tint(theme.accent).padding(.trailing, 8).padding(.bottom, 8)
            }
        }
    }

    private func displayTitle(for tab: ChannelTab) -> String {
        switch tab.kind {
        case "featured", "home": return "Home"
        case "videos": return "Videos"
        case "shorts": return "Shorts"
        case "streams", "live": return "Live"
        case "playlists": return "Playlists"
        case "community", "posts": return "Community"
        case "courses": return "Courses"
        case "podcasts": return "Podcasts"
        case "releases": return "Releases"
        default: return tab.title.isEmpty ? tab.kind.capitalized : tab.title
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !sortChips.isEmpty, ["videos", "shorts", "streams", "live"].contains(activeTab?.kind ?? "") {
                HStack(spacing: 8) {
                    ForEach(sortChips, id: \.title) { chip in
                        let selected = chip.title == selectedSortTitle
                        ChipButton(label: chip.title, selected: selected) {
                            Task { await selectSort(chip) }
                        }
                        .disabled(switchingTab)
                    }
                }
            }
            let filtered = ContentFilter.filter(items, settings: app.settings.data, watched: app.library.watchedVideoIDs)
            let videos = filtered.compactMap(\.video)
            let playlists = filtered.compactMap { item -> PlaylistItem? in if case .playlist(let p) = item { return p }; return nil }
            let channels = filtered.compactMap { item -> ChannelItem? in if case .channel(let c) = item { return c }; return nil }

            if switchingTab {
                LoadingStateView(label: "Loading tab…").frame(minHeight: 300)
            } else if filtered.isEmpty {
                EmptyStateView(
                    symbol: "rectangle.on.rectangle.slash",
                    title: emptyTitle,
                    message: emptyMessage
                )
                .frame(minHeight: 300)
            } else {
                if !videos.isEmpty { VideoGrid(videos: videos) }
                if !channels.isEmpty {
                    ForEach(channels) { ChannelCard(channel: $0) }
                }
                if !playlists.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 520), spacing: 22, alignment: .top)], alignment: .leading, spacing: 24) {
                        ForEach(playlists) { PlaylistCard(playlist: $0) }
                    }
                }
                if let continuation {
                    PaginationFooter(failed: failedLoadMoreToken == continuation) {
                        failedLoadMoreToken = nil
                        Task { await loadMore(token: continuation) }
                    }
                    .id(continuation)
                }
            }
        }
    }

    private var emptyTitle: String {
        switch activeTab?.kind {
        case "community", "posts": return "Community posts aren't available signed out"
        case "about": return "No channel details"
        default: return "Nothing to show here"
        }
    }

    private var emptyMessage: String {
        switch activeTab?.kind {
        case "community", "posts": return "YouTube only serves this tab to signed-in sessions. Try Videos, Shorts or Playlists instead."
        default: return "This tab is empty, or your content filters hid all of its videos."
        }
    }

    // MARK: - Loading actions

    private func loadInitial() async {
        loading = true
        errorMessage = nil
        items = []
        continuation = nil
        failedLoadMoreToken = nil
        requestGeneration += 1
        tabs = []
        sortChips = []
        activeTabKind = ""
        selectedSortTitle = nil
        switchingTab = false
        info = ChannelItem(id: channelID)
        banner = nil
        do {
            let page = try await InnerTubeClient.shared.channel(channelID, tabParams: nil)
            guard !Task.isCancelled else { return }
            apply(page: page, preserveTabs: false)
            if let first = visibleTabs.first(where: { $0.selected }) ?? visibleTabs.first {
                activeTabKind = first.kind
                selectedSortTitle = sortChips.first(where: { $0.selected })?.title
                if first.params != nil, page.page.items.isEmpty {
                    await selectTab(first)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func selectTab(_ tab: ChannelTab) async {
        guard !switchingTab else { return }
        switchingTab = true
        let previousKind = activeTabKind
        activeTabKind = tab.kind
        requestGeneration += 1
        let generation = requestGeneration
        defer {
            if generation == requestGeneration { switchingTab = false }
        }
        do {
            let page = try await InnerTubeClient.shared.channel(channelID, tabParams: tab.params)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            apply(page: page, preserveTabs: true)
            selectedSortTitle = sortChips.first(where: { $0.selected })?.title
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            activeTabKind = previousKind
            app.showToast("Could not open the \(displayTitle(for: tab)) tab", style: .error)
        }
    }

    private func apply(page: ChannelPage, preserveTabs: Bool) {
        if !page.info.name.isEmpty { info = page.info }
        if let pageBanner = page.banner { banner = pageBanner }
        if !preserveTabs || tabs.isEmpty, !page.tabs.isEmpty {
            tabs = page.tabs
        }
        sortChips = page.sortChips
        items = page.page.items
        continuation = page.page.continuation
        failedLoadMoreToken = nil
        if let id = items.compactMap(\.video).first?.channelID, info.id.isEmpty { info.id = id }
    }

    private func selectSort(_ chip: SortChip) async {
        guard !switchingTab, chip.title != selectedSortTitle else { return }
        let previousTitle = selectedSortTitle
        selectedSortTitle = chip.title
        switchingTab = true
        requestGeneration += 1
        let generation = requestGeneration
        defer {
            if generation == requestGeneration { switchingTab = false }
        }
        do {
            let page = try await InnerTubeClient.shared.browseContinue(chip.token)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            items = page.items
            continuation = page.continuation
            failedLoadMoreToken = nil
            sortChips = sortChips.map { var copy = $0; copy.selected = copy.title == chip.title; return copy }
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            selectedSortTitle = previousTitle
            app.showToast("Could not sort this tab", style: .error)
        }
    }

    private func loadMore(token: String) async {
        guard !loadingMore, !switchingTab, continuation == token else { return }
        loadingMore = true
        let generation = requestGeneration
        defer { loadingMore = false }
        do {
            let page = try await InnerTubeClient.shared.browseContinue(token)
            guard !Task.isCancelled, generation == requestGeneration, continuation == token else { return }
            let existing = Set(items.compactMap(\.video?.id))
            items.append(contentsOf: page.items.filter { item in
                guard let video = item.video else { return true }
                return !existing.contains(video.id)
            })
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, generation == requestGeneration, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more videos", style: .error)
        }
    }
}
