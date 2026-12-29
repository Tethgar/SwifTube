import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - AVPlayerLayer host

final class PlayerSurfaceNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var isActiveLayer = true
    var onPiPControllerReady: ((AVPictureInPictureController) -> Void)?
    private var pipController: AVPictureInPictureController?
    private let cornerMaskLayer = CAShapeLayer()
    private var appliedCorners: PlayerCornerRadii = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        // Keep the backing root transparent so only the player layer paints
        // black/video; stacking black layers under the video creates a dark
        // antialias fringe along rounded SwiftUI clip corners.
        // Assign layer before wantsLayer = true for a layer-hosting NSView.
        layer = root
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        // AVPlayerLayer tone maps HDR to SDR automatically, but on macOS 26+
        // a layer's default preferredDynamicRange is `.standard`; opt into the
        // full EDR range so HDR10/HLG video uses the display's headroom. Older
        // systems use the legacy EDR opt-in instead.
        if #available(macOS 26.0, *) {
            playerLayer.preferredDynamicRange = .high
        } else {
            playerLayer.wantsExtendedDynamicRangeContent = true
        }
        cornerMaskLayer.fillColor = NSColor.black.cgColor
        root.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        layoutPlayerLayer()
    }

    private func layoutPlayerLayer() {
        guard bounds.width > 0, bounds.height > 0,
              let root = layer, playerLayer.superlayer === root else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        if !appliedCorners.isZero, bounds.width > 1, bounds.height > 1 {
            if playerLayer.mask !== cornerMaskLayer {
                playerLayer.mask = cornerMaskLayer
            }
            cornerMaskLayer.frame = bounds
            cornerMaskLayer.path = appliedCorners.path(in: bounds, verticallyFlipped: true)
        } else if playerLayer.mask === cornerMaskLayer, appliedCorners.isZero {
            playerLayer.mask = nil
        }
        CATransaction.commit()
    }

    /// Applies the per-corner mask without changing the view's frame. The
    /// layer mask lets the theater's square-top/rounded-bottom shape morph
    /// smoothly into the uniformly rounded mini card.
    func applyCorners(_ corners: PlayerCornerRadii) {
        appliedCorners = corners
        // While PiP has parked the layer in its off-screen anchor window,
        // leave the layer's mask alone; reattach applies the latest corners.
        guard let root = layer, playerLayer.superlayer === root else { return }
        if corners.isZero {
            if playerLayer.mask != nil { playerLayer.mask = nil }
            return
        }
        // Never install an empty mask while the portal container is still
        // waiting for its first non-zero layout; that would mask the whole
        // video black until another layout pass happens.
        let currentBounds = bounds
        guard currentBounds.width > 1, currentBounds.height > 1 else { return }
        if playerLayer.mask !== cornerMaskLayer {
            playerLayer.mask = cornerMaskLayer
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cornerMaskLayer.frame = currentBounds
        cornerMaskLayer.path = corners.path(in: currentBounds, verticallyFlipped: true)
        CATransaction.commit()
    }

    /// Forces layer geometry to match the current bounds immediately after a
    /// portal move instead of waiting for the next AppKit layout pass.
    func layoutNow() {
        layoutPlayerLayer()
    }

    /// Positions the shared surface during a stage transition. The surface
    /// view lives inside the flipped stage container, so `geometry.rect` uses
    /// the same top-left coordinates as SwiftUI.
    /// Reattaches the player sublayer after `PlayerController` parked it in
    /// the off-screen PiP anchor window.
    func reattachPlayerLayerIfNeeded() {
        guard let root = layer else { return }
        if playerLayer.superlayer !== root {
            playerLayer.removeFromSuperlayer()
            root.addSublayer(playerLayer)
        }
        applyCorners(appliedCorners)
        layoutPlayerLayer()
    }

    func applyStageGeometry(_ geometry: PlayerSurfaceRect, alpha: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if frame != geometry.rect {
            frame = geometry.rect
        }
        alphaValue = alpha
        CATransaction.commit()
        applyCorners(geometry.corners)
        layoutPlayerLayer()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isActiveLayer, playerLayer.player != nil { registerPiPController() }
    }

    /// Creates the layer's PiP controller once and hands it to the player. Calling
    /// this again re-registers this layer as the active PiP source (for example
    /// after the fullscreen overlay closes).
    func registerPiPController() {
        guard isActiveLayer, playerLayer.player != nil, window != nil,
              AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if pipController == nil {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        }
        if let pipController { onPiPControllerReady?(pipController) }
    }
}

// MARK: - Scrub bar

private struct ScrubTooltipWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Coalescing scrub-preview loader. A fetch already in flight is allowed to
/// finish while pointer movement keeps replacing `latestSeconds`; as soon as
/// it returns, the newest target is fetched immediately. That lets previews
/// keep updating while the mouse is moving instead of waiting for movement
/// to stop (no debounce reset loop and no cancellation on every bucket).
@MainActor
private final class ScrubPreviewLoader {
    private var drainTask: Task<Void, Never>?
    private var latestSeconds: Double?
    private var latestIdentity = ""
    private var completedSeconds: Double?
    private var completedIdentity = ""
    private var provider: (@MainActor (Double) async -> CGImage?)?
    private var onImage: (@MainActor (Double, String, CGImage) -> Void)?
    private var generation = 0

    func update(seconds: Double?,
                identity: String,
                provider: (@MainActor (Double) async -> CGImage?)?,
                onImage: @escaping @MainActor (Double, String, CGImage) -> Void) {
        if identity != latestIdentity {
            generation += 1
            latestIdentity = identity
            latestSeconds = nil
            completedIdentity = ""
            completedSeconds = nil
            // Drop any in-flight decode for the old item immediately so the
            // new item's first preview does not wait behind it.
            drainTask?.cancel()
            drainTask = nil
        }
        self.provider = provider
        self.onImage = onImage
        latestSeconds = seconds
        guard seconds != nil else {
            drainTask?.cancel()
            drainTask = nil
            completedSeconds = nil
            return
        }
        startDrainIfNeeded()
    }

    func cancel() {
        drainTask?.cancel()
        drainTask = nil
        latestSeconds = nil
        provider = nil
        onImage = nil
    }

    private var needsFetch: Bool {
        guard let latestSeconds, provider != nil else { return false }
        return !(completedIdentity == latestIdentity && completedSeconds == latestSeconds)
    }

