import AppKit
import Darwin
import SwiftUI

/// Process-wide advisory lock that keeps SwifTube to a single running instance.
/// The lock is released automatically when the process exits, so a crash never
/// leaves a stale lock behind.
final class SingleInstanceLock {
    enum AcquireResult {
        case acquired(SingleInstanceLock)
        case alreadyHeld
        case unavailable
    }

    private let fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    deinit {
        close(fd)
    }

    static func acquire(at url: URL) -> AcquireResult {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(fd)
            return code == EWOULDBLOCK ? .alreadyHeld : .unavailable
        }
        return .acquired(SingleInstanceLock(fd: fd))
    }
}

/// Enforces a single SwifTube process. Launching another copy activates the
/// existing instance and exits the new one. It never terminates other copies:
/// doing so needs Apple Events automation permission, which is unavailable in
/// a sandboxed Mac App Store build.
@MainActor
enum SingleInstanceGuard {
    /// Automated tests and SwiftUI previews host the app executable without
    /// launching a real user session, so background account work must stay off.
    static var isAutomatedTestOrPreview: Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment.keys.contains(where: { $0.hasPrefix("XCTest") }) { return true }
        if environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return true }
        if NSClassFromString("XCTestCase") != nil { return true }
        return false
    }

    static var shouldEnforce: Bool { !isAutomatedTestOrPreview }

    static var lockFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support
            .appendingPathComponent("SwifTube", isDirectory: true)
            .appendingPathComponent("instance.lock")
    }

    static func otherRunningInstances() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
    }

    enum StartupResult {
        case acquired(SingleInstanceLock)
        case deferToExisting
        case unavailable
    }

    /// Makes the advisory lock the source of truth for single-instance
    /// startup. An existing copy is activated and this launch defers to it;
    /// cross-copy termination is avoided so sandboxed builds need no Apple
    /// Events automation permission.
    static func claimInstance() -> StartupResult {
        let deadline = Date().addingTimeInterval(2.0)
        while true {
            switch SingleInstanceLock.acquire(at: lockFileURL) {
            case .acquired(let lock):
                // No other instance holds the lock. A concurrently launching
                // copy will see it and defer, so never defer to that copy here.
                return .acquired(lock)
            case .unavailable:
                if let existing = otherRunningInstances().first {
                    existing.activate(options: [.activateAllWindows])
                    return .deferToExisting
                }
                return .unavailable
            case .alreadyHeld:
                if let existing = otherRunningInstances().first {
                    existing.activate(options: [.activateAllWindows])
                    return .deferToExisting
                }
                // The lock holder may still be registering with LaunchServices.
                if Date() >= deadline { return .deferToExisting }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
    }
}

/// SwiftUI hosts window content in a flipped AppKit view. AVKit's native PiP
/// restore animation derives its destination from the player layer's window
/// geometry and mirrors the target vertically around the window center when
/// the window's content view is flipped, sending the PiP window below the
/// video before it snaps into place. Host SwiftUI's view inside a standard
/// non-flipped container so the window-relative geometry is unambiguous.
///
/// The host is kept rigidly pinned to the container's bounds. Autoresizing
/// alone can leave the hosting view taller than the window after repeated
/// Dynamic Theater shrink/expand cycles; because the container is non-flipped
/// that excess height appears as the whole UI being clipped off the top.
@MainActor
final class NonFlippedWindowContentView: NSView {
    private weak var hostedView: NSView?
    nonisolated(unsafe) private var layoutObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []
    private weak var observedWindow: NSWindow?
    nonisolated(unsafe) private var hostFrameObservation: NSKeyValueObservation?
    private var isFittingHost = false
    private var hostFitScheduled = false

    override var isFlipped: Bool { false }

    deinit {
        layoutObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        hostFrameObservation?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowIfNeeded()
        scheduleHostFit()
    }

    func install(host: NSView) {
        removeLayoutObservers()
        hostFrameObservation?.invalidate()
        hostFrameObservation = nil
        host.removeFromSuperview()
        addSubview(host)
        hostedView = host
        host.autoresizingMask = [.width, .height]
        host.postsFrameChangedNotifications = true
        self.postsFrameChangedNotifications = true
        fitHostedViewToBounds()

        // KVO catches frame writes from SwiftUI even if the hosting view stops
        // posting AppKit frame-change notifications during a layout pass.
        hostFrameObservation = host.observe(\.frame, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.scheduleHostFit()
            }
        }

        let center = NotificationCenter.default
        // Observe the container itself so an AppKit/SwiftUI overshoot of the
        // window content view is corrected back to the window's content bounds.
        for target in [host, self] {
            layoutObservers.append(center.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: target,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleHostFit()
                }
            })
        }
        observeWindowIfNeeded()
    }

    private func observeWindowIfNeeded() {
        let current = window
        guard current !== observedWindow else {
            if current == nil { removeWindowObservers() }
            return
        }
        removeWindowObservers()
        observedWindow = current
        guard let current else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didChangeBackingPropertiesNotification
        ]
        for name in names {
            windowObservers.append(center.addObserver(
                forName: name,
                object: current,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleHostFit()
                }
            })
        }
    }

    private func removeWindowObservers() {
        let center = NotificationCenter.default
        windowObservers.forEach(center.removeObserver)
        windowObservers.removeAll()
        observedWindow = nil
    }

    func fitHostedViewToBounds() {
        guard !isFittingHost else { return }
        isFittingHost = true
        defer { isFittingHost = false }
        clampContainerToWindowIfNeeded()
        guard let host = hostedView ?? subviews.first else { return }
        if !host.postsFrameChangedNotifications {
            host.postsFrameChangedNotifications = true
        }
        let target = bounds
        let needsFit = abs(host.frame.minX - target.minX) > 0.5
            || abs(host.frame.minY - target.minY) > 0.5
            || abs(host.frame.width - target.width) > 0.5
            || abs(host.frame.height - target.height) > 0.5
        guard needsFit else { return }
        host.frame = target
        host.autoresizingMask = [.width, .height]
    }

    /// Defensively keep the container from exceeding the window's content
    /// size; excess height in this non-flipped container clips the top of the
    /// SwiftUI layout.
    private func clampContainerToWindowIfNeeded() {
        guard let window else { return }
        let windowSize = window.frame.size
        let expected = window.contentRect(forFrameRect: window.frame).size
        let targetSize = NSSize(
            width: min(max(1, expected.width), max(1, windowSize.width)),
            height: min(max(1, expected.height), max(1, windowSize.height))
        )
        let oversized = frame.width > targetSize.width + 0.5
            || frame.height > targetSize.height + 0.5
            || bounds.width > targetSize.width + 0.5
            || bounds.height > targetSize.height + 0.5
        guard oversized else { return }
        frame = NSRect(origin: .zero, size: targetSize)
    }

    private func scheduleHostFit() {
        guard !hostFitScheduled else { return }
        hostFitScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hostFitScheduled = false
                self.fitHostedViewToBounds()
            }
        }
    }

    private func removeLayoutObservers() {
        let center = NotificationCenter.default
        layoutObservers.forEach(center.removeObserver)
        layoutObservers.removeAll()
    }

    override func layout() {
        super.layout()
        fitHostedViewToBounds()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitHostedViewToBounds()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        fitHostedViewToBounds()
    }
}

