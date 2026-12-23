import AppKit
import SwiftUI

/// Creates and owns secondary SwifTube windows. The primary window belongs to
/// SwiftUI's single `Window` scene; links opened by the Safari extension are
/// hosted here so they never replace what is already showing in the current
/// window.
@MainActor
final class AppWindowManager: NSObject, NSWindowDelegate {
    static let shared = AppWindowManager()

    private final class Session {
        let window: NSWindow
        let state: AppState

        init(window: NSWindow, state: AppState) {
            self.window = window
            self.state = state
        }
    }

    private var sessions: [ObjectIdentifier: Session] = [:]

    private override init() {
        super.init()
    }

    func openWindow(for route: Route) {
        let state = AppState(initialRoute: route, isPrimaryWindow: false)

        let root = RootView()
            .environment(state)
            .frame(minWidth: AppWindowMetrics.minWidth, minHeight: AppWindowMetrics.minHeight)
        let hostingView = NSHostingView(rootView: root)

        let frame = initialFrame()
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = Branding.displayName(for: state.settings.data)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: AppWindowMetrics.minWidth, height: AppWindowMetrics.minHeight)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.setFrame(frame, display: false)
        window.delegate = self

        sessions[ObjectIdentifier(window)] = Session(window: window, state: state)
        state.attachWindow(window)
        window.makeKeyAndOrderFront(nil)
        state.player.activate()
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let session = sessions.removeValue(forKey: ObjectIdentifier(window)) else { return }
        window.delegate = nil
        session.state.windowWillClose()
    }

    /// Place a new window beside the current SwifTube window with a small
    /// cascade offset, keeping it fully on the same screen's visible area.
    private func initialFrame() -> NSRect {
        let source = NSApp.keyWindow.flatMap { $0 is NSPanel ? nil : $0 }
            ?? NSApp.windows.first {
                !($0 is NSPanel) && $0.isVisible && $0.styleMask.contains(.titled)
            }
        let screen = source?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        if let source, !source.styleMask.contains(.fullScreen),
           source.frame.width > 0, source.frame.height > 0 {
            let width = min(max(source.frame.width, AppWindowMetrics.minWidth), visible.width)
            let height = min(max(source.frame.height, AppWindowMetrics.minHeight), visible.height)
            var x = source.frame.minX + 24
            var y = source.frame.minY - 24
            if x + width > visible.maxX { x = visible.maxX - width }
            if x < visible.minX { x = visible.minX }
            y = max(visible.minY, min(y, visible.maxY - height))
            return NSRect(x: x, y: y, width: width, height: height)
        }

        let width = min(1440, visible.width)
        let height = min(900, visible.height)
        return NSRect(
            x: visible.midX - width / 2,
            y: visible.midY - height / 2,
            width: width,
            height: height
        )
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
            guard let onWindowChange else { return }
            let window = window
            MainActor.assumeIsolated {
                onWindowChange(window)
            }
        }
    }
}
