import SwiftUI

/// Scroll metrics for infinite feeds. A pagination request fires when the
/// content's bottom edge is within `threshold` of the viewport bottom.
struct EndlessScrollMetrics: Equatable {
    var distance: CGFloat
    var overflow: CGFloat
}

/// Pure scroll-position math shared by paginated feeds. A failed continuation
/// stays parked until the user scrolls far enough back up that the feed can be
/// retried naturally; feeds whose entire scroll range is tiny use the footer's
/// explicit Retry button instead.
enum EndlessScroll {
    static let threshold: CGFloat = 280
    static let resetThreshold: CGFloat = 560
    static let hysteresis: CGFloat = 20

    static func bottomDistance(contentOffsetY: CGFloat, contentHeight: CGFloat,
                               containerHeight: CGFloat) -> CGFloat {
        max(0, contentHeight - (contentOffsetY + containerHeight))
    }

    static func metrics(_ geometry: ScrollGeometry) -> EndlessScrollMetrics {
        EndlessScrollMetrics(
            distance: bottomDistance(contentOffsetY: geometry.contentOffset.y,
                                     contentHeight: geometry.contentSize.height,
                                     containerHeight: geometry.containerSize.height),
            overflow: max(0, geometry.contentSize.height - geometry.containerSize.height)
        )
    }

    static func shouldTrigger(distance: CGFloat, threshold: CGFloat = threshold) -> Bool {
        distance <= threshold
    }

    /// The distance from the bottom that re-arms a failed token, or nil when
    /// the feed cannot scroll far enough away and must offer an explicit retry.
    static func failureResetDistance(overflow: CGFloat, threshold: CGFloat = threshold,
                                     resetThreshold: CGFloat = resetThreshold) -> CGFloat? {
        let overflow = max(0, overflow)
        guard overflow > threshold + hysteresis else { return nil }
        let half = overflow * 0.5
        let preferred = max(threshold + hysteresis, half)
        return min(resetThreshold, min(preferred, overflow - hysteresis))
    }

    static func shouldResetFailure(distance: CGFloat, overflow: CGFloat,
                                   threshold: CGFloat = threshold,
                                   resetThreshold: CGFloat = resetThreshold) -> Bool {
        guard let reset = failureResetDistance(overflow: overflow, threshold: threshold,
                                               resetThreshold: resetThreshold) else { return false }
        return distance > reset
    }
}

/// Footer shown beneath a paginated list while a continuation is pending.
/// Once a load fails it swaps the spinner for a visible Retry affordance so
/// the feed never looks busy forever.
struct PaginationFooter: View {
    let failed: Bool
    var height: CGFloat = 44
    let retry: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            if failed {
                Text("Couldn't load more videos.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                Button("Retry", action: retry)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
            } else {
                Spacer()
                ProgressView().controlSize(.small).tint(theme.accent)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }
}

struct VideoGrid: View {
    let videos: [VideoItem]
    var playlistID: String? = nil
    var minimumWidth: CGFloat = 280

    static let minimumColumnWidth: CGFloat = 240
    private let columns = [GridItem(.adaptive(minimum: minimumColumnWidth, maximum: 520), spacing: 22, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 26) {
            ForEach(videos) { video in
                VideoCard(video: video, playlistID: playlistID)
            }
        }
    }
}

/// Parallel per-channel feed built from YouTube's lightweight RSS feeds.
/// This is the signed-out equivalent of the original app's local subscription feed.
enum SubscriptionFeedService {
    static func fetch(subscriptions: [Subscription]) async -> [VideoItem] {
        let results = await concurrentMap(subscriptions, limit: 8) { subscription -> [VideoItem] in
            guard let (name, videos) = try? await RSSService.channelFeed(channelID: subscription.channelID) else { return [] }
            return videos.map { video in
                var updated = video
                if updated.channelName.isEmpty { updated.channelName = name.isEmpty ? subscription.name : name }
                if updated.channelAvatar == nil { updated.channelAvatar = subscription.avatar }
                return updated
            }
        }
        let all = results.flatMap { $0 }.sorted {
            ($0.publishedTimestamp ?? 0, $0.id) > ($1.publishedTimestamp ?? 0, $1.id)
        }
        return ContentFilter.spreadByChannel(ContentFilter.dedupe(all))
    }
}

struct HomeView: View {
    /// Keeps the filter pills below the floating/invisible title bar while
    /// letting scrolled feed content pass underneath the transparent chrome.
    nonisolated static let topPadding: CGFloat = TopBarView.minimalContentTopInset
    nonisolated static let defaultChipBarHeight: CGFloat = 36