@MainActor
enum WindowContentViewContainer {
    static func installIfNeeded(on window: NSWindow) {
        if let container = window.contentView as? NonFlippedWindowContentView {
            container.fitHostedViewToBounds()
            return
        }
        guard let host = window.contentView else { return }
        let container = NonFlippedWindowContentView(frame: host.frame)
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]
        window.contentView = container
        container.install(host: host)
        container.fitHostedViewToBounds()
    }

    /// Watchdog hook used after external window-frame changes to verify the
    /// SwiftUI host still matches the window's content bounds.
    static func fitIfNeeded(on window: NSWindow?) {
        guard let container = window?.contentView as? NonFlippedWindowContentView else { return }
        container.fitHostedViewToBounds()
    }
}

/// Routes the hardware Fn+F shortcut to native window full screen instead of
/// the Watch page's video-fullscreen shortcut.
enum WindowFullScreenShortcut {
    static func isFnF(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard keyCode == 3 else { return false }
        let disallowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        return modifiers.contains(.function)
            && modifiers.intersection(disallowed).isEmpty
    }
}

/// Pure geometry for Dynamic Theater Mode, expressed in screen coordinates
/// (AppKit's bottom-left origin).
enum DynamicTheaterGeometry {
    /// Extra distance the collapsed window bottom extends into the video so
    /// the window border crops the bottom pixel instead of sitting exactly on
    /// the video edge, avoiding an antialiasing/alignment seam.
    static let bottomPixelCrop: CGFloat = 1