    private func startDrainIfNeeded() {
        guard drainTask == nil, needsFetch else { return }
        drainTask = Task { [weak self] in
            guard let self else { return }
            await self.drain()
        }
    }

    private func drain() async {
        while !Task.isCancelled {
            guard let seconds = latestSeconds, let provider else { break }
            let identity = latestIdentity
            let gen = generation
            let image = await provider(seconds)
            guard !Task.isCancelled else { return }
            if gen == generation, identity == latestIdentity {
                completedSeconds = seconds
                completedIdentity = identity
                if let image {
                    onImage?(seconds, identity, image)
                }
            }
            if latestSeconds == seconds && latestIdentity == identity { break }
        }
        // Cancellation paths already cleared or replaced `drainTask`; an old
        // cancelled task must never clobber the newer one.
        guard !Task.isCancelled else { return }
        drainTask = nil
        startDrainIfNeeded()
    }
}

struct PlayerScrubBar: View {
    static let heatmapHeight: CGFloat = 36

    let duration: Double
    let currentTime: Double
    let loadedTime: Double
    let chapters: [Chapter]
    let segments: [SponsorSegment]
    let heatmap: [HeatMarker]
    let heatmapEnabled: Bool
    let onSeek: (Double) -> Void
    /// Optional scrub preview still provider at a timeline second.
    /// Nil means time/chapter tooltip only.
    var previewFrameProvider: (@MainActor (Double) async -> CGImage?)? = nil
    /// Identifies the playing item/session so a preview from a previous item
    /// is never shown under the next item's timeline.
    var previewIdentity: String = ""
    /// Bumps when the preview extractor is rebuilt so a failed/stale still is
    /// retried even while the pointer stays on the same item.
    var previewSourceVersion: String = ""
    /// Called when the hovered/dragged preview closes so the preview session
    /// can wrap up; storyboard previews keep their cached sheets and frames.
    var previewEndProvider: (@MainActor () async -> Void)? = nil

    @State private var dragFraction: Double?
    @State private var hoverFraction: Double?
    @State private var tooltipWidth: CGFloat = 0
    @State private var hovering = false
    @State private var previewImage: CGImage?
    @State private var previewImageIdentity = ""
    @State private var previewLoader = ScrubPreviewLoader()
    @State private var previewWasActive = false
    @State private var previewEndTask: Task<Void, Never>?

    nonisolated static func chapter(at time: Double, in chapters: [Chapter]) -> Chapter? {
        chapters
            .filter { $0.start <= time }
            .max { $0.start < $1.start }
    }

    nonisolated static func shouldShowHeatmap(
        isActive: Bool,
        isEnabled: Bool,
        duration: Double,
        markers: [HeatMarker]
    ) -> Bool {
        isActive && isEnabled && duration > 0 && !markers.isEmpty
    }

    /// Smooths YouTube's per-bucket intensity scores into normalized points
    /// spanning the full scrub bar (x and y in 0...1), matching the upstream
    /// Stream Tube graph.
    nonisolated static func smoothHeatmapPoints(_ markers: [HeatMarker], duration: Double) -> [CGPoint] {
        guard duration > 0, !markers.isEmpty else { return [] }
        var raw: [CGPoint] = markers.map { marker in
            let center = marker.start + marker.duration * 0.5
            return CGPoint(
                x: min(1, max(0, center / duration)),
                y: min(1, max(0, marker.intensity))
            )
        }
        raw.sort { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }

        let count = raw.count
        var points: [CGPoint] = []
        points.reserveCapacity(count + 2)
        for index in 0..<count {
            let intensity: CGFloat
            if count == 1 {
                intensity = raw[0].y
            } else if index == 0 {
                intensity = 0.75 * raw[0].y + 0.25 * raw[1].y
            } else if index + 1 == count {
                intensity = 0.25 * raw[count - 2].y + 0.75 * raw[count - 1].y
            } else {
                intensity = 0.20 * raw[index - 1].y + 0.60 * raw[index].y + 0.20 * raw[index + 1].y
            }
            points.append(CGPoint(x: raw[index].x, y: min(1, max(0, intensity))))
        }
        if let first = points.first, first.x > 0 {
            points.insert(CGPoint(x: 0, y: first.y), at: 0)
        }
        if let last = points.last, last.x < 1 {
            points.append(CGPoint(x: 1, y: last.y))
        }
        return points
    }

    /// Builds the filled area and top stroke of the "Most replayed" graph in
    /// the given canvas size.
    nonisolated static func heatmapPaths(points: [CGPoint], size: CGSize) -> (fill: Path, stroke: Path)? {
        guard points.count >= 2, size.width > 1, size.height > 1 else { return nil }
        let screen = points.map { point in
            CGPoint(
                x: size.width * point.x,
                y: size.height * (1 - (0.06 + 0.88 * point.y))
            )
        }
        var fill = Path()
        var stroke = Path()
        fill.move(to: CGPoint(x: 0, y: size.height))
        fill.addLine(to: screen[0])
        stroke.move(to: screen[0])

        let last = screen.count - 1
        for index in 0..<last {
            let p0 = screen[max(0, index - 1)]
            let p1 = screen[index]
            let p2 = screen[index + 1]
            let p3 = screen[min(last, index + 2)]
            let minY = min(p1.y, p2.y)
            let maxY = max(p1.y, p2.y)
            // Clamp Catmull-Rom tangents to each segment's vertical bounds so
            // the curve stays smooth without dipping below the bar.
            let control1 = CGPoint(
                x: min(max(p1.x + (p2.x - p0.x) / 6, p1.x), p2.x),
                y: min(max(p1.y + (p2.y - p0.y) / 6, minY), maxY)
            )
            let control2 = CGPoint(
                x: min(max(p2.x - (p3.x - p1.x) / 6, p1.x), p2.x),
                y: min(max(p2.y - (p3.y - p1.y) / 6, minY), maxY)
            )
            fill.addCurve(to: p2, control1: control1, control2: control2)
            stroke.addCurve(to: p2, control1: control1, control2: control2)
        }
        fill.addLine(to: CGPoint(x: size.width, y: size.height))
        fill.closeSubpath()
        return (fill, stroke)
    }

    private var previewFraction: Double? {
        dragFraction ?? hoverFraction
    }