    /// Offset for the pull-to-refresh pill below the measured category bar.
    /// Attached to the bar itself so it stays below the pills while the feed
    /// bounces during the pull gesture.
    nonisolated static func refreshIndicatorOffset(chipBarHeight: CGFloat) -> CGFloat {
        // Ignore sub-pixel/unmeasured heights so the pill cannot jump near the
        // top edge before the chip bar has a real layout height.
        (chipBarHeight > 1 ? chipBarHeight : defaultChipBarHeight) + 10
    }

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var chipBarHeight: CGFloat = HomeView.defaultChipBarHeight
    @State private var selectedChip = 0
    @State private var chips: [FeedChip] = []
    @State private var items: [FeedItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var refreshingRecommendations = false
    @State private var paginationGeneration = 0
    @State private var errorMessage: String?
    @State private var isAtTop = true
    @State private var pullProgress: CGFloat = 0

    private struct LoadKey: Hashable {
        var chip: Int
        var refresh: Int
        var subscriptions: Int
        var account: String
    }

    private var loadKey: LoadKey {
        LoadKey(chip: selectedChip, refresh: app.refreshID, subscriptions: app.library.subscriptions.count,
                account: app.account.isSignedIn ? (app.account.accountKey ?? "account") : "guest")
    }

    private var fallbackChips: [FeedChip] {
        var list = [FeedChip(title: "All", selected: true)]
        list.append(contentsOf: ExploreCategory.all.map {
            FeedChip(title: $0.name, channelID: $0.channelID)
        })
        return list
    }

    /// The site's own chip list can include a "Your custom feed" entry; the
    /// default feed is represented by a synthetic All pill backed by `homeFeed`.
    private func normalizedChips(from serverChips: [FeedChip]) -> [FeedChip] {
        var seen = Set<String>(["all"])
        var result = [FeedChip(title: "All", selected: true)]
        for chip in serverChips {
            let title = chip.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = title.lowercased()
            guard !key.isEmpty, key != "all", !key.contains("custom feed"),
                  seen.insert(key).inserted else { continue }
            result.append(FeedChip(title: title, token: chip.token))
        }
        return result
    }

    private var activeChips: [FeedChip] {
        chips.isEmpty ? fallbackChips : chips
    }

    private var activeChip: FeedChip? {
        let list = activeChips
        return selectedChip >= 0 && list.indices.contains(selectedChip) ? list[selectedChip] : nil
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                chipBar
                    // The refresh pill overlays downward past the chip bar;
                    // keep the bar above the video grid so previews/thumbnails
                    // never draw over the indicator.
                    .zIndex(1)
                content
            }
            .padding(.horizontal, 26)
            .padding(.top, Self.topPadding)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.home)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top <= 1
        } action: { _, atTop in
            if atTop != isAtTop { isAtTop = atTop }
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .background(
            HomePullToRefreshMonitor(
                isEnabled: !loading && !refreshingRecommendations,
                isAtTop: isAtTop,
                onPull: { pullProgress = $0 },
                onRefresh: { Task { await refreshRecommendations() } }
            )
        )
        .task(id: loadKey) {
            await load(reset: true)
        }
        .onChange(of: app.homeRecommendationsRefreshID) { _, _ in
            Task { await refreshRecommendations() }
        }
        .onChange(of: app.account.accountKey) { _, _ in
            paginationGeneration += 1
            loadingMore = false
            chips = []
            selectedChip = 0
        }
    }

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(Array(activeChips.enumerated()), id: \.element.id) { index, chip in
                    ChipButton(label: chip.title, selected: selectedChip == index) {
                        selectChip(index)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
        .softHorizontalScrollEdges()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, height in
            if height > 1, abs(chipBarHeight - height) > 0.5 {
                chipBarHeight = height
            }
        }
        .overlay(alignment: .top) {
            if showsRefreshIndicator {
                refreshIndicator
                    .offset(y: Self.refreshIndicatorOffset(chipBarHeight: chipBarHeight))
                    .transition(
                        .asymmetric(
                            insertion: .offset(y: -12)
                                .combined(with: .scale(scale: 0.72, anchor: .top))
                                .combined(with: .opacity),
                            removal: .offset(y: -8)
                                .combined(with: .scale(scale: 0.82, anchor: .top))
                                .combined(with: .opacity)
                        )
                    )
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.56, blendDuration: 0.12),
                   value: showsRefreshIndicator)
    }

