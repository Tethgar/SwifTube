import AppKit
import SwiftUI

/// Responsive geometry for the Shorts screen. The vertical video fills the
/// available height with a small top/bottom inset; when that card would leave
/// too little room for the info panel, the info panel stacks below instead.
enum ShortsLayout {
    enum Mode: Equatable {
        case sideBySide(cardHeight: CGFloat, infoWidth: CGFloat)
        case stacked(cardHeight: CGFloat, infoWidth: CGFloat)
    }

    static let verticalPadding: CGFloat = 16
    static let compactHorizontalPadding: CGFloat = 16
    static let regularHorizontalPadding: CGFloat = 22
    static let compactTrailingPadding: CGFloat = 28
    static let regularTrailingPadding: CGFloat = 32
    static let compactColumnSpacing: CGFloat = 18
    static let regularColumnSpacing: CGFloat = 30
    static let minInfoWidth: CGFloat = 220
    static let maxInfoWidth: CGFloat = 330
    static let compactInfoMaxWidth: CGFloat = 560
    static let stackedMinCardHeight: CGFloat = 280

    static func cardWidth(forCardHeight height: CGFloat) -> CGFloat {
        height * 9 / 16
    }

    static func horizontalPadding(for contentWidth: CGFloat) -> CGFloat {
        contentWidth < 900 ? compactHorizontalPadding : regularHorizontalPadding
    }

    static func columnSpacing(for contentWidth: CGFloat) -> CGFloat {
        contentWidth < 900 ? compactColumnSpacing : regularColumnSpacing
    }

    static func trailingPadding(for contentWidth: CGFloat) -> CGFloat {
        contentWidth < 900 ? compactTrailingPadding : regularTrailingPadding
    }

