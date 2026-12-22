import AppKit
import SwiftUI

struct ShortsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    @State private var items: [VideoItem] = []
    @State private var continuation: String?
    @State private var index = 0
    @State private var loading = true
    @State private var loadingMore = false
    @State private var errorMessage: String?

    private var player: PlayerController { app.player }
    private var currentShort: VideoItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                theme.background
                if loading {
                    LoadingStateView(label: "Loading Shorts…")
                } else if let errorMessage, items.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await loadFeed() } }
                } else if let short = currentShort {
                    let availableHeight = max(420, geo.size.height - 36)
                    let cardHeight = min(availableHeight, 780)
                    let cardWidth = cardHeight * 9 / 16
                    HStack(spacing: 30) {
                        Spacer(minLength: 0)
                        ZStack {
                            ShortsChrome(player: player)
                            navigationButtons
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: theme.shadow, radius: 24, y: 10)
                        .gesture(
                            DragGesture(minimumDistance: 30)
                                .onEnded { value in
                                    if value.translation.height < -60 { goNext() }
                                    else if value.translation.height > 60 { goPrevious() }
                                }
                        )

                        infoColumn(short, height: cardHeight)
                            .frame(width: 330)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(symbol: "bolt.slash", title: "No Shorts right now", message: "YouTube did not return any Shorts for this session.", actionTitle: "Reload", action: { Task { await loadFeed() } })
                }
            }
        }
        .task(id: app.refreshID) {
            await loadFeed()
        }
        .task(id: currentShort?.id) {
            guard let short = currentShort else { return }
            player.load(videoID: short.id, playlistID: nil, mode: .short)
            player.isLooping = true
        }
        .onChange(of: player.watchInfo?.id) { _, _ in
            guard let info = player.watchInfo, items.indices.contains(index), items[index].id == info.id else { return }
            var item = items[index]
            item.title = info.title
            item.channelName = info.channel.name
            item.channelID = info.channel.id
            item.channelAvatar = info.channel.avatar
            item.viewsText = info.viewsText
            item.isShort = true
            items[index] = item
        }
        .background(
            KeyMonitorView { event in
                guard app.route.isShortsRoute, !app.isFullscreenPlayer else { return false }
                if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView || responder is NSTextField { return false }
                if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
                switch event.keyCode {
                case 126: // Up arrow
                    goPrevious()
                    return true
                case 125: // Down arrow
                    goNext()
                    return true
                default:
                    return handleWatchKey(event, app: app, isOverlay: false)
                }
            }
        )
    }

    private var navigationButtons: some View {
        HStack {
            Spacer()
            VStack(spacing: 10) {
                Button {
                    goPrevious()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .disabled(index == 0)
                .opacity(index == 0 ? 0.35 : 1)
                .help("Previous Short (↑)")
                Button {
                    goNext()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .help("Next Short (↓)")
            }
            .padding(.trailing, 12)
        }
    }

    @ViewBuilder
    private func infoColumn(_ short: VideoItem, height: CGFloat) -> some View {
        let info = player.watchInfo?.id == short.id ? player.watchInfo : nil
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(theme.accent)
                Text("Shorts").font(.system(size: 20, weight: .heavy)).foregroundStyle(theme.textPrimary)
                Spacer()
                if items.count > 0 {
                    Text("\(index + 1) / \(items.count)\(continuation != nil ? "+" : "")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                        .monospacedDigit()
                }
            }

            if let info {
                HStack(spacing: 11) {
                    Button {
                        app.openChannel(info.channel.id)
                    } label: {
                        HStack(spacing: 10) {
                            AvatarView(url: info.channel.avatar, size: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.channel.name.isEmpty ? "Channel" : info.channel.name)
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                if let subs = info.channel.subscribersText, !subs.isEmpty {
                                    Text(subs).font(.system(size: 11.5)).foregroundStyle(theme.textSecondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(info.channel.id.isEmpty)
                    Spacer(minLength: 6)
                    if !info.channel.id.isEmpty {
                        let subscribed = app.library.isSubscribed(info.channel.id)
                        Button {
                            Task {
                                let now = await app.toggleSubscription(channelID: info.channel.id, name: info.channel.name, avatar: info.channel.avatar)
                                app.showToast(now ? "Subscribed to \(info.channel.name)" : "Unsubscribed", style: .success)
                            }
                        } label: {
                            Text(subscribed ? "Subscribed" : "Subscribe")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(subscribed ? theme.textPrimary : Color.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(subscribed ? theme.elevated : theme.accent))
                                .overlay(Capsule().strokeBorder(subscribed ? theme.border : Color.clear, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(info.title.isEmpty ? "Short" : info.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if !app.settings.data.hideViewCounts, !info.viewsText.isEmpty {
                        Text(info.viewsText).foregroundStyle(theme.textSecondary)
                    }
                    if !info.dateText.isEmpty {
                        Text(info.dateText).foregroundStyle(theme.textSecondary)
                    }
                }
                .font(.system(size: 12.5))

                if !info.description.isEmpty {
                    Text(info.description)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineSpacing(2.5)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }

                DividerLine()

                HStack(spacing: 9) {
                    Button {
                        app.presentSaveSheet(short)
                    } label: {
                        infoPill(symbol: "text.badge.plus", text: "Save")
                    }
                    .buttonStyle(.plain)
                    Button {
                        app.copyLink(short, at: player.currentTime)
                    } label: {
                        infoPill(symbol: "link", text: "Share")
                    }
                    .buttonStyle(.plain)
                    Menu {
                        DownloadMenuItems(video: short)
                    } label: {
                        infoPill(symbol: "arrow.down.circle", text: "Download")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Button {
                    app.push(.watch(videoID: short.id))
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.rectangle").font(.system(size: 13, weight: .semibold))
                        Text("Watch in regular player").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.chip))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 5) {
                    shortcutLine("↑", "Previous Short")
                    shortcutLine("↓", "Next Short")
                    shortcutLine("Space", "Play or pause")
                    shortcutLine("F", "Fullscreen")
                    shortcutLine("P", "Picture in Picture")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.card.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 11) {
                        Circle().fill(theme.elevated).frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 140, height: 12)
                            RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 90, height: 10)
                        }
                    }
                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(height: 14)
                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 240, height: 12)
                    RoundedRectangle(cornerRadius: 4).fill(theme.elevated).frame(width: 180, height: 12)
                }
                .redacted(reason: .placeholder)
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(maxHeight: height, alignment: .top)
        .cardSurface(theme)
    }

    private func infoPill(symbol: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(theme.textPrimary)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Capsule().fill(theme.chip))
        .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
    }

    private func shortcutLine(_ key: String, _ label: String) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(theme.chip, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .frame(minWidth: 34)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textSecondary)
        }
    }

    // MARK: - Feed navigation

    private func goNext() {
        if index + 1 < items.count {
            index += 1
            prefetchIfNeeded()
        } else if continuation != nil {
            Task {
                await loadMoreFeed()
                if index + 1 < items.count { index += 1 }
            }
        } else if !items.isEmpty {
            index = 0
        }
    }

    private func goPrevious() {
        guard index > 0 else { return }
        index -= 1
    }

    private func prefetchIfNeeded() {
        if index >= items.count - 2, continuation != nil {
            Task { await loadMoreFeed() }
        }
    }

    private func loadFeed() async {
        loading = true
        errorMessage = nil
        items = []
        continuation = nil
        index = 0
        do {
            let seed = app.library.history.first(where: { $0.video.isShort })?.video.id
            let result = try await InnerTubeClient.shared.shortsFeed(token: nil, seed: seed)
            guard !Task.isCancelled else { return }
            items = result.items.filter { allowsShort($0) }
            continuation = result.continuation
            if items.isEmpty { errorMessage = "No Shorts are available right now." }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func loadMoreFeed() async {
        guard !loadingMore, let token = continuation else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let result = try await InnerTubeClient.shared.shortsFeed(token: token, seed: nil)
            guard continuation == token else { return }
            let existing = Set(items.map(\.id))
            items.append(contentsOf: result.items.filter { allowsShort($0) && !existing.contains($0.id) })
            continuation = result.continuation == token ? nil : result.continuation
        } catch {
            app.showToast("Could not load more Shorts", style: .error)
        }
    }

    private func allowsShort(_ video: VideoItem) -> Bool {
        if app.settings.data.hideShorts { return false }
        return ContentFilter.allows(video, settings: app.settings.data, watched: [])
    }
}

/// Compact controls sized for the vertical Shorts player.
struct ShortsChrome: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let player: PlayerController
    @State private var hovering = false

    private var showControls: Bool { hovering || !player.isPlaying || player.phase != .ready }

    var body: some View {
        ZStack {
            PlayerLayerView(player: player.player, isActiveLayer: !app.isFullscreenPlayer) { controller in
                player.attachPiPController(controller)
            }

            switch player.phase {
            case .idle, .loading:
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Loading Short…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.75))
                }
            case .failed(let message):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 26, weight: .light)).foregroundStyle(.white)
                    Text("Could not play this Short").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    Text(message).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.65)).multilineTextAlignment(.center).lineLimit(4)
                    Button("Try Again") { player.retry() }.buttonStyle(AccentButtonStyle(theme: theme))
                }
                .padding(20)
            case .ready:
                if player.isCaptionOverlayVisible {
                    Text(player.currentCaption)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 16)
                        .padding(.bottom, showControls ? 98 : 50)
                        .allowsHitTesting(false)
                }
                if !player.isPlaying, !player.isBuffering {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Circle().fill(Color.black.opacity(0.5)).frame(width: 62, height: 62)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 24, weight: .bold)).foregroundStyle(.white).offset(x: 2))
                    }
                    .buttonStyle(.plain)
                } else if player.isBuffering {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    if player.phase == .ready {
                        Button {
                            player.toggleMute()
                        } label: {
                            Image(systemName: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                        }
                        .buttonStyle(.plain)
                        .help("Mute (M)")
                        Button {
                            app.isFullscreenPlayer = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                        }
                        .buttonStyle(.plain)
                        .help("Fullscreen (F)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 68)

                Spacer(minLength: 0)

                if showControls, player.phase == .ready {
                    ShortsPlaybackControls(player: player)
                        .padding(.horizontal, 10)
                        .padding(.top, 26)
                        .padding(.bottom, 8)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showControls)

            if let toast = player.activeSkipToast, showControls {
                SponsorSkipBanner(toast: toast, player: player, theme: theme)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 96)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
            }
        }
        .clipped()
        .onHover { hovering = $0 }
    }
}

private struct ShortsPlaybackControls: View {
    let player: PlayerController

    var body: some View {
        VStack(spacing: 5) {
            PlayerScrubBar(
                duration: player.duration, currentTime: player.currentTime, loadedTime: player.loadedTime,
                chapters: [], segments: player.markerSegments
            ) { target in
                player.seek(to: target)
            }
            HStack(spacing: 2) {
                PlayerIconButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", size: 16) {
                    player.togglePlayPause()
                }
                PlayerIconButton(symbol: "gobackward.10") { player.skip(by: -10) }
                PlayerIconButton(symbol: "goforward.10") { player.skip(by: 10) }
                Text(TimeFormat.duration(player.currentTime))
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.leading, 4)
                Spacer(minLength: 0)
                PlayerIconButton(symbol: player.isPiPActive ? "pip.exit" : "pip.enter", active: player.isPiPActive) {
                    player.togglePictureInPicture()
                }
                PlayerIconButton(symbol: player.isLooping ? "repeat.circle.fill" : "repeat", active: player.isLooping) {
                    player.toggleLoop()
                }
            }
        }
    }
}
