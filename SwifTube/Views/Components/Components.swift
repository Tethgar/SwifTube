import SwiftUI

struct ChipButton: View {
    let label: String
    var symbol: String?
    var selected = false
    var action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                }
                Text(label).font(.system(size: 13, weight: .semibold))
            }
            // Match the sidebar's selected row: accent-colored foreground
            // over the neutral Liquid Glass selection tint.
            .foregroundStyle(selected ? theme.accent : theme.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassSurface(
                in: Capsule(style: .continuous),
                tint: selected ? theme.neutralGlassTint : nil,
                // Keep the liquid-glass material but avoid an interactive
                // hover/press surface inside a horizontal scroller: AppKit
                // latches momentum scroll events to the view under the pointer,
                // and interactive glass can swallow them over the pills.
                interactive: false,
                fallbackFill: selected ? theme.selected : theme.chip,
                fallbackStroke: selected ? nil : theme.hairline
            )
        }
        .buttonStyle(.plain)
    }
}

struct LoadingStateView: View {
    var label: String = "Loading…"
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.regular)
                .tint(theme.accent)
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct ErrorStateView: View {
    let message: String
    var retry: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text("Something went wrong")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(theme.textPrimary)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(6)
                .frame(maxWidth: 460)
                .textSelection(.enabled)
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String = ""
    var actionTitle: String?
    var action: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(theme.textTertiary)
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(theme.textPrimary)
            if !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct PageHeader: View {
    let title: String
    var subtitle: String?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 26, weight: .heavy))
                .foregroundStyle(theme.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }
}

/// Shared pull-to-refresh capsule shown while pulling, after crossing the
/// release threshold, and while the refresh request is in flight.
struct PullToRefreshPill: View {
    let pullProgress: CGFloat
    let isRefreshing: Bool
    @Environment(\.theme) private var theme

    private var isReadyToRelease: Bool {
        !isRefreshing && pullProgress >= 1
    }

    private var scale: CGFloat {
        if isRefreshing { return 1 }
        let progress = min(max(pullProgress, 0), 1)
        return 0.86 + 0.14 * progress + (progress >= 1 ? 0.04 : 0)
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.accent)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    Image(systemName: pullProgress >= 1 ? "arrow.up.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .scaleEffect(isReadyToRelease ? 1.18 : 1)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .frame(width: 16, height: 16)
            .animation(.spring(response: 0.26, dampingFraction: 0.45), value: isReadyToRelease)
            .animation(.spring(response: 0.26, dampingFraction: 0.45), value: isRefreshing)

            // Lay out every state's label simultaneously so the capsule keeps
            // one stable width while switching between Pull, Release, and
            // Refreshing instead of jumping as the text changes.
            ZStack {
                Text("Pull to refresh")
                    .opacity(!isRefreshing && pullProgress < 1 ? 1 : 0)
                Text("Release to refresh")
                    .opacity(isReadyToRelease ? 1 : 0)
                Text("Refreshing…")
                    .opacity(isRefreshing ? 1 : 0)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .fixedSize(horizontal: true, vertical: false)
            .animation(.easeInOut(duration: 0.16), value: isReadyToRelease)
            .animation(.easeInOut(duration: 0.16), value: isRefreshing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(theme.elevated, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        .scaleEffect(scale)
        .opacity(isRefreshing ? 1 : min(1, max(0.25, pullProgress)))
        .allowsHitTesting(false)
        .animation(.spring(response: 0.34, dampingFraction: 0.52, blendDuration: 0.08),
                   value: isReadyToRelease)
        .animation(.spring(response: 0.34, dampingFraction: 0.52, blendDuration: 0.08),
                   value: isRefreshing)
    }
}

struct DividerLine: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Rectangle().fill(theme.hairline).frame(height: 1)
    }
}

/// Wrapping layout for chips, tags and filter rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return arrange(subviews: subviews, maxWidth: maxWidth).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(subviews: subviews, maxWidth: bounds.width)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: min(widest, maxWidth), height: y + rowHeight), frames)
    }
}

/// A rounded thumbnail image with duration / live badges and a watched-progress bar.
struct ThumbnailView: View {
    let video: VideoItem
    var progress: Double = 0
    var showProgress = true
    var cornerRadius: CGFloat = 11
    var badgeText: String?
    var badgeStyle: BadgeStyle = .dark
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme

    enum BadgeStyle { case dark, live, accent }

    private var deArrowEnabled: Bool {
        let settings = app.settings.data
        return settings.dearrowTitles || settings.dearrowThumbnails
    }

    var body: some View {
        let thumbnail = DeArrowService.thumbnailSource(for: video, settings: app.settings.data)
        GeometryReader { geo in
            ZStack {
                RemoteImage(url: thumbnail.url, fallbackURL: thumbnail.fallback)
                LinearGradient(colors: [.clear, .black.opacity(0.15)], startPoint: .center, endPoint: .bottom)
                if video.isUpcoming {
                    badge("Upcoming", style: .accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(7)
                }
                if video.isMembersOnly {
                    badge("Members", style: .dark)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(7)
                }
                if video.isLive {
                    badge("LIVE", style: .live)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(7)
                } else if let text = badgeText ?? video.durationText {
                    badge(text, style: badgeStyle)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(7)
                }
                if showProgress, progress > 0.01 {
                    VStack {
                        Spacer()
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.28))
                                Rectangle().fill(theme.accent).frame(width: barGeo.size.width * min(1, progress))
                            }
                        }
                        .frame(height: 4)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .background(theme.elevated, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
        // Cards are where most DeArrow lookups start; titles in the same card
        // read the shared cache and refresh as soon as the answer arrives.
        .task(id: "\(video.id)|\(deArrowEnabled)|\(app.deArrowRefreshID)") {
            if deArrowEnabled { DeArrowService.shared.prefetch([video.id]) }
        }
    }

    private func badge(_ text: String, style: BadgeStyle) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(style == .live ? Color(hex: 0xFF1744) : (style == .accent ? theme.accent : Color.black.opacity(0.78)))
            )
    }
}

struct MetadataLine: View {
    let video: VideoItem
    var hideViewCounts = false
    var fontSize: CGFloat = 12
    @Environment(\.theme) private var theme

    var body: some View {
        let parts = metadataParts
        Text(parts.joined(separator: "  ·  "))
            .font(.system(size: fontSize))
            .foregroundStyle(theme.textSecondary)
            .lineLimit(1)
    }

    private var metadataParts: [String] {
        var parts: [String] = []
        if !hideViewCounts, let views = video.viewsText, !views.isEmpty { parts.append(views) }
        if let published = video.publishedText, !published.isEmpty { parts.append(published) }
        return parts
    }
}