    /// Same width, horizontal position, and top edge as the expanded frame,
    /// with the bottom moved just past the video viewport's bottom edge. The
    /// video's own frame/layout is left untouched; only the window border
    /// crops the bottom `bottomCrop` points. The crop applies in both Dynamic
    /// Theater modes; the aspect-ratio lock holds the settled frame's
    /// crop-inclusive aspect instead of dropping the crop.
    static func shrunkWindowFrame(from expandedFrame: CGRect,
                                  videoScreenRect: CGRect,
                                  bottomCrop: CGFloat = bottomPixelCrop) -> CGRect {
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else { return expandedFrame }
        let croppedBottom = videoScreenRect.minY + bottomCrop
        let targetHeight = min(expandedFrame.height,
                               max(1, expandedFrame.maxY - croppedBottom))
        return CGRect(
            x: expandedFrame.minX,
            y: expandedFrame.maxY - targetHeight,
            width: expandedFrame.width,
            height: targetHeight
        )
    }

    /// Vertical distance around the video bottom edge that extends the page
    /// hit region, keeping an expanded window open while the pointer rests
    /// near the video/page seam or over its bottom control bar.
    static let bottomBoundaryTolerance: CGFloat = 24

    /// The pointer counts as over the page only inside the pre-shrunken window
    /// and below the video viewport. This keeps an already expanded window
    /// open while the pointer is on its details/Up Next area.
    static func isPointerOverPage(_ point: CGPoint,
                                  expandedWindowFrame: CGRect,
                                  videoScreenRect: CGRect) -> Bool {
        guard expandedWindowFrame.contains(point) else { return false }
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else {
            return true
        }
        return point.y < videoScreenRect.minY
    }

    /// The pointer is near the video viewport bottom, which is also the
    /// collapsed window's bottom boundary. While expanded, a pointer here
    /// keeps the window open (it covers the page seam just below the video
    /// and the bottom control bar); a collapsed window no longer expands on
    /// pointer position. The pre-shrunken frame is used for horizontal
    /// containment because the page area below the shrunk window is outside
    /// its current frame.
    static func isPointerNearBottomBoundary(
        _ point: CGPoint,
        expandedWindowFrame: CGRect,
        videoScreenRect: CGRect,
        tolerance: CGFloat = bottomBoundaryTolerance
    ) -> Bool {
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else { return false }
        guard expandedWindowFrame.contains(point) else { return false }
        return abs(point.y - videoScreenRect.minY) <= max(0, tolerance)
    }

    /// Dynamic Theater must not shrink when scrolling or layout has already
    /// cropped part of the video viewport; only shrink the window around a
    /// fully visible video rect.
    static func isVideoFullyVisible(videoScreenRect: CGRect,
                                    in windowFrame: CGRect,
                                    tolerance: CGFloat = 1.5) -> Bool {
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else { return false }
        // The collapsed window intentionally crops the video bottom by
        // bottomPixelCrop, so allow that plus the alignment tolerance there.
        return videoScreenRect.minX >= windowFrame.minX - tolerance
            && videoScreenRect.maxX <= windowFrame.maxX + tolerance
            && videoScreenRect.minY >= windowFrame.minY - tolerance - bottomPixelCrop
            && videoScreenRect.maxY <= windowFrame.maxY + tolerance
    }

    struct OnScreenWindow: Equatable {
        let windowNumber: Int
        let ownerPID: Int32
    }

