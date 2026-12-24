import AppKit
import SwiftUI

/// Tracks visible search-suggestion panels that own scroll events while open.
/// Page-level scroll monitors ignore wheel events during that time so scrolling
/// suggestions doesn't minimize/refresh/advance the page underneath.
@MainActor
enum SearchOverlayScrollGate {
    private static var owners = Set<UUID>()
    static var isActive: Bool { !owners.isEmpty }
    static func setActive(_ active: Bool, id: UUID) {
        if active { owners.insert(id) } else { owners.remove(id) }
    }
    static func reset() {
        owners.removeAll()
    }
}

/// Reference-counts the window-level `acceptsMouseMovedEvents` flag so multiple
/// hover/activity monitors and the top-band hover monitor never restore an
/// older `false` while another monitor still needs mouse-moved delivery.
@MainActor
final class WindowMouseMovedObservation {
    private struct State {
        let window: NSWindow
        let previous: Bool
        var count: Int
    }
    private static var states: [ObjectIdentifier: State] = [:]
    private var observedWindowID: ObjectIdentifier?

    func attach(to window: NSWindow?) {
        guard let window else {
            detach()
            return
        }
        let id = ObjectIdentifier(window)
        guard observedWindowID != id else { return }
        detach()
        observedWindowID = id
        if var state = Self.states[id] {
            state.count += 1
            Self.states[id] = state
        } else {
            let previous = window.acceptsMouseMovedEvents
            window.acceptsMouseMovedEvents = true
            Self.states[id] = State(window: window, previous: previous, count: 1)
        }
    }

    func detach() {
        guard let id = observedWindowID else { return }
        observedWindowID = nil
        guard var state = Self.states[id] else { return }
        state.count -= 1
        if state.count <= 0 {
            state.window.acceptsMouseMovedEvents = state.previous
            Self.states.removeValue(forKey: id)
        } else {
            Self.states[id] = state
        }
    }
}

enum SwipeNavigationDirection: Equatable {
    case back
    case forward
}

/// Accumulates one trackpad scroll gesture and decides whether it was a
/// horizontal page-navigation swipe. Horizontal values follow scroll-content
/// direction: positive (content moves right) is back, negative is forward.
struct SwipeNavigationTracker {
    static let triggerDistance: CGFloat = 60
    static let horizontalDominance: CGFloat = 1.5

    private(set) var isTracking = false
    private(set) var totalX: CGFloat = 0
    private(set) var totalY: CGFloat = 0

    var isHorizontalSwipe: Bool {
        isTracking
            && abs(totalX) >= 12
            && abs(totalX) >= abs(totalY) * Self.horizontalDominance
    }

    mutating func begin() {
        isTracking = true
        totalX = 0
        totalY = 0
    }

    mutating func add(horizontal: CGFloat, vertical: CGFloat) {
        guard isTracking else { return }
        totalX += horizontal
        totalY += vertical
    }

    mutating func cancel() {
        isTracking = false
        totalX = 0
        totalY = 0
    }

    mutating func end() -> SwipeNavigationDirection? {
        defer { cancel() }
        guard isTracking,
              abs(totalX) >= Self.triggerDistance,
              abs(totalX) >= abs(totalY) * Self.horizontalDominance else { return nil }
        return totalX > 0 ? .back : .forward
    }
}

