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
            guard !view.isHiddenOrHasHiddenAncestor else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            guard view.visibleRect.contains(location) else { return event }

            let phase = event.phase
            guard !phase.isEmpty else { return event }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if phase.contains(.cancelled) {
                tracker.cancel()
                return abs(dy) >= abs(dx) ? nil : event
            }
            if phase.contains(.ended) {
                guard tracker.isTracking else { return event }
                if abs(dy) >= abs(dx) {
                    tracker.add(horizontal: dx, vertical: dy)
                }
                if let action = tracker.end() {
                    onSwipe(action)
                }
                return nil
            }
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
                  !view.isHiddenOrHasHiddenAncestor,
                  event.buttonNumber == 2 else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            // Use `bounds`: SwiftUI transforms/overlays can inflate visibleRect
            // to cover the whole tab strip, misrouting middle clicks to other
            // tabs or content behind the strip.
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

    /// Invokes `action` when the secondary mouse button is clicked inside this
    /// view, without triggering the left-click button action.
    func onRightClick(perform action: @escaping @MainActor () -> Void) -> some View {
        background(RightClickMonitor(action: action))
    }
}

/// Reports a right mouse button press inside the attached view. The monitor
/// view ignores hit testing so left clicks continue to reach the control.
struct RightClickMonitor: NSViewRepresentable {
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
            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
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
                  !view.isHiddenOrHasHiddenAncestor else { return event }
            let location = view.convert(event.locationInWindow, from: nil)
            // See MiddleClickMonitor: `bounds` avoids SwiftUI's inflated visibleRect.
            guard view.bounds.contains(location) else { return event }
            action()
            return nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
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
            MainActor.assumeIsolated { cancelTracking(notify: true, deferred: true) }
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
                cancelTracking(notify: true, deferred: true)
            }
        }

        @MainActor
        private func cancelTracking(notify: Bool, deferred: Bool = false) {
            wheelResetTask?.cancel()
            wheelResetTask = nil
            let shouldNotify = didBeginTransition
            tracker.cancel()
            rawDistance = 0
            didBeginTransition = false
            if notify, shouldNotify {
                if deferred {
                    let callback = onCancel
                    Task { @MainActor in callback() }
                } else {
                    onCancel()
                }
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
            guard isEnabled, let view, let window = view.window, event.window === window else {
                return event
            }
            if !event.momentumPhase.isEmpty {
                if suppressMomentum {
                    if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                        suppressMomentum = false
                    }
                    return nil
                }
                return event
            }
            guard !view.isHiddenOrHasHiddenAncestor else { return event }
            // Use `bounds`, not `visibleRect`: SwiftUI's `.scaleEffect` on the
            // mini player makes AppKit report a visibleRect inflated to the
            // whole stage, which would treat scrolls anywhere in the window as
            // inside the mini player.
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
            }
            scheduleWheelReset()
            return nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Tuning for the Watch page's pull-down-to-minimize gesture. A longer travel
/// and higher commit threshold make the page wait for a deliberate drag and
/// keep the surface's shrink animation slower during the gesture.
enum WatchMiniPlayerPullGesture {
    static let fullTravel: CGFloat = 240
    static let activationDistance: CGFloat = 6
    static let commitThreshold: CGFloat = 0.5
    static let projectionHorizon: TimeInterval = 0.12

    static func makeTracker() -> PlayerGestureTracker {
        PlayerGestureTracker(
            fullTravel: fullTravel,
            activationDistance: activationDistance,
            commitThreshold: commitThreshold,
            projectionHorizon: projectionHorizon
        )
    }
}

/// Tracks whether the current scroll gesture is still a deliberate pull past
/// the top of the Watch page. Once the page scrolls away from the top, the
/// same gesture must not turn into a minimize pull when it reverses back up;
/// a fresh gesture has to start at the top.
struct WatchMiniPlayerPullEligibility: Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case ignore
        case cancelTransition
        case accumulate
    }

    private(set) var isEligible = false

    mutating func begin(inside: Bool, atTop: Bool) {
        isEligible = inside && atTop
    }

    mutating func reset() {
        isEligible = false
    }

    mutating func decide(isAtTop: Bool, didBeginTransition: Bool) -> Decision {
        guard isEligible else { return .ignore }
        guard isAtTop else {
            isEligible = false
            return didBeginTransition ? .cancelTransition : .ignore
        }
        return .accumulate
    }
}

extension WatchMiniPlayerPullEligibility {
    /// True when the event hit-tests inside a nested scroll view (such as the
    /// Watch sidebar playlist panel) rather than the outer page scroll view.
    /// Those events belong to the inner list and must not drive the page's
    /// pull-to-minimize gesture.
    @MainActor
    static func containsNestedScrollView(startingAt view: NSView?) -> Bool {
        var scrollViewCount = 0
        var current = view
        while let candidate = current {
            if candidate is NSScrollView {
                scrollViewCount += 1
                if scrollViewCount > 1 { return true }
            }
            current = candidate.superview
        }
        return false
    }
}