    /// Quantized 0.5s request bucket so pointer movement does not hammer
    /// image extraction; the preview follows the pointer when the bucket moves.
    nonisolated static func previewRequestSeconds(fraction: Double?, duration: Double) -> Double? {
        guard let fraction, fraction.isFinite, duration.isFinite, duration > 0 else { return nil }
        let target = min(1, max(0, fraction)) * duration
        return (target * 2).rounded() / 2
    }

    private var previewRequestSeconds: Double? {
        Self.previewRequestSeconds(fraction: previewFraction, duration: duration)
    }

    private var previewTaskKey: String {
        guard let seconds = previewRequestSeconds else {
            return "none|\(previewIdentity)|\(previewSourceVersion)"
        }
        return "\(previewIdentity)|\(previewSourceVersion)|\(seconds)"
    }

    /// The last decoded still for this item stays up while the next 0.5s
    /// bucket decodes (and across hover-exit so re-entering starts with a
    /// card immediately). A different item/session never reuses it.
    private var currentPreviewImage: CGImage? {
        guard previewImageIdentity == previewIdentity else { return nil }
        return previewImage
    }

    private var previewChapterTitle: String? {
        guard let previewFraction, duration > 0 else { return nil }
        let time = min(1, max(0, previewFraction)) * duration
        guard let chapter = Self.chapter(at: time, in: chapters) else { return nil }
        let trimmed = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Timestamp label for the hovered/dragged scrub position.
    nonisolated static func previewTimeText(fraction: Double?, duration: Double) -> String? {
        guard let fraction, fraction.isFinite,
              duration.isFinite, duration > 0 else { return nil }
        let clamped = min(1, max(0, fraction))
        return TimeFormat.duration(clamped * duration)
    }

    private var playedFraction: Double {
        if let dragFraction { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    private var bufferedFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, loadedTime / duration))
    }