    private var showsRefreshIndicator: Bool {
        pullProgress > 0 || refreshingRecommendations
    }

    private var refreshReadyToRelease: Bool {
        !refreshingRecommendations && pullProgress >= 1
    }

    private var refreshIndicatorScale: CGFloat {
        if refreshingRecommendations { return 1 }
        let progress = min(max(pullProgress, 0), 1)
        return 0.86 + 0.14 * progress + (progress >= 1 ? 0.04 : 0)
    }

    private var refreshIndicator: some View {
        HStack(spacing: 8) {
            ZStack {
                if refreshingRecommendations {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.accent)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    Image(systemName: pullProgress >= 1 ? "arrow.up.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .scaleEffect(refreshReadyToRelease ? 1.18 : 1)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .frame(width: 16, height: 16)
            .animation(.spring(response: 0.26, dampingFraction: 0.45), value: refreshReadyToRelease)
            .animation(.spring(response: 0.26, dampingFraction: 0.45), value: refreshingRecommendations)

            // Lay out every state's label simultaneously so the capsule keeps
            // one stable width while switching between Pull, Release, and
            // Refreshing instead of jumping as the text changes.
            ZStack {
                Text("Pull to refresh")
                    .opacity(!refreshingRecommendations && pullProgress < 1 ? 1 : 0)
                Text("Release to refresh")
                    .opacity(refreshReadyToRelease ? 1 : 0)
                Text("Refreshing…")
                    .opacity(refreshingRecommendations ? 1 : 0)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .fixedSize(horizontal: true, vertical: false)
            .animation(.easeInOut(duration: 0.16), value: refreshReadyToRelease)
            .animation(.easeInOut(duration: 0.16), value: refreshingRecommendations)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(theme.elevated, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        .scaleEffect(refreshIndicatorScale)
        .opacity(refreshingRecommendations ? 1 : min(1, max(0.25, pullProgress)))
        .allowsHitTesting(false)
        .animation(.spring(response: 0.34, dampingFraction: 0.52, blendDuration: 0.08),
                   value: refreshReadyToRelease)
        .animation(.spring(response: 0.34, dampingFraction: 0.52, blendDuration: 0.08),
                   value: refreshingRecommendations)
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            LoadingStateView(label: "Loading your feed…")
                .frame(minHeight: 420)
        } else if let errorMessage, items.isEmpty {
            ErrorStateView(message: errorMessage) {
                Task { await load(reset: true) }
            }
            .frame(minHeight: 420)
        } else {
            let settings = app.settings.data
            let watched = app.library.watchedVideoIDs
            let filtered = ContentFilter.filter(items, settings: settings, watched: watched)
            let videos = filtered.compactMap(\.video)
            let channels = filtered.compactMap { item -> ChannelItem? in if case .channel(let c) = item { return c }; return nil }
            let playlists = filtered.compactMap { item -> PlaylistItem? in if case .playlist(let p) = item { return p }; return nil }
            if filtered.isEmpty {
                EmptyStateView(
                    symbol: "line.3.horizontal.decrease.circle",
                    title: "Nothing to show",
                    message: "Your content filters hid everything in this feed. Adjust them in Settings → Content Filters."
                )
                .frame(minHeight: 360)
            } else {
                VStack(alignment: .leading, spacing: 26) {
                    if !videos.isEmpty {
                        VideoGrid(videos: videos)
                    }
                    if !channels.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Channels").font(.system(size: 16, weight: .bold)).foregroundStyle(theme.textPrimary)
                            ForEach(channels) { ChannelCard(channel: $0) }
                        }
                    }
                    if !playlists.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Playlists").font(.system(size: 16, weight: .bold)).foregroundStyle(theme.textPrimary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: VideoGrid.minimumColumnWidth, maximum: 520), spacing: 22, alignment: .top)], alignment: .leading, spacing: 24) {
                                ForEach(playlists) { PlaylistCard(playlist: $0) }
                            }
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
    }

    private func selectChip(_ chip: Int) {
        // Clicking the active filter again returns to the default All view.
        if selectedChip == chip {
            if chip == 0 {
                Task { await load(reset: true) }
            } else {
                selectedChip = 0
            }
            return
        }
        selectedChip = chip
    }

    /// Manual refresh advances to the next recommendations page when one is
    /// available, so pressing refresh produces a fresh set of videos instead of
    /// fetching the same first page again.
    private func refreshRecommendations() async {
        guard !loading, !refreshingRecommendations else { return }
        refreshingRecommendations = true
        defer { refreshingRecommendations = false }

        let chipIndex = selectedChip
        let useAccount = usesAccount(for: activeChip)
        if let token = continuation, !items.isEmpty {
            paginationGeneration += 1
            let generation = paginationGeneration
            loading = true
            loadingMore = false
            errorMessage = nil
            do {
                let page = try await fetchContinuation(token, useAccount: useAccount)
                guard !Task.isCancelled, paginationGeneration == generation,
                      selectedChip == chipIndex, continuation == token else {
                    if paginationGeneration == generation, selectedChip == chipIndex {
                        loading = false
                    }
                    return
                }
                if !page.items.isEmpty {
                    items = page.items
                    continuation = page.continuation == token ? nil : page.continuation
                    finishLoading()
                    return
                }
            } catch {
                guard !Task.isCancelled, paginationGeneration == generation,
                      selectedChip == chipIndex else {
                    if paginationGeneration == generation, selectedChip == chipIndex {
                        loading = false
                    }
                    return
                }
                loading = false
                app.showToast("Could not reload recommendations", style: .error)
                return
            }
        }
        await load(reset: true)
    }

    private func usesAccount(for chip: FeedChip?) -> Bool {
        guard app.account.isSignedIn else { return false }
        guard let chip else { return true }
        return chip.token != nil || chip.channelID == nil
    }

    private func fetchContinuation(_ token: String, useAccount: Bool) async throws -> FeedPage {
        if useAccount {
            return try await app.account.feedContinue(token)
        }
        return try await InnerTubeClient.shared.browseContinue(token)
    }

    private func load(reset: Bool) async {
        let chipIndex = selectedChip
        let chipList = activeChips
        let chip = chipIndex >= 0 && chipList.indices.contains(chipIndex) ? chipList[chipIndex] : nil
        if reset {
            paginationGeneration += 1
            loading = true
            loadingMore = false
            failedLoadMoreToken = nil
            errorMessage = nil
            continuation = nil
        }
        let generation = paginationGeneration

        // Official feed-filter chips load their topic feed via continuation.
        if let chip, let token = chip.token, !token.isEmpty {
            do {
                let page = try await fetchContinuation(token, useAccount: usesAccount(for: chip))
                guard !Task.isCancelled, generation == paginationGeneration, selectedChip == chipIndex, activeChip?.token == token else { return }
                items = page.items
                continuation = page.continuation
                if page.items.isEmpty { errorMessage = "YouTube did not return any videos for this topic." }
                finishLoading()
            } catch {
                guard !Task.isCancelled, generation == paginationGeneration, selectedChip == chipIndex else { return }
                items = []
                continuation = nil
                errorMessage = error.localizedDescription
                finishLoading()
            }
            return
        }

        if chipIndex <= 0 {
            if app.account.isSignedIn {
                let identity = app.account.accountKey
                do {
                    let page = try await app.account.homeFeed()
                    guard !Task.isCancelled, generation == paginationGeneration, selectedChip == chipIndex, app.account.accountKey == identity else { return }
                    items = page.items
                    continuation = page.continuation
                    if !page.chips.isEmpty {
                        chips = normalizedChips(from: page.chips)
                    }
                    if page.items.isEmpty { errorMessage = "YouTube did not return any Home videos." }
                } catch {
                    guard !Task.isCancelled, generation == paginationGeneration, selectedChip == chipIndex, app.account.accountKey == identity else { return }
                    items = []
                    continuation = nil
                    errorMessage = error.localizedDescription
                }
                finishLoading()
                return
            }
            let subscriptions = app.library.subscriptions
            if !subscriptions.isEmpty {
                let videos = await SubscriptionFeedService.fetch(subscriptions: subscriptions)
                guard !Task.isCancelled, generation == paginationGeneration, selectedChip == chipIndex else { return }
                items = videos.map { .video($0) }
                if videos.isEmpty { errorMessage = "Could not refresh your subscriptions. Check your connection and try again." }
                finishLoading()
                return
            }
            let categories = Array(ExploreCategory.all.prefix(4))
            let lists = await concurrentMap(categories, limit: 4) { category -> [VideoItem] in
                guard let page = try? await InnerTubeClient.shared.explore(channelID: category.channelID) else { return [] }
                return page.items.compactMap(\.video)
            }
            guard !Task.isCancelled, selectedChip == chipIndex else { return }
            var seen = Set<String>()
            var interleaved: [VideoItem] = []
            let maxCount = lists.map(\.count).max() ?? 0
            for index in 0..<maxCount {
                for list in lists where index < list.count {
                    let video = list[index]
                    if seen.insert(video.id).inserted { interleaved.append(video) }
                }
            }
            items = interleaved.map { .video($0) }
            if interleaved.isEmpty { errorMessage = "YouTube did not return any popular videos." }
            finishLoading()
        } else {
            let channelID: String
            if let fallbackID = chip?.channelID {
                channelID = fallbackID
            } else if ExploreCategory.all.indices.contains(chipIndex - 1) {
                channelID = ExploreCategory.all[chipIndex - 1].channelID
            } else {
                channelID = ""
            }
            do {
                let page = try await InnerTubeClient.shared.explore(channelID: channelID)
                guard !Task.isCancelled, selectedChip == chipIndex else { return }
                items = page.items
                continuation = page.continuation
                finishLoading()
            } catch {
                guard !Task.isCancelled, selectedChip == chipIndex else { return }
                items = []
                errorMessage = error.localizedDescription
                finishLoading()
            }
        }
    }

    private func finishLoading() {
        loading = false
        loadingMore = false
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

    private func loadMore(token: String) async {
        guard !loadingMore, continuation == token else { return }
        loadingMore = true
        let generation = paginationGeneration
        defer {
            if paginationGeneration == generation {
                loadingMore = false
            }
        }
        let chipIndex = selectedChip
        let useAccount = usesAccount(for: activeChip)
        do {
            let page = try await fetchContinuation(token, useAccount: useAccount)
            guard !Task.isCancelled, paginationGeneration == generation,
                  continuation == token, selectedChip == chipIndex else { return }
            let existing = Set(items.compactMap(\.video?.id))
            let fresh = page.items.filter { item in
                guard let video = item.video else { return true }
                return !existing.contains(video.id)
            }
            items.append(contentsOf: fresh)
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, paginationGeneration == generation,
                  continuation == token, selectedChip == chipIndex else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more videos", style: .error)
        }
    }
}

/// Full-page feed for one Explore category opened from the sidebar.
struct ExploreFeedView: View {
    let category: ExploreCategory
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var items: [FeedItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: category.symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .frame(width: 42, height: 42)
                        .background(theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    PageHeader(title: category.name, subtitle: "Popular right now on YouTube")
                }
                if loading {
                    LoadingStateView(label: "Loading \(category.name)…")
                        .frame(minHeight: 420)
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await load(reset: true) } }
                        .frame(minHeight: 420)
                } else {
                    let filtered = ContentFilter.filter(items, settings: app.settings.data, watched: app.library.watchedVideoIDs)
                    let videos = filtered.compactMap(\.video)
                    if videos.isEmpty {
                        EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: "Nothing to show", message: "Your content filters hid this category.")
                            .frame(minHeight: 360)
                    } else {
                        VideoGrid(videos: videos)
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
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.explore(category))
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .task(id: "\(category.id)-\(app.refreshID)") {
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

    private func load(reset: Bool) async {
        if reset {
            items = []
            loading = true
            loadingMore = false
            failedLoadMoreToken = nil
            errorMessage = nil
            continuation = nil
        }
        do {
            let page = try await InnerTubeClient.shared.explore(channelID: category.channelID)
            guard !Task.isCancelled else { return }
            items = page.items
            continuation = page.continuation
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
            let page = try await InnerTubeClient.shared.browseContinue(token)
            guard !Task.isCancelled, continuation == token else { return }
            let existing = Set(items.compactMap(\.video?.id))
            items.append(contentsOf: page.items.filter { item in
                guard let video = item.video else { return true }
                return !existing.contains(video.id)
            })
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more videos", style: .error)
        }
    }
}
