import AppKit
import SwiftUI

struct VideoCard: View {
    let video: VideoItem
    var playlistID: String? = nil
    var showChannelAvatar = true
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    private func openVideo() {
        let resolvedPlaylistID = playlistID ?? video.playlistID
        if NSEvent.modifierFlags.contains(.command) {
            app.openVideoInNewTab(video, playlistID: resolvedPlaylistID)
        } else {
            app.openVideo(video, playlistID: resolvedPlaylistID)
        }
    }

    private func openFromMiddleClick() {
        app.openVideoFromMiddleClick(video, playlistID: playlistID ?? video.playlistID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                openVideo()
            } label: {
                ZStack {
                    let box = app.library.progressBox(for: video.id)
                    let fraction = box.duration > 0 ? min(1, max(0, box.progress / box.duration)) : 0
                    ThumbnailView(
                        video: video,
                        progress: fraction,
                        showProgress: app.settings.data.historyEnabled
                    )
                    .aspectRatio(16 / 9, contentMode: .fit)
                    if hovering {
                        Circle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 46, height: 46)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                            .transition(.opacity)
                    }
                }
                .scaleEffect(hovering ? 1.012 : 1)
                .animation(.easeOut(duration: 0.16), value: hovering)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .onMiddleClick { openFromMiddleClick() }
            .help(DeArrowService.displayTitle(for: video, settings: app.settings.data))

            HStack(alignment: .top, spacing: 10) {
                if showChannelAvatar, let channelID = video.channelID, !channelID.isEmpty,
                   let avatar = video.channelAvatar, !avatar.isEmpty {
                    Button {
                        app.openChannel(channelID)
                    } label: {
                        AvatarView(url: avatar, size: 34)
                    }
                    .buttonStyle(.plain)
                    .help(video.channelName.isEmpty ? "Channel" : video.channelName)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        openVideo()
                    } label: {
                        let title = DeArrowService.displayTitle(for: video, settings: app.settings.data)
                        Text(title.isEmpty ? "Untitled video" : title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .onMiddleClick { openFromMiddleClick() }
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
                Spacer(minLength: 0)
                VideoActionsMenu(video: video, playlistID: playlistID ?? video.playlistID)
                    .padding(.top, -4)
                    .padding(.trailing, -6)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            VideoContextMenu(video: video, playlistID: playlistID)
        }
    }
}

struct VideoRow: View {
    enum Style { case search, related }
    let video: VideoItem
    var style: Style = .search
    var playlistID: String? = nil
    var stacked = false
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var resolvedAuthor: String?

    private var isStackedRelated: Bool { stacked && style == .related }

    private var displayChannelName: String {
        video.channelName.isEmpty ? (resolvedAuthor ?? "") : video.channelName
    }

    private func openVideo() {
        let resolvedPlaylistID = playlistID ?? video.playlistID
        if NSEvent.modifierFlags.contains(.command) {
            app.openVideoInNewTab(video, playlistID: resolvedPlaylistID)
        } else {
            app.openVideo(video, playlistID: resolvedPlaylistID)
        }
    }

    private func openFromMiddleClick() {
        app.openVideoFromMiddleClick(video, playlistID: playlistID ?? video.playlistID)
    }

    private var thumbnailButton: some View {
        Button {
            openVideo()
        } label: {
            ZStack {
                let box = app.library.progressBox(for: video.id)
                let fraction = box.duration > 0 ? min(1, max(0, box.progress / box.duration)) : 0
                ThumbnailView(
                    video: video,
                    progress: fraction,
                    showProgress: app.settings.data.historyEnabled,
                    badgeText: style == .related ? video.durationText : nil
                )
                .aspectRatio(16 / 9, contentMode: .fit)
                if hovering {
                    Circle().fill(Color.black.opacity(0.55)).frame(width: 40, height: 40)
                        .overlay(Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white).offset(x: 1))
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onMiddleClick { openFromMiddleClick() }
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: style == .related ? 4 : 6) {
            Button {
                openVideo()
            } label: {
                let title = DeArrowService.displayTitle(for: video, settings: app.settings.data)
                Text(title.isEmpty ? "Untitled video" : title)
                    .font(.system(size: style == .related ? (isStackedRelated ? 13 : 13.5) : 16, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(style == .related ? 2 : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            .onMiddleClick { openFromMiddleClick() }
            .help(DeArrowService.displayTitle(for: video, settings: app.settings.data))

            if style == .search {
                MetadataLine(video: video, hideViewCounts: app.settings.data.hideViewCounts)
            }

            if !displayChannelName.isEmpty {
                Button {
                    if let id = video.channelID { app.openChannel(id) }
                } label: {
                    HStack(spacing: 7) {
                        if style == .search, let avatar = video.channelAvatar, !avatar.isEmpty {
                            AvatarView(url: avatar, size: 24)
                        }
                        Text(displayChannelName)
                            .font(.system(size: isStackedRelated ? 12 : 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(video.channelID == nil)
            }

            if style == .related {
                MetadataLine(
                    video: video,
                    hideViewCounts: app.settings.data.hideViewCounts,
                    fontSize: isStackedRelated ? 11.5 : 12
                )
            } else if let snippet = video.descriptionSnippet, !snippet.isEmpty {
                Text(snippet)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(2)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        Group {
            if isStackedRelated {
                VStack(alignment: .leading, spacing: 8) {
                    thumbnailButton
                        .frame(maxWidth: .infinity)
                    textColumn
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    thumbnailButton
                        .frame(width: style == .related ? 168 : 260)
                    textColumn
                    if style == .search {
                        VideoActionsMenu(video: video, playlistID: playlistID ?? video.playlistID)
                    }
                }
            }
        }
        .padding(.vertical, style == .related ? 6 : 8)
        .padding(.horizontal, style == .related ? 6 : 4)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovering ? theme.hover : Color.clear)
        )
        .onHover { hovering = $0 }
        .contextMenu { VideoContextMenu(video: video, playlistID: playlistID) }
        .task(id: video.id) {
            guard video.channelName.isEmpty else { return }
            resolvedAuthor = nil
            if let name = await VideoAuthorService.shared.author(videoID: video.id), !Task.isCancelled {
                resolvedAuthor = name
            }
        }
    }
}

struct VideoActionsMenu: View {
    let video: VideoItem
    var playlistID: String? = nil
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        Menu {
            VideoContextMenu(video: video, playlistID: playlistID)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
    }
}

struct VideoContextMenu: View {
    let video: VideoItem
    var playlistID: String? = nil
    @Environment(AppState.self) private var app

    var body: some View {
        Button {
            app.presentSaveSheet(video)
        } label: {
            Label("Save to Playlist…", systemImage: "text.badge.plus")
        }
        Button {
            app.openVideoInNewTab(video, playlistID: playlistID ?? video.playlistID)
        } label: {
            Label("Open in New Tab", systemImage: "plus.rectangle.on.rectangle")
        }
        Menu {
            DownloadMenuItems(video: video)
        } label: {
            Label("Download", systemImage: "arrow.down.circle")
        }
        Divider()
        Button {
            app.copyText(DeArrowService.displayTitle(for: video, settings: app.settings.data), confirmation: "Title copied")
        } label: {
            Label("Copy Title", systemImage: "doc.on.doc")
        }
        Button {
            app.copyLink(video)
        } label: {
            Label("Copy Link", systemImage: "link")
        }
        Button {
            app.openInYouTube(video)
        } label: {
            Label("Open on YouTube", systemImage: "safari")
        }
        if let channelID = video.channelID, !channelID.isEmpty {
            Divider()
            Button {
                app.openChannel(channelID)
            } label: {
                Label("Go to Channel", systemImage: "person.crop.circle")
            }
        }
    }
}

/// Shared download menu. The first item uses the default quality chosen in
/// Settings → Downloads; the rest of the list lets you override it per download.
struct DownloadMenuItems: View {
    let video: VideoItem
    @Environment(AppState.self) private var app

    var body: some View {
        let defaultQuality = DownloadQuality(rawValue: app.settings.data.downloadQuality) ?? .best
        Button {
            app.startDownload(video: video, quality: defaultQuality)
        } label: {
            Label("Download · \(defaultQuality.rawValue)", systemImage: "arrow.down.circle.fill")
        }
        Divider()
        ForEach(DownloadQuality.allCases) { quality in
            Button {
                app.startDownload(video: video, quality: quality)
            } label: {
                Text(quality == defaultQuality ? "\(quality.rawValue) (default)" : quality.rawValue)
            }
        }
    }
}

/// Glass-friendly download options button. SwiftUI `Menu` labels drop
/// background/glass styling on macOS, so the action pill stays a normal
/// Button and presents the quality choices in a popover.
struct DownloadMenuButton<Label: View>: View {
    let video: VideoItem
    @ViewBuilder var label: () -> Label
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var showingOptions = false

    var body: some View {
        Button {
            showingOptions.toggle()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                let defaultQuality = DownloadQuality(rawValue: app.settings.data.downloadQuality) ?? .best
                option("Download · \(defaultQuality.rawValue)", symbol: "arrow.down.circle.fill", accented: true) {
                    app.startDownload(video: video, quality: defaultQuality)
                }
                Divider()
                ForEach(DownloadQuality.allCases) { quality in
                    option(quality == defaultQuality ? "\(quality.rawValue) (default)" : quality.rawValue, symbol: nil) {
                        app.startDownload(video: video, quality: quality)
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 220)
            .environment(app)
            .environment(\.theme, theme)
            .tint(theme.accent)
            .preferredColorScheme(app.settings.resolvedColorScheme)
        }
    }

    private func option(_ title: String, symbol: String?, accented: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button {
            showingOptions = false
            action()
        } label: {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).frame(width: 16)
                }
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: accented ? .semibold : .medium))
            .foregroundStyle(accented ? theme.accent : theme.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(theme: theme, radius: 6, horizontalPadding: 0, verticalPadding: 0,
                                      hoverFill: theme.accent.opacity(0.18)))
    }
}

struct ChannelCard: View {
    let channel: ChannelItem
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            app.openChannel(channel.id)
        } label: {
            HStack(alignment: .top, spacing: 18) {
                AvatarView(url: channel.avatar, size: 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text(channel.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    let details = [channel.handle, channel.subscribersText, channel.videoCountText].compactMap { $0 }.filter { !$0.isEmpty }
                    if !details.isEmpty {
                        Text(details.joined(separator: "  ·  "))
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                    if let description = channel.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 6)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(theme)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovering ? theme.hover.opacity(0.6) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct PlaylistCard: View {
    let playlist: PlaylistItem
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            app.openPlaylist(playlist.id)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let thumbnail = playlist.thumbnail {
                            RemoteImage(url: thumbnail)
                        } else {
                            theme.elevated.overlay(
                                Image(systemName: "list.and.film")
                                    .font(.system(size: 32, weight: .light))
                                    .foregroundStyle(theme.textTertiary)
                            )
                        }
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                    .overlay(alignment: .bottomTrailing) {
                        if let count = playlist.videoCountText, !count.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "list.bullet").font(.system(size: 10, weight: .bold))
                                Text(count).font(.system(size: 11, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.78)))
                            .padding(7)
                        }
                    }
                    .overlay(alignment: .center) {
                        if hovering {
                            Circle().fill(Color.black.opacity(0.55)).frame(width: 46, height: 46)
                                .overlay(Image(systemName: "play.square.stack.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(.white))
                        }
                    }
                }
                .scaleEffect(hovering ? 1.012 : 1)
                .animation(.easeOut(duration: 0.16), value: hovering)

                Text(playlist.title.isEmpty ? "Untitled playlist" : playlist.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                if let channel = playlist.channelName, !channel.isEmpty {
                    Text(channel)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Sheet for saving any video into Favorites, Watch Later or a custom playlist.
struct SaveToPlaylistSheet: View {
    let video: VideoItem
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""
    @State private var accountPlaylists: [PlaylistItem] = []
    @State private var accountContaining: [String: Bool] = [:]
    @State private var loadingAccount = false
    @State private var accountBusy: Set<String> = []
    @State private var accountError: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                ThumbnailView(video: video, showProgress: false)
                    .frame(width: 112, height: 63)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Save to Playlist")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    Text(DeArrowService.displayTitle(for: video, settings: app.settings.data))
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 6, verticalPadding: 6))
                .foregroundStyle(theme.textSecondary)
                .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            DividerLine()

            ScrollView {
                LazyVStack(spacing: 4) {
                    if app.account.isSignedIn {
                        HStack(spacing: 6) {
                            Image(systemName: "play.rectangle.on.rectangle")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(theme.accent)
                            Text("YouTube · \(app.account.account?.name ?? "Account")")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(theme.textSecondary)
                            Spacer()
                            if loadingAccount { ProgressView().controlSize(.mini).tint(theme.textSecondary) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 4)

                        if let accountError {
                            Text(accountError)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if accountPlaylists.isEmpty && !loadingAccount {
                            Text("No YouTube playlists found for this account.")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        ForEach(accountPlaylists) { playlist in
                            let saved = accountContaining[playlist.id] ?? false
                            let busy = accountBusy.contains(playlist.id)
                            Button {
                                toggleAccountPlaylist(playlist)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.square.stack")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(theme.textSecondary)
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(playlist.title.isEmpty ? "Untitled playlist" : playlist.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                        if let count = playlist.videoCountText, !count.isEmpty {
                                            Text(count)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(theme.textTertiary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if busy {
                                        ProgressView().controlSize(.mini).tint(theme.textSecondary)
                                    } else {
                                        Image(systemName: saved ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 17))
                                            .foregroundStyle(saved ? theme.accent : theme.textTertiary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(theme.hover.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                        }

                        DividerLine().padding(.vertical, 6)
                        Text("On this Mac")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)
                    }

                    ForEach(app.library.playlists.filter {
                        !(app.account.isSignedIn && $0.systemKey == "watch_later")
                    }) { playlist in
                        let saved = playlist.items.contains { $0.id == video.id }
                        Button {
                            let added = app.library.toggleInPlaylist(playlist.id, video: video)
                            app.showToast(added ? "Saved to \(playlist.name)" : "Removed from \(playlist.name)", style: .success)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: playlist.systemKey == "favorites" ? "heart.fill" : playlist.systemKey == "watch_later" ? "clock.fill" : "list.bullet")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(playlist.systemKey == "favorites" ? theme.accent : theme.textSecondary)
                                    .frame(width: 26)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(playlist.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(theme.textPrimary)
                                    Text("\(playlist.items.count) video\(playlist.items.count == 1 ? "" : "s")")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(theme.textTertiary)
                                }
                                Spacer()
                                Image(systemName: saved ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 17))
                                    .foregroundStyle(saved ? theme.accent : theme.textTertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(theme.hover.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 320)

            DividerLine()
            HStack(spacing: 8) {
                TextField("New playlist name", text: $newPlaylistName)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    .onSubmit(createPlaylist)
                Button("Create & Save", action: createPlaylist)
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .disabled(newPlaylistName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 440, height: 510)
        .background(theme.card)
        .onAppear { nameFocused = false }
        .task(id: "\(video.id)|\(app.account.isSignedIn ? (app.account.accountKey ?? "account") : "guest")") {
            await loadAccountPlaylists()
        }
    }

    private func loadAccountPlaylists() async {
        guard app.account.isSignedIn else {
            accountPlaylists = []
            accountContaining = [:]
            accountError = nil
            return
        }
        loadingAccount = true
        defer { loadingAccount = false }
        let playlists = try? await app.account.myPlaylists()
        let containing = try? await app.account.playlistsContaining(videoID: video.id)
        guard !Task.isCancelled else { return }
        accountPlaylists = playlists ?? []
        accountContaining = containing ?? [:]
        if playlists == nil { accountError = "Could not load your YouTube playlists." } else { accountError = nil }
    }

    private func toggleAccountPlaylist(_ playlist: PlaylistItem) {
        guard !accountBusy.contains(playlist.id) else { return }
        let target = !(accountContaining[playlist.id] ?? false)
        accountBusy.insert(playlist.id)
        Task {
            defer { accountBusy.remove(playlist.id) }
            do {
                if target {
                    try await app.account.addToAccountPlaylist(playlistID: playlist.id, videoID: video.id)
                } else {
                    try await app.account.removeFromAccountPlaylist(playlistID: playlist.id, videoID: video.id)
                }
                accountContaining[playlist.id] = target
                let name = playlist.title.isEmpty ? "playlist" : playlist.title
                app.showToast(target ? "Saved to \(name) on YouTube" : "Removed from \(name) on YouTube", style: .success)
            } catch {
                app.showToast("YouTube did not accept that: \(error.localizedDescription)", style: .error)
            }
        }
    }

    private func createPlaylist() {
        guard let playlist = app.library.createPlaylist(name: newPlaylistName) else { return }
        app.library.addToPlaylist(playlist.id, video: video)
        app.showToast("Saved to \(playlist.name)", style: .success)
        newPlaylistName = ""
    }
}
