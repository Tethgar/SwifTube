import AppKit
import SwiftUI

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

    final class Coordinator {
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
                return MainActor.assumeIsolated { self.handle(event) }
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

            if event.type == .swipe {
                let horizontal = event.deltaX
                guard abs(horizontal) > abs(event.deltaY), horizontal != 0 else { return event }
                onSwipe(horizontal < 0 ? .back : .forward)
                return nil
            }

            guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas else { return event }
            let phase = event.phase
            guard !phase.isEmpty else { return event }

            if phase.contains(.began) {
                tracker.begin()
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
                    return nil
                }
                return event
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

    final class Coordinator {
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
                return MainActor.assumeIsolated { self.handle(event) }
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
