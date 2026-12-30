import Foundation
import Observation
import SwiftUI

enum ThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark, light, system

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// In-app identity: SwifTube's own branding, or a YouTube look-alike.
enum BrandingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case swiftube, youtube

    var id: String { rawValue }
}

/// Dock icon choice. The YouTube option is drawn programmatically at runtime;
/// the bundle icon itself always stays SwifTube's.
enum AppIconChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case swiftube, youtube

    var id: String { rawValue }
}

/// Where a tab opened by a middle mouse click lands: focused immediately or
/// inserted unfocused in the background.
enum MiddleClickTabOpening: String, Codable, CaseIterable, Identifiable, Sendable {
    case focused
    case background

    var id: String { rawValue }

    var label: String {
        switch self {
        case .focused: return "Focused"
        case .background: return "Unfocused in background"
        }
    }

    /// A background middle-click must always take focus when there is no
    /// existing tab to keep active.
    func selectsNewTab(hasExistingTabs: Bool) -> Bool {
        !hasExistingTabs || self == .focused
    }
}

/// When playback should float into a Picture in Picture window on its own.
enum AutoPiPMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case spaceSwitch
    case focusLoss
    case both

    var id: String { rawValue }

    /// Triggers when the window is left behind on another desktop Space.
    var handlesSpaceSwitch: Bool { self == .spaceSwitch || self == .both }
    /// Triggers when the app loses focus while staying on the current Space.
    var handlesFocusLoss: Bool { self == .focusLoss || self == .both }
    var isEnabled: Bool { self != .off }
}

struct AppSettingsData: Codable, Equatable, Sendable {
    // Appearance
    var themeMode: ThemeMode = .dark
    var accentHex: UInt32 = 0x3B82F6
    var brandingMode: BrandingMode = .swiftube
    var appIcon: AppIconChoice = .swiftube
    var startPage: String = "home"
    var region: String = "US"
    var language: String = "en"

    /// How middle-clicked videos open their new tab.
    var middleClickTabOpening: MiddleClickTabOpening = .focused

    // Sidebar
    var sidebarIconsOnly: Bool = true

    // Playback
    var defaultQualityHeight: Int = 0
    /// Prefer HDR10/HLG variants in Auto mode when the current display is
    /// HDR-capable. Explicit HDR quality picks remain available either way.
    var preferHDR: Bool = true
    var autoplayNext: Bool = true
    var resumePlayback: Bool = true
    var autoPiP: AutoPiPMode = .both
    var defaultSpeed: Double = 1.0
    var volume: Double = 0.8
    /// Whether theater-mode page dimming is enabled (the eye toggle on Watch).
    var theaterDimmingEnabled: Bool = false
    /// Shrinks windowed theater down to the video viewport while the pointer
    /// is outside the details/page area. The shrunk window stays collapsed
    /// until Dynamic Theater is disabled or a restore path fires; pointer
    /// position does not expand it.
    var dynamicTheaterModeEnabled: Bool = false
    /// QuickTime-style aspect-ratio lock for the Dynamic Theater shrunk
    /// window: while shrunk, resizing constrains the window frame to the
    /// video viewport's aspect ratio instead of cropping or free-resizing.
    /// Defaults to on; only takes effect while Dynamic Theater is shrunk.
    var dynamicTheaterAspectRatioLockEnabled: Bool = true
    /// How dark the non-video page fades in windowed theater, from 0 to 1.
    var theaterFadeDarknessWindowed: Double = 0.0
    /// How dark the non-video page fades in full-screen theater, from 0 to 1.
    var theaterFadeDarknessFullScreen: Double = 0.0

    func theaterFadeDarkness(isWindowFullScreen: Bool) -> Double {
        let value = isWindowFullScreen ? theaterFadeDarknessFullScreen : theaterFadeDarknessWindowed
        return min(max(value, 0), 1)
    }

    mutating func setTheaterFadeDarkness(_ value: Double, isWindowFullScreen: Bool) {
        let clamped = min(max(value, 0), 1)
        if isWindowFullScreen {
            theaterFadeDarknessFullScreen = clamped
        } else {
            theaterFadeDarknessWindowed = clamped
        }
    }

