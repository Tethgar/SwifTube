import SwiftUI

// MARK: - Subscriptions

struct SubscriptionsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var items: [VideoItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?
    @State private var refreshing = false
    @State private var loadGeneration = 0

    private var isSignedIn: Bool { app.account.isSignedIn }
    private var accountName: String? { app.account.account?.name }
    private var hasChannels: Bool { isSignedIn || !app.library.subscriptions.isEmpty }

    private var subtitle: String {
        if let accountName {
            let count = app.library.subscriptions.count
            return count > 0 ? "\(accountName) · \(count) channel\(count == 1 ? "" : "s")" : "\(accountName)'s YouTube subscriptions"
        }
        return app.library.subscriptions.isEmpty
            ? "Follow channels locally — no account required"
            : "\(app.library.subscriptions.count) channel\(app.library.subscriptions.count == 1 ? "" : "s") · refreshed from YouTube"
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    PageHeader(title: "Subscriptions", subtitle: subtitle)
                    Spacer()
                    if hasChannels {
                        Button {
                            Task { await load(showSpinner: true) }
                        } label: {
                            HStack(spacing: 7) {
                                if refreshing {
                                    ProgressView().controlSize(.mini).tint(theme.textPrimary)
                                } else {
                                    Image(systemName: "arrow.clockwise").font(.system(size: 12.5, weight: .semibold))
                                }
                                Text("Refresh").font(.system(size: 13, weight: .semibold))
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
                        .disabled(refreshing)
                    }
                }

                if !hasChannels {
                    EmptyStateView(
                        symbol: "play.rectangle.on.rectangle",
                        title: "No subscriptions yet",
                        message: "Sign in with your Google account to see your YouTube subscriptions here, or open any channel and click Subscribe to follow it locally on this Mac.",
                        actionTitle: "Sign in",
                        action: { app.presentSignIn() }
                    )
                    .frame(minHeight: 380)
                } else {
                    if !app.library.subscriptions.isEmpty { channelStrip }
                    if loading {
                        LoadingStateView(label: isSignedIn ? "Fetching your subscriptions from YouTube…" : "Fetching the latest uploads…")
                            .frame(minHeight: 300)
                    } else if let errorMessage, items.isEmpty {
                        ErrorStateView(message: errorMessage) { Task { await load(showSpinner: false) } }
                            .frame(minHeight: 300)
                    } else {
                        let filtered = ContentFilter.filter(items, settings: app.settings.data, watched: app.library.watchedVideoIDs)
                        if filtered.isEmpty {
                            EmptyStateView(
                                symbol: "line.3.horizontal.decrease.circle",
                                title: "No new videos to show",
                                message: "Your content filters hid all recent uploads, or the channels have not posted recently."
                            )
                            .frame(minHeight: 280)
                        } else {
                            VideoGrid(videos: filtered)
                            if isSignedIn, let continuation {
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
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.subscriptions)
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .task(id: "\(isSignedIn ? (app.account.accountKey ?? "account") : "guest")|\(app.library.subscriptionsRevision)|\(app.refreshID)") {
            await load(showSpinner: false)
        }
    }

    private func handleScrollMetrics(_ metrics: EndlessScrollMetrics) {
        if EndlessScroll.shouldResetFailure(distance: metrics.distance, overflow: metrics.overflow) {
            failedLoadMoreToken = nil
        }
        guard EndlessScroll.shouldTrigger(distance: metrics.distance),
              let token = continuation, isSignedIn, !loading, !loadingMore,
              token != failedLoadMoreToken else { return }
        Task { await loadMore(token: token) }
    }

    private var channelStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(app.library.subscriptions) { subscription in
                    Button {
                        app.openChannel(subscription.channelID)
                    } label: {
                        VStack(spacing: 6) {
                            AvatarView(url: subscription.avatar, size: 54)
                            Text(subscription.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                                .frame(width: 72)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(subscription.name)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
        }
    }

    private func load(showSpinner: Bool) async {
        loadGeneration += 1
        let generation = loadGeneration
        loadingMore = false
        if showSpinner { refreshing = true } else { loading = items.isEmpty }
        defer {
            if generation == loadGeneration {
                loading = false
                refreshing = false
            }
        }
        errorMessage = nil
        failedLoadMoreToken = nil
        if isSignedIn {
            let identity = app.account.accountKey
            if showSpinner {
                _ = await app.account.syncSubscriptions(into: app.library)
                guard !Task.isCancelled, generation == loadGeneration else { return }
            }
            do {
                let page = try await app.account.subscriptionsFeed()
                guard !Task.isCancelled, generation == loadGeneration,
                      app.account.accountKey == identity else { return }
                var videos = page.items.compactMap(\.video)
                var seen = Set(videos.map(\.id))
                var token = page.continuation
                // Follow a couple of continuations so the feed starts out full.
                var pages = 0
                while let next = token, pages < 2, !Task.isCancelled {
                    guard let more = try? await app.account.feedContinue(next) else { break }
                    videos.append(contentsOf: more.items.compactMap(\.video).filter { seen.insert($0.id).inserted })
                    token = more.continuation == next ? nil : more.continuation
                    pages += 1
                }
                guard !Task.isCancelled, generation == loadGeneration else { return }
                items = videos
                continuation = token
                if videos.isEmpty { errorMessage = "YouTube did not return any subscription videos yet." }
            } catch {
                guard !Task.isCancelled, generation == loadGeneration else { return }
                if items.isEmpty { errorMessage = error.localizedDescription }
            }
            return
        }
        let subscriptions = app.library.subscriptions
        guard !subscriptions.isEmpty else {
            guard generation == loadGeneration else { return }
            items = []
            continuation = nil
            return
        }
        let fetched = await SubscriptionFeedService.fetch(subscriptions: subscriptions)
        guard !Task.isCancelled, generation == loadGeneration else { return }
        items = fetched
        continuation = nil
        if fetched.isEmpty { errorMessage = "Could not refresh your subscription feed. Check your internet connection and try again." }
    }

    private func loadMore(token: String) async {
        guard isSignedIn, !loadingMore, continuation == token else { return }
        let generation = loadGeneration
        loadingMore = true
        defer {
            if generation == loadGeneration {
                loadingMore = false
            }
        }
        do {
            let page = try await app.account.feedContinue(token)
            guard !Task.isCancelled, generation == loadGeneration, continuation == token else { return }
            let existing = Set(items.map(\.id))
            items.append(contentsOf: page.items.compactMap(\.video).filter { !existing.contains($0.id) })
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, generation == loadGeneration, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more videos", style: .error)
        }
    }
}

// MARK: - History

struct HistoryTimelineGroup: Identifiable {
    let label: String
    let entries: [HistoryEntry]

    var id: String { label }
}

/// Buckets history entries into the History page's timeline sections. Kept
/// pure so grouping and ordering can be tested without rendering SwiftUI.
enum HistoryTimeline {
    static func groups(_ history: [HistoryEntry], now: Date = Date(),
                       calendar: Calendar = .current) -> [HistoryTimelineGroup] {
        let startNow = calendar.startOfDay(for: now)
        var today: [HistoryEntry] = []
        var yesterday: [HistoryEntry] = []
        var week: [HistoryEntry] = []
        var earlier: [HistoryEntry] = []
        for entry in history {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.watchedAt))
            let startDate = calendar.startOfDay(for: date)
            let days = calendar.dateComponents([.day], from: startDate, to: startNow).day ?? 0
            if days == 0 { today.append(entry) }
            else if days == 1 { yesterday.append(entry) }
            else if days > 1, days < 7 { week.append(entry) }
            else { earlier.append(entry) }
        }
        var out: [HistoryTimelineGroup] = []
        if !today.isEmpty { out.append(HistoryTimelineGroup(label: "Today", entries: today)) }
        if !yesterday.isEmpty { out.append(HistoryTimelineGroup(label: "Yesterday", entries: yesterday)) }
        if !week.isEmpty { out.append(HistoryTimelineGroup(label: "This week", entries: week)) }
        if !earlier.isEmpty { out.append(HistoryTimelineGroup(label: "Earlier", entries: earlier)) }
        return out
    }
}

private enum HistoryDisplayRow: Identifiable {
    case header(String)
    case entry(HistoryEntry)

    var id: String {
        switch self {
        case .header(let label): return "h-\(label)"
        case .entry(let entry): return "e-\(entry.id)"
        }
    }
}

struct HistoryView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showClearConfirmation = false
    @State private var syncingHistory = false
    @State private var didAutoRepairHistory = false
    @State private var timelineNow = Date()

    private var syncingDisplayed: Bool {
        syncingHistory || app.account.isImportingHistory
    }

    private var groups: [HistoryTimelineGroup] {
        HistoryTimeline.groups(app.library.history, now: timelineNow)
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    PageHeader(
                        title: "History",
                        subtitle: historySubtitle
                    )
                    Spacer()
                    if app.account.isSignedIn {
                        Button {
                            syncFromAccount()
                        } label: {
                            HStack(spacing: 6) {
                                if syncingDisplayed {
                                    ProgressView().controlSize(.mini).tint(theme.textPrimary)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12, weight: .semibold))
                                }
                                Text(syncingDisplayed ? "Syncing…" : "Sync from YouTube").font(.system(size: 13, weight: .semibold))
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
                        .disabled(app.account.isSyncing || syncingDisplayed)
                        .help("Import watch history from your signed-in YouTube account")
                    }
                    if !app.library.history.isEmpty {
                        Button {
                            showClearConfirmation = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "trash").font(.system(size: 12, weight: .semibold))
                                Text("Clear History").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(theme.textSecondary)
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
                    }
                }

                if app.library.history.isEmpty {
                    EmptyStateView(
                        symbol: "clock.arrow.circlepath",
                        title: "No watch history",
                        message: app.account.isSignedIn
                            ? "Videos you play will show up here with your progress, ready to resume. Your YouTube account's watch history syncs automatically when SwifTube opens and when you view History."
                            : "Videos you play will show up here with your progress, ready to resume.",
                        actionTitle: app.account.isSignedIn ? "Sync from YouTube" : "Find something to watch",
                        action: { if app.account.isSignedIn { syncFromAccount() } else { app.goRoot(.home) } }
                    )
                    .frame(minHeight: 380)
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(displayRows.enumerated()), id: \.element.id) { index, row in
                            switch row {
                            case .header(let label):
                                Text(label)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(theme.textSecondary)
                                    .padding(.leading, 4)
                                    .padding(.top, index > 0 ? 12 : 0)
                            case .entry(let entry):
                                HistoryRow(entry: entry, now: timelineNow)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.history)
        }
        .task {
            timelineNow = Date()
            // Opening History refreshes from YouTube even if the app stayed
            // open while videos were watched elsewhere.
            app.syncHistoryOnOpen()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                timelineNow = Date()
            }
        }
        .task(id: "\(app.account.accountKey ?? "guest")|\(app.library.historyRevision)") {
            // Old builds imported history with an artificial "one hour ago"
            // timestamp. Automatically run one repair sync when History opens;
            // the merge backfills accurate day labels from YouTube's sections.
            guard !didAutoRepairHistory, app.account.isSignedIn,
                  !app.account.isImportingHistory, !app.account.isSyncing,
                  app.library.hasLegacyImportedHistory else { return }
            didAutoRepairHistory = true
            if !syncingHistory { syncFromAccount() }
        }
        .confirmationDialog("Clear your entire watch history?", isPresented: $showClearConfirmation) {
            Button("Clear History", role: .destructive) {
                app.library.clearHistory()
                app.showToast("Watch history cleared", style: .success)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all locally saved videos and resume positions. It cannot be undone.")
        }
    }

    private var displayRows: [HistoryDisplayRow] {
        var rows: [HistoryDisplayRow] = []
        for group in groups {
            rows.append(.header(group.label))
            rows.append(contentsOf: group.entries.map { .entry($0) })
        }
        return rows
    }

    private var historySubtitle: String {
        let count = app.library.history.count
        if count == 0 {
            return app.account.isSignedIn ? "Videos you watch here and on YouTube appear here" : "Videos you watch appear here"
        }
        let base = "\(count) video\(count == 1 ? "" : "s")"
        return app.account.isSignedIn ? "\(base) · synced with your YouTube account" : "\(base) · stored only on this Mac"
    }

    private func syncFromAccount() {
        guard app.account.isSignedIn, !syncingHistory,
              !app.account.isSyncing, !app.account.isImportingHistory else { return }
        syncingHistory = true
        Task { @MainActor in
            let imported = await app.account.importWatchHistory(into: app.library)
            syncingHistory = false
            app.refreshID += 1
            app.showToast(imported > 0 ? "Imported \(imported) video\(imported == 1 ? "" : "s") from YouTube" : "YouTube watch history is up to date", style: .success)
        }
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    let now: Date
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                app.openVideo(entry.video)
            } label: {
                ZStack {
                    ThumbnailView(video: entry.video, progress: entry.fraction, showProgress: true)
                    if hovering {
                        Circle().fill(Color.black.opacity(0.55)).frame(width: 42, height: 42)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                    }
                }
                .frame(width: 224, height: 126)
            }
            .buttonStyle(.plain)
            .onMiddleClick { app.openVideoFromMiddleClick(entry.video) }

            VStack(alignment: .leading, spacing: 5) {
                Button {
                    app.openVideo(entry.video)
                } label: {
                    let title = DeArrowService.displayTitle(for: entry.video, settings: app.settings.data)
                    Text(title.isEmpty ? "Untitled video" : title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .onMiddleClick { app.openVideoFromMiddleClick(entry.video) }
                .help(DeArrowService.displayTitle(for: entry.video, settings: app.settings.data))
                if !entry.video.channelName.isEmpty {
                    Button {
                        if let id = entry.video.channelID { app.openChannel(id) }
                    } label: {
                        Text(entry.video.channelName)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(entry.video.channelID == nil)
                }
                if entry.fraction > 0.01, entry.duration > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle.fill").font(.system(size: 12)).foregroundStyle(theme.accent)
                        Text(entry.fraction >= 0.97 ? "Watched" : "Resume at \(TimeFormat.duration(entry.progress))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.accent)
                        Text("· \(Int(entry.fraction * 100))%")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                Text("Watched \(TimeFormat.historyWatchedLabel(for: entry.watchedAt, isImported: entry.isImported, importedPrecision: entry.importedPrecision, importedDateLabel: entry.importedDateLabel, now: now))")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)

            Button {
                app.library.removeHistory(videoID: entry.video.id)
                app.showToast("Removed from history")
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(hovering ? theme.hover : Color.clear))
            }
            .buttonStyle(.plain)
            .help("Remove from history")
            .padding(.top, 2)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(hovering ? theme.hover.opacity(0.65) : Color.clear))
        .onHover { hovering = $0 }
        .contextMenu { VideoContextMenu(video: entry.video) }
    }
}

// MARK: - Local playlists overview

struct PlaylistsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var renameTarget: LocalPlaylist?
    @State private var renameText = ""
    @State private var deleteTarget: LocalPlaylist?
    @State private var accountPlaylists: [PlaylistItem] = []
    @State private var loadingAccountPlaylists = false
    @State private var accountPlaylistError: String?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    PageHeader(
                        title: "Playlists",
                        subtitle: app.account.isSignedIn
                            ? "Your YouTube playlists and local playlists"
                            : "Your local playlists, stored on this Mac"
                    )
                    Spacer()
                    Button {
                        newPlaylistName = ""
                        showNewPlaylist = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "plus").font(.system(size: 12.5, weight: .bold))
                            Text("New Playlist").font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .buttonStyle(AccentButtonStyle(theme: theme, radius: 11))
                }

                if app.account.isSignedIn {
                    accountSection
                    Text("On this Mac")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                        .padding(.top, 2)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 22, alignment: .top)], alignment: .leading, spacing: 24) {
                    ForEach(app.library.playlists.filter {
                        !(app.account.isSignedIn && $0.systemKey == "watch_later")
                    }) { playlist in
                        LocalPlaylistCard(
                            playlist: playlist,
                            onOpen: { app.push(.localPlaylist(playlist.id)) },
                            onRename: playlist.isSystem ? nil : {
                                renameTarget = playlist
                                renameText = playlist.name
                            },
                            onDelete: playlist.isSystem ? nil : { deleteTarget = playlist }
                        )
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.playlists)
        }
        .task(id: "\(app.account.isSignedIn ? (app.account.accountKey ?? "account") : "guest")|\(app.refreshID)") {
            await loadAccountPlaylists()
        }
        .alert("New Playlist", isPresented: $showNewPlaylist) {
            TextField("Playlist name", text: $newPlaylistName)
            Button("Create") {
                if let playlist = app.library.createPlaylist(name: newPlaylistName) {
                    app.showToast("Created \(playlist.name)", style: .success)
                    app.push(.localPlaylist(playlist.id))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Give your playlist a name. You can add videos with the ⋯ menu on any video.")
        }
        .alert("Rename Playlist", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Playlist name", text: $renameText)
            Button("Rename") {
                if let target = renameTarget { app.library.renamePlaylist(target.id, name: renameText) }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .alert("Delete Playlist?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("Delete", role: .destructive) {
                if let target = deleteTarget {
                    app.library.deletePlaylist(target.id)
                    app.showToast("Deleted \(target.name)")
                }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("“\(deleteTarget?.name ?? "")” and its saved videos will be removed from this Mac. The videos stay on YouTube.")
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "play.rectangle.on.rectangle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text("YouTube")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                if let name = app.account.account?.name {
                    Text("· \(name)")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if loadingAccountPlaylists {
                    ProgressView().controlSize(.mini).tint(theme.accent)
                } else {
                    Button {
                        Task { await loadAccountPlaylists(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 28, height: 28)
                            .glassSurface(in: Circle(), interactive: true, fallbackFill: theme.chip)
                    }
                    .buttonStyle(.plain)
                    .help("Refresh YouTube playlists")
                }
            }
            if accountPlaylists.isEmpty {
                if let accountPlaylistError {
                    Text(accountPlaylistError)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.vertical, 8)
                } else if !loadingAccountPlaylists {
                    Text("No YouTube playlists found for this account.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.vertical, 8)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 22, alignment: .top)], alignment: .leading, spacing: 24) {
                    ForEach(accountPlaylists) { playlist in
                        PlaylistCard(playlist: playlist)
                    }
                }
            }
        }
    }

    private func loadAccountPlaylists(force: Bool = false) async {
        guard app.account.isSignedIn else {
            accountPlaylists = []
            accountPlaylistError = nil
            loadingAccountPlaylists = false
            return
        }
        if accountPlaylists.isEmpty || force { loadingAccountPlaylists = true }
        defer { loadingAccountPlaylists = false }
        let identity = app.account.accountKey
        do {
            let fetched = try await app.account.myPlaylists()
            guard !Task.isCancelled, app.account.accountKey == identity else { return }
            accountPlaylists = fetched
            accountPlaylistError = nil
        } catch {
            guard !Task.isCancelled, app.account.accountKey == identity else { return }
            accountPlaylistError = error.localizedDescription
        }
    }
}

struct LocalPlaylistCard: View {
    let playlist: LocalPlaylist
    let onOpen: () -> Void
    var onRename: (() -> Void)?
    var onDelete: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var hovering = false

    private var systemSymbol: String? {
        switch playlist.systemKey {
        case "favorites": return "heart.fill"
        case "watch_later": return "clock.fill"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onOpen) {
                ZStack {
                    if let symbol = systemSymbol {
                        LinearGradient(
                            colors: playlist.systemKey == "favorites"
                                ? [theme.accent.opacity(0.85), theme.accent.opacity(0.45)]
                                : [Color(hex: 0x3B82F6), Color(hex: 0x1D4ED8)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                        Image(systemName: symbol)
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    } else if let first = playlist.items.first {
                        RemoteImage(url: first.thumbnail)
                    } else {
                        theme.elevated.overlay(
                            Image(systemName: "list.and.film")
                                .font(.system(size: 34, weight: .light))
                                .foregroundStyle(theme.textTertiary)
                        )
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                    if hovering {
                        Circle().fill(Color.black.opacity(0.5)).frame(width: 46, height: 46)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                .overlay(alignment: .bottomLeading) {
                    Text("\(playlist.items.count) video\(playlist.items.count == 1 ? "" : "s")")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .padding(9)
                }
                .scaleEffect(hovering ? 1.012 : 1)
                .animation(.easeOut(duration: 0.16), value: hovering)
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Button(action: onOpen) {
                        Text(playlist.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    Text(playlist.isSystem ? "Built-in playlist" : "Local playlist")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer(minLength: 0)
                if onRename != nil || onDelete != nil {
                    Menu {
                        if let onRename { Button("Rename…", action: onRename) }
                        if let onDelete {
                            Divider()
                            Button("Delete Playlist", role: .destructive, action: onDelete)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: 26, height: 26)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open", action: onOpen)
            if let onRename { Button("Rename…", action: onRename) }
            if let onDelete {
                Divider()
                Button("Delete Playlist", role: .destructive, action: onDelete)
            }
        }
    }
}

// MARK: - Local playlist detail

struct LocalPlaylistDetailView: View {
    let playlistID: Int64
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showDelete = false

    private var playlist: LocalPlaylist? {
        app.library.playlists.first { $0.id == playlistID }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                if let playlist {
                    header(playlist)
                    let filtered = ContentFilter.filter(playlist.items, settings: app.settings.data, watched: app.library.watchedVideoIDs)
                    if playlist.items.isEmpty {
                        EmptyStateView(
                            symbol: "text.badge.plus",
                            title: "This playlist is empty",
                            message: "Use the ⋯ menu on any video and choose Save to Playlist to add it here.",
                            actionTitle: "Browse Home",
                            action: { app.goRoot(.home) }
                        )
                        .frame(minHeight: 320)
                    } else if filtered.isEmpty {
                        EmptyStateView(
                            symbol: "line.3.horizontal.decrease.circle",
                            title: "Everything here is filtered out",
                            message: "Your content filters hid all videos in this playlist."
                        )
                        .frame(minHeight: 280)
                    } else {
                        let positions = Dictionary(
                            playlist.items.enumerated().map { ($0.element.id, $0.offset) },
                            uniquingKeysWith: { first, _ in first }
                        )
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, video in
                                LocalPlaylistEntryRow(
                                    index: (positions[video.id] ?? index) + 1,
                                    video: video,
                                    playlistID: playlistID,
                                    playlistName: playlist.name
                                )
                            }
                        }
                    }
                } else {
                    EmptyStateView(
                        symbol: "list.and.film",
                        title: "Playlist not found",
                        message: "It may have been deleted.",
                        actionTitle: "Back to Playlists",
                        action: { app.goRoot(.playlists) }
                    )
                    .frame(minHeight: 380)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.localPlaylist(playlistID))
        }
        .alert("Rename Playlist", isPresented: $showRename) {
            TextField("Playlist name", text: $renameText)
            Button("Rename") { app.library.renamePlaylist(playlistID, name: renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete Playlist?", isPresented: $showDelete) {
            Button("Delete", role: .destructive) {
                app.library.deletePlaylist(playlistID)
                app.showToast("Playlist deleted")
                app.goRoot(.playlists)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(playlist?.name ?? "")” and its saved videos will be removed from this Mac. The videos stay on YouTube.")
        }
    }

    private func header(_ playlist: LocalPlaylist) -> some View {
        HStack(alignment: .top, spacing: 20) {
            ZStack {
                if let first = playlist.items.first {
                    RemoteImage(url: first.thumbnail)
                } else {
                    theme.elevated
                }
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                Image(systemName: playlist.systemKey == "favorites" ? "heart.fill" : playlist.systemKey == "watch_later" ? "clock.fill" : "list.and.film")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: 238, height: 134)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.name)
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                Text("\(playlist.items.count) video\(playlist.items.count == 1 ? "" : "s") · Local playlist on this Mac")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    if !playlist.items.isEmpty {
                        Button {
                            app.playLocalPlaylist(playlist.id)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                                Text("Play All").font(.system(size: 13.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(AccentButtonStyle(theme: theme, radius: 11))
                        Button {
                            app.playLocalPlaylist(playlist.id, shuffled: true)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "shuffle").font(.system(size: 12, weight: .semibold))
                                Text("Shuffle").font(.system(size: 13, weight: .semibold))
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
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if !playlist.isSystem {
                Menu {
                    Button("Rename…") {
                        renameText = playlist.name
                        showRename = true
                    }
                    Divider()
                    Button("Delete Playlist", role: .destructive) { showDelete = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(theme.chip))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }
}

struct LocalPlaylistEntryRow: View {
    let index: Int
    let video: VideoItem
    let playlistID: Int64
    let playlistName: String
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(theme.textTertiary)
                .frame(width: 28, alignment: .trailing)
                .padding(.top, 36)

            Button {
                app.openLocalPlaylistVideo(video, playlistID: playlistID)
            } label: {
                ZStack {
                    ThumbnailView(
                        video: video,
                        progress: app.library.historyEntry(for: video.id)?.fraction ?? 0,
                        showProgress: app.settings.data.historyEnabled
                    )
                    .frame(width: 176, height: 99)
                    if hovering {
                        Circle().fill(Color.black.opacity(0.55)).frame(width: 38, height: 38)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                    }
                }
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .onMiddleClick { app.openLocalPlaylistVideoInNewTab(video, playlistID: playlistID) }

            VStack(alignment: .leading, spacing: 5) {
                Button {
                    app.openLocalPlaylistVideo(video, playlistID: playlistID)
                } label: {
                    let title = DeArrowService.displayTitle(for: video, settings: app.settings.data)
                    Text(title.isEmpty ? "Untitled video" : title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .onMiddleClick { app.openLocalPlaylistVideoInNewTab(video, playlistID: playlistID) }
                .help(DeArrowService.displayTitle(for: video, settings: app.settings.data))
                if !video.channelName.isEmpty {
                    Button {
                        if let id = video.channelID { app.openChannel(id) }
                    } label: {
                        Text(video.channelName)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(video.channelID == nil)
                }
                MetadataLine(video: video, hideViewCounts: app.settings.data.hideViewCounts)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)

            Button {
                app.library.removeFromPlaylist(playlistID, videoID: video.id)
                app.showToast("Removed from \(playlistName)")
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .help("Remove from playlist")
            .padding(.top, 8)

            VideoActionsMenu(video: video)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? theme.hover.opacity(0.7) : Color.clear))
        .contextMenu { VideoContextMenu(video: video) }
    }
}
