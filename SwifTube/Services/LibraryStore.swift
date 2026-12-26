import Foundation
import Observation
import OSLog
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private let libraryLogger = Logger(subsystem: "com.swiftube.app", category: "LibraryStore")

/// Per-video observable progress state so updating playback progress every 10 s
/// invalidates only cards showing that video instead of every mounted card.
@MainActor
@Observable
final class HistoryProgressBox {
    var progress: Double
    var duration: Double

    init(progress: Double = 0, duration: Double = 0) {
        self.progress = progress
        self.duration = duration
    }
}

/// Minimal SQLite wrapper. SwifTube keeps the same kind of local tables as the
/// original app, stored at ~/Library/Application Support/SwifTube/swiftube.sqlite3.
final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private var inTransaction = false
    private var transactionFailed = false
    let isMemoryFallback: Bool
    let openError: String?

    init(path: String) {
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            libraryLogger.error("Failed to open SQLite database at \(path, privacy: .private): \(message, privacy: .public)")
            sqlite3_close(handle)
            handle = nil
            isMemoryFallback = true
            openError = message
            _ = sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        } else {
            isMemoryFallback = false
            openError = nil
        }
        if let handle {
            sqlite3_busy_timeout(handle, 3_000)
        }
        if !execute("PRAGMA journal_mode=WAL") {
            libraryLogger.error("Failed to enable WAL mode for SQLite database")
        }
        _ = execute("PRAGMA synchronous=NORMAL")
    }

    deinit {
        sqlite3_close(handle)
    }

    @discardableResult
    func transaction(_ body: () -> Void) -> Bool {
        if inTransaction {
            body()
            return !transactionFailed
        }
        inTransaction = true
        transactionFailed = false
        defer {
            inTransaction = false
            transactionFailed = false
        }
        guard execute("BEGIN IMMEDIATE") else { return false }
        body()
        if transactionFailed {
            _ = execute("ROLLBACK")
            return false
        }
        if !execute("COMMIT") {
            _ = execute("ROLLBACK")
            return false
        }
        return true
    }

    @discardableResult
    func execute(_ sql: String, _ binds: [Any?] = []) -> Bool {
        guard let handle else {
            if inTransaction { transactionFailed = true }
            return false
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            if inTransaction { transactionFailed = true }
            return false
        }
        defer { sqlite3_finalize(statement) }
        bindValues(binds, to: statement)
        let step = sqlite3_step(statement)
        let succeeded = step == SQLITE_DONE || step == SQLITE_ROW
        if !succeeded, inTransaction { transactionFailed = true }
        return succeeded
    }

    func rows(_ sql: String, _ binds: [Any?] = []) -> [[String: Any]] {
        guard let handle else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        bindValues(binds, to: statement)
        var out: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, column)
                case SQLITE_TEXT:
                    if let cString = sqlite3_column_text(statement, column) {
                        row[name] = String(cString: cString)
                    } else {
                        row[name] = nil
                    }
                default: row[name] = nil
                }
            }
            out.append(row)
        }
        return out
    }

    var lastInsertRowID: Int64 {
        guard let handle else { return 0 }
        return sqlite3_last_insert_rowid(handle)
    }

    private func bindValues(_ values: [Any?], to statement: OpaquePointer) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let string as String: sqlite3_bind_text(statement, index, string, -1, sqliteTransient)
            case let int as Int: sqlite3_bind_int64(statement, index, Int64(int))
            case let int as Int64: sqlite3_bind_int64(statement, index, int)
            case let double as Double: sqlite3_bind_double(statement, index, double)
            default: sqlite3_bind_null(statement, index)
            }
        }
    }
}

enum SubscriptionNotificationLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case personalized
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .personalized: return "Personalized"
        case .none: return "None"
        }
    }

    var buttonSymbol: String {
        self == .none ? "bell.slash" : "bell"
    }
}

struct Subscription: Codable, Hashable, Identifiable, Sendable {
    var channelID: String
    var name: String
    var avatar: String?
    var addedAt: Int
    var notificationLevel: SubscriptionNotificationLevel = .all

    var id: String { channelID }
}

/// Local-first library: subscriptions, history, playlists, search history and
/// download records. Everything is write-through to SQLite and observable by SwiftUI.
@MainActor
@Observable
final class LibraryStore {
    var subscriptions: [Subscription] = []
    var history: [HistoryEntry] = []
    var seenShortIDs: Set<String> = []
    var playlists: [LocalPlaylist] = []
    var searchHistory: [String] = []
    var downloads: [DownloadRecord] = []

    private(set) var historyRevision = 0
    private(set) var watchedRevision = 0
    private(set) var subscriptionsRevision = 0
    private(set) var playlistsRevision = 0
    private(set) var persistenceError: String?

    @ObservationIgnored private let db: SQLiteDatabase
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private let decoder = JSONDecoder()
    @ObservationIgnored private let maxHistoryEntries: Int
    @ObservationIgnored private var historyIndex: [String: Int] = [:]
    @ObservationIgnored private var watchedIDs: Set<String> = []
    @ObservationIgnored private var progressBoxes: [String: HistoryProgressBox] = [:]

    static let defaultMaxHistoryEntries = 5000
    static let maxSeenShorts = 5000
    private static let historyTimelineClusterKey = "history_timeline_cluster_v1"
    private static let historyLocalReferenceKey = "history_local_reference_v1"

