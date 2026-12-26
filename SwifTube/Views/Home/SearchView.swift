import SwiftUI

struct SearchResultsView: View {
    let query: String
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    @State private var filter = SearchFilter()
    @State private var selectedKind = 0
    @State private var items: [FeedItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?
    @State private var showFilters = false

    private var loadKey: String {
        "\(query)|\(filter.encode() ?? "default")|\(app.refreshID)"
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                header
                if loading {
                    LoadingStateView(label: "Searching YouTube…")
                        .frame(minHeight: 420)
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) {
                        Task { await load(reset: true) }
                    }
                    .frame(minHeight: 420)
                } else {
                    results
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.search(query: query))
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .task(id: loadKey) {
            await load(reset: true)
        }
    }

    private func handleScrollMetrics(_ metrics: EndlessScrollMetrics) {
        if EndlessScroll.shouldResetFailure(distance: metrics.distance, overflow: metrics.overflow) {
            failedLoadMoreToken = nil
        }
        guard EndlessScroll.shouldTrigger(distance: metrics.distance),
              let token = continuation, !loading, !loadingMore,
              token != failedLoadMoreToken else { return }
        Task { await loadMore(token: token) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Search results")
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundStyle(theme.textPrimary)
                Text("“\(query)”")
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.textSecondary)
            }
            HStack(spacing: 9) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 9) {
                        ForEach(Array(kindLabels.enumerated()), id: \.offset) { index, label in
                            ChipButton(label: label, selected: selectedKind == index) {
                                selectedKind = index
                                filter.kind = index
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                }
                .softHorizontalScrollEdges()
                Spacer(minLength: 8)
                Button {
                    showFilters.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 12.5, weight: .semibold))
                        Text("Filters").font(.system(size: 13, weight: .semibold))
                        if hasExtraFilters {
                            Circle().fill(theme.accent).frame(width: 6, height: 6)
                        }
                    }
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .glassSurface(
                        in: Capsule(style: .continuous),
                        interactive: true,
                        fallbackFill: theme.chip,
                        fallbackStroke: theme.hairline
                    )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showFilters, arrowEdge: .bottom) {
                    filtersPopover
                        .environment(\.theme, theme)
                        .tint(theme.accent)
                        .preferredColorScheme(app.settings.resolvedColorScheme)
                }
            }
        }
    }

    private let kindLabels = ["All", "Videos", "Channels", "Playlists", "Movies"]

    private var hasExtraFilters: Bool {
        var copy = filter
        copy.kind = 0
        return !copy.isDefault
    }

    @ViewBuilder
    private var results: some View {
        let settings = app.settings.data
        let watched = app.library.watchedVideoIDs
        let filtered = ContentFilter.filter(items, settings: settings, watched: watched)
        if filtered.isEmpty {
            EmptyStateView(
                symbol: "magnifyingglass",
                title: "No results found",
                message: hasExtraFilters ? "Try removing some filters or searching for something else." : "Try a different search."
            )
            .frame(minHeight: 360)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(filtered) { item in
                    switch item {
                    case .video(let video):
                        VideoRow(video: video, style: .search)
                    case .channel(let channel):
                        ChannelCard(channel: channel)
                    case .playlist(let playlist):
                        PlaylistSearchRow(playlist: playlist)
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

    private var filtersPopover: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Search filters")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button("Reset") {
                    let kind = filter.kind
                    filter = SearchFilter()
                    filter.kind = kind
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.accent)
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("Sort by").font(.system(size: 11.5, weight: .bold)).foregroundStyle(theme.textSecondary)
                Picker("Sort by", selection: $filter.sort) {
                    Text("Relevance").tag(0)
                    Text("Rating").tag(1)
                    Text("Upload date").tag(2)
                    Text("View count").tag(3)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .tint(theme.accent)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Upload date").font(.system(size: 11.5, weight: .bold)).foregroundStyle(theme.textSecondary)
                    Picker("Upload date", selection: $filter.date) {
                        Text("Any time").tag(0)
                        Text("Last hour").tag(1)
                        Text("Today").tag(2)
                        Text("This week").tag(3)
                        Text("This month").tag(4)
                        Text("This year").tag(5)
                    }
                    .labelsHidden()
                    .tint(theme.accent)
                    .frame(width: 165)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Duration").font(.system(size: 11.5, weight: .bold)).foregroundStyle(theme.textSecondary)
                    Picker("Duration", selection: $filter.duration) {
                        Text("Any length").tag(0)
                        Text("Under 4 minutes").tag(1)
                        Text("4–20 minutes").tag(3)
                        Text("Over 20 minutes").tag(2)
                    }
                    .labelsHidden()
                    .tint(theme.accent)
                    .frame(width: 165)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Features").font(.system(size: 11.5, weight: .bold)).foregroundStyle(theme.textSecondary)
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    featureChip("HD", isOn: $filter.hd)
                    featureChip("Subtitles/CC", isOn: $filter.subtitles)
                    featureChip("Creative Commons", isOn: $filter.creativeCommons)
                    featureChip("Live", isOn: $filter.live)
                    featureChip("4K", isOn: $filter.fourK)
                    featureChip("HDR", isOn: $filter.hdr)
                }
            }
        }
        .padding(18)
        .frame(width: 390)
        .background(theme.card)
    }

    private func featureChip(_ label: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                if isOn.wrappedValue { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                Text(label).font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(isOn.wrappedValue ? theme.accent : theme.textPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .glassSurface(
                in: Capsule(style: .continuous),
                tint: isOn.wrappedValue ? theme.accent.opacity(0.2) : nil,
                interactive: true,
                fallbackFill: isOn.wrappedValue ? theme.accent.opacity(0.16) : theme.chip,
                fallbackStroke: isOn.wrappedValue ? theme.accent.opacity(0.45) : nil
            )
        }
        .buttonStyle(.plain)
    }

    private func load(reset: Bool) async {
        if reset {
            items = []
            loading = true
            errorMessage = nil
            continuation = nil
            loadingMore = false
            failedLoadMoreToken = nil
        }
        do {
            let page = try await InnerTubeClient.shared.search(query, filter: filter)
            guard !Task.isCancelled else { return }
            items = page.items
            continuation = page.continuation
            if items.isEmpty { errorMessage = nil }
        } catch {
            guard !Task.isCancelled else { return }
            if items.isEmpty { errorMessage = error.localizedDescription }
        }
        loading = false
    }

    private func loadMore(token: String) async {
        guard !loadingMore, continuation == token else { return }
        loadingMore = true
        defer {
            if continuation == token || Task.isCancelled {
                loadingMore = false
            }
        }
        do {
            let page = try await InnerTubeClient.shared.searchContinue(token)
            guard !Task.isCancelled, continuation == token else { return }
            let existing = Set(items.compactMap(\.video?.id))
            let newItems = page.items.filter { item in
                guard let video = item.video else { return true }
                return !existing.contains(video.id)
            }
            items.append(contentsOf: newItems)
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more results", style: .error)
        }
    }
}

struct PlaylistSearchRow: View {
    let playlist: PlaylistItem
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            app.openPlaylist(playlist.id)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    if let thumbnail = playlist.thumbnail {
                        RemoteImage(url: thumbnail)
                    } else {
                        theme.elevated.overlay(Image(systemName: "list.and.film").font(.system(size: 28, weight: .light)).foregroundStyle(theme.textTertiary))
                    }
                }
                .frame(width: 260, height: 146)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                .overlay(alignment: .bottomTrailing) {
                    if let count = playlist.videoCountText, !count.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "list.bullet").font(.system(size: 10, weight: .bold))
                            Text(count).font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.78)))
                        .padding(7)
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(playlist.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let channel = playlist.channelName, !channel.isEmpty {
                        Text(channel).font(.system(size: 12.5)).foregroundStyle(theme.textSecondary)
                    }
                    if let count = playlist.videoCountText, !count.isEmpty {
                        Text(count).font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 6)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(hovering ? theme.hover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