    private static func scrubFraction(forX x: CGFloat, inset: CGFloat, trackWidth: CGFloat) -> Double {
        guard trackWidth > 0 else { return 0 }
        return Double(min(1, max(0, (x - inset) / trackWidth)))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width)
            let isActive = hovering || dragFraction != nil
            let railHeight: CGFloat = 12
            let barHeight: CGFloat = isActive ? 6 : 4
            let barInset = max(0, (railHeight - barHeight) / 2)
            let barTrackWidth = max(0, width - barInset * 2)
            let playedHeight: CGFloat = 8
            let playedInset = max(0, (railHeight - playedHeight) / 2)
            let playedTrackWidth = max(0, width - playedInset * 2)
            let playedWidth = playedTrackWidth * playedFraction
            let thumbCenterX = playedInset + playedWidth
            let thumbDiameter: CGFloat = dragFraction != nil ? 14 : 11
            let heatmapVisible = Self.shouldShowHeatmap(
                isActive: isActive,
                isEnabled: heatmapEnabled,
                duration: duration,
                markers: heatmap
            )
            ZStack(alignment: .leading) {
                // Liquid Glass rail behind the progress, buffered, chapter and
                // sponsor markers; older systems get the translucent fallback.
                Capsule()
                    .fill(Color.clear)
                    .frame(height: 12)
                    .glassSurface(
                        in: Capsule(style: .continuous),
                        interactive: false,
                        fallbackFill: Color.white.opacity(0.16),
                        fallbackStroke: Color.white.opacity(0.15)
                    )
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(width: barTrackWidth, height: barHeight)
                    .offset(x: barInset)
                Capsule()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: barTrackWidth * bufferedFraction, height: barHeight)
                    .offset(x: barInset)
                ForEach(segments) { segment in
                    if duration > 0 {
                        let startX = barInset + barTrackWidth * min(1, max(0, segment.start / duration))
                        let endX = barInset + barTrackWidth * min(1, max(0, segment.end / duration))
                        let availableWidth = max(0, (width - barInset) - startX)
                        let segmentWidth = min(availableWidth, max(barHeight, endX - startX))
                        if segmentWidth > 0 {
                            Capsule(style: .continuous)
                                .fill(Color(hex: segment.colorHex))
                                .frame(width: segmentWidth, height: barHeight)
                                .offset(x: startX)
                        }
                    }
                }
                if playedWidth > 0.5 {
                    Capsule()
                        .fill(Color.clear)
                        .frame(width: playedWidth, height: playedHeight)
                        .glassSurface(
                            in: Capsule(style: .continuous),
                            tint: Color.white.opacity(0.26),
                            interactive: false,
                            fallbackFill: Color.white.opacity(0.88)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.85), Color.white.opacity(0.18)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                                .allowsHitTesting(false)
                        )
                        .offset(x: playedInset)
                }
                ForEach(chapters.dropFirst()) { chapter in
                    if duration > 0 {
                        let fraction = chapter.start / duration
                        let passed = fraction <= playedFraction
                        Rectangle()
                            .fill(passed ? Color.black.opacity(0.4) : Color.white.opacity(0.58))
                            .frame(width: 1.5, height: barHeight + 3)
                            .offset(x: min(width - barInset - 1,
                                           max(barInset, barInset + barTrackWidth * fraction)))
                    }
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: min(width - playedInset, max(playedInset, thumbCenterX)) - thumbDiameter / 2)
                    .opacity(hovering || dragFraction != nil || duration > 0 ? 1 : 0)
            }
            .frame(width: width, height: 20)
            .overlay(alignment: .topLeading) {
                if heatmapVisible {
                    ScrubHeatmapGraph(markers: heatmap, duration: duration)
                        .frame(width: width, height: Self.heatmapHeight)
                        .offset(y: (20 - barHeight) / 2 - 1 - Self.heatmapHeight)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if let previewFraction,
                   let timeText = Self.previewTimeText(fraction: previewFraction, duration: duration),
                   playedTrackWidth > 0 {
                    let chapterTitle = previewChapterTitle
                    if let previewImage = currentPreviewImage {
                        // Fixed 192×136 card (192×108 16:9 still + 28pt
                        // time/chapter strip), bottom edge 10pt above the rail
                        // or heatmap when visible.
                        let cardWidth: CGFloat = 192
                        let cardHeight: CGFloat = 136
                        let half = cardWidth / 2
                        let minX = min(width / 2, half + 4)
                        let maxX = max(minX, width - half - 4)
                        let x = min(max(playedInset + playedTrackWidth * previewFraction, minX), maxX)
                        let heatmapTop = (20 - barHeight) / 2 - 1 - Self.heatmapHeight
                        let y = heatmapVisible
                            ? heatmapTop - 10 - cardHeight / 2
                            : -cardHeight / 2 - 10
                        imagePreviewTooltip(timeText: timeText,
                                            chapterTitle: chapterTitle,
                                            image: previewImage)
                            .frame(width: cardWidth, height: cardHeight)
                            .position(x: x, y: y)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    } else {
                        let measured = tooltipWidth > 0 ? tooltipWidth : 120
                        let clampedWidth = min(measured, max(60, width - 8))
                        let half = clampedWidth / 2
                        let minX = min(width / 2, half + 4)
                        let maxX = max(minX, width - half - 4)
                        let x = min(max(playedInset + playedTrackWidth * previewFraction, minX), maxX)
                        textPreviewTooltip(timeText: timeText, chapterTitle: chapterTitle)
                            .position(x: x, y: heatmapVisible ? -42 : -8)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if !inside { hoverFraction = nil }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverFraction = playedTrackWidth > 0
                        ? Self.scrubFraction(forX: location.x, inset: playedInset, trackWidth: playedTrackWidth)
                        : nil
                case .ended:
                    hoverFraction = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, playedTrackWidth > 0 else { return }
                        dragFraction = Self.scrubFraction(forX: value.location.x, inset: playedInset, trackWidth: playedTrackWidth)
                    }
                    .onEnded { value in
                        guard duration > 0, playedTrackWidth > 0 else { return }
                        let fraction = Self.scrubFraction(forX: value.location.x, inset: playedInset, trackWidth: playedTrackWidth)
                        dragFraction = nil
                        onSeek(fraction * duration)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(height: 20)
        .opacity(duration > 0 ? 1 : 0.45)
        .onChange(of: previewTaskKey, initial: true) { _, _ in
            syncPreviewLoader()
        }
        .onDisappear {
            previewLoader.cancel()
            let needsEnd = previewWasActive || previewEndTask != nil
            previewWasActive = false
            previewEndTask?.cancel()
            previewEndTask = nil
            if needsEnd {
                let end = previewEndProvider
                Task { await end?() }
            }
        }
    }

    // MARK: - Preview tooltip

    private func imagePreviewTooltip(timeText: String,
                                     chapterTitle: String?,
                                     image: CGImage) -> some View {
        VStack(spacing: 0) {
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .aspectRatio(16 / 9, contentMode: .fill)
                .frame(width: 192, height: 108)
                .clipped()
            previewLabel(timeText: timeText, chapterTitle: chapterTitle)
                .frame(width: 192, height: 28, alignment: .leading)
        }
        .background(Color.black.opacity(0.86))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
    }

    private func textPreviewTooltip(timeText: String, chapterTitle: String?) -> some View {
        previewLabel(timeText: timeText, chapterTitle: chapterTitle)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.82))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            .frame(maxWidth: 260)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ScrubTooltipWidthKey.self, value: proxy.size.width)
                }
            )
            .onPreferenceChange(ScrubTooltipWidthKey.self) { tooltipWidth = $0 }
    }

    private func previewLabel(timeText: String, chapterTitle: String?) -> some View {
        HStack(spacing: 5) {
            Text(timeText)
                .monospacedDigit()
                .fixedSize(horizontal: true, vertical: false)
            if let chapterTitle {
                Text("·")
                    .foregroundStyle(Color.white.opacity(0.45))
                Text(chapterTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
    }

    /// Feeds the coalescing preview loader whenever the target bucket/item
    /// changes. The loader starts immediately (no debounce wait) and keeps a
    /// single fetch in flight so rapid mouse movement updates the card as fast
    /// as decodes complete; the newest target runs right after each result.
    private func syncPreviewLoader() {
        let identity = previewIdentity
        let loaderIdentity = "\(identity)|\(previewSourceVersion)"
        // Never carry a still across an item/session change. A same-item
        // extractor rebuild keeps the last still visible until the new one
        // arrives, while the loader identity change retries its bucket.
        if previewImageIdentity != identity {
            previewImage = nil
            previewImageIdentity = ""
        }
        guard let seconds = previewRequestSeconds,
              let previewFrameProvider,
              duration > 0 else {
            previewLoader.update(seconds: nil, identity: loaderIdentity, provider: nil,
                                 onImage: { _, _, _ in })
            if previewWasActive {
                previewWasActive = false
                if let previewEndProvider {
                    // Small grace period + cancellation check: a quick
                    // hover-exit → re-enter cancels the teardown instead of
                    // racing the next fetch's fresh extractor.
                    previewEndTask?.cancel()
                    previewEndTask = Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        guard !Task.isCancelled else { return }
                        await previewEndProvider()
                    }
                }
            }
            return
        }
        previewWasActive = true
        previewEndTask?.cancel()
        previewEndTask = nil
        previewLoader.update(seconds: seconds, identity: loaderIdentity,
                             provider: previewFrameProvider) { seconds, _, image in
            previewImage = image
            previewImageIdentity = identity
        }
    }
}

private struct ScrubHeatmapGraph: View {
    let markers: [HeatMarker]
    let duration: Double

    var body: some View {
        let points = PlayerScrubBar.smoothHeatmapPoints(markers, duration: duration)
        Canvas { context, size in
            guard let paths = PlayerScrubBar.heatmapPaths(points: points, size: size) else { return }
            context.fill(paths.fill, with: .color(.white.opacity(0.22)))
            context.stroke(paths.stroke, with: .color(.white.opacity(0.42)), lineWidth: 1.25)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Control bar

struct PlayerIconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 15
    var active = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.94))
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering ? Color.white.opacity(0.16) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct PlayerControlsBar: View {
    let player: PlayerController
    var showTheaterButton = true
    var isTheater = false
    var onToggleTheater: (() -> Void)?
    var showFullscreenButton = true
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)?
    var onMiniPlayer: (() -> Void)?

    var body: some View {
        // Keep the scrub rail the same length as the controls capsule below,
        // with compact vertical spacing between them.
        VStack(spacing: 4) {
            PlayerScrubBarHost(player: player)

            ViewThatFits(in: .horizontal) {
                controlsRow(
                    showVolumeSlider: true, showQuality: true, showSpeed: true,
                    showPiP: true, showMiniPlayer: true, showTheater: true,
                    showFullscreen: true, showCaptions: true
                )
                controlsRow(
                    showVolumeSlider: false, showQuality: true, showSpeed: true,
                    showPiP: false, showMiniPlayer: false, showTheater: true,
                    showFullscreen: true, showCaptions: true
                )
                controlsRow(
                    showVolumeSlider: false, showQuality: false, showSpeed: false,
                    showPiP: false, showMiniPlayer: false, showTheater: false,
                    showFullscreen: true, showCaptions: true
                )
            }
        }
    }

    private func controlsRow(
        showVolumeSlider: Bool,
        showQuality: Bool,
        showSpeed: Bool,
        showPiP: Bool,
        showMiniPlayer: Bool,
        showTheater: Bool,
        showFullscreen: Bool,
        showCaptions: Bool
    ) -> some View {
        HStack(spacing: 4) {
            PlayerIconButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", help: "Play/Pause (Space)", size: 17) {
                player.togglePlayPause()
            }
            PlayerIconButton(symbol: "gobackward.10", help: "Back 10 seconds (J)") {
                player.skip(by: -10)
            }
            PlayerIconButton(symbol: "goforward.10", help: "Forward 10 seconds (L)") {
                player.skip(by: 10)
            }

            PlayerIconButton(symbol: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", help: "Mute (M)") {
                player.toggleMute()
            }
            if showVolumeSlider {
                Slider(
                    value: Binding(get: { player.volume }, set: { player.setVolume($0) }),
                    in: 0...1,
                    onEditingChanged: { editing in if !editing { player.setVolume(player.volume, persist: true) } }
                )
                .controlSize(.mini)
                .frame(width: 72)
                .tint(.white)
            }

            PlayerTimeLabel(player: player)
                .padding(.leading, 8)

            Spacer(minLength: 8)

            if showCaptions, !player.captionTracks.isEmpty {
                Menu {
                    captionMenuContent
                } label: {
                    menuLabel(player.captionsEnabled ? "CC" : "CC", symbol: player.captionsEnabled ? "captions.bubble.fill" : "captions.bubble", dimmed: !player.captionsEnabled)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Captions")
            }

            if showQuality, !player.variants.isEmpty {
                Menu {
                    Button {
                        player.setQuality(nil)
                    } label: {
                        menuChoice(player.autoSelectionIsHDR ? "Auto · HDR" : "Auto",
                                   selected: player.selectedVariantID == nil)
                    }
                    Divider()
                    ForEach(player.variants) { variant in
                        Button {
                            player.setQuality(variant)
                        } label: {
                            menuChoice("\(variant.label)  ·  \(bitrateLabel(variant.bandwidth))", selected: player.selectedVariantID == variant.url)
                        }
                    }
                } label: {
                    menuLabel(player.selectedVariant?.label
                              ?? (player.autoSelectionIsHDR ? "Auto · HDR" : "Auto"),
                              symbol: "slider.horizontal.3", dimmed: false)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Quality")
            }

            if showSpeed {
                Menu {
                    ForEach(PlaybackSpeed.options, id: \.self) { value in
                        Button {
                            player.setSpeed(value)
                        } label: {
                            menuChoice(speedLabel(value), selected: abs(player.speed - value) < 0.001)
                        }
                    }
                } label: {
                    menuLabel(speedLabel(player.speed), symbol: nil, dimmed: false)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Playback speed")
            }

            if showPiP {
                PlayerIconButton(symbol: player.isPiPActive ? "pip.exit" : "pip.enter", help: "Picture in Picture (P)", active: player.isPiPActive) {
                    player.togglePictureInPicture()
                }
            }

            if showMiniPlayer, let onMiniPlayer {
                PlayerIconButton(symbol: "rectangle.bottomthird.inset.filled", help: "Miniplayer (I)") {
                    onMiniPlayer()
                }
            }

            if showTheaterButton, showTheater, !isFullscreen {
                PlayerIconButton(symbol: "rectangle.inset.filled", help: "Theater Mode (T)", active: isTheater) {
                    onToggleTheater?()
                }
            }
            if showFullscreenButton, showFullscreen {
                PlayerIconButton(
                    symbol: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: isFullscreen ? "Exit Fullscreen (Esc)" : "Fullscreen (F)"
                ) {
                    onToggleFullscreen?()
                }
            }

            PlayerMoreMenu(player: player)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .glassSurface(
            in: RoundedRectangle(cornerRadius: 17, style: .continuous),
            interactive: false,
            fallbackFill: .clear
        )
    }

    private func menuLabel(_ text: String, symbol: String?, dimmed: Bool) -> some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold))
            }
            Text(text).font(.system(size: 12.5, weight: .semibold))
        }
        .foregroundStyle(dimmed ? Color.white.opacity(0.6) : Color.white.opacity(0.95))
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Color.white.opacity(0.001), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func menuChoice(_ text: String, selected: Bool) -> some View {
        if selected {
            Label(text, systemImage: "checkmark")
        } else {
            Text(text)
        }
    }

    @ViewBuilder
    private var captionMenuContent: some View {
        Button {
            player.disableCaptions()
        } label: {
            menuChoice("Off", selected: !player.captionsEnabled)
        }
        Divider()
        ForEach(player.captionTracks) { track in
            Button {
                player.selectCaptionTrack(track)
            } label: {
                menuChoice("\(track.name.isEmpty ? track.lang : track.name)\(track.auto ? " (auto)" : "")", selected: player.captionsEnabled && player.selectedCaptionID == track.id)
            }
        }
    }

    private func speedLabel(_ value: Double) -> String {
        PlaybackSpeed.label(value)
    }

    private func bitrateLabel(_ bandwidth: Int) -> String {
        if bandwidth <= 0 { return "" }
        if bandwidth >= 1_000_000 { return String(format: "%.1f Mbps", Double(bandwidth) / 1_000_000) }
        return "\(bandwidth / 1000) kbps"
    }
}