/// Watches vertical scroll gestures on the watch page. A gesture that begins
/// at the top and continues past it drives an interactive minimize of the
/// video into the mini player. Eligibility (inside + at top) is latched at
/// gesture start, invalidated as soon as the page leaves the top, and momentum
/// never begins a new transition.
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

        private var tracker = WatchMiniPlayerPullGesture.makeTracker()
        private var rawDistance: CGFloat = 0
        private var eligibility = WatchMiniPlayerPullEligibility()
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
            if !isEnabled || !isAtTop {
                cancelTracking(notify: true, deferred: true)
            }
        }

        @MainActor
        private func cancelTracking(notify: Bool, deferred: Bool = false) {
            wheelResetTask?.cancel()
            wheelResetTask = nil
            let shouldNotify = didBeginTransition
            tracker.cancel()
            rawDistance = 0
            eligibility.reset()
            didBeginTransition = false
            pullRequiresConfirmation = false
            if notify, shouldNotify {
                if deferred {
                    let callback = onCancel
                    Task { @MainActor in callback() }
                } else {
                    onCancel()
                }
            }
        }

        @MainActor
        private func finishWheelGesture() {
            wheelResetTask = nil
            guard tracker.isTracking else { return }
            let shouldNotify = didBeginTransition
            let release = tracker.end(at: CACurrentMediaTime())
            rawDistance = 0
            eligibility.reset()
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
        private func isOverNestedScrollView(_ event: NSEvent, in window: NSWindow) -> Bool {
            guard let hitView = window.contentView?.hitTest(event.locationInWindow) else {
                return false
            }
            return WatchMiniPlayerPullEligibility.containsNestedScrollView(startingAt: hitView)
        }

        @MainActor
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.momentumPhase.isEmpty else { return event }
            guard isEnabled, let view, let window = view.window, event.window === window,
                  !view.isHiddenOrHasHiddenAncestor else {
                return event
            }
            guard !isOverNestedScrollView(event, in: window) else {
                cancelTracking(notify: true)
                return event
            }
            guard !SearchOverlayScrollGate.isActive else {
                cancelTracking(notify: true)
                return event
            }
            let inside = view.visibleRect.contains(view.convert(event.locationInWindow, from: nil))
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
                    eligibility.begin(inside: inside, atTop: isAtTop)
                    pullRequiresConfirmation = false
                    if eligibility.isEligible {
                        pullRequiresConfirmation = WatchPullTriggerPolicy.requiresConfirmation(
                            topEntryTime: topEntryTime,
                            now: CACurrentMediaTime()
                        )
                        tracker.begin(at: event.timestamp)
                    }
                    return event
                }
                guard eligibility.isEligible, tracker.isTracking else { return event }
                switch eligibility.decide(isAtTop: isAtTop, didBeginTransition: didBeginTransition) {
                case .ignore:
                    cancelTracking(notify: false)
                    return event
                case .cancelTransition:
                    rawDistance = 0
                    cancelTracking(notify: true)
                    return event
                case .accumulate:
                    break
                }
                if phase.contains(.ended) {
                    if didBeginTransition {
                        let release = tracker.end(at: event.timestamp)
                        rawDistance = 0
                        eligibility.reset()
                        didBeginTransition = false
                        pullRequiresConfirmation = false
                        onEnd(release)
                    } else {
                        tracker.cancel()
                        rawDistance = 0
                        eligibility.reset()
                        pullRequiresConfirmation = false
                    }
                    return event
                }
                guard abs(dy) >= abs(dx) else {
                    cancelTracking(notify: true)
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
                eligibility.begin(inside: true, atTop: true)
                didBeginTransition = false
                pullRequiresConfirmation = WatchPullTriggerPolicy.requiresConfirmation(
                    topEntryTime: topEntryTime,
                    now: CACurrentMediaTime()
                )
            } else {
                guard inside, isAtTop, dy > 0, abs(dy) >= abs(dx) else {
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
            guard isEnabled, let view, let window = view.window, event.window === window,
                  !view.isHiddenOrHasHiddenAncestor else { return event }
            guard !SearchOverlayScrollGate.isActive else {
                wheelResetTask?.cancel()
                wheelResetTask = nil
                cancelPull()
                return event
            }
            let location = view.convert(event.locationInWindow, from: nil)
            let inside = view.visibleRect.contains(location)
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

/// Drives Dynamic Theater Mode in windowed theater presentations: when the
/// pointer is outside the details/page area (including while hovering the
/// video), the window's bottom edge animates up to the video viewport bottom;
/// placing the pointer near that bottom boundary restores the original frame.
/// While settled shrunk with `isAspectRatioLockEnabled` on, the window frame
/// is constrained to the video viewport's aspect ratio (QuickTime-style
/// scaling) and user resizes fold their width into the remembered expanded
/// frame. Runs whether or not the app is focused so the window can still
/// collapse while unfocused; pauses only for attached sheets and full-screen
/// transitions.
struct DynamicTheaterWindowMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let videoFrame: CGRect
    let isAspectRatioLockEnabled: Bool
    let onPhaseChange: @MainActor (DynamicTheaterWindowPhase) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPhaseChange: onPhaseChange)
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        context.coordinator.update(
            isEnabled: isEnabled,
            videoFrame: videoFrame,
            isAspectRatioLockEnabled: isAspectRatioLockEnabled,
            onPhaseChange: onPhaseChange
        )
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class MonitorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator: @unchecked Sendable {
        private weak var view: MonitorView?
        private weak var trackedWindow: NSWindow?
        private var isEnabled = false
        private var videoFrame: CGRect = .zero
        private var onPhaseChange: @MainActor (DynamicTheaterWindowPhase) -> Void
        private var timer: Timer?
        private var isShrunk = false
        private var expandedFrame: CGRect?
        private var shrunkTargetFrame: CGRect?
        private var savedMinSize: NSSize?
        private var originalAutosaveName: String?
        private var lastObservedWindowFrame: CGRect?
        private var shrinkEligibleSince: CFTimeInterval?
        private var expandEligibleSince: CFTimeInterval?
        private var awaitingShrinkSettle = false
        private var awaitingExpandSettle = false
        private var expandFrameGeneration = 0
        private var pendingFullScreenRestoreFrame: CGRect?
        private var pendingFullScreenAutosaveName: String?
        private var frameSettleDeadline: CFTimeInterval = 0
        private var suppressUntil: CFTimeInterval = 0
        private var lastNotifiedPhase: DynamicTheaterWindowPhase = .expanded
        /// Synchronous mirror of the notified phase for the pure aspect-lock
        /// policy (notifyPhase dispatches its SwiftUI callback asynchronously).
        private var phase: DynamicTheaterWindowPhase = .expanded
        private var isTerminating = false
        private var windowObservers: [NSObjectProtocol] = []
        private var isAspectRatioLockEnabled = false
        /// Window constraints saved while shrunk. SwiftUI's
        /// `.windowResizability(.contentMinSize)` can land the content minimum
        /// on either `minSize` or `contentMinSize`, so both are saved/lowered.
        private var savedContentMinSize: NSSize?
        private var loweredTargetHeight: CGFloat?
        private var loweredTargetWidth: CGFloat?
        /// Active window aspect ratio while the QuickTime-style resize lock is
        /// engaged (nil when unlocked); applied only while settled shrunk.
        private var lockedAspectRatio: CGFloat?
        private var aspectConstraintApplied = false
        /// Last measured video viewport in screen coordinates; the ratio
        /// fallback when the lock engages between measurements.
        private var lastVideoScreenRect: CGRect?
        /// Suppresses the video-visibility restore guard for a short grace
        /// window after a user live resize ends while SwiftUI's measured video
        /// rect catches up with the new window geometry.
        private var liveResizeGraceDeadline: CFTimeInterval = 0

        init(onPhaseChange: @escaping @MainActor (DynamicTheaterWindowPhase) -> Void) {
            self.onPhaseChange = onPhaseChange
        }

        deinit {
            timer?.invalidate()
            for observer in windowObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        @MainActor
        func attach(to view: MonitorView) {
            self.view = view
            if let window = view.window { trackedWindow = window }
            let center = NotificationCenter.default
            let windowNames: [Notification.Name] = [
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.willCloseNotification,
                NSWindow.willMiniaturizeNotification
            ]
            for name in windowNames {
                windowObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let box = MainThreadNotificationBox(note: note)
                    MainActor.assumeIsolated {
                        guard let self, let window = self.targetWindow,
                              (box.note.object as? NSWindow) === window else { return }
                        if name == NSWindow.willEnterFullScreenNotification {
                            self.capturePreFullScreenFrameIfNeeded(window: window)
                            self.suppressUntil = CACurrentMediaTime() + 1.5
                            self.restoreIfNeeded(animated: false)
                        } else if name == NSWindow.didExitFullScreenNotification {
                            self.restorePreFullScreenFrameIfNeeded(window: window)
                        } else {
                            self.pendingFullScreenRestoreFrame = nil
                            self.pendingFullScreenAutosaveName = nil
                            if name == NSWindow.willCloseNotification {
                                self.restoreBeforeWindowClose()
                            } else {
                                self.restoreIfNeeded(animated: false)
                            }
                        }
                    }
                })
            }
            windowObservers.append(center.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.prepareForTermination()
                }
            })
            windowObservers.append(center.addObserver(
                forName: NSWindow.didEndLiveResizeNotification, object: nil, queue: .main
            ) { [weak self] note in
                let box = MainThreadNotificationBox(note: note)
                MainActor.assumeIsolated {
                    guard let self, let window = self.targetWindow,
                          (box.note.object as? NSWindow) === window else { return }
                    self.liveResizeGraceDeadline = CACurrentMediaTime()
                        + DynamicTheaterTiming.liveResizeGracePeriod
                }
            })
            windowObservers.append(center.addObserver(
                forName: Notification.Name.restoreDynamicTheaterWindow, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restoreIfNeeded(animated: false)
                }
            })
        }

        @MainActor
        func detach() {
            stopTimer()
            for observer in windowObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            windowObservers.removeAll()
            pendingFullScreenRestoreFrame = nil
            pendingFullScreenAutosaveName = nil
            restoreIfNeeded(animated: false)
        }

        @MainActor
        func update(isEnabled: Bool, videoFrame: CGRect, isAspectRatioLockEnabled: Bool,
                    onPhaseChange: @escaping @MainActor (DynamicTheaterWindowPhase) -> Void) {
            let wasEnabled = self.isEnabled
            self.isEnabled = isEnabled
            self.videoFrame = videoFrame
            self.isAspectRatioLockEnabled = isAspectRatioLockEnabled
            self.onPhaseChange = onPhaseChange
            if let window = view?.window ?? trackedWindow { trackedWindow = window }
            if !isEnabled {
                stopTimer()
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                restoreIfNeeded(animated: false)
            } else if !wasEnabled {
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                startTimerIfNeeded()
            }
        }

        @MainActor
        private var targetWindow: NSWindow? {
            view?.window ?? trackedWindow
        }

        @MainActor
        private func startTimerIfNeeded() {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        @MainActor
        private func stopTimer() {
            timer?.invalidate()
            timer = nil
        }

        @MainActor
        private func tick() {
            guard isEnabled else { restoreIfNeeded(animated: false); return }
            guard let window = targetWindow else { return }
            // Keep the AppKit aspect/size constraints in step with the lock
            // state on every exit path; the restore paths disarm the lock.
            defer { maintainAspectLock(window: window) }
            trackedWindow = window
            reapplyLoweredMinSizeIfNeeded(window: window)
            let now = CACurrentMediaTime()
            guard window.attachedSheet == nil,
                  now >= suppressUntil,
                  window.isVisible,
                  !window.isMiniaturized,
                  !window.styleMask.contains(.fullScreen) else {
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                restoreIfNeeded(animated: false)
                return
            }
            guard let view else { return }
            guard let videoScreenRect = videoScreenRect(from: view, window: window) else {
                restoreIfNeeded(animated: false)
                return
            }
            lastVideoScreenRect = videoScreenRect

            if awaitingShrinkSettle {
                let target = shrunkTargetFrame
                let settled = target.map { isFrame(window.frame, near: $0) } ?? true
                if settled {
                    awaitingShrinkSettle = false
                    lastObservedWindowFrame = window.frame
                    WindowContentViewContainer.fitIfNeeded(on: window)
                    notifyPhase(.shrunk)
                } else if now >= frameSettleDeadline {
                    // An interrupted animation must never leave the window at
                    // an intermediate height; snap to the settled target while
                    // preserving any user move made during the animation.
                    if let target {
                        window.setFrame(snapFrame(target, preservingTopOf: window.frame), display: true, animate: false)
                    }
                    awaitingShrinkSettle = false
                    lastObservedWindowFrame = window.frame
                    WindowContentViewContainer.fitIfNeeded(on: window)
                    notifyPhase(.shrunk)
                } else {
                    lastObservedWindowFrame = window.frame
                    return
                }
            }
            if awaitingExpandSettle {
                let target = expandedFrame
                let settled = target.map { isFrame(window.frame, near: $0) } ?? true
                if settled {
                    awaitingExpandSettle = false
                    restoreAutosaveNameIfNeeded(window: window, save: true)
                    expandedFrame = window.frame
                    WindowContentViewContainer.fitIfNeeded(on: window)
                    clearRecoveryMarkerIfAllowed()
                    notifyPhase(.expanded)
                } else if now >= frameSettleDeadline {
                    // If AppKit's expand animation was interrupted, re-assert
                    // the saved size instead of accepting a half-expanded
                    // window as the new expanded state.
                    if let target {
                        window.setFrame(snapFrame(target, preservingTopOf: window.frame), display: true, animate: false)
                    }
                    awaitingExpandSettle = false
                    restoreAutosaveNameIfNeeded(window: window, save: true)
                    expandedFrame = window.frame
                    WindowContentViewContainer.fitIfNeeded(on: window)
                    clearRecoveryMarkerIfAllowed()
                    notifyPhase(.expanded)
                } else {
                    return
                }
            }

            if !isShrunk, !awaitingShrinkSettle, !awaitingExpandSettle {
                // Keep the pre-shrunken frame fresh while expanded so moving
                // the window updates both page hit-testing and any later
                // restore, and so a steady expanded cache never triggers a
                // frame write during restore.
                expandedFrame = window.frame
            }
            if isShrunk {
                trackWindowChange(window: window)
            }

            // While the user is live-resizing the shrunk window, SwiftUI's
            // measured video rect can lag the new window frame for a frame or
            // two; defer the visibility restore guard and the pointer gates
            // until the resize settles so a QuickTime-style aspect-locked
            // drag never trips a spurious expand.
            if isShrunk, window.inLiveResize || now < liveResizeGraceDeadline {
                return
            }

            let expanded = expandedFrame ?? window.frame
            let fullyVisible = DynamicTheaterGeometry.isVideoFullyVisible(
                videoScreenRect: videoScreenRect,
                in: window.frame
            )
            guard fullyVisible else {
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                if isShrunk {
                    expand(window: window, animated: true)
                } else {
                    expandedFrame = window.frame
                }
                return
            }

            let pointer = NSEvent.mouseLocation
            let geometryOverPage = DynamicTheaterGeometry.isPointerOverPage(
                pointer,
                expandedWindowFrame: expanded,
                videoScreenRect: videoScreenRect
            )
            let geometryNearBottomBoundary = DynamicTheaterGeometry.isPointerNearBottomBoundary(
                pointer,
                expandedWindowFrame: expanded,
                videoScreenRect: videoScreenRect
            )
            let pointerCovered = (geometryOverPage || geometryNearBottomBoundary)
                && isPointerCoveredByForeignWindow(pointer, mainWindow: window)
            let overPage = geometryOverPage && !pointerCovered
            let nearBottomBoundary = geometryNearBottomBoundary && !pointerCovered

            if isShrunk {
                guard nearBottomBoundary else {
                    expandEligibleSince = nil
                    return
                }
                let isFocused = NSApp.isActive && window.isKeyWindow
                let requiredDelay = DynamicTheaterTiming.expandDelay(isFocused: isFocused)
                if requiredDelay > 0 {
                    if expandEligibleSince == nil { expandEligibleSince = now }
                    guard let started = expandEligibleSince,
                          now - started >= requiredDelay else { return }
                }
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                expand(window: window, animated: true)
            } else if overPage || nearBottomBoundary {
                shrinkEligibleSince = nil
                expandEligibleSince = nil
                expandedFrame = window.frame
            } else {
                expandEligibleSince = nil
                if shrinkEligibleSince == nil { shrinkEligibleSince = now }
                guard let started = shrinkEligibleSince,
                      now - started >= DynamicTheaterTiming.shrinkDelay else { return }
                let target = DynamicTheaterGeometry.shrunkWindowFrame(
                    from: window.frame,
                    videoScreenRect: videoScreenRect,
                    // The aspect lock shrinks to the video's exact aspect
                    // ratio; the unlocked mode keeps the 1 pt bottom crop.
                    bottomCrop: isAspectRatioLockEnabled ? 0 : DynamicTheaterGeometry.bottomPixelCrop
                )
                guard target.height >= DynamicTheaterTiming.minimumShrinkHeight,
                      target.height < window.frame.height - 1 else { return }
                shrink(window: window, to: target, animated: true)
            }
        }

        private var lastForeignWindowCheck: (pointer: CGPoint, mainWindowNumber: Int, timestamp: TimeInterval, covered: Bool)?

        @MainActor
        private func isPointerCoveredByForeignWindow(_ pointer: CGPoint,
                                                     mainWindow: NSWindow) -> Bool {
            let now = CACurrentMediaTime()
            if let cached = lastForeignWindowCheck,
               cached.mainWindowNumber == mainWindow.windowNumber,
               abs(cached.pointer.x - pointer.x) < 1,
               abs(cached.pointer.y - pointer.y) < 1,
               now - cached.timestamp < 0.25 {
                return cached.covered
            }
            let topWindowNumber = NSWindow.windowNumber(
                at: pointer,
                belowWindowWithWindowNumber: 0
            )
            let ownedWindowNumbers = Set(NSApp.windows.map(\.windowNumber))
            guard topWindowNumber > 0,
                  topWindowNumber != mainWindow.windowNumber,
                  !ownedWindowNumbers.contains(topWindowNumber) else {
                lastForeignWindowCheck = (pointer, mainWindow.windowNumber, now, false)
                return false
            }
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] ?? []
            let onScreenWindows: [DynamicTheaterGeometry.OnScreenWindow] = list.compactMap { info in
                guard let number = info[kCGWindowNumber as String] as? Int,
                      let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
                return DynamicTheaterGeometry.OnScreenWindow(
                    windowNumber: number,
                    ownerPID: Int32(pid)
                )
            }
            let covered = DynamicTheaterGeometry.isPointerCoveredByForeignWindow(
                topWindowNumber: topWindowNumber,
                mainWindowNumber: mainWindow.windowNumber,
                ownedWindowNumbers: ownedWindowNumbers,
                ownPID: ProcessInfo.processInfo.processIdentifier,
                onScreenWindows: onScreenWindows
            )
            lastForeignWindowCheck = (pointer, mainWindow.windowNumber, now, covered)
            return covered
        }

        @MainActor
        private func isFrame(_ frame: CGRect, near target: CGRect, tolerance: CGFloat = 1.5) -> Bool {
            abs(frame.minX - target.minX) <= tolerance
                && abs(frame.minY - target.minY) <= tolerance
                && abs(frame.width - target.width) <= tolerance
                && abs(frame.height - target.height) <= tolerance
        }

        private func snapFrame(_ target: CGRect, preservingTopOf current: CGRect) -> CGRect {
            CGRect(
                x: current.minX,
                y: current.maxY - target.height,
                width: target.width,
                height: target.height
            )
        }

        @MainActor
        private func videoScreenRect(from view: MonitorView, window: NSWindow) -> CGRect? {
            guard videoFrame.width > 1, videoFrame.height > 1 else { return nil }
            let rectInWindow = view.convert(videoFrame, to: nil)
            let rectInScreen = window.convertToScreen(rectInWindow)
            guard rectInScreen.width > 1, rectInScreen.height > 1 else { return nil }
            return rectInScreen
        }

        /// Tracks user moves and resizes of the window while settled shrunk,
        /// folding them into the remembered expanded frame via
        /// `DynamicTheaterAspectLock.fold`: moves offset both axes, resizes
        /// fold the new width (preserving the fixed or centered horizontal
        /// edge) while keeping the expanded page height, and height-only
        /// changes from aspect-locked edge drags never alter it.
        @MainActor
        private func trackWindowChange(window: NSWindow) {
            let current = window.frame
            defer { lastObservedWindowFrame = current }
            guard let last = lastObservedWindowFrame,
                  let expanded = expandedFrame,
                  shrunkTargetFrame != nil else { return }
            switch DynamicTheaterAspectLock.fold(expanded: expanded, last: last, current: current) {
            case .noChange:
                return
            case .targetOnly:
                shrunkTargetFrame = current
            case .foldedExpanded(let updated):
                expandedFrame = updated
                shrunkTargetFrame = current
                if updated != expanded {
                    DynamicTheaterWindowRecovery.rememberExpandedFrame(updated)
                }
            }
        }

        @MainActor
        private func shrink(window: NSWindow, to target: CGRect, animated: Bool) {
            expandedFrame = window.frame
            if let expandedFrame {
                DynamicTheaterWindowRecovery.rememberExpandedFrame(expandedFrame)
            }
            if originalAutosaveName == nil {
                let name = window.frameAutosaveName
                if !name.isEmpty {
                    originalAutosaveName = name
                    window.setFrameAutosaveName("")
                }
            }
            lowerMinSizeIfNeeded(window: window, targetHeight: target.height)
            isShrunk = true
            shrunkTargetFrame = target
            lastObservedWindowFrame = window.frame
            shrinkEligibleSince = nil
            expandEligibleSince = nil
            awaitingShrinkSettle = animated
            awaitingExpandSettle = false
            expandFrameGeneration += 1
            frameSettleDeadline = CACurrentMediaTime() + 1.0
            window.setFrame(target, display: true, animate: animated)
            WindowContentViewContainer.fitIfNeeded(on: window)
            notifyPhase(animated ? .shrinking : .shrunk)
        }

        @MainActor
        private func expand(window: NSWindow, animated: Bool) {
            guard let expanded = expandedFrame else {
                isShrunk = false
                awaitingShrinkSettle = false
                awaitingExpandSettle = false
                shrunkTargetFrame = nil
                shrinkEligibleSince = nil
                restoreWindowConstraints(window: window)
                restoreAutosaveNameIfNeeded(window: window, save: true)
                clearRecoveryMarkerIfAllowed()
                notifyPhase(.expanded)
                return
            }
            isShrunk = false
            shrunkTargetFrame = nil
            lastObservedWindowFrame = nil
            shrinkEligibleSince = nil
            expandEligibleSince = nil
            awaitingShrinkSettle = false
            restoreWindowConstraints(window: window)
            if animated {
                awaitingExpandSettle = true
                expandFrameGeneration += 1
                let generation = expandFrameGeneration
                frameSettleDeadline = CACurrentMediaTime() + 1.0
                // Let SwiftUI apply the expanding phase (which removes the
                // collapsed corner backing and restores rounded corners)
                // before the window frame starts animating.
                notifyPhase(.expanding)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self,
                              self.awaitingExpandSettle,
                              self.expandFrameGeneration == generation else { return }
                        self.targetWindow?.setFrame(expanded, display: true, animate: true)
                        WindowContentViewContainer.fitIfNeeded(on: self.targetWindow)
                    }
                }
            } else {
                awaitingExpandSettle = false
                expandFrameGeneration += 1
                window.setFrame(expanded, display: true, animate: false)
                WindowContentViewContainer.fitIfNeeded(on: window)
                restoreAutosaveNameIfNeeded(window: window, save: true)
                expandedFrame = window.frame
                clearRecoveryMarkerIfAllowed()
                notifyPhase(.expanded)
            }
        }

        /// Drops the QuickTime-style aspect lock and restores the saved window
        /// size constraints before any expanded-frame write, so AppKit cannot
        /// clamp the restore to the video's aspect ratio.
        @MainActor
        private func restoreWindowConstraints(window: NSWindow) {
            clearAspectLock(on: window)
            loweredTargetHeight = nil
            loweredTargetWidth = nil
            if let contentMin = savedContentMinSize {
                window.contentMinSize = contentMin
                savedContentMinSize = nil
            }
            if let savedMinSize {
                window.minSize = savedMinSize
                self.savedMinSize = nil
            }
        }

        @MainActor
        private func restoreAutosaveNameIfNeeded(window: NSWindow, save: Bool) {
            guard let name = originalAutosaveName, !name.isEmpty else { return }
            if save {
                // Persist the current, possibly recently moved frame BEFORE
                // reattaching the autosave name. AppKit immediately restores
                // the stored frame inside setFrameAutosaveName(_:); without
                // this ordering the window snaps back to its pre-move origin.
                window.saveFrame(usingName: name)
            }
            window.setFrameAutosaveName(name)
            if save { window.saveFrame(usingName: name) }
            WindowContentViewContainer.fitIfNeeded(on: window)
            originalAutosaveName = nil
        }

        @MainActor
        private func capturePreFullScreenFrameIfNeeded(window: NSWindow) {
            guard isShrunk || awaitingShrinkSettle || awaitingExpandSettle
                || originalAutosaveName != nil else { return }
            if isShrunk, !awaitingShrinkSettle {
                trackWindowChange(window: window)
            }
            guard let expanded = expandedFrame else { return }
            pendingFullScreenRestoreFrame = expanded
            let name = originalAutosaveName ?? window.frameAutosaveName
            pendingFullScreenAutosaveName = name.isEmpty ? nil : name
        }

        @MainActor
        private func restorePreFullScreenFrameIfNeeded(window: NSWindow) {
            guard let frame = pendingFullScreenRestoreFrame else { return }
            let name = pendingFullScreenAutosaveName
            pendingFullScreenRestoreFrame = nil
            pendingFullScreenAutosaveName = nil
            // AppKit can restore the frame captured at full-screen entry,
            // which may be the Dynamic Theater collapsed viewport height.
            // Re-apply the pre-shrunken frame captured before the transition.
            window.setFrame(frame, display: true, animate: false)
            WindowContentViewContainer.fitIfNeeded(on: window)
            if let name, !name.isEmpty {
                window.saveFrame(usingName: name)
            }
            expandedFrame = window.frame
            lastObservedWindowFrame = nil
            clearRecoveryMarkerIfAllowed()
        }

        @MainActor
        private func prepareForTermination() {
            isTerminating = true
            restoreWithRecoveryMarker(animated: false)
        }

        @MainActor
        private func restoreBeforeWindowClose() {
            restoreWithRecoveryMarker(animated: false)
        }

        /// Restores the pre-shrink frame while leaving the recovery marker in
        /// place so the next window launch can repair the saved frame if AppKit
        /// persisted the collapsed height or an animation finished late.
        @MainActor
        private func restoreWithRecoveryMarker(animated: Bool) {
            guard let window = targetWindow else {
                restoreIfNeeded(animated: animated)
                return
            }
            if isShrunk, !awaitingShrinkSettle {
                trackWindowChange(window: window)
            }
            let hadSuspendedState = isShrunk || awaitingShrinkSettle || awaitingExpandSettle
                || originalAutosaveName != nil
            let pendingFrame = hadSuspendedState ? expandedFrame : nil
            restoreIfNeeded(animated: animated)
            if let pendingFrame {
                DynamicTheaterWindowRecovery.rememberExpandedFrame(pendingFrame)
            }
        }

        @MainActor
        private func clearRecoveryMarkerIfAllowed() {
            guard !isTerminating else { return }
            DynamicTheaterWindowRecovery.clearPendingExpandedFrame()
        }

        @MainActor
        private func restoreIfNeeded(animated: Bool) {
            shrinkEligibleSince = nil
            expandEligibleSince = nil
            expandFrameGeneration += 1
            guard let window = targetWindow else {
                // A dead window cannot keep any state; clear without touching it.
                isShrunk = false
                expandedFrame = nil
                shrunkTargetFrame = nil
                savedMinSize = nil
                savedContentMinSize = nil
                loweredTargetHeight = nil
                loweredTargetWidth = nil
                lockedAspectRatio = nil
                aspectConstraintApplied = false
                originalAutosaveName = nil
                awaitingShrinkSettle = false
                awaitingExpandSettle = false
                notifyPhase(.expanded)
                return
            }
            trackedWindow = window
            // Only track settled collapsed frames here. Mid-shrink frame
            // deltas are animation progress, not user movement, and must not
            // be folded into expandedFrame during a quit/full-screen restore.
            if isShrunk, !awaitingShrinkSettle {
                trackWindowChange(window: window)
            }
            let hadSuspendedState = isShrunk || awaitingShrinkSettle || awaitingExpandSettle
                || originalAutosaveName != nil
            if hadSuspendedState, let expanded = expandedFrame {
                isShrunk = false
                shrunkTargetFrame = nil
                lastObservedWindowFrame = nil
                awaitingShrinkSettle = false
                awaitingExpandSettle = false
                restoreWindowConstraints(window: window)
                window.setFrame(expanded, display: true, animate: false)
                WindowContentViewContainer.fitIfNeeded(on: window)
                restoreAutosaveNameIfNeeded(window: window, save: true)
                expandedFrame = nil
                clearRecoveryMarkerIfAllowed()
            } else if hadSuspendedState {
                isShrunk = false
                shrunkTargetFrame = nil
                lastObservedWindowFrame = nil
                awaitingShrinkSettle = false
                awaitingExpandSettle = false
                restoreWindowConstraints(window: window)
                restoreAutosaveNameIfNeeded(window: window, save: true)
                expandedFrame = nil
                clearRecoveryMarkerIfAllowed()
            }
            notifyPhase(.expanded)
        }

        // MARK: - QuickTime-style aspect-ratio lock

        /// Keeps the AppKit window aspect constraint in sync with the current
        /// shrink phase and the aspect-lock toggle. Active only while settled
        /// shrunk with Dynamic Theater armed; cleared before every expanded
        /// frame write so AppKit cannot clamp the restore to the video's ratio.
        @MainActor
        private func maintainAspectLock(window: NSWindow) {
            let active = DynamicTheaterAspectLock.isActive(
                phase: phase, gateArmed: isEnabled, lockEnabled: isAspectRatioLockEnabled
            )
            if active {
                let ratio = lockedAspectRatio ?? currentVideoAspect()
                guard let ratio else { return }
                if lockedAspectRatio == nil {
                    lockedAspectRatio = ratio
                    applyAspectConstraint(ratio, to: window)
                    normalizeFrameIfNeeded(ratio, on: window)
                } else {
                    reassertAspectConstraint(ratio, on: window)
                }
            } else if lockedAspectRatio != nil {
                clearAspectLock(on: window)
                // Drop the ratio-aware height floor immediately instead of
                // waiting for the next tick; the lowered constraints (if any)
                // still apply while shrunk.
                reapplyLoweredMinSizeIfNeeded(window: window)
            }
        }

        @MainActor
        private func currentVideoAspect() -> CGFloat? {
            guard let last = lastVideoScreenRect else { return nil }
            return DynamicTheaterAspectLock.aspectRatio(videoScreenRect: last)
        }

        @MainActor
        private func applyAspectConstraint(_ ratio: CGFloat, to window: NSWindow) {
            window.contentAspectRatio = .zero
            window.aspectRatio = NSSize(width: ratio, height: 1)
            aspectConstraintApplied = true
        }

        @MainActor
        private func reassertAspectConstraint(_ ratio: CGFloat, on window: NSWindow) {
            let desired = NSSize(width: ratio, height: 1)
            let current = window.aspectRatio
            // SwiftUI can reassert its own resizability after a layout pass;
            // reinstall the ratio if it was cleared or changed externally.
            if !aspectConstraintApplied
                || abs(current.width - desired.width) > 0.001
                || abs(current.height - desired.height) > 0.001 {
                applyAspectConstraint(ratio, to: window)
            }
        }

        @MainActor
        private func normalizeFrameIfNeeded(_ ratio: CGFloat, on window: NSWindow) {
            let current = window.frame
            guard current.width > 1, current.height > 1 else { return }
            let normalized = DynamicTheaterAspectLock.normalizedFrame(
                current,
                aspectRatio: ratio,
                minimumHeight: DynamicTheaterTiming.minimumShrinkHeight
            )
            guard abs(normalized.width - current.width) > 0.5
                    || abs(normalized.height - current.height) > 0.5
                    || abs(normalized.minY - current.minY) > 0.5 else { return }
            reapplyLoweredMinSizeIfNeeded(window: window)
            window.setFrame(normalized, display: true)
            lastObservedWindowFrame = window.frame
            WindowContentViewContainer.fitIfNeeded(on: window)
        }

        @MainActor
        private func clearAspectLock(on window: NSWindow?) {
            lockedAspectRatio = nil
            guard aspectConstraintApplied else { return }
            aspectConstraintApplied = false
            if let window {
                window.aspectRatio = .zero
                window.resizeIncrements = NSSize(width: 1, height: 1)
            }
        }

        /// Lowest width allowed while shrunk: matches the app's root window
        /// minimum width so QuickTime-style scaling cannot collapse the window
        /// below the app's normal minimum width.
        private static var minimumShrunkWindowWidth: CGFloat { AppWindowMetrics.minWidth }

        /// Lowers whichever size constraints would clamp the shrunk window:
        /// `minSize` and/or `contentMinSize` (SwiftUI's
        /// `.windowResizability(.contentMinSize)` can set either), saving the
        /// originals for `restoreWindowConstraints`. The width floor stays at
        /// the app's minimum width; the height floor opens to the Dynamic
        /// Theater minimum so the shrunk window can be scaled down while
        /// aspect-locked.
        @MainActor
        private func lowerMinSizeIfNeeded(window: NSWindow, targetHeight: CGFloat) {
            let targetMinHeight = min(max(1, targetHeight), DynamicTheaterTiming.minimumShrinkHeight)
            let targetMinWidth = max(
                window.minSize.width,
                window.contentMinSize.width,
                Self.minimumShrunkWindowWidth
            )
            if targetMinHeight < window.minSize.height || window.minSize.width < targetMinWidth {
                if savedMinSize == nil { savedMinSize = window.minSize }
                window.minSize = NSSize(width: max(window.minSize.width, targetMinWidth),
                                        height: targetMinHeight)
            }
            if targetMinHeight < window.contentMinSize.height
                || window.contentMinSize.width < targetMinWidth {
                if savedContentMinSize == nil { savedContentMinSize = window.contentMinSize }
                window.contentMinSize = NSSize(width: max(window.contentMinSize.width, targetMinWidth),
                                               height: targetMinHeight)
            }
            if savedMinSize != nil || savedContentMinSize != nil {
                loweredTargetHeight = targetMinHeight
                loweredTargetWidth = targetMinWidth
            }
        }

        /// SwiftUI can reassert its `.frame(minWidth:minHeight:)` content
        /// minimum on a root-view layout pass triggered by the shrink itself;
        /// while the window is meant to stay collapsed, lower the constraint
        /// again before each frame write / tick so AppKit cannot clamp the
        /// target.
        @MainActor
        private func reapplyLoweredMinSizeIfNeeded(window: NSWindow) {
            guard let targetHeight = loweredTargetHeight else { return }
            let targetWidth = loweredTargetWidth ?? Self.minimumShrunkWindowWidth
            // AppKit's aspect-ratio live resize enforces the minimum height
            // and derives width from the ratio, so keep the height floor at
            // least the height corresponding to the minimum width while
            // locked.
            let ratioMinHeight = lockedAspectRatio.map { targetWidth / $0 } ?? 0
            let effectiveHeight = max(targetHeight, ratioMinHeight)
            if abs(window.minSize.height - effectiveHeight) > 0.5
                || window.minSize.width < targetWidth {
                window.minSize = NSSize(width: max(window.minSize.width, targetWidth),
                                        height: effectiveHeight)
            }
            if abs(window.contentMinSize.height - effectiveHeight) > 0.5
                || window.contentMinSize.width < targetWidth {
                window.contentMinSize = NSSize(width: max(window.contentMinSize.width, targetWidth),
                                               height: effectiveHeight)
            }
        }

        private func notifyPhase(_ phase: DynamicTheaterWindowPhase) {
            guard lastNotifiedPhase != phase else { return }
            lastNotifiedPhase = phase
            self.phase = phase
            let callback = onPhaseChange
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    callback(phase)
                }
            }
        }
    }
}

/// Sendable box for Notifications delivered on the main queue.
fileprivate struct MainThreadNotificationBox: @unchecked Sendable {
    let note: Notification
}

/// Box for NSEvents delivered synchronously on the main thread by an event
/// monitor, letting them cross into MainActor-isolated closures under Swift 6.
fileprivate struct MainThreadEventBox: @unchecked Sendable {
    let event: NSEvent
}
