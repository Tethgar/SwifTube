import SwiftUI

struct RemotePlaylistView: View {
    private enum ContinuationSource {
        case account
        case publicClient
    }

    let playlistID: String
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    @State private var info = PlaylistItem(id: "")
    @State private var description: String?
    @State private var videos: [VideoItem] = []
    @State private var continuation: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?
    @State private var descriptionExpanded = false
    @State private var continuationSource: ContinuationSource = .publicClient

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                if loading {
                    LoadingStateView(label: "Loading playlist…")
                        .frame(minHeight: 420)
                } else if let errorMessage, videos.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 420)
                } else {
                    let displayVideos = playableVideos
                    header(displayVideos: displayVideos)
                    listContent(displayVideos: displayVideos)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.remotePlaylist(playlistID: playlistID))
        }
        .onScrollGeometryChange(for: EndlessScrollMetrics.self) { geometry in
            EndlessScroll.metrics(geometry)
        } action: { _, metrics in
            handleScrollMetrics(metrics)
        }
        .task(id: "\(playlistID)|\(app.account.isSignedIn ? (app.account.accountKey ?? "account") : "guest")|\(app.refreshID)") {
            await load()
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

    private func header(displayVideos: [VideoItem]) -> some View {
        HStack(alignment: .top, spacing: 22) {
            Group {
                if let thumbnail = info.thumbnail ?? displayVideos.first?.thumbnail ?? videos.first?.thumbnail {
                    RemoteImage(url: thumbnail)
                } else {
                    theme.elevated.overlay(Image(systemName: "list.and.film").font(.system(size: 38, weight: .light)).foregroundStyle(theme.textTertiary))
                }
            }
            .frame(width: 290, height: 163)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Text(info.title.isEmpty ? "Playlist" : info.title)
                    .font(.system(size: 23, weight: .heavy))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    let hasChannel = !(info.channelName ?? "").isEmpty
                    if let channelID = info.channelID, !channelID.isEmpty {
                        Button {
                            app.openChannel(channelID)
                        } label: {
                            Text(info.channelName ?? "Channel")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                        }
                        .buttonStyle(.plain)
                    } else if let channel = info.channelName, !channel.isEmpty {
                        Text(channel).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                    }
                    if let count = info.videoCountText, !count.isEmpty {
                        if hasChannel { Text("·").foregroundStyle(theme.textTertiary) }
                        Text(count).font(.system(size: 13)).foregroundStyle(theme.textSecondary)
                    }
                }
                if let description, !description.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(description)
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                            .lineSpacing(2.5)
                            .lineLimit(descriptionExpanded ? nil : 3)
                            .textSelection(.enabled)
                        Button(descriptionExpanded ? "Show less" : "Show more") {
                            withAnimation(.easeInOut(duration: 0.18)) { descriptionExpanded.toggle() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(theme.accent)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    if let first = displayVideos.first {
                        Button {
                            app.openVideo(first, playlistID: info.id.isEmpty ? playlistID : info.id)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                                Text("Play All").font(.system(size: 13.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(AccentButtonStyle(theme: theme, radius: 11))
                    }
                    Button {
                        app.copyText("https://www.youtube.com/playlist?list=\(playlistID)", confirmation: "Playlist link copied")
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "link").font(.system(size: 12, weight: .semibold))
                            Text("Copy Link").font(.system(size: 13, weight: .semibold))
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playableVideos: [VideoItem] {
        ContentFilter.filter(videos, settings: app.settings.data, watched: app.library.watchedVideoIDs)
    }

    @ViewBuilder
    private func listContent(displayVideos: [VideoItem]) -> some View {
        if displayVideos.isEmpty {
            if videos.isEmpty {
                EmptyStateView(symbol: "list.and.film", title: "This playlist is empty", message: "No playable videos were returned for this playlist.")
                    .frame(minHeight: 260)
            } else {
                EmptyStateView(
                    symbol: "line.3.horizontal.decrease.circle",
                    title: "Your content filters hid this playlist",
                    message: "All \(videos.count) video\(videos.count == 1 ? "" : "s") here match a hidden category or blocked keyword. Adjust Content Filters in Settings to see them again."
                )
                .frame(minHeight: 260)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 4) {
                let positions = Dictionary(
                    videos.enumerated().map { ($0.element.id, $0.offset) },
                    uniquingKeysWith: { first, _ in first }
                )
                ForEach(Array(displayVideos.enumerated()), id: \.element.id) { index, video in
                    PlaylistVideoRow(
                        index: (positions[video.id] ?? index) + 1,
                        video: video,
                        playlistID: info.id.isEmpty ? playlistID : info.id
                    )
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

    private func load() async {
        loading = true
        errorMessage = nil
        continuation = nil
        failedLoadMoreToken = nil
        videos = []
        info = PlaylistItem(id: playlistID)
        description = nil
        do {
            // Signed in, ask the account's TV client so private and unlisted
            // playlists (Watch later, Liked videos, …) load too.
            let page: PlaylistPage
            if app.account.isSignedIn {
                do {
                    page = try await app.account.playlist(id: playlistID)
                    continuationSource = .account
                } catch {
                    if Task.isCancelled { return }
                    page = try await InnerTubeClient.shared.playlist(playlistID)
                    continuationSource = .publicClient
                }
            } else {
                page = try await InnerTubeClient.shared.playlist(playlistID)
                continuationSource = .publicClient
            }
            guard !Task.isCancelled else { return }
            var updatedInfo = page.info
            if updatedInfo.id.isEmpty { updatedInfo.id = playlistID }
            info = updatedInfo
            description = page.description
            videos = page.videos.map { video in
                var copy = video
                if copy.channelName.isEmpty { copy.channelName = updatedInfo.channelName ?? "" }
                if copy.channelID == nil { copy.channelID = updatedInfo.channelID }
                return copy
            }
            continuation = page.continuation
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func loadMore(token: String) async {
        guard !loadingMore, continuation == token else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let videos: [VideoItem]
            let next: String?
            switch continuationSource {
            case .account:
                let page = try await app.account.browseContinue(token)
                videos = page.items.compactMap(\.video)
                next = page.continuation
            case .publicClient:
                let page = try await InnerTubeClient.shared.playlistContinue(token)
                videos = page.videos
                next = page.continuation
            }
            guard continuation == token else { return }
            let existing = Set(self.videos.map(\.id))
            self.videos.append(contentsOf: videos.filter { !existing.contains($0.id) })
            failedLoadMoreToken = nil
            continuation = next == token ? nil : next
        } catch {
            guard !Task.isCancelled, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more playlist items", style: .error)
        }
    }
}

struct PlaylistVideoRow: View {
    let index: Int
    let video: VideoItem
    let playlistID: String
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
                app.openVideo(video, playlistID: playlistID)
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
            .onMiddleClick { app.openVideoFromMiddleClick(video, playlistID: playlistID) }

            VStack(alignment: .leading, spacing: 5) {
                Button {
                    app.openVideo(video, playlistID: playlistID)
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
                .onMiddleClick { app.openVideoFromMiddleClick(video, playlistID: playlistID) }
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

            VideoActionsMenu(video: video, playlistID: playlistID)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? theme.hover.opacity(0.7) : Color.clear))
        .contextMenu { VideoContextMenu(video: video, playlistID: playlistID) }
    }
}