private struct PlayerScrubBarHost: View {
    let player: PlayerController

    var body: some View {
        PlayerScrubBar(
            duration: player.duration,
            currentTime: player.currentTime,
            loadedTime: player.loadedTime,
            chapters: player.chapters,
            segments: player.markerSegments,
            heatmap: player.heatmap,
            heatmapEnabled: player.settings.data.showHeatmap,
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
    }
}

private struct PlayerTimeLabel: View {
    let player: PlayerController

    var body: some View {
        HStack(spacing: 6) {
            if player.isLive {
                HStack(spacing: 4) {
                    Circle().fill(Color(hex: 0xFF1744)).frame(width: 6, height: 6)
                    Text("LIVE").font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(.white)
            }
            Text(player.duration > 0 ? "\(TimeFormat.duration(player.currentTime)) / \(TimeFormat.duration(player.duration))" : TimeFormat.duration(player.currentTime))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
        }
    }
}

private struct PlayerMoreMenu: View {
    @Environment(AppState.self) private var app
    let player: PlayerController

    var body: some View {
        Menu {
            Button {
                player.toggleLoop()
            } label: {
                Label(player.isLooping ? "Loop On" : "Loop Off", systemImage: "repeat")
            }
            if let videoID = player.videoID {
                let video = currentVideo(videoID)
                Button {
                    app.copyLink(video, at: player.currentTime)
                } label: {
                    Label("Copy Link at Current Time", systemImage: "link")
                }
                Button {
                    app.presentSaveSheet(video)
                } label: {
                    Label("Save to Playlist…", systemImage: "text.badge.plus")
                }
                Menu {
                    DownloadMenuItems(video: video)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Button {
                    app.openInYouTube(video)
                } label: {
                    Label("Open on YouTube", systemImage: "safari")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.94))
                .frame(width: 32, height: 32)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }

    private func currentVideo(_ videoID: String) -> VideoItem {
        VideoItem(
            id: videoID,
            title: player.originalTitle,
            channelName: player.channelName,
            channelID: player.watchInfo?.channel.id,
            thumbnail: InnerTubeParser.defaultThumbnail(videoID),
            durationText: player.duration > 0 ? TimeFormat.duration(player.duration) : nil,
            durationSeconds: player.duration > 0 ? Int(player.duration) : nil
        )
    }
}

private final class ChromeActivityClock {
    private var lastTouch = ProcessInfo.processInfo.systemUptime
    var menuTrackingDepth = 0

    var isMenuTracking: Bool { menuTrackingDepth > 0 }

    func touch() {
        lastTouch = ProcessInfo.processInfo.systemUptime
    }

    var idleTime: TimeInterval {
        max(0, ProcessInfo.processInfo.systemUptime - lastTouch)
    }
}

// MARK: - Full player chrome (video + overlays + controls)

/// Pinch directions for toggling theater mode on the watch player.
enum TheaterPinchGesture {
    static let transitionThreshold: CGFloat = 0.12
    static let minimumScaleDelta: CGFloat = 0.08

    static func wantsTheater(magnification: CGFloat) -> Bool {
        magnification >= 1 + transitionThreshold
    }

    static func wantsExitTheater(magnification: CGFloat) -> Bool {
        magnification <= 1 - transitionThreshold
    }
}

struct PlayerChrome: View {
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    let player: PlayerController
    var showTheaterButton = true
    var isTheater = false
    var onToggleTheater: (() -> Void)?
    var showFullscreenButton = true
    var isFullscreen = false
    var onToggleFullscreen: (() -> Void)?
    var onMiniPlayer: (() -> Void)?

    @State private var hovering = false
    @State private var interactionIdle = false
    @State private var cursorHidden = false
    @State private var isMenuTracking = false
    @State private var hideChromeTask: Task<Void, Never>?
    @State private var activityClock = ChromeActivityClock()
    @State private var hoverRecheck = 0

    private var playbackActive: Bool {
        player.isPlaying && !player.isBuffering && player.phase == .ready
    }

    private var controlsVisible: Bool {
        !playbackActive || isMenuTracking || (hovering && !interactionIdle)
    }

    var body: some View {
        ZStack {
            switch player.phase {
            case .idle, .loading:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(.white)
                    Text(player.watchInfo?.title.isEmpty == false ? "Preparing \(player.watchInfo?.title ?? "")" : "Finding the best stream…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                        .padding(.horizontal, 30)
                }
            case .failed(let message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("This video could not be played")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .frame(maxWidth: 460)
                        .textSelection(.enabled)
                    Button("Try Again") { player.retry() }
                        .buttonStyle(VideoOverlayButtonStyle())
                        .padding(.top, 2)
                }
                .padding(24)
            case .ready:
                if player.isCaptionOverlayVisible {
                    CaptionOverlay(text: player.currentCaption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 40)
                        .padding(.bottom, controlsVisible ? 92 : 30)
                        .animation(.easeOut(duration: 0.15), value: controlsVisible)
                        .allowsHitTesting(false)
                }
                if player.isBuffering || !player.isPlaying {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.clear)
                                .frame(width: 66, height: 66)
                                .glassSurface(
                                    in: Circle(),
                                    interactive: true,
                                    fallbackFill: Color.black.opacity(0.55)
                                )
                            if player.isBuffering {
                                ProgressView().controlSize(.regular).tint(.white)
                            } else {
                                Image(systemName: "play.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(.white).offset(x: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(player.isBuffering ? "Buffering…" : "Play (Space)")
                    .transition(.opacity)
                }
            }

            // Bottom gradient and controls.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if controlsVisible {
                    VStack(spacing: 8) {
                        PlayerControlsBar(
                            player: player,
                            showTheaterButton: showTheaterButton,
                            isTheater: isTheater,
                            onToggleTheater: onToggleTheater,
                            showFullscreenButton: showFullscreenButton,
                            isFullscreen: isFullscreen,
                            onToggleFullscreen: onToggleFullscreen,
                            onMiniPlayer: onMiniPlayer
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .padding(.top, 26)
                    .contentShape(Rectangle())
                    // Clicks in the padding around the controls belong to the
                    // controls, not to the click-to-play gesture underneath.
                    .onTapGesture {}
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.16), value: controlsVisible)

            // SponsorBlock prompts/skip toasts must stay visible and clickable
            // even after the player chrome auto-hides.
            if let toast = player.activeSkipToast {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SponsorSkipBanner(toast: toast, player: player)
                        .padding(.horizontal, 14)
                        .padding(.bottom, controlsVisible ? 98 : 22)
                        .contentShape(Rectangle())
                        .onTapGesture {}
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.easeOut(duration: 0.18), value: player.activeSkipToast?.id)
                .zIndex(2)
            }
        }
        // Without the old always-present AVPlayerLayer child, the root ZStack
        // collapses to zero width while playing with controls hidden. Keep the
        // interaction surface full-size so hover wake-up and click-to-pause
        // still cover the whole video area.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            PointerActivityMonitor(
                onActivity: pointerActivity,
                onExit: pointerExited,
                recheck: hoverRecheck
            )
        )
        .clipped()
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                pointerActivity()
            } else {
                pointerExited()
            }
        }
        // Click anywhere on the video to play or pause, like YouTube.
        .onTapGesture {
            if player.phase == .ready { player.togglePlayPause() }
        }
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: TheaterPinchGesture.minimumScaleDelta)
                .onEnded { value in
                    guard !isFullscreen, showTheaterButton, let onToggleTheater else { return }
                    if !isTheater, TheaterPinchGesture.wantsTheater(magnification: value.magnification) {
                        onToggleTheater()
                    } else if isTheater, TheaterPinchGesture.wantsExitTheater(magnification: value.magnification) {
                        onToggleTheater()
                    }
                }
        )
        .opacity(isFullscreen ? 1 : app.playerPresentation.inlineChromeOpacity)
        .allowsHitTesting(isFullscreen ? true : app.playerPresentation.isInlineChromeHitTestingEnabled)
        .onAppear {
            // Ask the pointer monitor to check whether the cursor is already
            // inside the fresh chrome view instead of fabricating hover state.
            hoverRecheck &+= 1
        }
        .onChange(of: app.playerPresentation.phase) { _, phase in
            if case .inline = phase {
                hoverRecheck &+= 1
            }
        }
        .onChange(of: playbackActive) { _, active in
            if active {
                if hovering { pointerActivity() } else { stopHidingChrome() }
            } else {
                stopHidingChrome()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopHidingChrome()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hoverRecheck &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuTrackingBegan()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuTrackingEnded()
        }
        .onDisappear {
            activityClock.menuTrackingDepth = 0
            isMenuTracking = false
            stopHidingChrome()
        }
        // The player is a dark surface in both app themes; without this the
        // borderless Menu labels (CC, quality, speed) inherit the light-mode
        // control text color and render black on the video. Keep every
        // in-player control white regardless of the app's accent color.
        .environment(\.colorScheme, .dark)
        .tint(.white)
    }

    /// Shows the controls and cursor, then hides both again when the pointer
    /// rests over the playing video.
    private func pointerActivity() {
        guard isFullscreen || !app.isFullscreenPlayer else { return }
        activityClock.touch()
        if !hovering { hovering = true }
        if interactionIdle { interactionIdle = false }
        showCursor()
        ensureHideChromeTask()
    }

    private func pointerExited() {
        if hovering { hovering = false }
        stopHidingChrome()
    }

    private func stopHidingChrome() {
        hideChromeTask?.cancel()
        hideChromeTask = nil
        if interactionIdle { interactionIdle = false }
        showCursor()
    }

    /// Keep the pointer and controls alive while any AppKit menu (including
    /// nested download/quality menus) is tracking. Menu tracking runs its own
    /// event loop, so the normal hover/activity monitor stops receiving the
    /// pointer events that would otherwise keep the chrome awake.
    private func menuTrackingBegan() {
        activityClock.menuTrackingDepth += 1
        isMenuTracking = true
        activityClock.touch()
        stopHidingChrome()
    }

    private func menuTrackingEnded() {
        activityClock.menuTrackingDepth = max(0, activityClock.menuTrackingDepth - 1)
        guard activityClock.menuTrackingDepth == 0 else { return }
        isMenuTracking = false
        // The pointer may have moved outside the player while the menu's own
        // tracking loop was running; re-check actual containment instead of
        // fabricating hover and hiding the system cursor.
        hoverRecheck &+= 1
    }

    /// Starts a single polling task that hides the controls once the pointer
    /// has been idle long enough. Pointer events only touch the clock; they do
    /// not cancel or recreate the task.
    private func ensureHideChromeTask() {
        guard hideChromeTask == nil else { return }
        guard playbackActive, hovering, isFullscreen || !app.isFullscreenPlayer else { return }
        hideChromeTask = Task { @MainActor in
            defer {
                if !Task.isCancelled { hideChromeTask = nil }
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                if activityClock.isMenuTracking {
                    activityClock.touch()
                    continue
                }
                guard playbackActive, hovering, isFullscreen || !app.isFullscreenPlayer else { return }
                if !NSApp.isActive || NSApp.keyWindow?.attachedSheet != nil {
                    activityClock.touch()
                    continue
                }
                // Keep the controls up while the user is dragging or holding a click.
                if NSEvent.pressedMouseButtons != 0 {
                    activityClock.touch()
                    continue
                }
                if activityClock.idleTime >= 2.5 {
                    if !interactionIdle { interactionIdle = true }
                    hideCursor()
                    return
                }
            }
        }
    }

    private func hideCursor() {
        guard !cursorHidden else { return }
        cursorHidden = true
        NSCursor.hide()
    }

    private func showCursor() {
        guard cursorHidden else { return }
        cursorHidden = false
        NSCursor.unhide()
    }
}

