import SwiftUI

struct CommentsSection: View {
    let watchInfo: WatchInfo
    let initialToken: String
    let sortTopToken: String?
    let sortNewToken: String?

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    @State private var comments: [Comment] = []
    @State private var continuation: String?
    @State private var countText: String?
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failedLoadMoreToken: String?
    @State private var errorMessage: String?
    @State private var sortMode = 0
    @State private var expandedComments: Set<String> = []
    @State private var repliesByComment: [String: [Comment]] = [:]
    @State private var replyContinuation: [String: String] = [:]
    @State private var loadingReplies: Set<String> = []
    @State private var requestGeneration = 0

    private var loadKey: String { "\(watchInfo.id)|\(sortMode)|\(app.refreshID)" }

    private var tokenForLoad: String {
        if sortMode == 1 { return sortNewToken ?? initialToken }
        return sortTopToken ?? initialToken
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Comments")
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(theme.textPrimary)
                if let count = countText ?? watchInfo.commentCountText, !count.isEmpty {
                    Text(count)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 2) {
                    sortButton("Top", mode: 0)
                    sortButton("Newest", mode: 1)
                }
                .padding(2)
                .background(theme.chip, in: Capsule(style: .continuous))
            }

            if loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(theme.accent)
                    Text("Loading comments…")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(.vertical, 16)
            } else if let errorMessage, comments.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Comments could not be loaded.")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(3)
                    Button("Try Again") { Task { await load(reset: true) } }
                        .buttonStyle(AccentButtonStyle(theme: theme))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(theme)
            } else if comments.isEmpty {
                Text("No comments yet.")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.vertical, 12)
            } else {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(comments) { comment in
                        commentThread(comment)
                    }
                    if let continuation {
                        PaginationFooter(failed: failedLoadMoreToken == continuation, height: 38) {
                            failedLoadMoreToken = nil
                            Task { await loadMore(token: continuation) }
                        }
                        .id(continuation)
                        .onScrollVisibilityChange(threshold: 0.1) { visible in
                            guard visible, failedLoadMoreToken != continuation else { return }
                            Task { await loadMore(token: continuation) }
                        }
                    }
                    if comments.count > 30 {
                        Text("Showing \(comments.count) comments. YouTube's web API does not expose every comment in this signed-out view.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.top, 6)
                    }
                }
            }
        }
        .padding(.top, 4)
        .task(id: loadKey) {
            await load(reset: true)
        }
        .onChange(of: watchInfo.id) { _, _ in
            comments = []
            resetReplies()
            continuation = nil
            failedLoadMoreToken = nil
            countText = nil
            errorMessage = nil
            sortMode = 0
        }
    }

    private func resetReplies() {
        repliesByComment = [:]
        replyContinuation = [:]
        expandedComments = []
        loadingReplies = []
    }

    private func sortButton(_ title: String, mode: Int) -> some View {
        Button {
            guard sortMode != mode else { return }
            sortMode = mode
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(sortMode == mode ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .glassSurface(
                    in: Capsule(style: .continuous),
                    tint: sortMode == mode ? theme.neutralGlassTint : nil,
                    interactive: sortMode == mode,
                    active: sortMode == mode,
                    fallbackFill: theme.card
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func commentThread(_ comment: Comment) -> some View {
        let expanded = expandedComments.contains(comment.id)
        let replies = repliesByComment[comment.id] ?? []
        let hasReplies = hasReplies(for: comment)
        VStack(alignment: .leading, spacing: 6) {
            CommentRowView(comment: comment, isReply: false)

            if hasReplies {
                Button {
                    toggleReplies(for: comment)
                } label: {
                    HStack(spacing: 6) {
                        if loadingReplies.contains(comment.id) {
                            ProgressView().controlSize(.mini).tint(theme.accent)
                        } else {
                            Image(systemName: expanded ? "chevron.up" : "arrow.turn.down.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(repliesButtonLabel(comment: comment, expanded: expanded, loadedCount: replies.count))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.leading, 46)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .disabled(loadingReplies.contains(comment.id))
            }

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(replies) { reply in
                        CommentRowView(comment: reply, isReply: true)
                    }
                    if let token = replyContinuation[comment.id] {
                        Button {
                            Task { await fetchReplies(for: comment, token: token, append: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if loadingReplies.contains(comment.id) { ProgressView().controlSize(.mini).tint(theme.accent) }
                                Text("Load more replies")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 46)
                    }
                }
                .padding(.leading, 24)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }

    private func repliesButtonLabel(comment: Comment, expanded: Bool, loadedCount: Int) -> String {
        if expanded { return "Hide replies" }
        if loadedCount > 0 { return "View \(loadedCount) replies" }
        let number = parsedReplyCount(comment)
        if number > 0 { return "View \(number) repl\(number == 1 ? "y" : "ies")" }
        return "View replies"
    }

    private func parsedReplyCount(_ comment: Comment) -> Int {
        let trimmed = comment.replyCount.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.prefix { $0.isNumber }
        return Int(String(digits)) ?? 0
    }

    private func hasReplies(for comment: Comment) -> Bool {
        let trimmed = comment.replyCount.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first?.isNumber == true {
            return parsedReplyCount(comment) > 0
        }
        return !(comment.repliesToken ?? "").isEmpty
    }

    private func toggleReplies(for comment: Comment) {
        if expandedComments.contains(comment.id) {
            expandedComments.remove(comment.id)
            return
        }
        expandedComments.insert(comment.id)
        guard repliesByComment[comment.id] == nil, let token = comment.repliesToken, !token.isEmpty else { return }
        Task { await fetchReplies(for: comment, token: token, append: false) }
    }

    private func fetchReplies(for comment: Comment, token: String, append: Bool) async {
        guard !loadingReplies.contains(comment.id) else { return }
        let generation = requestGeneration
        loadingReplies.insert(comment.id)
        defer {
            if generation == requestGeneration {
                loadingReplies.remove(comment.id)
            }
        }
        do {
            let page = try await InnerTubeClient.shared.comments(token)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            if append {
                let existing = Set((repliesByComment[comment.id] ?? []).map(\.id))
                repliesByComment[comment.id, default: []].append(contentsOf: page.comments.filter { !existing.contains($0.id) })
            } else {
                repliesByComment[comment.id] = page.comments
            }
            replyContinuation[comment.id] = page.continuation
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            app.showToast("Could not load replies", style: .error)
        }
    }

    private func load(reset: Bool) async {
        if reset {
            requestGeneration += 1
            comments = []
            countText = nil
            loading = true
            errorMessage = nil
            continuation = nil
            failedLoadMoreToken = nil
            loadingMore = false
            resetReplies()
        }
        let generation = requestGeneration
        do {
            let page = try await InnerTubeClient.shared.comments(tokenForLoad)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            comments = page.comments
            continuation = page.continuation
            if let text = page.countText { countText = text }
        } catch {
            guard !Task.isCancelled, generation == requestGeneration else { return }
            if comments.isEmpty { errorMessage = error.localizedDescription }
        }
        if generation == requestGeneration {
            loading = false
        }
    }

    private func loadMore(token: String) async {
        guard !loadingMore, continuation == token else { return }
        let generation = requestGeneration
        loadingMore = true
        defer {
            if generation == requestGeneration {
                loadingMore = false
            }
        }
        do {
            let page = try await InnerTubeClient.shared.comments(token)
            guard !Task.isCancelled, generation == requestGeneration, continuation == token else { return }
            let existing = Set(comments.map(\.id))
            comments.append(contentsOf: page.comments.filter { !existing.contains($0.id) })
            failedLoadMoreToken = nil
            continuation = page.continuation == token ? nil : page.continuation
        } catch {
            guard !Task.isCancelled, generation == requestGeneration, continuation == token else { return }
            failedLoadMoreToken = token
            app.showToast("Could not load more comments", style: .error)
        }
    }
}

struct CommentRowView: View {
    let comment: Comment
    let isReply: Bool
    @Environment(\.theme) private var theme
    @State private var textExpanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            AvatarView(url: comment.authorAvatar, size: isReply ? 28 : 36)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(comment.author.isEmpty ? "Viewer" : comment.author)
                        .font(.system(size: isReply ? 12.5 : 13.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if comment.isCreator {
                        Text("Author")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.accent.opacity(0.14), in: Capsule())
                    }
                    if comment.isPinned {
                        Label("Pinned", systemImage: "pin.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(theme.textTertiary)
                    }
                    if !comment.published.isEmpty {
                        Text(comment.published)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Text(comment.text)
                    .font(.system(size: isReply ? 12.5 : 13.5))
                    .foregroundStyle(theme.textPrimary.opacity(0.93))
                    .lineSpacing(3)
                    .lineLimit(textExpanded ? nil : 6)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if comment.text.count > 340, !textExpanded {
                    Button("Read more") { textExpanded = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(theme.accent)
                }
                if let imageURL = comment.imageURL, !imageURL.isEmpty {
                    RemoteImage(url: imageURL)
                        .aspectRatio(comment.imageAspectRatio > 0 ? comment.imageAspectRatio : 1, contentMode: .fit)
                        .frame(maxWidth: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                        .padding(.top, 4)
                }
                HStack(spacing: 12) {
                    if !comment.likes.isEmpty, comment.likes != "0" {
                        Label(comment.likes, systemImage: "hand.thumbsup")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textSecondary)
                    }
                    if comment.hearted {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.accent)
                            .help("Loved by the creator")
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }
}