    /// Effective dimming opacity for the current window mode, respecting the
    /// master theater-dimming toggle.
    func effectiveTheaterFadeDarkness(isWindowFullScreen: Bool) -> Double {
        guard theaterDimmingEnabled else { return 0 }
        return theaterFadeDarkness(isWindowFullScreen: isWindowFullScreen)
    }

    /// Master eye-button toggle: enables/disables Dynamic Theater Mode together
    /// with theater dimming. Enabling never overrides a 0% darkness preset;
    /// dimming is only switched on when the active mode's preset is nonzero.
    mutating func toggleTheaterMode(isWindowFullScreen: Bool) {
        let enabling = !(dynamicTheaterModeEnabled || theaterDimmingEnabled)
        dynamicTheaterModeEnabled = enabling
        if enabling {
            if theaterFadeDarkness(isWindowFullScreen: isWindowFullScreen) > 0.001 {
                theaterDimmingEnabled = true
            }
        } else {
            theaterDimmingEnabled = false
        }
    }
    var captionsEnabled: Bool = false
    var captionLanguage: String = "en"
    var showHeatmap: Bool = true

    // SponsorBlock, DeArrow, Return YouTube Dislike
    var sponsorBlockEnabled: Bool = true
    var sponsorBlockServer: String = "https://sponsor.ajay.app"
    var sponsorBlockNotify: Bool = true
    var sponsorBlockMinDuration: Double = 0
    var sponsorBlockActions: [String: String] = SponsorCategory.defaultActions
    var dearrowTitles: Bool = true
    var dearrowThumbnails: Bool = true
    var dearrowShowOriginalTitle: Bool = true
    var rydEnabled: Bool = true

    // Content filters
    var hideShorts: Bool = false
    var hideLive: Bool = false
    var hideUpcoming: Bool = false
    var hideMembersOnly: Bool = false
    var hideWatched: Bool = false
    var hideViewCounts: Bool = false
    var hideComments: Bool = false
    var blockedKeywords: [String] = []

    // Privacy
    var historyEnabled: Bool = true
    var searchHistoryEnabled: Bool = true

    // Updates
    /// Mirrors Sparkle's automatic update-check preference; defaults to on.
    var autoCheckForUpdates: Bool = true

    // Downloads
    var downloadDirectory: String = AppSettingsData.defaultDownloadDirectory
    /// Security-scoped bookmark for a user-selected download folder outside
    /// `~/Downloads`. Nil for the default folder (covered by the Downloads
    /// entitlement) or legacy settings saved before bookmarks were stored.
    var downloadDirectoryBookmark: Data? = nil
    var downloadQuality: String = DownloadQuality.best.rawValue
    var ytDlpPath: String = ""

    static var downloadsDirectoryURL: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        return downloads.standardizedFileURL
    }

    static var defaultDownloadDirectory: String {
        downloadsDirectoryURL.appendingPathComponent("SwifTube", isDirectory: true).path
    }

    static func downloadDirectoryURL(forPath path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard !expanded.isEmpty else {
            return downloadsDirectoryURL.appendingPathComponent("SwifTube", isDirectory: true)
        }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    /// Whether `url` is inside the user's Downloads directory, which the
    /// Downloads entitlement already covers without a security-scoped bookmark.
    static func isInsideDownloadsDirectory(_ url: URL) -> Bool {
        let root = downloadsDirectoryURL.path
        let target = url.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return target == root || target.hasPrefix(prefix)
    }
}

/// A resolved download folder plus the bookmark (when one is required) used
/// to create scoped accesses for file operations.
struct ResolvedDownloadFolder {
    let url: URL
    let bookmarkData: Data?

    var requiresSecurityScope: Bool { bookmarkData != nil }

    func beginAccess() -> DownloadFolderAccess {
        DownloadFolderAccess(url: url, securityScoped: requiresSecurityScope)
    }
}

/// Keeps security-scoped access alive for the duration of a file or download
/// operation. Closing the access in `deinit` balances `startAccessing...`.
final class DownloadFolderAccess {
    private let url: URL
    private let didStartAccessing: Bool

    init(url: URL, securityScoped: Bool) {
        self.url = url
        if securityScoped {
            didStartAccessing = url.startAccessingSecurityScopedResource()
        } else {
            didStartAccessing = false
        }
    }

