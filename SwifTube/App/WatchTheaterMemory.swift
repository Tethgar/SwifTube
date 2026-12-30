import Foundation

/// Remembers the user's theater-mode choice across launches. A Watch page
/// created while no mini-player restore state is pending seeds its theater
/// toggle from this memory, so reopening the app keeps the mode the user
/// last chose instead of always starting collapsed.
enum WatchTheaterMemory {
    static let rememberedEnabledKey = "swiftube.watchTheater.rememberedEnabled"

    static func remember(_ enabled: Bool, store: UserDefaults = .standard) {
        store.set(enabled, forKey: rememberedEnabledKey)
    }

    /// The last remembered theater choice; false when nothing was stored
    /// or the stored value is not a boolean.
    static func rememberedEnabled(store: UserDefaults = .standard) -> Bool {
        store.object(forKey: rememberedEnabledKey) as? Bool ?? false
    }
}