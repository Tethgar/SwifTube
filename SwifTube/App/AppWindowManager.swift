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
    static var shouldEnforce: Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment.keys.contains(where: { $0.hasPrefix("XCTest") }) { return false }
        if environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return false }
        if NSClassFromString("XCTestCase") != nil { return false }
        return true
    }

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
        let deadline = Date().addingTimeInterval(2.0)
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