    deinit {
        if didStartAccessing {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

@MainActor
@Observable
final class AppSettings {
    static let storageKey = "swiftube.settings.v1"

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let encoder = JSONEncoder()

    var data: AppSettingsData {
        didSet {
            guard data != oldValue else { return }
            persist()
        }
    }

    init(store: UserDefaults = .standard) {
        self.store = store
        if let raw = store.data(forKey: Self.storageKey),
           let decoded = try? Self.decode(raw) {
            var loaded = decoded
            // Make sure newly added SponsorBlock categories have a default action.
            for (category, action) in SponsorCategory.defaultActions where loaded.sponsorBlockActions[category] == nil {
                loaded.sponsorBlockActions[category] = action
            }
            data = loaded
        } else {
            data = AppSettingsData()
        }
    }

    /// Tolerant decoder: keys missing from an older save fall back to the
    /// current defaults instead of discarding every stored preference.
    private static func decode(_ raw: Data) throws -> AppSettingsData {
        guard var object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            return try JSONDecoder().decode(AppSettingsData.self, from: raw)
        }
        let defaults = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettingsData()))) as? [String: Any] ?? [:]
        let hadWindowedDarkness = object["theaterFadeDarknessWindowed"] != nil
            && !(object["theaterFadeDarknessWindowed"] is NSNull)
        let hadFullScreenDarkness = object["theaterFadeDarknessFullScreen"] != nil
            && !(object["theaterFadeDarknessFullScreen"] is NSNull)
        let hadDimmingEnabled = object["theaterDimmingEnabled"] != nil
            && !(object["theaterDimmingEnabled"] is NSNull)
        let legacyDarkness = (object["theaterFadeDarkness"] as? NSNumber)?.doubleValue
        for (key, value) in defaults where object[key] == nil || object[key] is NSNull {
            object[key] = value
        }
        if let legacyDarkness {
            if !hadWindowedDarkness {
                object["theaterFadeDarknessWindowed"] = legacyDarkness
            }
            if !hadFullScreenDarkness {
                object["theaterFadeDarknessFullScreen"] = legacyDarkness
            }
            if !hadDimmingEnabled, legacyDarkness > 0.0001 {
                object["theaterDimmingEnabled"] = true
            }
        }
        let merged = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(AppSettingsData.self, from: merged)
    }

    private func persist() {
        if let encoded = try? encoder.encode(data) {
            store.set(encoded, forKey: Self.storageKey)
        }
    }

    func reset() {
        data = AppSettingsData()
    }

    /// Saves a folder chosen in `NSOpenPanel`. Custom folders outside
    /// `~/Downloads` are persisted as a security-scoped bookmark so the
    /// sandbox can reach them again after relaunching.
    func setDownloadDirectory(_ url: URL) throws {
        let target = url.standardizedFileURL
        let bookmark: Data?
        if AppSettingsData.isInsideDownloadsDirectory(target) {
            bookmark = nil
        } else {
            bookmark = try target.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        var updated = data
        updated.downloadDirectory = target.path
        updated.downloadDirectoryBookmark = bookmark
        data = updated
    }

    /// Resolves the configured download folder, refreshing a stale
    /// security-scoped bookmark when possible. Callers must keep the returned
    /// access token alive while touching files in the folder.
    func resolvedDownloadFolder() -> ResolvedDownloadFolder {
        if let bookmark = data.downloadDirectoryBookmark {
            do {
                var isStale = false
                let url = try URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if isStale {
                    let access = DownloadFolderAccess(url: url, securityScoped: true)
                    var refreshed: Data?
                    withExtendedLifetime(access) {
                        refreshed = try? url.bookmarkData(
                            options: [.withSecurityScope],
                            includingResourceValuesForKeys: nil,
                            relativeTo: nil
                        )
                    }
                    if let refreshed {
                        var updated = data
                        updated.downloadDirectory = url.path
                        updated.downloadDirectoryBookmark = refreshed
                        data = updated
                        return ResolvedDownloadFolder(url: url, bookmarkData: refreshed)
                    }
                }
                return ResolvedDownloadFolder(url: url, bookmarkData: bookmark)
            } catch {
                // Corrupt or unavailable bookmark: fall back to the recorded
                // path so legacy/non-sandboxed setups still work.
            }
        }
        return ResolvedDownloadFolder(
            url: AppSettingsData.downloadDirectoryURL(forPath: data.downloadDirectory),
            bookmarkData: nil
        )
    }

    var resolvedColorScheme: ColorScheme? {
        switch data.themeMode {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}
