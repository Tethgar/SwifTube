import Foundation
import Observation
import Sparkle

/// Owns Sparkle's standard updater for the lifetime of the app. Sparkle handles
/// scheduled checks, EdDSA verification, download, installation and relaunch;
/// this wrapper exposes observable state for Settings and the app menu.
@MainActor
@Observable
final class AppUpdater: NSObject {
    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var hasStarted = false

    /// Whether Sparkle can accept a manual check right now (no update session in progress).
    private(set) var canCheckForUpdates = false

    override init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        super.init()
        canCheckForUpdates = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = value
            }
        }
    }

    /// Starts Sparkle's schedule once at launch. Repeated calls are ignored.
    func start(automaticallyChecks: Bool) {
        guard !hasStarted else { return }
        hasStarted = true
        controller.updater.automaticallyChecksForUpdates = automaticallyChecks
        controller.startUpdater()
    }

    /// Applies the Settings toggle to Sparkle's persisted preference.
    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard hasStarted, controller.updater.automaticallyChecksForUpdates != enabled else { return }
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func checkForUpdates() {
        guard hasStarted else { return }
        controller.checkForUpdates(nil)
    }
}
