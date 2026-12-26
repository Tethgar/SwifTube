import AppKit
import SwiftUI

struct DownloadsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        let activeItems = app.downloads.active
        let activeIDs = Set(activeItems.map { $0.id.uuidString })
        let completedRecords = app.library.downloads.filter { !activeIDs.contains($0.id) }
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    PageHeader(
                        title: "Downloads",
                        subtitle: app.downloads.ytDlpPath == nil ? "Offline downloads need yt-dlp" : "Saved to \(app.settings.data.downloadDirectory)"
                    )
                    Spacer()
                    Button {
                        openFolder(app.settings.data.downloadDirectory)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "folder").font(.system(size: 12.5, weight: .semibold))
                            Text("Open Folder").font(.system(size: 13, weight: .semibold))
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
                    if !activeItems.isEmpty {
                        Button("Clear Finished") { app.downloads.clearFinished() }
                            .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 10, verticalPadding: 8))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                    }
                }

                toolCard

                if !activeItems.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        Text("In Progress")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        ForEach(activeItems) { item in
                            ActiveDownloadRow(item: item)
                        }
                    }
                }

                LazyVStack(alignment: .leading, spacing: 9) {
                    if !completedRecords.isEmpty {
                        Text("Completed")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        ForEach(completedRecords) { record in
                            CompletedDownloadRow(record: record)
                        }
                    } else if activeItems.isEmpty {
                        EmptyStateView(
                            symbol: "arrow.down.circle",
                            title: "No downloads yet",
                            message: app.downloads.ytDlpPath == nil
                                ? "Install yt-dlp above, then use the ⋯ menu on any video to save it for offline viewing."
                                : "Use the ⋯ menu on any video, or the Download button on the watch page, to save it for offline viewing.",
                            actionTitle: "Browse Home",
                            action: { app.goRoot(.home) }
                        )
                        .frame(minHeight: 300)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, TopBarView.minimalContentTopInset)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preserveTabScrollPosition(.downloads)
        }
        .task {
            app.downloads.refreshTools()
        }
    }

    @ViewBuilder
    private var toolCard: some View {
        if let path = app.downloads.ytDlpPath {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(theme.success)
                VStack(alignment: .leading, spacing: 3) {
                    Text("yt-dlp is ready")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    Text(path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(app.downloads.ffmpegPath == nil
                         ? "ffmpeg not found · downloads use single-file muxed streams (usually up to 360p)"
                         : "ffmpeg found · high-resolution video and audio are merged automatically")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(app.downloads.ffmpegPath == nil ? theme.textTertiary : theme.success)
                }
                Spacer()
                Button("Settings") { app.goRoot(.settings(.downloads)) }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 11, verticalPadding: 7))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(theme)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("yt-dlp is not installed")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        Text("SwifTube uses the open-source yt-dlp tool to save videos and audio. Install it with Homebrew, or set a custom path in Settings → Downloads. Without ffmpeg, yt-dlp saves single-file muxed streams (usually up to 360p); with ffmpeg installed it merges high-resolution video and audio automatically. Files are saved to \(app.settings.data.downloadDirectory).")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    if app.downloads.isInstallingYtDlp {
                        ProgressView().controlSize(.small).tint(theme.accent)
                        Text("Installing with Homebrew…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                    } else if app.downloads.brewPath != nil {
                        Button {
                            Task {
                                await app.downloads.installYtDlp()
                                if app.downloads.ytDlpPath != nil { app.showToast("yt-dlp installed", style: .success) }
                                else { app.showToast("Homebrew could not install yt-dlp", style: .error) }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.down.to.line").font(.system(size: 12, weight: .bold))
                                Text("Install yt-dlp with Homebrew").font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .buttonStyle(AccentButtonStyle(theme: theme, radius: 10))
                        .disabled(app.downloads.isInstallingYtDlp)
                    } else {
                        Text("Homebrew was not found. Install yt-dlp manually and point SwifTube to it in Settings.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                    }
                    Button("Download Settings") { app.goRoot(.settings(.downloads)) }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 11, verticalPadding: 7))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Button("Check Again") {
                        app.downloads.refreshTools()
                        app.showToast(app.downloads.ytDlpPath != nil ? "yt-dlp found" : "yt-dlp is still missing", style: app.downloads.ytDlpPath != nil ? .success : .info)
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 11, verticalPadding: 7))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                }
                if !app.downloads.installLog.isEmpty, app.downloads.isInstallingYtDlp || app.downloads.ytDlpPath == nil {
                    ScrollView {
                        Text(app.downloads.installLog)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(maxHeight: 130)
                    .background(theme.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
                }
            }
            .padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(theme)
        }
    }

    private func openFolder(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

struct ActiveDownloadRow: View {
    let item: ActiveDownload
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                statusIcon
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? "Video" : item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                    HStack(spacing: 7) {
                        if !item.channelName.isEmpty {
                            Text(item.channelName).foregroundStyle(theme.textSecondary)
                            Text("·").foregroundStyle(theme.textTertiary)
                        }
                        Text(item.quality).foregroundStyle(theme.textSecondary)
                        Text("·").foregroundStyle(theme.textTertiary)
                        Text(item.detail).foregroundStyle(statusColor)
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if item.status == .running || item.status == .queued {
                        Button("Cancel") { app.downloads.cancel(item.id) }
                            .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 5))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.textSecondary)
                    } else {
                        if case .finished = item.status {
                            Button("Reveal") { app.downloads.revealActive(item) }
                                .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 5))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                        }
                        Button {
                            app.downloads.removeActive(item.id)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                        }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 7, verticalPadding: 6))
                        .foregroundStyle(theme.textSecondary)
                        .help("Remove from list")
                    }
                }
            }
            if item.status == .running || item.status == .queued {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.elevated)
                        Capsule().fill(theme.accent).frame(width: max(item.progress > 0 ? 6 : 0, geo.size.width * item.progress))
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(theme)
    }

    private var statusIcon: some View {
        Group {
            switch item.status {
            case .running, .queued:
                ProgressView().controlSize(.small).tint(theme.accent)
            case .finished:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(theme.success)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(theme.danger)
            case .cancelled:
                Image(systemName: "xmark.circle.fill").font(.system(size: 19)).foregroundStyle(theme.textTertiary)
            }
        }
        .frame(width: 24, height: 24)
    }

    private var statusColor: Color {
        switch item.status {
        case .failed: return theme.danger
        case .finished: return theme.success
        case .cancelled: return theme.textTertiary
        default: return theme.accent
        }
    }
}