/// Watches for mouse movement anywhere in the player window and reports when
/// the pointer moves inside or leaves the player bounds. A local event monitor
/// is needed because SwiftUI hover updates can stop arriving while the cursor
/// is hidden, which would otherwise leave the cursor invisible after a move.
struct PointerActivityMonitor: NSViewRepresentable {
    let onActivity: () -> Void
    let onExit: () -> Void
    var recheck: Int = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.reportIfNeeded(recheck: recheck)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
        nsView.restore()
    }

    final class MonitorView: NSView {
        private let mouseObservation = WindowMouseMovedObservation()
        var onWindowAvailable: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            mouseObservation.attach(to: window)
            if window != nil { onWindowAvailable?() }
        }

        func restore() {
            mouseObservation.detach()
        }

        deinit {
            MainActor.assumeIsolated { restore() }
        }
    }

    final class Coordinator: @unchecked Sendable {
        var parent: PointerActivityMonitor
        private weak var view: MonitorView?
        private var monitor: Any?
        private var wasInside = false
        private var lastRecheck = 0

        init(parent: PointerActivityMonitor) {
            self.parent = parent
            self.lastRecheck = parent.recheck
        }

        func reportIfNeeded(recheck: Int) {
            guard recheck != lastRecheck else { return }
            lastRecheck = recheck
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.reportInitialHoverIfNeeded()
                }
            }
        }

        @MainActor
        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [
                    .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                    .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
                ]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handle(event)
                }
                return event
            }
            view.onWindowAvailable = { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.reportInitialHoverIfNeeded()
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.reportInitialHoverIfNeeded()
                }
            }
        }

        /// SwiftUI hover callbacks are not guaranteed to fire for a freshly
        /// inserted view when the cursor is already inside it. Report the
        /// current pointer position once after the view has been laid out.
        @MainActor
        private func reportInitialHoverIfNeeded() {
            guard let view, let window = view.window, window.isVisible else { return }
            let screenPoint = NSEvent.mouseLocation
            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let point = view.convert(windowPoint, from: nil)
            let inside = view.bounds.contains(point)
            if inside {
                wasInside = true
                parent.onActivity()
            } else {
                wasInside = false
                parent.onExit()
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        @MainActor
        private func handle(_ event: NSEvent) {
            guard let view, let window = view.window, event.window === window else { return }
            let windowPoint: NSPoint
            if event.type == .keyDown {
                windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            } else {
                windowPoint = event.locationInWindow
            }
            let point = view.convert(windowPoint, from: nil)
            let inside = view.bounds.contains(point)
            if inside {
                wasInside = true
                parent.onActivity()
            } else if wasInside {
                wasInside = false
                parent.onExit()
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

struct SponsorSkipBanner: View {
    let toast: SponsorSkipToast
    let player: PlayerController

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.kind == .skipped ? "forward.end.fill" : "shield.lefthalf.filled")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: toast.segment.colorHex))
            Text(toast.message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            if toast.kind == .skipped {
                Button("Undo") { player.undoLastSkip() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Button("Skip") { player.skipActiveSegment() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            Button {
                player.dismissSkipToast()
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .glassSurface(
            in: Capsule(style: .continuous),
            interactive: false,
            fallbackFill: Color.black.opacity(0.82),
            fallbackStroke: Color.white.opacity(0.15)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CaptionOverlay: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Mini player

/// Floating mini player chrome layered over the shared hero surface while the
/// user browses other pages — SwifTube's version of YouTube's miniplayer (I).
/// The video itself is painted by `PlayerSurfaceOwner` in the stage overlay;
/// this view supplies the translucent controls, border, and hover surface.
struct MiniPlayerView: View {
    /// Shared inset from the mini player's edges to the expand, close, and
    /// play/pause controls so all three corner buttons sit evenly.
    static let controlEdgePadding: CGFloat = 10

    @Environment(AppState.self) private var app
    @State private var hovering = false
    @State private var hoverRecheck = 0

    private var player: PlayerController { app.player }
    private var controlsVisible: Bool {
        hovering || !player.isPlaying || player.isBuffering || player.phase != .ready
    }

    var body: some View {
        ZStack {
            switch player.phase {
            case .idle, .loading:
                ProgressView().controlSize(.small).tint(.white)
            case .failed:
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("This video could not be played")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Button("Try Again") { player.retry() }
                        .buttonStyle(VideoOverlayButtonStyle())
                }
            case .ready:
                // Play/pause lives in the mini player's bottom control strip;
                // don't draw a second center play button over the video.
                EmptyView()
            }

            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if controlsVisible {
                        miniButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open in watch page") {
                            app.expandMiniPlayer()
                        }
                    }
                    Spacer(minLength: 0)
                    if controlsVisible {
                        miniButton(symbol: "xmark", help: "Close miniplayer") {
                            app.closeMiniPlayer()
                        }
                    }
                }
                .padding(Self.controlEdgePadding)
                .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))
                .opacity(controlsVisible ? 1 : 0)

                Spacer(minLength: 0)

                if controlsVisible {
                    HStack(spacing: 8) {
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .glassSurface(in: Circle(), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                        Text(player.displayTitle.isEmpty ? "Now playing" : player.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        MiniPlayerTimeLabel(player: player)
                    }
                    .padding(.horizontal, Self.controlEdgePadding)
                    .padding(.top, 22)
                    .padding(.bottom, Self.controlEdgePadding)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                    .contentShape(Rectangle())
                    // Clicks on the control strip don't toggle playback.
                    .onTapGesture {}
                    .transition(.opacity)
                }
            }

            MiniPlayerProgressBar(player: player)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(.white)
        .clipShape(RoundedRectangle(cornerRadius: PlayerStageGeometry.miniCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PlayerStageGeometry.miniCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: PlayerStageGeometry.miniCornerRadius, style: .continuous))
        .background(
            MiniPlayerExpandScrollMonitor(
                isEnabled: app.playerPresentation.isMiniGestureEnabled,
                onBegin: {
                    _ = app.playerPresentation.beginRestoreGesture(trigger: .miniScroll)
                },
                onUpdate: { progress, velocity in
                    app.playerPresentation.updateRestoreGesture(progress: progress, velocity: velocity)
                },
                onEnd: { release in
                    app.playerPresentation.endRestoreGesture(release)
                },
                onCancel: {
                    app.playerPresentation.cancelRestoreGesture()
                }
            )
        )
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
        .onHover { hovering = $0 }
        .onAppear { hoverRecheck &+= 1 }
        // Click the video to play or pause; buttons above keep their clicks.
        .onTapGesture {
            if player.phase == .ready { player.togglePlayPause() }
        }
        .animation(.easeOut(duration: 0.16), value: controlsVisible)
    }

    private func miniButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .glassSurface(
                    in: Circle(),
                    interactive: true,
                    fallbackFill: Color.black.opacity(0.55),
                    fallbackStroke: Color.white.opacity(0.18)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct MiniPlayerTimeLabel: View {
    let player: PlayerController

    var body: some View {
        Text(timeText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.82))
            .lineLimit(1)
    }

    private var timeText: String {
        if player.duration > 0 {
            return "\(TimeFormat.duration(player.currentTime)) / \(TimeFormat.duration(player.duration))"
        }
        return TimeFormat.duration(player.currentTime)
    }
}

private struct MiniPlayerProgressBar: View {
    @Environment(\.theme) private var theme
    let player: PlayerController

    var body: some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                let fraction: Double = {
                    guard player.duration > 0 else { return 0 }
                    return min(1, max(0, player.currentTime / player.duration))
                }()
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.22))
                    Rectangle().fill(theme.accent).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 3)
        }
        .allowsHitTesting(false)
    }
}