    /// While expanded, the pointer over the page area normally hits the app's
    /// own window. Treat the page as hoverable unless the topmost window at
    /// the pointer is a foreign application window: desktop/background
    /// elements are excluded from the on-screen list and do not block
    /// shrinking, while another app's window covering the page area makes the
    /// expanded window shrink-eligible.
    static func isPointerCoveredByForeignWindow(topWindowNumber: Int,
                                                mainWindowNumber: Int,
                                                ownedWindowNumbers: Set<Int>,
                                                ownPID: Int32,
                                                onScreenWindows: [OnScreenWindow]) -> Bool {
        guard topWindowNumber > 0 else { return false }
        if topWindowNumber == mainWindowNumber || ownedWindowNumbers.contains(topWindowNumber) {
            return false
        }
        guard let hit = onScreenWindows.first(where: { $0.windowNumber == topWindowNumber }) else {
            return false
        }
        return hit.ownerPID != ownPID
    }
}

enum DynamicTheaterTiming {
    /// Keep the expanded window in place for two seconds after the pointer
    /// leaves the page before shrinking again.
    static let shrinkDelay: CFTimeInterval = 2.0

    /// Never shrink below this window height (a window smaller than this is
    /// not a useful video window). Also the height floor a shrunk window's
    /// minimum size opens to, so a QuickTime-style aspect-locked resize can
    /// scale the window down.
    static let minimumShrinkHeight: CGFloat = 80
    /// Grace window after a user live resize ends: SwiftUI's measured video
    /// rect can lag the new window geometry mid-drag, so the video-visibility
    /// restore guard is deferred until the resize settles.
    static let liveResizeGracePeriod: CFTimeInterval = 0.25
}

/// Pure aspect-ratio lock policy and geometry for the shrunk Dynamic Theater
/// window (QuickTime-style window scaling). Locked resizing constrains the
/// window frame to the measured video viewport's aspect ratio; the AppKit
/// constraint itself is applied by `DynamicTheaterWindowMonitor.Coordinator`.
enum DynamicTheaterAspectLock {
    /// Guard against corrupt/degenerate video rects producing an unusable ratio.
    static let validAspectRange: ClosedRange<CGFloat> = 0.1...10.0

    /// The aspect ratio (width / height) of a measured video viewport; nil
    /// for degenerate or non-finite geometry.
    static func aspectRatio(videoScreenRect: CGRect) -> CGFloat? {
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else { return nil }
        let ratio = videoScreenRect.width / videoScreenRect.height
        guard ratio.isFinite, validAspectRange.contains(ratio) else { return nil }
        return ratio
    }

    /// The aspect ratio the QuickTime-style lock holds once Dynamic Theater
    /// has settled shrunk: the settled window frame's own ratio, which
    /// already includes the intentional bottom crop. Locking to the raw
    /// video ratio instead would normalize the window back onto the video's
    /// bottom edge, undoing the crop and reintroducing the edge seam.
    static func settledShrunkAspectRatio(_ settledFrame: CGRect) -> CGFloat? {
        aspectRatio(videoScreenRect: settledFrame)
    }

    /// The lock is active only once Dynamic Theater has settled shrunk while
    /// armed and the user's aspect-lock toggle is on.
    static func isActive(phase: DynamicTheaterWindowPhase,
                         gateArmed: Bool,
                         lockEnabled: Bool) -> Bool {
        gateArmed && lockEnabled && phase == .shrunk
    }

    /// Result of folding an observed window move/resize while shrunk into the
    /// remembered expanded frame.
    enum Fold: Equatable {
        /// Nothing moved beyond noise; the shrunk target is untouched.
        case noChange
        /// Height-only change with a fixed width — AppKit's aspect-locked
        /// vertical centering, or Dynamic Theater's own bottom-edge animation.
        /// Only the shrunk target follows the window.
        case targetOnly
        /// The updated expanded frame to remember for the next expand.
        case foldedExpanded(CGRect)
    }