struct CompletedDownloadRow: View {
    let record: DownloadRecord
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            Button {
                app.downloads.open(record)
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.elevated)
                    Image(systemName: record.quality.contains("Audio") ? "music.note" : "play.rectangle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
                .frame(width: 62, height: 42)
            }
            .buttonStyle(.plain)
            .help("Open file")

            VStack(alignment: .leading, spacing: 3) {
                Text(record.title.isEmpty ? "Video" : record.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(record.quality)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(theme.accent.opacity(0.13), in: Capsule())
                    if !record.channelName.isEmpty {
                        Text(record.channelName).foregroundStyle(theme.textSecondary).lineLimit(1)
                    }
                    if let size = record.fileSize {
                        Text("·").foregroundStyle(theme.textTertiary)
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(theme.textSecondary)
                    }
                    Text("·").foregroundStyle(theme.textTertiary)
                    Text(TimeFormat.relativeFromTimestamp(record.createdAt)).foregroundStyle(theme.textTertiary)
                }
                .font(.system(size: 12))
                Text(record.filePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)

            Button {
                app.downloads.open(record)
            } label: {
                Image(systemName: "play.fill").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 7))
            .foregroundStyle(theme.textPrimary)
            .help("Open")

            Button {
                app.downloads.revealInFinder(record)
            } label: {
                Image(systemName: "folder").font(.system(size: 12.5, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 7))
            .foregroundStyle(theme.textPrimary)
            .help("Reveal in Finder")

            Button {
                if app.downloads.delete(record) {
                    app.showToast("Moved to Trash", style: .success)
                } else {
                    app.showToast("Could not move file to Trash", style: .error)
                }
            } label: {
                Image(systemName: "trash").font(.system(size: 12.5, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 9, verticalPadding: 7))
            .foregroundStyle(theme.textSecondary)
            .help("Move to Trash")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(theme)
        .contextMenu {
            Button("Open") { app.downloads.open(record) }
            Button("Reveal in Finder") { app.downloads.revealInFinder(record) }
            Divider()
            Button("Move to Trash", role: .destructive) {
                if app.downloads.delete(record) {
                    app.showToast("Moved to Trash", style: .success)
                } else {
                    app.showToast("Could not move file to Trash", style: .error)
                }
            }
        }
    }
}