    init(path: String? = nil, maxHistoryEntries: Int = LibraryStore.defaultMaxHistoryEntries) {
        let resolvedPath: String
        var directoryError: String?
        if let path {
            resolvedPath = path
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let directory = support.appendingPathComponent("SwifTube", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            } catch {
                directoryError = error.localizedDescription
                libraryLogger.error("Failed to create library directory: \(error.localizedDescription, privacy: .public)")
            }
            resolvedPath = directory.appendingPathComponent("swiftube.sqlite3").path
        }
        self.maxHistoryEntries = max(1, maxHistoryEntries)
        db = SQLiteDatabase(path: resolvedPath)
        if path == nil, !db.isMemoryFallback {
            for suffix in ["", "-wal", "-shm"] {
                let filePath = resolvedPath + suffix
                if FileManager.default.fileExists(atPath: filePath) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: filePath)
                }
            }
        }
        if let error = directoryError ?? db.openError {
            persistenceError = error
        }
        migrate()
        seedSystemPlaylists()
        reloadAll()
        normalizeImportedHistoryTimelineIfNeeded()
        backfillLocalWatchTimestampsIfNeeded()
    }

    private func migrate() {
        db.execute("""
            CREATE TABLE IF NOT EXISTS subscriptions (
                channel_id TEXT PRIMARY KEY, name TEXT NOT NULL, avatar TEXT, added_at INTEGER NOT NULL,
                notification_level TEXT NOT NULL DEFAULT 'all'
            )
            """)
        let subscriptionColumns = Set(db.rows("PRAGMA table_info(subscriptions)").compactMap { $0["name"] as? String })
        if !subscriptionColumns.contains("notification_level") {
            db.execute("ALTER TABLE subscriptions ADD COLUMN notification_level TEXT NOT NULL DEFAULT 'all'")
        }
        db.execute("""
            CREATE TABLE IF NOT EXISTS history (
                video_id TEXT PRIMARY KEY, json TEXT NOT NULL, watched_at INTEGER NOT NULL,
                progress REAL NOT NULL DEFAULT 0, duration REAL NOT NULL DEFAULT 0,
                is_imported INTEGER NOT NULL DEFAULT 0, local_watched_at INTEGER,
                imported_precision TEXT, imported_date_label TEXT
            )
            """)
        let historyColumns = Set(db.rows("PRAGMA table_info(history)").compactMap { $0["name"] as? String })
        if !historyColumns.contains("is_imported") {
            db.execute("ALTER TABLE history ADD COLUMN is_imported INTEGER NOT NULL DEFAULT 0")
        }
        if !historyColumns.contains("local_watched_at") {
            db.execute("ALTER TABLE history ADD COLUMN local_watched_at INTEGER")
        }
        if !historyColumns.contains("imported_precision") {
            db.execute("ALTER TABLE history ADD COLUMN imported_precision TEXT")
        }
        if !historyColumns.contains("imported_date_label") {
            db.execute("ALTER TABLE history ADD COLUMN imported_date_label TEXT")
        }
        db.execute("CREATE INDEX IF NOT EXISTS idx_history_watched_at ON history(watched_at DESC)")
        db.execute("""
            CREATE TABLE IF NOT EXISTS playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, created_at INTEGER NOT NULL, system_key TEXT UNIQUE
            )
            """)
        db.execute("""
            CREATE TABLE IF NOT EXISTS playlist_items (
                playlist_id INTEGER NOT NULL, video_id TEXT NOT NULL, json TEXT NOT NULL,
                added_at INTEGER NOT NULL, position INTEGER NOT NULL, PRIMARY KEY(playlist_id, video_id)
            )
            """)
        db.execute("CREATE TABLE IF NOT EXISTS search_history (query TEXT PRIMARY KEY, at INTEGER NOT NULL)")
        db.execute("CREATE TABLE IF NOT EXISTS downloads (id TEXT PRIMARY KEY, json TEXT NOT NULL, created_at INTEGER NOT NULL)")
        db.execute("CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        db.execute("CREATE TABLE IF NOT EXISTS seen_shorts (video_id TEXT PRIMARY KEY, seen_at INTEGER NOT NULL)")
        db.execute("CREATE INDEX IF NOT EXISTS idx_seen_shorts_seen_at ON seen_shorts(seen_at DESC)")
    }

    private func seedSystemPlaylists() {
        let now = Self.now()
        if db.rows("SELECT id FROM playlists WHERE system_key = 'favorites'").isEmpty {
            db.execute("INSERT OR IGNORE INTO playlists(name, created_at, system_key) VALUES(?, ?, 'favorites')", ["Favorites", now])
        }
        if db.rows("SELECT id FROM playlists WHERE system_key = 'watch_later'").isEmpty {
            db.execute("INSERT OR IGNORE INTO playlists(name, created_at, system_key) VALUES(?, ?, 'watch_later')", ["Watch Later", now])
        }
    }

    static func now() -> Int { Int(Date().timeIntervalSince1970) }

    func reloadAll() {
        reloadSubscriptions()
        reloadHistory()
        reloadSeenShorts()
        reloadPlaylists()
        reloadSearchHistory()
        reloadDownloads()
        subscriptionsRevision &+= 1
        historyRevision &+= 1
        watchedRevision &+= 1
        playlistsRevision &+= 1
    }

    private func reloadSeenShorts() {
        seenShortIDs = Set(db.rows("SELECT video_id FROM seen_shorts").compactMap { $0["video_id"] as? String })
    }

    private func reloadSubscriptions() {
        subscriptions = db.rows("SELECT channel_id, name, avatar, added_at, notification_level FROM subscriptions ORDER BY name COLLATE NOCASE")
            .compactMap { row in
                guard let id = row["channel_id"] as? String, let name = row["name"] as? String else { return nil }
                let level = SubscriptionNotificationLevel(rawValue: row["notification_level"] as? String ?? "") ?? .all
                return Subscription(channelID: id, name: name, avatar: row["avatar"] as? String,
                                    addedAt: row["added_at"] as? Int ?? 0, notificationLevel: level)
            }
    }

    private func reloadHistory() {
        history = db.rows("""
            SELECT json, watched_at, progress, duration, is_imported, local_watched_at,
                   imported_precision, imported_date_label
            FROM history ORDER BY watched_at DESC, rowid DESC
            """)
            .compactMap { row in
                guard let json = row["json"] as? String, let data = json.data(using: .utf8),
                      let video = try? decoder.decode(VideoItem.self, from: data) else { return nil }
                let precision = (row["imported_precision"] as? String).flatMap(HistoryDatePrecision.init(rawValue:))
                return HistoryEntry(
                    video: video,
                    watchedAt: row["watched_at"] as? Int ?? 0,
                    progress: row["progress"] as? Double ?? 0,
                    duration: row["duration"] as? Double ?? 0,
                    isImported: (row["is_imported"] as? Int ?? 0) != 0,
                    localWatchedAt: row["local_watched_at"] as? Int,
                    importedPrecision: precision,
                    importedDateLabel: row["imported_date_label"] as? String
                )
            }
        rebuildHistoryIndex()
        watchedIDs = Set(history.map(\.video.id))
    }

    private func rebuildHistoryIndex() {
        historyIndex.removeAll(keepingCapacity: true)
        for (index, entry) in history.enumerated() {
            historyIndex[entry.video.id] = index
        }
    }

    private static func startOfDay(for timestamp: Int, calendar: Calendar) -> Int {
        Int(calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(timestamp))).timeIntervalSince1970)
    }

    /// Imported history only carries day-level dates. Keep those rows at the
    /// start of their watched day (preserving YouTube's newest-first order)
    /// instead of at sync/end-of-day timestamps that made them sort above
    /// exact local watches on the same day.
    private func normalizeImportedHistoryTimelineIfNeeded() {
        guard kvValue(forKey: Self.historyTimelineClusterKey) == nil else { return }
        let calendar = Calendar.current
        var grouped: [Int: [Int]] = [:]
        for (index, entry) in history.enumerated() where entry.isImported {
            let day = Self.startOfDay(for: entry.watchedAt, calendar: calendar)
            grouped[day, default: []].append(index)
        }
        var changedRows: [(id: String, watchedAt: Int)] = []
        for (day, indices) in grouped {
            let sorted = indices.sorted { lhs, rhs in
                if history[lhs].watchedAt != history[rhs].watchedAt {
                    return history[lhs].watchedAt > history[rhs].watchedAt
                }
                return lhs < rhs
            }
            let count = sorted.count
            for (rank, index) in sorted.enumerated() {
                let stamp = day + max(1, count - rank)
                if history[index].watchedAt != stamp {
                    changedRows.append((history[index].video.id, stamp))
                }
            }
        }
        if !changedRows.isEmpty {
            let applied = db.transaction({
                for row in changedRows {
                    db.execute("UPDATE history SET watched_at = ? WHERE video_id = ?", [row.watchedAt, row.id])
                }
            })
            guard applied else {
                libraryLogger.error("Failed to normalize imported history timeline")
                return
            }
        }
        setKV("1", forKey: Self.historyTimelineClusterKey)
        if !changedRows.isEmpty {
            reloadHistory()
            historyRevision &+= 1
        }
    }

    /// Older databases stored local watches only in `watched_at` when the row
    /// was not imported. Backfill `local_watched_at` so the History source
    /// toggle can show exact local watch times even after a row is promoted to
    /// a YouTube-imported timeline entry.
    private func backfillLocalWatchTimestampsIfNeeded() {
        guard kvValue(forKey: Self.historyLocalReferenceKey) == nil else { return }
        let legacyIDs = Self.legacyImportedIDs(in: history)
        let updates: [(id: String, watchedAt: Int)] = history.compactMap { entry in
            guard !entry.isImported, entry.localWatchedAt == nil,
                  !legacyIDs.contains(entry.video.id) else { return nil }
            return (entry.video.id, entry.watchedAt)
        }
        if !updates.isEmpty {
            let applied = db.transaction({
                for update in updates {
                    db.execute("UPDATE history SET local_watched_at = ? WHERE video_id = ?",
                               [update.watchedAt, update.id])
                }
            })
            guard applied else {
                libraryLogger.error("Failed to backfill local history timestamps")
                return
            }
        }
        setKV("1", forKey: Self.historyLocalReferenceKey)
        if !updates.isEmpty {
            reloadHistory()
            historyRevision &+= 1
        }
    }

    private func reloadPlaylists() {
        let base = db.rows("SELECT id, name, system_key, created_at FROM playlists ORDER BY CASE WHEN system_key = 'favorites' THEN 0 WHEN system_key = 'watch_later' THEN 1 ELSE 2 END, created_at")
        playlists = base.compactMap { row in
            guard let id = row["id"] as? Int, let name = row["name"] as? String else { return nil }
            let items = db.rows("SELECT json FROM playlist_items WHERE playlist_id = ? ORDER BY position, added_at", [id])
                .compactMap { itemRow -> VideoItem? in
                    guard let json = itemRow["json"] as? String, let data = json.data(using: .utf8) else { return nil }
                    return try? decoder.decode(VideoItem.self, from: data)
                }
            return LocalPlaylist(id: Int64(id), name: name, systemKey: row["system_key"] as? String,
                                 createdAt: row["created_at"] as? Int ?? 0, items: items)
        }
    }

    private func reloadSearchHistory() {
        searchHistory = db.rows("SELECT query FROM search_history ORDER BY at DESC, rowid DESC LIMIT 20").compactMap { $0["query"] as? String }
    }

    private func reloadDownloads() {
        downloads = db.rows("SELECT json FROM downloads ORDER BY created_at DESC")
            .compactMap { row -> DownloadRecord? in
                guard let json = row["json"] as? String, let data = json.data(using: .utf8) else { return nil }
                return try? decoder.decode(DownloadRecord.self, from: data)
            }
    }

    private func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Subscriptions

    func isSubscribed(_ channelID: String) -> Bool {
        subscriptions.contains { $0.channelID == channelID }
    }

    @discardableResult
    func toggleSubscription(channelID: String, name: String, avatar: String? = nil) -> Bool {
        if let index = subscriptions.firstIndex(where: { $0.channelID == channelID }) {
            guard db.execute("DELETE FROM subscriptions WHERE channel_id = ?", [channelID]) else {
                return true
            }
            subscriptions.remove(at: index)
            subscriptionsRevision &+= 1
            return false
        }
        let addedAt = Self.now()
        guard db.execute("INSERT OR REPLACE INTO subscriptions(channel_id, name, avatar, added_at, notification_level) VALUES(?, ?, ?, ?, 'all')",
                         [channelID, name, avatar, addedAt]) else {
            return false
        }
        subscriptions.append(Subscription(channelID: channelID, name: name, avatar: avatar, addedAt: addedAt))
        sortSubscriptions()
        subscriptionsRevision &+= 1
        return true
    }

    func restoreSubscription(_ subscription: Subscription) {
        guard db.execute(
            "INSERT OR REPLACE INTO subscriptions(channel_id, name, avatar, added_at, notification_level) VALUES(?, ?, ?, ?, ?)",
            [subscription.channelID, subscription.name, subscription.avatar, subscription.addedAt, subscription.notificationLevel.rawValue]
        ) else { return }
        if let index = subscriptions.firstIndex(where: { $0.channelID == subscription.channelID }) {
            subscriptions[index] = subscription
        } else {
            subscriptions.append(subscription)
        }
        sortSubscriptions()
        subscriptionsRevision &+= 1
    }

    func notificationLevel(for channelID: String) -> SubscriptionNotificationLevel {
        subscriptions.first { $0.channelID == channelID }?.notificationLevel ?? .all
    }

    func setNotificationLevel(_ level: SubscriptionNotificationLevel, for channelID: String) {
        guard let index = subscriptions.firstIndex(where: { $0.channelID == channelID }),
              subscriptions[index].notificationLevel != level else { return }
        db.execute("UPDATE subscriptions SET notification_level = ? WHERE channel_id = ?", [level.rawValue, channelID])
        subscriptions[index].notificationLevel = level
        subscriptionsRevision &+= 1
    }

    func updateSubscription(channelID: String, name: String, avatar: String?) {
        guard let index = subscriptions.firstIndex(where: { $0.channelID == channelID }) else { return }
        let current = subscriptions[index]
        if current.name == name, avatar == nil || avatar == current.avatar { return }
        db.execute("UPDATE subscriptions SET name = ?, avatar = COALESCE(?, avatar) WHERE channel_id = ?", [name, avatar, channelID])
        var updated = current
        updated.name = name
        if let avatar { updated.avatar = avatar }
        subscriptions[index] = updated
        sortSubscriptions()
        subscriptionsRevision &+= 1
    }

    /// Adds the channel or refreshes its name/avatar (account subscriptions sync).
    func upsertSubscription(channelID: String, name: String, avatar: String?) {
        let addedAt = Self.now()
        db.execute("""
            INSERT INTO subscriptions(channel_id, name, avatar, added_at) VALUES(?, ?, ?, ?)
            ON CONFLICT(channel_id) DO UPDATE SET name = excluded.name, avatar = COALESCE(excluded.avatar, subscriptions.avatar)
            """, [channelID, name, avatar, addedAt])
        if let index = subscriptions.firstIndex(where: { $0.channelID == channelID }) {
            let current = subscriptions[index]
            let newAvatar = avatar ?? current.avatar
            guard current.name != name || current.avatar != newAvatar else { return }
            var updated = current
            updated.name = name
            updated.avatar = newAvatar
            subscriptions[index] = updated
            sortSubscriptions()
            subscriptionsRevision &+= 1
        } else {
            subscriptions.append(Subscription(channelID: channelID, name: name, avatar: avatar, addedAt: addedAt))
            sortSubscriptions()
            subscriptionsRevision &+= 1
        }
    }

    func removeSubscription(channelID: String) {
        db.execute("DELETE FROM subscriptions WHERE channel_id = ?", [channelID])
        if let index = subscriptions.firstIndex(where: { $0.channelID == channelID }) {
            subscriptions.remove(at: index)
            subscriptionsRevision &+= 1
        }
    }

    /// Applies an account subscriptions sync in one transaction and one
    /// in-memory update: removed channels leave, upserts add or refresh the
    /// name/avatar (a nil avatar keeps the existing one, matching SQL).
    func applySubscriptionChanges(remove: [String], upsert: [(channelID: String, name: String, avatar: String?)]) {
        guard !remove.isEmpty || !upsert.isEmpty else { return }
        let addedAt = Self.now()
        guard db.transaction({
            for id in remove {
                db.execute("DELETE FROM subscriptions WHERE channel_id = ?", [id])
            }
            for channel in upsert {
                db.execute("""
                    INSERT INTO subscriptions(channel_id, name, avatar, added_at) VALUES(?, ?, ?, ?)
                    ON CONFLICT(channel_id) DO UPDATE SET name = excluded.name, avatar = COALESCE(excluded.avatar, subscriptions.avatar)
                    """, [channel.channelID, channel.name, channel.avatar, addedAt])
            }
        }) else {
            libraryLogger.error("Failed to commit subscription changes")
            return
        }
        let removedIDs = Set(remove)
        var changed = false
        if !removedIDs.isEmpty {
            let before = subscriptions.count
            subscriptions.removeAll { removedIDs.contains($0.channelID) }
            if subscriptions.count != before { changed = true }
        }
        for channel in upsert {
            if let index = subscriptions.firstIndex(where: { $0.channelID == channel.channelID }) {
                let current = subscriptions[index]
                let newAvatar = channel.avatar ?? current.avatar
                if current.name != channel.name || current.avatar != newAvatar {
                    var updated = current
                    updated.name = channel.name
                    updated.avatar = newAvatar
                    subscriptions[index] = updated
                    changed = true
                }
            } else {
                subscriptions.append(Subscription(channelID: channel.channelID, name: channel.name,
                                                  avatar: channel.avatar, addedAt: addedAt))
                changed = true
            }
        }
        if changed {
            sortSubscriptions()
            subscriptionsRevision &+= 1
        }
    }

    private func sortSubscriptions() {
        subscriptions.sort { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.channelID < rhs.channelID
        }
    }

    // MARK: Key-value metadata

    func kvValue(forKey key: String) -> String? {
        db.rows("SELECT value FROM kv WHERE key = ?", [key]).first?["value"] as? String
    }

    func setKV(_ value: String?, forKey key: String) {
        if let value {
            db.execute("INSERT OR REPLACE INTO kv(key, value) VALUES(?, ?)", [key, value])
        } else {
            db.execute("DELETE FROM kv WHERE key = ?", [key])
        }
    }

    /// Which local subscriptions came from the signed-in account, so switching
    /// accounts takes the previous account's channels away but keeps channels
    /// that were followed locally (same record as upstream `AccountSubscriptions`).
    func accountSubscriptions() -> AccountSubscriptionsRecord? {
        guard let json = kvValue(forKey: "account_subscriptions"), let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(AccountSubscriptionsRecord.self, from: data)
    }

    func saveAccountSubscriptions(_ record: AccountSubscriptionsRecord) {
        setKV(encode(record), forKey: "account_subscriptions")
    }

    // MARK: History

    func hasSeenShort(_ videoID: String) -> Bool {
        seenShortIDs.contains(videoID)
    }

    /// Remembers a Short that was shown or scrolled past so future feed loads
    /// (including after relaunch) can avoid suggesting it again.
    func markShortSeen(_ videoID: String) {
        guard !videoID.isEmpty, seenShortIDs.insert(videoID).inserted else { return }
        let ok = db.transaction {
            db.execute("INSERT OR IGNORE INTO seen_shorts(video_id, seen_at) VALUES(?, ?)", [videoID, Self.now()])
            if seenShortIDs.count > Self.maxSeenShorts {
                db.execute("""
                    DELETE FROM seen_shorts WHERE video_id NOT IN (
                        SELECT video_id FROM seen_shorts ORDER BY seen_at DESC, rowid DESC LIMIT ?
                    )
                    """, [Self.maxSeenShorts])
            }
        }
        if ok, seenShortIDs.count > Self.maxSeenShorts {
            seenShortIDs = Set(db.rows("SELECT video_id FROM seen_shorts").compactMap { $0["video_id"] as? String })
        }
    }

    func historyEntry(for videoID: String) -> HistoryEntry? {
        guard let index = historyIndex[videoID], history.indices.contains(index) else { return nil }
        return history[index]
    }

    /// Returns a per-video observable progress box so video cards don't all
    /// redraw whenever an unrelated video updates playback progress.
    func progressBox(for videoID: String) -> HistoryProgressBox {
        if let existing = progressBoxes[videoID] { return existing }
        let entry = historyIndex[videoID].flatMap { history.indices.contains($0) ? history[$0] : nil }
        let box = HistoryProgressBox(progress: entry?.progress ?? 0, duration: entry?.duration ?? 0)
        progressBoxes[videoID] = box
        return box
    }

    var watchedVideoIDs: Set<String> {
        _ = watchedRevision
        return watchedIDs
    }

    func recordHistory(video: VideoItem, progress: Double, duration: Double) {
        if video.isShort { markShortSeen(video.id) }
        guard let json = encode(video) else { return }
        let localWatchedAt = Self.now()
        // Videos already present in YouTube-imported history keep their
        // timeline slot and day-level label; local playback only updates the
        // resume/progress reference and the local-history timestamp.
        if let existingIndex = historyIndex[video.id],
           history.indices.contains(existingIndex),
           history[existingIndex].isImported {
            var updated = history[existingIndex]
            updated.video = video
            updated.progress = progress
            updated.duration = duration
            updated.localWatchedAt = localWatchedAt
            guard db.execute(
                "UPDATE history SET json = ?, progress = ?, duration = ?, local_watched_at = ? WHERE video_id = ?",
                [json, progress, duration, localWatchedAt, video.id]
            ) else {
                libraryLogger.error("Failed to update history progress for \(video.id, privacy: .private)")
                return
            }
            history[existingIndex] = updated
            if let box = progressBoxes[video.id] {
                if box.progress != progress { box.progress = progress }
                if box.duration != duration { box.duration = duration }
            }
            historyRevision &+= 1
            return
        }
        let watchedAt = localWatchedAt
        let isNew = historyIndex[video.id] == nil
        let entry = HistoryEntry(
            video: video,
            watchedAt: watchedAt,
            progress: progress,
            duration: duration,
            localWatchedAt: localWatchedAt
        )
        var nextHistory = history
        if let existingIndex = historyIndex[video.id], nextHistory.indices.contains(existingIndex) {
            nextHistory.remove(at: existingIndex)
        }
        nextHistory.insert(entry, at: 0)
        var prunedIDs: [String] = []
        if nextHistory.count > maxHistoryEntries {
            let overflow = nextHistory.count - maxHistoryEntries
            prunedIDs = nextHistory.suffix(overflow).map(\.video.id)
            nextHistory.removeLast(overflow)
        }
        guard db.transaction({
            db.execute("""
                INSERT OR REPLACE INTO history(video_id, json, watched_at, progress, duration, is_imported, local_watched_at)
                VALUES(?, ?, ?, ?, ?, 0, ?)
                """, [video.id, json, watchedAt, progress, duration, localWatchedAt])
            for id in prunedIDs {
                db.execute("DELETE FROM history WHERE video_id = ?", [id])
            }
        }) else {
            libraryLogger.error("Failed to record history entry for \(video.id, privacy: .private)")
            return
        }
        history = nextHistory
        rebuildHistoryIndex()
        if let box = progressBoxes[video.id] {
            if box.progress != progress { box.progress = progress }
            if box.duration != duration { box.duration = duration }
        }
        for id in prunedIDs {
            if let box = progressBoxes[id] {
                box.progress = 0
                box.duration = 0
            }
        }
        var watchedChanged = false
        if isNew, watchedIDs.insert(video.id).inserted {
            watchedChanged = true
        }
        if !prunedIDs.isEmpty {
            let remaining = Set(history.map(\.video.id))
            if remaining != watchedIDs {
                watchedIDs = remaining
                watchedChanged = true
            }
        }
        if watchedChanged { watchedRevision &+= 1 }
        historyRevision &+= 1
    }

    /// Legacy history imports assigned `watchedAt = importedAt - 3600 - index`,
    /// producing descending-by-one-second runs. Requiring four consecutive
    /// rows avoids matching pairs/triples of genuinely local watches recorded
    /// in adjacent seconds.
    private static func legacyImportedIDs(in history: [HistoryEntry]) -> Set<String> {
        var legacyIDs = Set<String>()
        var run: [String] = []
        var previousTime: Int?
        func flushRun() {
            if run.count >= 4 { legacyIDs.formUnion(run) }
            run.removeAll(keepingCapacity: true)
        }
        for entry in history {
            if entry.isImported {
                flushRun()
                previousTime = nil
                continue
            }
            if let previousTime, previousTime - entry.watchedAt == 1 {
                run.append(entry.video.id)
            } else {
                flushRun()
                run = [entry.video.id]
            }
            previousTime = entry.watchedAt
        }
        flushRun()
        return legacyIDs
    }

    /// True while this library still contains pre-date-header imported rows
    /// that need one sync to recover their YouTube day labels.
    var hasLegacyImportedHistory: Bool {
        !Self.legacyImportedIDs(in: history).isEmpty
    }

    /// Merges entries from the account's YouTube watch history into the local
    /// history. Locally watched entries keep their exact timestamp and progress.
    /// Imported entries only know their watched day (or a coarser bucket), so
    /// they are clustered at the start of that day in YouTube's newest-first
    /// order; this keeps them in the right day on the timeline without pinning
    /// them above more precise local watches at sync time.
    @discardableResult
    func mergeRemoteHistory(_ entries: [RemoteHistoryEntry], importedAt: Int) -> Int {
        let calendar = Calendar.current
        let oldByID = Dictionary(uniqueKeysWithValues: history.map { ($0.video.id, $0) })
        var nextHistory = history
        var pending: [(id: String, json: String, entry: HistoryEntry)] = []
        var pendingJSON: [String: String] = [:]
        var metadataChangedIDs = Set<String>()
        var remoteRank: [String: Int] = [:]
        var seen = Set<String>()

        for (index, entry) in entries.enumerated() {
            let id = entry.video.id
            if let existingIndex = historyIndex[id], nextHistory.indices.contains(existingIndex) {
                guard let day = entry.watchedDay else { continue }
                if remoteRank[id] == nil { remoteRank[id] = index }
                let existing = nextHistory[existingIndex]
                let existingDay = Self.startOfDay(for: existing.watchedAt, calendar: calendar)
                // A local watch also present in YouTube history is promoted to
                // an imported timeline entry while keeping its local progress
                // for resume. Legacy hidden rows are promoted the same way.
                let shouldPromoteLocal = !existing.isImported
                let shouldRefreshImported = existing.isImported && (
                    existingDay != day
                        || existing.importedPrecision != entry.watchedPrecision
                        || existing.importedDateLabel != entry.importedDateLabel
                )
                if shouldPromoteLocal || shouldRefreshImported {
                    var updated = existing
                    // Genuine local watches already carry localWatchedAt from
                    // recordHistory/backfill; rows without it are date-less
                    // legacy imports and must stay out of Local history.
                    updated.watchedAt = day
                    updated.isImported = true
                    updated.importedPrecision = entry.watchedPrecision
                    updated.importedDateLabel = entry.importedDateLabel
                    nextHistory[existingIndex] = updated
                    metadataChangedIDs.insert(id)
                }
                continue
            }

            guard seen.insert(id).inserted, let json = encode(entry.video) else { continue }
            let duration = Double(entry.video.durationSeconds ?? 0)
            if let day = entry.watchedDay {
                if remoteRank[id] == nil { remoteRank[id] = index }
                pending.append((
                    id,
                    json,
                    HistoryEntry(video: entry.video, watchedAt: day,
                                 progress: entry.progress ?? 0, duration: duration,
                                 isImported: true,
                                 importedPrecision: entry.watchedPrecision,
                                 importedDateLabel: entry.importedDateLabel)
                ))
            } else {
                // Legacy responses without dated sections retain the old
                // relative-import fallback; current WEB history is always dated.
                pending.append((
                    id,
                    json,
                    HistoryEntry(video: entry.video,
                                 watchedAt: importedAt - 3600 - index,
                                 progress: entry.progress ?? 0, duration: duration,
                                 isImported: false)
                ))
            }
            pendingJSON[id] = json
        }

        var combined = nextHistory + pending.map(\.entry)

        // Cluster imported entries at the start of their watched day, newest
        // first, using YouTube's current list order as the ordering signal.
        var importedByDay: [Int: [Int]] = [:]
        for (index, entry) in combined.enumerated() where entry.isImported {
            let day = Self.startOfDay(for: entry.watchedAt, calendar: calendar)
            importedByDay[day, default: []].append(index)
        }
        for (day, indices) in importedByDay {
            let sorted = indices.sorted { lhs, rhs in
                let lRank = remoteRank[combined[lhs].video.id]
                let rRank = remoteRank[combined[rhs].video.id]
                if let lRank, let rRank { return lRank < rRank }
                if lRank != nil { return true }
                if rRank != nil { return false }
                if combined[lhs].watchedAt != combined[rhs].watchedAt {
                    return combined[lhs].watchedAt > combined[rhs].watchedAt
                }
                return lhs < rhs
            }
            let count = sorted.count
            for (rank, index) in sorted.enumerated() {
                combined[index].watchedAt = day + max(1, count - rank)
            }
        }

        let ordered = combined.enumerated().sorted { lhs, rhs in
            if lhs.element.watchedAt != rhs.element.watchedAt {
                return lhs.element.watchedAt > rhs.element.watchedAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        var finalHistory = ordered
        var prunedIDs: [String] = []
        if finalHistory.count > maxHistoryEntries {
            let overflow = finalHistory.count - maxHistoryEntries
            prunedIDs = finalHistory.suffix(overflow).map(\.video.id)
            finalHistory.removeLast(overflow)
        }
        let oldIDs = Set(history.map(\.video.id))
        let deletesToRun = prunedIDs.filter { oldIDs.contains($0) }

        var updates: [(
            id: String, watchedAt: Int, isImported: Int, localWatchedAt: Int?,
            precision: String?, dateLabel: String?
        )] = []
        var inserts: [(id: String, json: String, entry: HistoryEntry)] = []
        var explicitUpdateCount = 0
        var newInsertCount = 0
        for entry in finalHistory {
            let id = entry.video.id
            if let old = oldByID[id] {
                let changed = old.watchedAt != entry.watchedAt
                    || old.isImported != entry.isImported
                    || old.localWatchedAt != entry.localWatchedAt
                    || old.importedPrecision != entry.importedPrecision
                    || old.importedDateLabel != entry.importedDateLabel
                if changed {
                    updates.append((
                        id,
                        entry.watchedAt,
                        entry.isImported ? 1 : 0,
                        entry.localWatchedAt,
                        entry.importedPrecision?.rawValue,
                        entry.importedDateLabel
                    ))
                    if metadataChangedIDs.contains(id) { explicitUpdateCount += 1 }
                }
            } else if let json = pendingJSON[id] {
                inserts.append((id, json, entry))
                newInsertCount += 1
            }
        }
        guard !inserts.isEmpty || !updates.isEmpty || !deletesToRun.isEmpty else { return 0 }

        guard db.transaction({
            for update in updates {
                db.execute("""
                    UPDATE history SET watched_at = ?, is_imported = ?, local_watched_at = ?,
                        imported_precision = ?, imported_date_label = ?
                    WHERE video_id = ?
                    """, [update.watchedAt, update.isImported, update.localWatchedAt,
                          update.precision, update.dateLabel, update.id])
            }
            for item in inserts {
                db.execute("""
                    INSERT OR IGNORE INTO history(video_id, json, watched_at, progress, duration, is_imported, local_watched_at, imported_precision, imported_date_label)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [item.id, item.json, item.entry.watchedAt, item.entry.progress,
                          item.entry.duration, item.entry.isImported ? 1 : 0,
                          item.entry.localWatchedAt,
                          item.entry.importedPrecision?.rawValue, item.entry.importedDateLabel])
            }
            for id in deletesToRun {
                db.execute("DELETE FROM history WHERE video_id = ?", [id])
            }
        }) else {
            libraryLogger.error("Failed to commit remote history merge")
            return 0
        }
        history = finalHistory
        rebuildHistoryIndex()
        for item in inserts {
            if let box = progressBoxes[item.id] {
                box.progress = item.entry.progress
                box.duration = item.entry.duration
            }
        }
        for id in deletesToRun {
            if let box = progressBoxes[id] {
                box.progress = 0
                box.duration = 0
            }
        }
        let remainingIDs = Set(history.map(\.video.id))
        if remainingIDs != watchedIDs {
            watchedIDs = remainingIDs
            watchedRevision &+= 1
        }
        historyRevision &+= 1
        return newInsertCount + explicitUpdateCount
    }

    func removeHistory(videoID: String) {
        guard db.execute("DELETE FROM history WHERE video_id = ?", [videoID]) else { return }
        guard let index = historyIndex[videoID], history.indices.contains(index) else { return }
        history.remove(at: index)
        rebuildHistoryIndex()
        if let box = progressBoxes[videoID] {
            box.progress = 0
            box.duration = 0
        }
        if watchedIDs.remove(videoID) != nil { watchedRevision &+= 1 }
        historyRevision &+= 1
    }

    func clearHistory() {
        guard db.transaction({
            db.execute("DELETE FROM history")
            db.execute("DELETE FROM seen_shorts")
        }) else { return }
        let hadEntries = !history.isEmpty
        history.removeAll()
        historyIndex.removeAll()
        seenShortIDs.removeAll()
        for box in progressBoxes.values {
            box.progress = 0
            box.duration = 0
        }
        if !watchedIDs.isEmpty {
            watchedIDs.removeAll()
            watchedRevision &+= 1
        }
        if hadEntries { historyRevision &+= 1 }
    }

    // MARK: Playlists

    var favoritesID: Int64? { playlists.first { $0.systemKey == "favorites" }?.id }
    var watchLaterID: Int64? { playlists.first { $0.systemKey == "watch_later" }?.id }

    func isInPlaylist(_ playlistID: Int64, videoID: String) -> Bool {
        playlists.first { $0.id == playlistID }?.items.contains { $0.id == videoID } ?? false
    }

    @discardableResult
    func addToPlaylist(_ playlistID: Int64, video: VideoItem) -> Bool {
        guard isInPlaylist(playlistID, videoID: video.id) == false, let json = encode(video) else { return false }
        let maxPosition = db.rows("SELECT COALESCE(MAX(position), -1) AS max_pos FROM playlist_items WHERE playlist_id = ?", [Int(playlistID)])
            .first?["max_pos"] as? Int ?? -1
        guard db.execute("INSERT OR IGNORE INTO playlist_items(playlist_id, video_id, json, added_at, position) VALUES(?, ?, ?, ?, ?)",
                         [Int(playlistID), video.id, json, Self.now(), maxPosition + 1]) else {
            return false
        }
        if let index = playlists.firstIndex(where: { $0.id == playlistID }) {
            playlists[index].items.append(video)
        }
        playlistsRevision &+= 1
        return true
    }

    /// Adds when absent, removes when present. Returns true if the video is now in the playlist.
    @discardableResult
    func toggleInPlaylist(_ playlistID: Int64, video: VideoItem) -> Bool {
        if isInPlaylist(playlistID, videoID: video.id) {
            removeFromPlaylist(playlistID, videoID: video.id)
            return false
        }
        return addToPlaylist(playlistID, video: video)
    }

    func removeFromPlaylist(_ playlistID: Int64, videoID: String) {
        guard db.execute("DELETE FROM playlist_items WHERE playlist_id = ? AND video_id = ?", [Int(playlistID), videoID]) else { return }
        guard let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }),
              let itemIndex = playlists[playlistIndex].items.firstIndex(where: { $0.id == videoID }) else { return }
        playlists[playlistIndex].items.remove(at: itemIndex)
        playlistsRevision &+= 1
    }

    @discardableResult
    func createPlaylist(name: String) -> LocalPlaylist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let createdAt = Self.now()
        guard db.execute("INSERT INTO playlists(name, created_at) VALUES(?, ?)", [trimmed, createdAt]) else {
            return nil
        }
        let id = Int64(db.lastInsertRowID)
        guard id > 0 else { return nil }
        let playlist = LocalPlaylist(id: id, name: trimmed, systemKey: nil, createdAt: createdAt, items: [])
        playlists.append(playlist)
        playlistsRevision &+= 1
        return playlist
    }

    func renamePlaylist(_ playlistID: Int64, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == playlistID }),
              !playlists[index].isSystem,
              playlists[index].name != trimmed else { return }
        guard db.execute("UPDATE playlists SET name = ? WHERE id = ? AND system_key IS NULL", [trimmed, Int(playlistID)]) else {
            return
        }
        playlists[index].name = trimmed
        playlistsRevision &+= 1
    }

    func deletePlaylist(_ playlistID: Int64) {
        guard db.transaction({
            db.execute("DELETE FROM playlist_items WHERE playlist_id = ?", [Int(playlistID)])
            db.execute("DELETE FROM playlists WHERE id = ? AND system_key IS NULL", [Int(playlistID)])
        }) else { return }
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if playlists[index].isSystem {
            if !playlists[index].items.isEmpty {
                playlists[index].items.removeAll()
                playlistsRevision &+= 1
            }
        } else {
            playlists.remove(at: index)
            playlistsRevision &+= 1
        }
    }

    // MARK: Search history

    func addSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let stamp = Int(Date().timeIntervalSince1970 * 1_000_000_000)
        db.execute("INSERT OR REPLACE INTO search_history(query, at) VALUES(?, ?)", [trimmed, stamp])
        db.execute("DELETE FROM search_history WHERE query NOT IN (SELECT query FROM search_history ORDER BY at DESC, rowid DESC LIMIT 20)")
        reloadSearchHistory()
    }

    func removeSearch(_ query: String) {
        db.execute("DELETE FROM search_history WHERE query = ?", [query])
        reloadSearchHistory()
    }

    /// Brings the account's recent searches (newest first) into the local
    /// search history. Existing entries are kept; imported ones are placed
    /// after recent local searches so the newest remote search ranks highest
    /// among them.
    @discardableResult
    func mergeRemoteSearchHistory(_ queries: [String]) -> Int {
        var existing = Set(searchHistory)
        let base = Self.now() - 7 * 86_400
        var added = 0
        for (index, raw) in queries.enumerated() {
            let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, existing.insert(query).inserted else { continue }
            db.execute("INSERT OR REPLACE INTO search_history(query, at) VALUES(?, ?)", [query, base - index * 60])
            added += 1
        }
        if added > 0 {
            db.execute("DELETE FROM search_history WHERE query NOT IN (SELECT query FROM search_history ORDER BY at DESC, rowid DESC LIMIT 20)")
            reloadSearchHistory()
        }
        return added
    }

    func clearSearchHistory() {
        db.execute("DELETE FROM search_history")
        reloadSearchHistory()
    }

    // MARK: Downloads

    func addDownloadRecord(_ record: DownloadRecord) {
        guard let json = encode(record),
              db.execute("INSERT OR REPLACE INTO downloads(id, json, created_at) VALUES(?, ?, ?)", [record.id, json, record.createdAt]) else {
            return
        }
        downloads.removeAll { $0.id == record.id }
        let index = downloads.firstIndex { $0.createdAt < record.createdAt } ?? downloads.endIndex
        downloads.insert(record, at: index)
    }

    func removeDownloadRecord(_ id: String) {
        guard db.execute("DELETE FROM downloads WHERE id = ?", [id]) else { return }
        downloads.removeAll { $0.id == id }
    }
}