    /// Folds a user move/resize observed while settled shrunk into the
    /// remembered expanded frame. Pure moves offset both axes; width changes
    /// fold the new width while preserving the fixed or centered horizontal
    /// edge, never altering the expanded page height. Track the top edge
    /// rather than the bottom edge: Dynamic Theater's own animations move the
    /// bottom edge while keeping the top anchored, so top-edge deltas are user
    /// moves and height-only changes are not moves.
    static func fold(expanded: CGRect, last: CGRect, current: CGRect) -> Fold {
        let dx = current.minX - last.minX
        let dy = current.maxY - last.maxY
        let widthDelta = current.width - last.width
        let heightDelta = current.height - last.height
        guard abs(dx) > 0.01 || abs(dy) > 0.01 || abs(widthDelta) > 0.01 else { return .noChange }
        // Aspect-locked edge resizes also move the top edge vertically
        // (AppKit centers the perpendicular axis), which is not a user move:
        // only the width/horizontal edge is folded into the expanded target.
        guard abs(widthDelta) > 0.01 || abs(heightDelta) <= 0.01 else { return .targetOnly }
        var updated = expanded
        if abs(widthDelta) <= 0.01 {
            // Pure move (no size change): offset both axes.
            updated = expanded.offsetBy(dx: dx, dy: dy)
        } else {
            let newWidth = max(1, expanded.width + widthDelta)
            let rightDelta = current.maxX - last.maxX
            let expandedX: CGFloat
            if abs(dx) <= 0.01 && abs(rightDelta) > 0.01 {
                // Right edge dragged: keep the left edge.
                expandedX = expanded.minX
            } else if abs(rightDelta) <= 0.01 && abs(dx) > 0.01 {
                // Left edge dragged: keep the right edge.
                expandedX = expanded.maxX - newWidth
            } else if abs(dx + rightDelta) <= 0.02 {
                // Symmetric horizontal change (e.g. bottom/top edge drag):
                // preserve the horizontal center.
                expandedX = expanded.midX - newWidth / 2
            } else {
                expandedX = expanded.minX + dx
            }
            updated.origin.x = expandedX
            updated.size.width = newWidth
        }
        return .foldedExpanded(updated)
    }

    /// Normalizes a window frame to `aspectRatio`, preserving the top edge and
    /// horizontal origin. If the normalized height would drop below
    /// `minimumHeight`, the width grows to keep the ratio.
    static func normalizedFrame(_ frame: CGRect,
                                aspectRatio: CGFloat,
                                minimumHeight: CGFloat = 1) -> CGRect {
        guard aspectRatio.isFinite, aspectRatio > 0 else { return frame }
        let minHeight = max(1, minimumHeight)
        let minWidth = minHeight * aspectRatio
        let width = max(frame.width, minWidth)
        let height = max(1, width / aspectRatio)
        return CGRect(x: frame.minX,
                      y: frame.maxY - height,
                      width: width,
                      height: height)
    }
}

enum DynamicTheaterWindowPhase: Equatable {
    case expanded
    case shrinking
    case shrunk
    case expanding

    /// The collapsed window needs backing behind the video's rounded bottom
    /// corners so the page background can't show as light wedges at the window
    /// edge. Once expansion starts the backing is removed before the frame
    /// animation, keeping the corners rounded without black triangles.
    var usesCollapsedCornerBacking: Bool {
        self == .shrunk
    }
}

/// Persists the pre-shrunken Dynamic Theater frame across unexpected or
/// mid-animation quits. AppKit can save the collapsed window height when the
/// app terminates during a shrink, so the next launch restores the remembered
/// pre-shrink frame before the window is used.
enum DynamicTheaterWindowRecovery {
    static let pendingExpandedFrameKey = "swiftube.dynamicTheater.pendingExpandedFrame"
    static let mainWindowAutosaveName = "main"

    static func rememberExpandedFrame(_ frame: CGRect, store: UserDefaults = .standard) {
        guard isValid(frame) else { return }
        store.set([
            "x": Double(frame.origin.x),
            "y": Double(frame.origin.y),
            "width": Double(frame.width),
            "height": Double(frame.height),
        ], forKey: pendingExpandedFrameKey)
    }

    static func clearPendingExpandedFrame(store: UserDefaults = .standard) {
        store.removeObject(forKey: pendingExpandedFrameKey)
    }

    static func pendingExpandedFrame(store: UserDefaults = .standard) -> CGRect? {
        guard let values = store.dictionary(forKey: pendingExpandedFrameKey),
              let x = number(values["x"]),
              let y = number(values["y"]),
              let width = number(values["width"]),
              let height = number(values["height"]) else { return nil }
        let frame = CGRect(x: x, y: y, width: width, height: height)
        return isValid(frame) ? frame : nil
    }