    static func layout(contentWidth: CGFloat, contentHeight: CGFloat) -> Mode {
        let width = max(0, contentWidth)
        let height = max(0, contentHeight)
        let preferredCardHeight = max(280, height - verticalPadding * 2)
        let preferredCardWidth = cardWidth(forCardHeight: preferredCardHeight)
        let hPad = horizontalPadding(for: width)
        let trailingPad = trailingPadding(for: width)
        let spacing = columnSpacing(for: width)
        let availableInfoWidth = width - hPad - trailingPad - spacing - preferredCardWidth
        if availableInfoWidth >= minInfoWidth {
            return .sideBySide(
                cardHeight: preferredCardHeight,
                infoWidth: min(maxInfoWidth, availableInfoWidth)
            )
        }

        let stackedWidth = max(0, width - compactHorizontalPadding - compactTrailingPadding)
        let stackedInfoWidth = min(compactInfoMaxWidth, max(200, stackedWidth))
        let widthLimitedCardHeight = stackedWidth * 16 / 9
        let stackedCardHeight = min(preferredCardHeight, max(stackedMinCardHeight, widthLimitedCardHeight))
        return .stacked(cardHeight: stackedCardHeight, infoWidth: stackedInfoWidth)
    }
}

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
                    shortsLayout(short, size: geo.size)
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
            app.library.markShortSeen(short.id)
            player.load(videoID: short.id, playlistID: nil, mode: .short)
            player.isLooping = true
        }
        .onAppear {
            app.playerPresentation.notifyShortsPortalReady()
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
                    if event.isARepeat { return true }
                    goPrevious()
                    return true
                case 125: // Down arrow
                    if event.isARepeat { return true }
                    goNext()
                    return true
                default:
                    return handleWatchKey(event, app: app, isOverlay: false)
                }
            }
        )
    }

    @ViewBuilder
    private func shortsLayout(_ short: VideoItem, size: CGSize) -> some View {
        switch ShortsLayout.layout(contentWidth: size.width, contentHeight: size.height) {
        case .sideBySide(let cardHeight, let infoWidth):
            HStack(spacing: ShortsLayout.columnSpacing(for: size.width)) {
                Spacer(minLength: 0)
                shortsCard(height: cardHeight, allowsVerticalNavigation: true)
                infoColumn(short, width: infoWidth, height: cardHeight)
                Spacer(minLength: 0)
            }
            .padding(.leading, ShortsLayout.horizontalPadding(for: size.width))
            .padding(.trailing, ShortsLayout.trailingPadding(for: size.width))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .stacked(let cardHeight, let infoWidth):
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 18) {
                    // In the stacked layout the page itself scrolls; let the
                    // ScrollView receive wheel gestures over the card instead
                    // of stealing them for Shorts navigation.
                    shortsCard(height: cardHeight, allowsVerticalNavigation: false)
                    infoColumn(short, width: infoWidth, height: nil)
                }
                .frame(maxWidth: .infinity)
                .padding(.leading, ShortsLayout.compactHorizontalPadding)
                .padding(.trailing, ShortsLayout.compactTrailingPadding)
                .padding(.vertical, ShortsLayout.verticalPadding)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func shortsCard(height: CGFloat, allowsVerticalNavigation: Bool) -> some View {
        let width = ShortsLayout.cardWidth(forCardHeight: height)
        let card = ZStack {
            ShortsChrome(player: player)
            navigationButtons
        }
        .frame(width: width, height: height)
        .background(
            ShortsSwipeMonitor(
                isEnabled: app.route.isShortsRoute && !app.isFullscreenPlayer && allowsVerticalNavigation
            ) { action in
                switch action {
                case .next: goNext()
                case .previous: goPrevious()
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: theme.shadow, radius: 24, y: 10)

        if allowsVerticalNavigation {
            card.gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        if value.translation.height < -60 { goNext() }
                        else if value.translation.height > 60 { goPrevious() }
                    }
            )
        } else {
            card
        }
    }

    private var navigationButtons: some View {
        HStack {
            Spacer()
            glassContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        goPrevious()
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .glassSurface(in: Circle(), interactive: true, fallbackFill: Color.black.opacity(0.5))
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
                            .glassSurface(in: Circle(), interactive: true, fallbackFill: Color.black.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .help("Next Short (↓)")
                }
            }
            .padding(.trailing, 12)
        }
    }

    @ViewBuilder
    private func infoColumn(_ short: VideoItem, width: CGFloat, height: CGFloat?) -> some View {
        let info = player.watchInfo?.id == short.id ? player.watchInfo : nil
        let compact = width < 280
        let padding: CGFloat = width < 260 ? 14 : (width < 320 ? 16 : 20)
        if let height {
            ScrollView(.vertical, showsIndicators: false) {
                infoBody(short, info: info, compact: compact)
                    .padding(padding)
                    .frame(minHeight: height, alignment: .top)
            }
            .frame(width: width, height: height)
            .cardSurface(theme)
        } else {
            infoBody(short, info: info, compact: compact)
                .padding(padding)
                .frame(width: width, alignment: .leading)
                .cardSurface(theme)
        }
    }

    @ViewBuilder
    private func infoBody(_ short: VideoItem, info: WatchInfo?, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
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
                if compact {
                    VStack(alignment: .leading, spacing: 10) {
                        channelButton(info)
                        if !info.channel.id.isEmpty {
                            subscribeButton(info, fullWidth: true)
                        }
                    }
                } else {
                    HStack(spacing: 11) {
                        channelButton(info)
                        Spacer(minLength: 6)
                        if !info.channel.id.isEmpty {
                            subscribeButton(info, fullWidth: false)
                        }
                    }
                }

                Text(info.title.isEmpty ? "Short" : info.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                metadataRow(info)

                if !info.description.isEmpty {
                    Text(info.description)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineSpacing(2.5)
                        .lineLimit(compact ? 3 : 4)
                        .textSelection(.enabled)
                }

                DividerLine()

                glassContainer(spacing: 7) {
                    if compact {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 7) {
                                saveButton(short)
                                shareButton(short)
                            }
                            downloadButton(short)
                        }
                    } else {
                        HStack(spacing: 7) {
                            saveButton(short)
                            shareButton(short)
                            downloadButton(short)
                        }
                    }
                }

                Button {
                    app.push(.watch(videoID: short.id))
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.rectangle").font(.system(size: 13, weight: .semibold))
                        Text("Watch in regular player")
                            .font(.system(size: compact ? 12.5 : 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, compact ? 8 : 14)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .glassSurface(
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous),
                        interactive: true,
                        fallbackFill: theme.chip,
                        fallbackStroke: theme.hairline
                    )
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
    }

    private func channelButton(_ info: WatchInfo) -> some View {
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
    }

    @ViewBuilder
    private func subscribeButton(_ info: WatchInfo, fullWidth: Bool) -> some View {
        let subscribed = app.library.isSubscribed(info.channel.id)
        Button {
            Task {
                let change = await app.toggleSubscription(channelID: info.channel.id, name: info.channel.name, avatar: info.channel.avatar)
                guard change.didChange else { return }
                app.showToast(change.isSubscribed ? "Subscribed to \(info.channel.name)" : "Unsubscribed", style: .success)
            }
        } label: {
            Text(subscribed ? "Subscribed" : "Subscribe")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(subscribed ? theme.textPrimary : Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: fullWidth ? .infinity : nil)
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

    @ViewBuilder
    private func metadataRow(_ info: WatchInfo) -> some View {
        let views = app.settings.data.hideViewCounts || info.viewsText.isEmpty ? nil : info.viewsText
        let date = info.dateText.isEmpty ? nil : info.dateText
        if views != nil || date != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if let views { Text(views).foregroundStyle(theme.textSecondary) }
                    if let date { Text(date).foregroundStyle(theme.textSecondary) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let views { Text(views).foregroundStyle(theme.textSecondary) }
                    if let date { Text(date).foregroundStyle(theme.textSecondary) }
                }
            }
            .font(.system(size: 12.5))
        }
    }

    private func saveButton(_ short: VideoItem) -> some View {
        Button {
            app.presentSaveSheet(short)
        } label: {
            infoPill(symbol: "text.badge.plus", text: "Save")
        }
        .buttonStyle(.plain)
    }

    private func shareButton(_ short: VideoItem) -> some View {
        Button {
            app.copyLink(short, at: player.currentTime)
        } label: {
            infoPill(symbol: "link", text: "Share")
        }
        .buttonStyle(.plain)
    }

    private func downloadButton(_ short: VideoItem) -> some View {
        DownloadMenuButton(video: short) {
            infoPill(symbol: "arrow.down.circle", text: "Download")
        }
    }

    private func infoPill(symbol: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(theme.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .glassSurface(
            in: Capsule(style: .continuous),
            interactive: true,
            fallbackFill: theme.chip,
            fallbackStroke: theme.hairline
        )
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
            app.showToast("No more new Shorts")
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

    private func fetchShorts(token: String?, seed: String?) async throws -> (items: [VideoItem], continuation: String?) {
        try await app.account.shortsFeed(token: token, seed: seed)
    }

    private func seenShortIDs() -> Set<String> {
        app.library.seenShortIDs.union(app.library.watchedVideoIDs)
    }

    private func loadFeed() async {
        // Clearing the cards removes the Shorts portal; don't leave the old
        // Short (which loops) playing invisibly while the feed reloads/fails.
        if player.videoID != nil { player.stop() }
        loading = true
        errorMessage = nil
        items = []
        continuation = nil
        index = 0
        do {
            let seen = seenShortIDs()
            let seed: String? = app.account.isSignedIn ? nil : app.library.history.first(where: {
                $0.video.isShort && !seen.contains($0.video.id)
            })?.video.id

            var collected: [VideoItem] = []
            var collectedIDs = Set<String>()
            var token: String?
            var nextContinuation: String?
            var attemptedTokens = Set<String>()
            var attempt = 0

            // Paginate through pages that only contain already-seen Shorts so
            // refreshing still lands on unseen recommendations.
            while attempt < 8 {
                if let token, !attemptedTokens.insert(token).inserted { break }
                let result = try await fetchShorts(token: token, seed: attempt == 0 ? seed : nil)
                guard !Task.isCancelled else { return }
                for item in result.items
                    where allowsShort(item, excluding: seen) && collectedIDs.insert(item.id).inserted {
                    collected.append(item)
                }
                nextContinuation = result.continuation
                if !collected.isEmpty || nextContinuation == nil { break }
                if let next = nextContinuation, next == token { break }
                token = nextContinuation
                attempt += 1
            }

            items = collected
            continuation = nextContinuation
            if items.isEmpty { errorMessage = "No new Shorts are available right now." }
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
        let seen = seenShortIDs()
        var existing = Set(items.map(\.id))
        var collected: [VideoItem] = []
        var currentToken: String? = token
        var nextContinuation: String?
        var attemptedTokens = Set<String>()
        var attempt = 0
        do {
            // Skip continuation pages made up entirely of already-seen Shorts.
            while let current = currentToken, attempt < 8, attemptedTokens.insert(current).inserted {
                let result = try await fetchShorts(token: current, seed: nil)
                guard continuation == token else { return }
                for item in result.items
                    where allowsShort(item, excluding: seen) && existing.insert(item.id).inserted {
                    collected.append(item)
                }
                nextContinuation = result.continuation == current ? nil : result.continuation
                if !collected.isEmpty || nextContinuation == nil { break }
                currentToken = nextContinuation
                attempt += 1
            }
            guard continuation == token else { return }
            items.append(contentsOf: collected)
            continuation = nextContinuation
        } catch {
            app.showToast("Could not load more Shorts", style: .error)
        }
    }

    private func allowsShort(_ video: VideoItem, excluding seen: Set<String>) -> Bool {
        guard !video.id.isEmpty, !seen.contains(video.id) else { return false }
        if app.settings.data.hideShorts { return false }
        return ContentFilter.allows(video, settings: app.settings.data, watched: seen)
    }
}

/// Compact controls sized for the vertical Shorts player.
struct ShortsChrome: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let player: PlayerController
    @State private var hovering = false
    @State private var hoverRecheck = 0

    private var showControls: Bool { hovering || !player.isPlaying || player.phase != .ready }

    var body: some View {
        ZStack {
            PlayerShortsPortalView(owner: app.playerSurfaceOwner)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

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
                    Button("Try Again") { player.retry() }.buttonStyle(VideoOverlayButtonStyle())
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
                        Circle().fill(Color.clear).frame(width: 62, height: 62)
                            .glassSurface(in: Circle(), interactive: true, fallbackFill: Color.black.opacity(0.5))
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
                        glassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Button {
                                    player.toggleMute()
                                } label: {
                                    Image(systemName: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .glassSurface(in: Circle(), interactive: true, fallbackFill: Color.black.opacity(0.45))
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
                                        .glassSurface(in: Circle(), interactive: true, fallbackFill: Color.black.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                                .help("Fullscreen (F)")
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 16)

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

            if let toast = player.activeSkipToast {
                SponsorSkipBanner(toast: toast, player: player)
                    .padding(.horizontal, 10)
                    .padding(.bottom, showControls ? 96 : 26)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            PointerActivityMonitor(
                onActivity: {
                    if !hovering { hovering = true }
                },
                onExit: {
                    if hovering { hovering = false }
                },
                recheck: hoverRecheck
            )
        )
        .clipped()
        .onHover { hovering = $0 }
        .onAppear { hoverRecheck &+= 1 }
        .tint(.white)
    }
}

private struct ShortsPlaybackControls: View {
    let player: PlayerController

    var body: some View {
        // Keep the scrubber the same length as the controls capsule, with
        // compact vertical spacing between them.
        VStack(spacing: 3) {
            PlayerScrubBar(
                duration: player.duration, currentTime: player.currentTime, loadedTime: player.loadedTime,
                chapters: [], segments: player.markerSegments,
                heatmap: [], heatmapEnabled: false,
                onSeek: { target in
                    player.seek(to: target)
                },
                previewFrameProvider: { seconds in
                    await player.scrubPreviewImage(at: seconds)
                },
                previewIdentity: player.scrubPreviewIdentity,
                previewSourceVersion: String(player.scrubPreviewSourceVersion),
                previewEndProvider: {
                    player.endScrubPreview()
                }
            )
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
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .glassSurface(in: Capsule(style: .continuous), interactive: false, fallbackFill: .clear)
        }
    }
}