/// Watches trackpad scroll gestures in the window and reports horizontal
/// two-finger swipes for back/forward navigation.
struct SwipeNavigationMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onSwipe: @MainActor (SwipeNavigationDirection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(isEnabled: isEnabled, onSwipe: onSwipe) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipe = onSwipe
        if !isEnabled { context.coordinator.cancel() }
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// True when `point` (in `contentView` coordinates) lies over a visible
    /// NSScrollView whose document is wider than its viewport.
    static func containsOverflowingHorizontalScrollView(in contentView: NSView, at point: NSPoint) -> Bool {
        func containsHorizontalScroll(_ candidate: NSView) -> Bool {
            if let scrollView = candidate as? NSScrollView,
               !scrollView.isHiddenOrHasHiddenAncestor,
               let documentView = scrollView.documentView {
                let visibleFrame = scrollView.convert(scrollView.bounds, to: contentView)
                let viewportWidth = scrollView.contentView.bounds.width
                if visibleFrame.contains(point),
                   documentView.frame.width > viewportWidth + 0.5 {
                    return true
                }
            }
            return candidate.subviews.contains(where: containsHorizontalScroll)
        }
        return containsHorizontalScroll(contentView)
    }

    final class Coordinator: @unchecked Sendable {
        var isEnabled: Bool
        var onSwipe: @MainActor (SwipeNavigationDirection) -> Void
        private var tracker = SwipeNavigationTracker()
        private weak var view: MonitorView?
        private var monitor: Any?

        init(isEnabled: Bool, onSwipe: @escaping @MainActor (SwipeNavigationDirection) -> Void) {
            self.isEnabled = isEnabled
            self.onSwipe = onSwipe
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func cancel() {
            tracker.cancel()
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled, let view, let window = view.window, event.window === window else { return event }
            guard !SearchOverlayScrollGate.isActive else {
                tracker.cancel()
                return event
            }

            if event.type == .swipe {
                let horizontal = event.deltaX
                guard abs(horizontal) > abs(event.deltaY), horizontal != 0,
                      !isOverHorizontalScrollView(at: event) else { return event }
                onSwipe(horizontal < 0 ? .back : .forward)
                return nil
            }

            guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas else { return event }
            let phase = event.phase
            guard !phase.isEmpty else { return event }

            if phase.contains(.began) {
                // Horizontal trackpad scrolling over a pill strip belongs to
                // that scroll view. Ignore the gesture here and pass every
                // phase through so AppKit can run its momentum/inertia.
                if isOverHorizontalScrollView(at: event) {
                    tracker.cancel()
                } else {
                    tracker.begin()
                }
            }
            if phase.contains(.began) || phase.contains(.changed) {
                guard tracker.isTracking else { return event }
                tracker.add(horizontal: event.scrollingDeltaX, vertical: event.scrollingDeltaY)
                return event
            }
            if phase.contains(.cancelled) {
                tracker.cancel()
                return event
            }
            if phase.contains(.ended) {
                guard tracker.isTracking else { return event }
                tracker.add(horizontal: event.scrollingDeltaX, vertical: event.scrollingDeltaY)
                if let direction = tracker.end() {
                    onSwipe(direction)
                }
                // Always forward the gesture-end event: consuming it prevents
                // the scroll view under the pointer from starting inertia.
                return event
            }
            return event
        }

        /// True when the pointer is over a horizontally scrollable NSScrollView
        /// (such as a SwiftUI horizontal ScrollView) that has overflow.
        @MainActor
        private func isOverHorizontalScrollView(at event: NSEvent) -> Bool {
            guard let contentView = event.window?.contentView else { return false }
            let point = contentView.convert(event.locationInWindow, from: nil)
            return SwipeNavigationMonitor.containsOverflowingHorizontalScrollView(
                in: contentView,
                at: point
            )
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

enum ShortsSwipeAction: Equatable {
    case previous
    case next
}

/// Accumulates one vertical trackpad gesture for stepping through Shorts.
/// Values follow scroll-content direction: positive (content moves down) is
/// the previous Short, negative (content moves up) is the next Short.
struct VerticalSwipeTracker {
    static let triggerDistance: CGFloat = 50
    static let verticalDominance: CGFloat = 1.5

    private(set) var isTracking = false
    private(set) var totalX: CGFloat = 0
    private(set) var totalY: CGFloat = 0

    var isVerticalSwipe: Bool {
        isTracking
            && abs(totalY) >= 12
            && abs(totalY) >= abs(totalX) * Self.verticalDominance
    }

    mutating func begin() {
        isTracking = true
        totalX = 0
        totalY = 0
    }

    mutating func add(horizontal: CGFloat, vertical: CGFloat) {
        guard isTracking else { return }
        totalX += horizontal
        totalY += vertical
    }

    mutating func cancel() {
        isTracking = false
        totalX = 0
        totalY = 0
    }

    mutating func end() -> ShortsSwipeAction? {
        defer { cancel() }
        guard isTracking,
              abs(totalY) >= Self.triggerDistance,
              abs(totalY) >= abs(totalX) * Self.verticalDominance else { return nil }
        return totalY < 0 ? .next : .previous
    }
}

/// Watches trackpad scroll gestures over the Shorts card and reports vertical
/// swipes for navigating to the previous/next Short.
struct ShortsSwipeMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onSwipe: @MainActor (ShortsSwipeAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(isEnabled: isEnabled, onSwipe: onSwipe) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipe = onSwipe
        if !isEnabled { context.coordinator.cancel() }
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var isEnabled: Bool
        var onSwipe: @MainActor (ShortsSwipeAction) -> Void
        private var tracker = VerticalSwipeTracker()
        private weak var view: MonitorView?
        private var monitor: Any?

        init(isEnabled: Bool, onSwipe: @escaping @MainActor (ShortsSwipeAction) -> Void) {
            self.isEnabled = isEnabled
            self.onSwipe = onSwipe
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func cancel() {
            tracker.cancel()
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled, let view, let window = view.window,
                  event.window === window else { return event }
            guard !SearchOverlayScrollGate.isActive else {
                tracker.cancel()
                return event
            }
            guard event.hasPreciseScrollingDeltas else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(location) else { return event }

            let phase = event.phase
            guard !phase.isEmpty else { return event }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            // Horizontal gestures belong to back/forward navigation and the
            // surrounding scroll view; only consume gestures led by vertical.
            guard abs(dy) >= abs(dx) else { return event }

            if phase.contains(.began) {
                tracker.begin()
            }
            if phase.contains(.began) || phase.contains(.changed) {
                guard tracker.isTracking else { return event }
                tracker.add(horizontal: dx, vertical: dy)
                return nil
            }
            if phase.contains(.cancelled) {
                tracker.cancel()
                return nil
            }
            if phase.contains(.ended) {
                guard tracker.isTracking else { return event }
                tracker.add(horizontal: dx, vertical: dy)
                if let action = tracker.end() {
                    onSwipe(action)
                }
                return nil
            }
            return event
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Reports a middle mouse button (button 2) press inside the attached view.
/// The monitor view ignores hit testing so it never interferes with normal
/// clicks in the underlying SwiftUI controls.
struct MiddleClickMonitor: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.action = action
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var action: @MainActor () -> Void
        private weak var view: MonitorView?
        private var monitor: Any?

        init(action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let view, let window = view.window,
                  event.window === window,
                  event.buttonNumber == 2 else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(location) else { return event }
            action()
            return nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

extension View {
    /// Invokes `action` when the middle mouse button is clicked inside this view.
    func onMiddleClick(perform action: @escaping @MainActor () -> Void) -> some View {
        background(MiddleClickMonitor(action: action))
    }
}


/// Accumulates one vertical pull at the top of a scroll view and reports a
/// refresh on release. Positive values follow scroll-content direction
/// (pulling the content down beyond the top edge).
struct PullToRefreshTracker {
    static let triggerDistance: CGFloat = 64
    /// A discrete mouse-wheel notch has no pixel delta, so each notch counts
    /// as a small fixed pull toward the threshold.
    static let wheelStep: CGFloat = 16

    private(set) var isTracking = false
    private(set) var pullDistance: CGFloat = 0

    var progress: CGFloat {
        min(1, max(0, pullDistance / Self.triggerDistance))
    }

    var isTriggered: Bool {
        isTracking && pullDistance >= Self.triggerDistance
    }

    mutating func begin(atTop: Bool) {
        isTracking = atTop
        pullDistance = 0
    }

    mutating func add(vertical: CGFloat) {
        guard isTracking else { return }
        pullDistance = max(0, pullDistance + vertical)
    }

    mutating func cancel() {
        isTracking = false
        pullDistance = 0
    }

    /// Ends the pull and returns whether it crossed the refresh threshold.
    mutating func end() -> Bool {
        let triggered = isTriggered
        cancel()
        return triggered
    }
}

/// Watches scroll gestures over the mini player. Scrolling up (downward
/// deltas are negative) previews and then expands the video back to the watch
/// page. Progress follows the gesture continuously; release commits or
/// cancels using distance plus velocity.
struct MiniPlayerExpandScrollMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onBegin: @MainActor () -> Void
    let onUpdate: @MainActor (CGFloat, CGFloat) -> Void
    let onEnd: @MainActor (PlayerGestureRelease) -> Void
    let onCancel: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onBegin: onBegin,
            onUpdate: onUpdate,
            onEnd: onEnd,
            onCancel: onCancel
        )
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.update(
            isEnabled: isEnabled,
            onBegin: onBegin,
            onUpdate: onUpdate,
            onEnd: onEnd,
            onCancel: onCancel
        )
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    nonisolated static func isPointerInside(_ location: NSPoint, bounds: NSRect) -> Bool {
        bounds.contains(location)
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var isEnabled: Bool
        var onBegin: @MainActor () -> Void
        var onUpdate: @MainActor (CGFloat, CGFloat) -> Void
        var onEnd: @MainActor (PlayerGestureRelease) -> Void
        var onCancel: @MainActor () -> Void

        private var tracker = PlayerGestureTracker(
            fullTravel: 140,
            activationDistance: 4,
            commitThreshold: 0.45
        )
        private var rawDistance: CGFloat = 0
        private var didBeginTransition = false
        private var suppressMomentum = false
        private var wheelResetTask: Task<Void, Never>?
        private weak var view: MonitorView?
        private var monitor: Any?

        init(isEnabled: Bool,
             onBegin: @escaping @MainActor () -> Void,
             onUpdate: @escaping @MainActor (CGFloat, CGFloat) -> Void,
             onEnd: @escaping @MainActor (PlayerGestureRelease) -> Void,
             onCancel: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.onBegin = onBegin
            self.onUpdate = onUpdate
            self.onEnd = onEnd
            self.onCancel = onCancel
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            MainActor.assumeIsolated { cancelTracking(notify: true) }
        }

        @MainActor
        func update(isEnabled: Bool,
                    onBegin: @escaping @MainActor () -> Void,
                    onUpdate: @escaping @MainActor (CGFloat, CGFloat) -> Void,
                    onEnd: @escaping @MainActor (PlayerGestureRelease) -> Void,
                    onCancel: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.onBegin = onBegin
            self.onUpdate = onUpdate
            self.onEnd = onEnd
            self.onCancel = onCancel
            if !isEnabled {
                cancelTracking(notify: true)
            }
        }

        @MainActor
        private func cancelTracking(notify: Bool) {
            wheelResetTask?.cancel()
            wheelResetTask = nil
            let shouldNotify = didBeginTransition
            tracker.cancel()
            rawDistance = 0
            didBeginTransition = false
            if notify, shouldNotify {
                onCancel()
            }
        }

        @MainActor
        private func finishWheelGesture() {
            wheelResetTask = nil
            guard tracker.isTracking else { return }
            let shouldNotify = didBeginTransition
            let release = tracker.end(at: CACurrentMediaTime())
            rawDistance = 0
            didBeginTransition = false
            if shouldNotify {
                onEnd(release)
            }
        }

        @MainActor
        private func scheduleWheelReset() {
            wheelResetTask?.cancel()
            wheelResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.finishWheelGesture()
            }
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard !SearchOverlayScrollGate.isActive else {
                wheelResetTask?.cancel()
                wheelResetTask = nil
                let shouldNotify = didBeginTransition
                tracker.cancel()
                rawDistance = 0
                didBeginTransition = false
                suppressMomentum = false
                if shouldNotify { onCancel() }
                return event
            }
            if !event.momentumPhase.isEmpty {
                if suppressMomentum {
                    if event.momentumPhase.contains(.ended) {
                        suppressMomentum = false
                    }
                    return nil
                }
                return event
            }
            guard isEnabled, let view, let window = view.window, event.window === window else {
                return event
            }
            let inside = MiniPlayerExpandScrollMonitor.isPointerInside(
                view.convert(event.locationInWindow, from: nil),
                bounds: view.bounds
            )
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if event.hasPreciseScrollingDeltas {
                let phase = event.phase
                guard !phase.isEmpty else { return event }
                if phase.contains(.cancelled) {
                    cancelTracking(notify: true)
                    return event
                }
                if phase.contains(.began) {
                    suppressMomentum = false
                    wheelResetTask?.cancel()
                    wheelResetTask = nil
                    tracker.cancel()
                    rawDistance = 0
                    didBeginTransition = false
                    if inside {
                        tracker.begin(at: event.timestamp)
                    }
                    return event
                }
                guard tracker.isTracking else { return event }
                if phase.contains(.ended) {
                    if didBeginTransition {
                        let release = tracker.end(at: event.timestamp)
                        rawDistance = 0
                        didBeginTransition = false
                        onEnd(release)
                        return nil
                    }
                    tracker.cancel()
                    rawDistance = 0
                    return event
                }
                guard abs(dy) >= abs(dx) else {
                    let wasConsuming = didBeginTransition
                    cancelTracking(notify: true)
                    return wasConsuming ? nil : event
                }
                // Upward swipe: downward deltas are negative.
                if dy >= 0 {
                    if didBeginTransition {
                        cancelTracking(notify: true)
                        return nil
                    }
                    tracker.cancel()
                    rawDistance = 0
                    return event
                }
                rawDistance = max(0, rawDistance - dy)
                let active = tracker.update(rawDistance: rawDistance, at: event.timestamp)
                if active, !didBeginTransition {
                    didBeginTransition = true
                    onBegin()
                }
                if didBeginTransition {
                    onUpdate(tracker.progress, tracker.velocity)
                    suppressMomentum = true
                    return nil
                }
                return event
            }

            if !tracker.isTracking {
                guard inside, dy < 0, abs(dy) >= abs(dx) else { return event }
                tracker.begin(at: event.timestamp)
                rawDistance = 0
                didBeginTransition = false
            } else {
                guard dy < 0, abs(dy) >= abs(dx) else {
                    cancelTracking(notify: true)
                    return nil
                }
            }
            rawDistance += PullToRefreshTracker.wheelStep
            let active = tracker.update(rawDistance: rawDistance, at: event.timestamp)
            if active {
                if !didBeginTransition {
                    didBeginTransition = true
                    onBegin()
                }
                onUpdate(tracker.progress, tracker.velocity)
                suppressMomentum = true
            }
            scheduleWheelReset()
            return nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Watches vertical scroll gestures on the watch page. A gesture that begins
/// at the top and continues past it drives an interactive minimize of the
/// video into the mini player. Eligibility (inside + at top) is latched at
/// gesture start, and momentum never begins a new transition.
struct WatchMiniPlayerPullMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let isAtTop: Bool
    let topEntryTime: TimeInterval?
    let onBegin: @MainActor (Bool) -> Void
    let onUpdate: @MainActor (CGFloat, CGFloat) -> Void
    let onEnd: @MainActor (PlayerGestureRelease) -> Void
    let onCancel: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            isAtTop: isAtTop,
            topEntryTime: topEntryTime,
            onBegin: onBegin,
            onUpdate: onUpdate,
            onEnd: onEnd,
            onCancel: onCancel
        )
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.update(
            isEnabled: isEnabled,
            isAtTop: isAtTop,
            topEntryTime: topEntryTime,
            onBegin: onBegin,
            onUpdate: onUpdate,
            onEnd: onEnd,
            onCancel: onCancel
        )
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var isEnabled: Bool
        var isAtTop: Bool
        var topEntryTime: TimeInterval?
        var onBegin: @MainActor (Bool) -> Void
        var onUpdate: @MainActor (CGFloat, CGFloat) -> Void
        var onEnd: @MainActor (PlayerGestureRelease) -> Void
        var onCancel: @MainActor () -> Void

        private var tracker = PlayerGestureTracker(
            fullTravel: 160,
            activationDistance: 4,
            commitThreshold: 0.45
        )
        private var rawDistance: CGFloat = 0
        private var eligible = false
        private var didBeginTransition = false
        private var pullRequiresConfirmation = false
        private var wheelResetTask: Task<Void, Never>?
        private weak var view: MonitorView?
        private var monitor: Any?

        init(isEnabled: Bool,
             isAtTop: Bool,
             topEntryTime: TimeInterval?,
             onBegin: @escaping @MainActor (Bool) -> Void,
             onUpdate: @escaping @MainActor (CGFloat, CGFloat) -> Void,
             onEnd: @escaping @MainActor (PlayerGestureRelease) -> Void,
             onCancel: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.isAtTop = isAtTop
            self.topEntryTime = topEntryTime
            self.onBegin = onBegin
            self.onUpdate = onUpdate
            self.onEnd = onEnd
            self.onCancel = onCancel
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            MainActor.assumeIsolated { cancelTracking(notify: true) }
        }

        @MainActor
        func update(isEnabled: Bool,
                    isAtTop: Bool,
                    topEntryTime: TimeInterval?,
                    onBegin: @escaping @MainActor (Bool) -> Void,
                    onUpdate: @escaping @MainActor (CGFloat, CGFloat) -> Void,
                    onEnd: @escaping @MainActor (PlayerGestureRelease) -> Void,
                    onCancel: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.isAtTop = isAtTop
            self.topEntryTime = topEntryTime
            self.onBegin = onBegin
            self.onUpdate = onUpdate
            self.onEnd = onEnd
            self.onCancel = onCancel
            if !isEnabled {
                cancelTracking(notify: true)
            }
        }

        @MainActor
        private func cancelTracking(notify: Bool) {
            wheelResetTask?.cancel()
            wheelResetTask = nil
            let shouldNotify = didBeginTransition
            tracker.cancel()
            rawDistance = 0
            eligible = false
            didBeginTransition = false
            pullRequiresConfirmation = false
            if notify, shouldNotify {
                onCancel()
            }
        }

        @MainActor
        private func finishWheelGesture() {
            wheelResetTask = nil
            guard tracker.isTracking else { return }
            let shouldNotify = didBeginTransition
            let release = tracker.end(at: CACurrentMediaTime())
            rawDistance = 0
            eligible = false
            didBeginTransition = false
            pullRequiresConfirmation = false
            if shouldNotify {
                onEnd(release)
            }
        }

        @MainActor
        private func scheduleWheelReset() {
            wheelResetTask?.cancel()
            wheelResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.finishWheelGesture()
            }
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.momentumPhase.isEmpty else { return event }
            guard isEnabled, let view, let window = view.window, event.window === window else {
                return event
            }
            guard !SearchOverlayScrollGate.isActive else {
                cancelTracking(notify: true)
                return event
            }
            let inside = view.bounds.contains(view.convert(event.locationInWindow, from: nil))
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if event.hasPreciseScrollingDeltas {
                let phase = event.phase
                guard !phase.isEmpty else { return event }
                if phase.contains(.cancelled) {
                    cancelTracking(notify: true)
                    return event
                }
                if phase.contains(.began) {
                    wheelResetTask?.cancel()
                    wheelResetTask = nil
                    tracker.cancel()
                    rawDistance = 0
                    didBeginTransition = false
                    eligible = inside && isAtTop
                    pullRequiresConfirmation = false
                    if eligible {
                        pullRequiresConfirmation = WatchPullTriggerPolicy.requiresConfirmation(
                            topEntryTime: topEntryTime,
                            now: CACurrentMediaTime()
                        )
                        tracker.begin(at: event.timestamp)
                    }
                    return event
                }
                guard eligible, tracker.isTracking else { return event }
                if phase.contains(.ended) {
                    if didBeginTransition {
                        let release = tracker.end(at: event.timestamp)
                        rawDistance = 0
                        eligible = false
                        didBeginTransition = false
                        pullRequiresConfirmation = false
                        onEnd(release)
                    } else {
                        tracker.cancel()
                        rawDistance = 0
                        eligible = false
                        pullRequiresConfirmation = false
                    }
                    return event
                }
                guard abs(dy) >= abs(dx) else {
                    cancelTracking(notify: true)
                    return event
                }
                // If the gesture began at the top but the page scrolled away
                // first, wait until it is back at the top before pulling the
                // player out of the page.
                if !didBeginTransition, !isAtTop {
                    rawDistance = 0
                    return event
                }
                rawDistance = max(0, rawDistance + dy)
                let active = tracker.update(rawDistance: rawDistance, at: event.timestamp)
                if active, !didBeginTransition {
                    didBeginTransition = true
                    onBegin(pullRequiresConfirmation)
                }
                if didBeginTransition {
                    onUpdate(tracker.progress, tracker.velocity)
                }
                return event
            }

            if !tracker.isTracking {
                guard inside, isAtTop, dy > 0, abs(dy) >= abs(dx) else { return event }
                tracker.begin(at: event.timestamp)
                rawDistance = 0
                eligible = true
                didBeginTransition = false
                pullRequiresConfirmation = WatchPullTriggerPolicy.requiresConfirmation(
                    topEntryTime: topEntryTime,
                    now: CACurrentMediaTime()
                )
            } else {
                guard inside, dy > 0, abs(dy) >= abs(dx) else {
                    cancelTracking(notify: true)
                    return event
                }
            }
            rawDistance += PullToRefreshTracker.wheelStep
            let active = tracker.update(rawDistance: rawDistance, at: event.timestamp)
            if active {
                if !didBeginTransition {
                    didBeginTransition = true
                    onBegin(pullRequiresConfirmation)
                }
                onUpdate(tracker.progress, tracker.velocity)
            }
            scheduleWheelReset()
            return event
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Watches vertical scroll gestures over the Home feed while it is at the top
/// and turns an oversized upward scroll / pull into a refresh on release.
/// The monitor view ignores hit testing and leaves the scroll events intact so
/// the scroll view keeps its normal elastic bounce.
struct HomePullToRefreshMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let isAtTop: Bool
    let onPull: @MainActor (CGFloat) -> Void
    let onRefresh: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, isAtTop: isAtTop, onPull: onPull, onRefresh: onRefresh)
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.update(isEnabled: isEnabled, isAtTop: isAtTop, onPull: onPull, onRefresh: onRefresh)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        var isEnabled: Bool
        var isAtTop: Bool
        var onPull: @MainActor (CGFloat) -> Void
        var onRefresh: @MainActor () -> Void
        private var tracker = PullToRefreshTracker()
        private weak var view: MonitorView?
        private var monitor: Any?
        private var wheelResetTask: Task<Void, Never>?

        init(isEnabled: Bool, isAtTop: Bool,
             onPull: @escaping @MainActor (CGFloat) -> Void,
             onRefresh: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.isAtTop = isAtTop
            self.onPull = onPull
            self.onRefresh = onRefresh
        }

        func attach(to view: MonitorView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                let box = MainThreadEventBox(event: event)
                var consumed = false
                MainActor.assumeIsolated {
                    consumed = self.handle(box.event) == nil
                }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            wheelResetTask?.cancel()
            wheelResetTask = nil
        }

        @MainActor
        func update(isEnabled: Bool, isAtTop: Bool,
                    onPull: @escaping @MainActor (CGFloat) -> Void,
                    onRefresh: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.isAtTop = isAtTop
            self.onPull = onPull
            self.onRefresh = onRefresh
            if !isEnabled {
                wheelResetTask?.cancel()
                wheelResetTask = nil
                let wasPulling = tracker.isTracking || tracker.progress > 0
                tracker.cancel()
                // Called during a SwiftUI update; defer the state reset.
                if wasPulling {
                    Task { @MainActor [weak self] in self?.onPull(0) }
                }
            }
        }

        @MainActor
        private func cancelPull() {
            guard tracker.isTracking || tracker.progress > 0 else { return }
            tracker.cancel()
            onPull(0)
        }

        /// Discrete mouse wheels have no gesture-end event, so clear the
        /// pull indicator after a short pause following the last notch.
        @MainActor
        private func scheduleWheelReset() {
            wheelResetTask?.cancel()
            wheelResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                self?.wheelResetTask = nil
                self?.cancelPull()
            }
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled, let view, let window = view.window, event.window === window else { return event }
            guard !SearchOverlayScrollGate.isActive else {
                wheelResetTask?.cancel()
                wheelResetTask = nil
                cancelPull()
                return event
            }
            let location = view.convert(event.locationInWindow, from: nil)
            let inside = view.bounds.contains(location)
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if event.hasPreciseScrollingDeltas {
                let phase = event.phase
                guard !phase.isEmpty else { return event }
                if phase.contains(.cancelled) {
                    cancelPull()
                    return event
                }
                if phase.contains(.began) {
                    tracker.begin(atTop: inside && isAtTop)
                }
                guard tracker.isTracking else { return event }
                guard inside, isAtTop else {
                    cancelPull()
                    return event
                }
                if phase.contains(.ended) {
                    // Trackpad ended events normally carry a zero delta;
                    // finish the gesture and refresh if the pull held.
                    let shouldRefresh = tracker.end()
                    onPull(0)
                    if shouldRefresh { onRefresh() }
                    return event
                }
                guard abs(dy) >= abs(dx) else {
                    cancelPull()
                    return event
                }
                tracker.add(vertical: dy)
                onPull(tracker.progress)
                return event
            }

            // Discrete mouse-wheel scrolling: count each positive notch at
            // the top as a step of a pull gesture.
            guard inside, isAtTop, dy > 0, abs(dy) >= abs(dx) else {
                cancelPull()
                return event
            }
            if !tracker.isTracking { tracker.begin(atTop: true) }
            tracker.add(vertical: PullToRefreshTracker.wheelStep)
            if tracker.isTriggered {
                wheelResetTask?.cancel()
                wheelResetTask = nil
                tracker.cancel()
                onPull(0)
                onRefresh()
            } else {
                onPull(tracker.progress)
                scheduleWheelReset()
            }
            return event
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Box for NSEvents delivered synchronously on the main thread by an event
/// monitor, letting them cross into MainActor-isolated closures under Swift 6.
fileprivate struct MainThreadEventBox: @unchecked Sendable {
    let event: NSEvent
}