    /// Returns the remembered frame constrained to the current visible screen
    /// area so a disconnected display cannot strand the next window off-screen.
    /// The screen with the largest overlap wins; when the remembered frame is
    /// on a disconnected display, the nearest connected screen is used.
    static func adjustedFrame(_ saved: CGRect, visibleFrames: [CGRect]) -> CGRect? {
        guard isValid(saved) else { return nil }
        let screens = visibleFrames.filter { isValid($0) }
        guard !screens.isEmpty else { return saved }
        let screen = bestScreen(for: saved, among: screens)
        let width = min(saved.width, screen.width)
        let height = min(saved.height, screen.height)
        let x = min(max(saved.minX, screen.minX), screen.maxX - width)
        let y = min(max(saved.minY, screen.minY), screen.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    @MainActor
    @discardableResult
    static func restorePendingExpandedFrameIfNeeded(on window: NSWindow,
                                                     store: UserDefaults = .standard,
                                                     visibleFrames: [CGRect]? = nil,
                                                     fallbackAutosaveName: String = mainWindowAutosaveName) -> Bool {
        guard let saved = pendingExpandedFrame(store: store) else {
            if store.object(forKey: pendingExpandedFrameKey) != nil {
                clearPendingExpandedFrame(store: store)
            }
            return false
        }
        let screens = visibleFrames ?? NSScreen.screens.map(\.visibleFrame)
        guard let target = adjustedFrame(saved, visibleFrames: screens) else {
            clearPendingExpandedFrame(store: store)
            return false
        }
        let current = window.frame
        let needsMove = abs(current.minX - target.minX) > 0.5
            || abs(current.minY - target.minY) > 0.5
            || abs(current.width - target.width) > 0.5
            || abs(current.height - target.height) > 0.5
        if needsMove {
            window.setFrame(target, display: true, animate: false)
            WindowContentViewContainer.fitIfNeeded(on: window)
        }
        let autosaveName = window.frameAutosaveName.isEmpty
            ? fallbackAutosaveName
            : window.frameAutosaveName
        window.saveFrame(usingName: autosaveName)
        clearPendingExpandedFrame(store: store)
        return true
    }

    private static func bestScreen(for saved: CGRect, among screens: [CGRect]) -> CGRect {
        var best = screens[0]
        var bestOverlap = intersectionArea(best, saved)
        var bestDistance = squaredDistance(best, saved)
        for screen in screens.dropFirst() {
            let overlap = intersectionArea(screen, saved)
            let distance = squaredDistance(screen, saved)
            let isBetter = overlap != bestOverlap
                ? overlap > bestOverlap
                : distance < bestDistance
            if isBetter {
                best = screen
                bestOverlap = overlap
                bestDistance = distance
            }
        }
        return best
    }

    private static func squaredDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let dx = max(0, max(lhs.minX - rhs.maxX, rhs.minX - lhs.maxX))
        let dy = max(0, max(lhs.minY - rhs.maxY, rhs.minY - lhs.maxY))
        return dx * dx + dy * dy
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? Double { return value }
        return nil
    }

    private static func isValid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.width.isFinite
            && frame.height.isFinite
            && frame.width > 1
            && frame.height > 1
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return max(0, intersection.width) * max(0, intersection.height)
    }
}

/// Reports the NSWindow hosting a SwiftUI view so per-window state can bind to
/// it (player tracking, PiP restore and menu-command routing).
struct WindowAccessor: NSViewRepresentable {
    let onWindowChange: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowAccessorView {
        let view = WindowAccessorView()
        view.onWindowChange = onWindowChange
        return view
    }

    func updateNSView(_ nsView: WindowAccessorView, context: Context) {
        nsView.onWindowChange = onWindowChange
    }

    final class WindowAccessorView: NSView {
        var onWindowChange: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                let onWindowChange = onWindowChange
                MainActor.assumeIsolated {
                    onWindowChange?(window)
                }
                return
            }
            // Reparenting the SwiftUI host (for example installing the
            // non-flipped window content container) briefly detaches this view
            // from its window. Only report a real window loss once the detach
            // survives the current run loop turn; otherwise a transient nil
            // would tell AppState the window closed and tear down playback.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.window == nil else { return }
                    self.onWindowChange?(nil)
                }
            }
        }
    }
}
