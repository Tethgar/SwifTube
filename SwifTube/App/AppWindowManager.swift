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

/// Enforces a single SwifTube process. Launching the same app bundle again
/// activates it; launching a newer/different copy replaces stale instances so
/// links from a build's Safari extension always open that build.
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

    static var currentAppURL: URL {
        Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
    }

    static func otherRunningInstances() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
    }

    static func isSameApplication(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL else {
            return false
        }
        return url.path == currentAppURL.path
    }

    enum StartupResult {
        case acquired(SingleInstanceLock)
        case deferToExisting
        case unavailable
    }

    /// Makes the advisory lock the source of truth for single-instance
    /// startup. A same-path copy is activated; a stale different-path copy is
    /// terminated while this process holds the lock, so two copies cannot both
    /// continue.
    static func claimInstance() -> StartupResult {
        var replacementAttempts = 0
        var deadline = Date().addingTimeInterval(2.0)
        while true {
            switch SingleInstanceLock.acquire(at: lockFileURL) {
            case .acquired(let lock):
                return resolveWithLock(lock, replacementAttempts: &replacementAttempts)
            case .unavailable:
                if let existing = otherRunningInstances().first {
                    existing.activate(options: [.activateAllWindows])
                    return .deferToExisting
                }
                return .unavailable
            case .alreadyHeld:
                if let same = otherRunningInstances().first(where: isSameApplication) {
                    same.activate(options: [.activateAllWindows])
                    return .deferToExisting
                }
                if let stale = otherRunningInstances().first(where: { !isSameApplication($0) }) {
                    if replacementAttempts >= 3 || !terminate(stale) {
                        stale.activate(options: [.activateAllWindows])
                        return .deferToExisting
                    }
                    replacementAttempts += 1
                    // Give the kernel a fresh window to reap the terminated process's lock fd.
                    deadline = Date().addingTimeInterval(1.5)
                    continue
                }
                // The lock holder may still be registering with LaunchServices.
                if Date() >= deadline { return .deferToExisting }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
    }

    private static func resolveWithLock(_ lock: SingleInstanceLock,
                                        replacementAttempts: inout Int) -> StartupResult {
        if let same = otherRunningInstances().first(where: isSameApplication) {
            same.activate(options: [.activateAllWindows])
            return .deferToExisting
        }
        for stale in otherRunningInstances() where !isSameApplication(stale) {
            guard replacementAttempts < 3, terminate(stale) else {
                stale.activate(options: [.activateAllWindows])
                return .deferToExisting
            }
            replacementAttempts += 1
        }
        if let remaining = otherRunningInstances().first {
            remaining.activate(options: [.activateAllWindows])
            return .deferToExisting
        }
        return .acquired(lock)
    }

    private static func terminate(_ app: NSRunningApplication) -> Bool {
        if app.isTerminated { return true }
        _ = app.terminate()
        if waitForTermination(app, timeout: 1.0) { return true }
        _ = app.forceTerminate()
        return waitForTermination(app, timeout: 0.6)
    }

    private static func waitForTermination(_ app: NSRunningApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !app.isTerminated {
            if Date() >= deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return true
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
    /// with the bottom moved just past the video viewport's bottom edge by
    /// one pixel. The video's own frame/layout is left untouched; only the
    /// window border crops that bottom pixel.
    static func shrunkWindowFrame(from expandedFrame: CGRect,
                                  videoScreenRect: CGRect) -> CGRect {
        guard videoScreenRect.width > 1, videoScreenRect.height > 1 else { return expandedFrame }
        let croppedBottom = videoScreenRect.minY + bottomPixelCrop
        let targetHeight = min(expandedFrame.height,
                               max(1, expandedFrame.maxY - croppedBottom))
        return CGRect(
            x: expandedFrame.minX,
            y: expandedFrame.maxY - targetHeight,
            width: expandedFrame.width,
            height: targetHeight
        )
    }

    /// Vertical distance from the collapsed window/video bottom edge that
    /// acts as the only expansion trigger while Dynamic Theater is contracted.
    static let bottomBoundaryExpansionTolerance: CGFloat = 24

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

    /// A contracted Dynamic Theater window expands only when the pointer is
    /// placed near the video viewport bottom, which is also the collapsed
    /// window's bottom boundary. The pre-shrunken frame is used for horizontal
    /// containment because the page area below the shrunk window is outside
    /// its current frame.
    static func isPointerNearBottomBoundary(
        _ point: CGPoint,
        expandedWindowFrame: CGRect,
        videoScreenRect: CGRect,
        tolerance: CGFloat = bottomBoundaryExpansionTolerance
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

    /// A shrunk window sits above the page region, so the pointer there hits
    /// the desktop or whatever window is behind/covering it. Treat the page as
    /// hoverable unless the topmost window at the pointer is a foreign
    /// application window: desktop/background elements are excluded from the
    /// on-screen list and do not block expansion, while another app's window
    /// covering the expansion zone keeps Dynamic Theater contracted.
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
    /// Require the pointer to rest near the bottom boundary for one second
    /// before expanding while the window is unfocused.
    static let unfocusedExpandDelay: CFTimeInterval = 1.0

    static func expandDelay(isFocused: Bool) -> CFTimeInterval {
        isFocused ? 0 : unfocusedExpandDelay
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
