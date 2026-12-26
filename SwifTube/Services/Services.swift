import Foundation
import CryptoKit
import Observation

// MARK: - SponsorBlock

enum SponsorCategory {
    static let all: [(id: String, name: String, color: UInt32)] = [
        ("sponsor", "Sponsor", 0x00D400),
        ("selfpromo", "Unpaid/Self Promotion", 0xFFFF00),
        ("interaction", "Interaction Reminder", 0xCC00FF),
        ("intro", "Intermission/Intro", 0x00FFFF),
        ("outro", "Endcards/Credits", 0x0202ED),
        ("preview", "Preview/Recap", 0x008FD6),
        ("hook", "Hook/Greetings", 0x395699),
        ("music_offtopic", "Music: Non-Music", 0xFF9900),
        ("filler", "Filler Tangent", 0x7300FF),
        ("poi_highlight", "Highlight", 0xFF1684),
        ("exclusive_access", "Exclusive Access", 0x008A5C),
    ]

    static func displayName(for id: String) -> String {
        all.first { $0.id == id }?.name ?? "Segment"
    }

    static func colorHex(for id: String) -> UInt32 {
        all.first { $0.id == id }?.color ?? 0xAAAAAA
    }

    static let defaultActions: [String: String] = [
        "sponsor": "skip", "selfpromo": "skip", "interaction": "skip",
        "poi_highlight": "show", "intro": "show", "outro": "show", "preview": "show",
        "filler": "show", "music_offtopic": "show", "hook": "show", "exclusive_access": "off",
    ]
}

enum SponsorBlockService {
    static func hashPrefix(_ videoID: String) -> String {
        let digest = SHA256.hash(data: Data(videoID.utf8))
        return digest.prefix(2).map { String(format: "%02x", $0) }.joined()
    }

    static func percentEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func segments(videoID: String, server: String, categories: [String]) async throws -> [SponsorSegment] {
        guard !categories.isEmpty else { return [] }
        let categoriesJSON = "[" + categories.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let base = server.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let urlString = "\(base)/api/skipSegments/\(hashPrefix(videoID))?categories=\(percentEncode(categoriesJSON))&actionTypes=%5B%22skip%22%2C%22mute%22%2C%22poi%22%2C%22full%22%5D"
        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("SwifTube/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.message("SponsorBlock did not answer.") }
        if http.statusCode == 404 { return [] }
        guard (200..<300).contains(http.statusCode) else { throw APIError.http(http.statusCode, "SponsorBlock") }
        let json = try JSONValue.parse(data)
        var out: [SponsorSegment] = []
        for entry in json.arrayValue ?? [] where entry["videoID"]?.stringValue == videoID {
            for segment in entry["segments"]?.arrayValue ?? [] {
                guard let values = segment["segment"]?.arrayValue, values.count >= 2,
                      let start = values[0].doubleValue, let end = values[1].doubleValue else { continue }
                out.append(SponsorSegment(
                    uuid: segment["UUID"]?.stringValue ?? "",
                    category: segment["category"]?.stringValue ?? "",
                    action: segment["actionType"]?.stringValue ?? "skip",
                    start: start,
                    end: end
                ))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    static func reportViewed(server: String, uuid: String) {
        guard !uuid.isEmpty, let url = URL(string: "\(server)/api/viewedVideoSponsorTime?UUID=\(percentEncode(uuid))") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        URLSession.shared.dataTask(with: request).resume()
    }
}

// MARK: - Video author lookup

/// Some renderer variants (such as the Shorts shelf in Up Next) omit the
/// uploader name. Resolve it lazily from YouTube's public oEmbed endpoint and
/// cache it for the session.
actor VideoAuthorService {
    static let shared = VideoAuthorService()

    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private let maxCacheEntries = 512
    private var pending: [String: Task<String?, Never>] = [:]
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 20
            configuration.requestCachePolicy = .useProtocolCachePolicy
            configuration.urlCache = URLCache.shared
            configuration.httpAdditionalHeaders = [
                "User-Agent": InnerTubeClient.browserUA,
                "Accept": "application/json",
            ]
            self.session = URLSession(configuration: configuration)
        }
    }

    nonisolated static func url(for videoID: String) -> URL? {
        var components = URLComponents(string: "https://www.youtube.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"),
        ]
        return components?.url
    }

    nonisolated static func parseAuthor(_ data: Data) -> String? {
        guard let json = try? JSONValue.parse(data) else { return nil }
        let name = json["author_name"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    func author(videoID: String) async -> String? {
        if let cached = cache[videoID] { return cached }
        if let running = pending[videoID] { return await running.value }
        let session = self.session
        let task = Task<String?, Never> {
            guard let url = Self.url(for: videoID) else { return nil }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return Self.parseAuthor(data)
        }
        pending[videoID] = task
        let name = await task.value
        pending[videoID] = nil
        if let name {
            if cache[videoID] == nil {
                cacheOrder.append(videoID)
            }
            cache[videoID] = name
            while cacheOrder.count > maxCacheEntries {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        return name
    }
}

// MARK: - DeArrow

struct DeArrowBranding: Equatable, Sendable {
    var title: String?
    var thumbnailTime: Double?
}

/// Observable per-video box for one DeArrow lookup. Views read `branding`
/// (which reads `state`) so only observers of that exact video refresh when
/// its lookup settles.
@MainActor
@Observable
final class DeArrowEntry {
    enum State {
        case idle
        case pending
        case found(DeArrowBranding)
        case miss
    }

    var state: State = .idle

    var branding: DeArrowBranding? {
        if case .found(let branding) = state { return branding }
        return nil
    }

    var isLookedUp: Bool {
        switch state {
        case .found, .miss: return true
        case .idle, .pending: return false
        }
    }
}

/// DeArrow community branding — de-clickbaited titles and representative
/// thumbnails from dearrow.ajay.app, served through the SponsorBlock API.
/// Answers are cached per video in per-video observable entries so cards,
/// lists and the watch page refresh independently as lookups arrive.
@MainActor
@Observable
final class DeArrowService {
    static let shared = DeArrowService()

    /// Number of videos with a cached DeArrow answer.
    private(set) var cachedCount = 0
    /// Number of videos looked up that have nothing to replace.
    private(set) var missCount = 0

    @ObservationIgnored private var entries: [String: DeArrowEntry] = [:]
    @ObservationIgnored private var entryStamps: [String: UInt64] = [:]
    @ObservationIgnored private var stamp: UInt64 = 0
    @ObservationIgnored private var tasks: [String: Task<LookupOutcome, Never>] = [:]
    @ObservationIgnored private var pendingPrefetch: [String] = []
    @ObservationIgnored private var pendingSet: Set<String> = []
    @ObservationIgnored private var activePrefetchWorkers = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let maxEntries: Int
    @ObservationIgnored private let maxConcurrentPrefetch: Int
    @ObservationIgnored private let session: URLSession

    /// Result of asking the DeArrow API about one video.
    enum LookupOutcome: Sendable {
        case found(DeArrowBranding)
        /// The API answered and has nothing to replace for this video.
        case none
        /// Network or server trouble: not cached, so a later attempt can retry.
        case failed
    }

    init(session: URLSession? = nil, maxEntries: Int = 1024, maxConcurrentPrefetch: Int = 4) {
        self.maxEntries = max(1, maxEntries)
        self.maxConcurrentPrefetch = max(1, maxConcurrentPrefetch)
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 30
            configuration.requestCachePolicy = .useProtocolCachePolicy
            configuration.urlCache = URLCache.shared
            configuration.httpAdditionalHeaders = ["User-Agent": InnerTubeClient.browserUA, "Accept": "application/json"]
            self.session = URLSession(configuration: configuration)
        }
    }

    func hasLookedUp(_ videoID: String) -> Bool {
        entries[videoID]?.isLookedUp ?? false
    }

    /// Returns the observable box for a video, creating it when absent. Tracks
    /// LRU stamps; never evicts here because views may already observe an idle
    /// box (creation happens for visible cards/prefetch requests). Settled
    /// boxes are LRU-capped when lookups finish, so idle boxes are retained
    /// until they settle or `clear()` runs.
    func entry(for videoID: String) -> DeArrowEntry {
        if let existing = entries[videoID] {
            touch(videoID)
            return existing
        }
        let entry = DeArrowEntry()
        entries[videoID] = entry
        touch(videoID)
        return entry
    }

    private func touch(_ videoID: String) {
        stamp &+= 1
        entryStamps[videoID] = stamp
    }

    /// Caps settled (`found`/`miss`) entries at `maxEntries` after a lookup
    /// settles, evicting least-recently-used settled boxes (never `.idle` or
    /// `.pending`, and never the just-settled id). Evicted observed boxes are
    /// reset to `.idle` so their views fall back; idle boxes are left alone so
    /// cards already observing them still receive their lookup result.
    private func trimEntriesToMax(keeping keepID: String) {
        while cachedCount + missCount > maxEntries {
            var victimID: String?
            var victimStamp: UInt64 = .max
            for (id, entry) in entries where id != keepID {
                guard entry.isLookedUp else { continue }
                let value = entryStamps[id] ?? 0
                if value < victimStamp {
                    victimStamp = value
                    victimID = id
                }
            }
            guard let victimID, let victim = entries.removeValue(forKey: victimID) else { break }
            entryStamps.removeValue(forKey: victimID)
            switch victim.state {
            case .found:
                cachedCount = max(0, cachedCount - 1)
                victim.state = .idle
            case .miss:
                missCount = max(0, missCount - 1)
                victim.state = .idle
            case .idle, .pending:
                break
            }
        }
    }

    /// Starts background lookups for the given videos. Cached, already-missed
    /// and in-flight ids are skipped, so calling this from every card is cheap.
    func prefetch(_ videoIDs: [String]) {
        var queued = false
        for id in videoIDs where !id.isEmpty {
            if hasLookedUp(id) || tasks[id] != nil || pendingSet.contains(id) { continue }
            while pendingPrefetch.count >= 512 {
                let dropped = pendingPrefetch.removeFirst()
                pendingSet.remove(dropped)
            }
            pendingPrefetch.append(id)
            pendingSet.insert(id)
            queued = true
        }
        if queued || (!pendingPrefetch.isEmpty && activePrefetchWorkers < maxConcurrentPrefetch) {
            startPrefetchWorkersIfNeeded()
        }
    }

    private func startPrefetchWorkersIfNeeded() {
        while activePrefetchWorkers < maxConcurrentPrefetch, !pendingPrefetch.isEmpty {
            activePrefetchWorkers += 1
            Task { [weak self] in
                await self?.runPrefetchWorker()
            }
        }
    }

    private func dequeuePrefetch() -> String? {
        while !pendingPrefetch.isEmpty {
            let id = pendingPrefetch.removeFirst()
            pendingSet.remove(id)
            if hasLookedUp(id) || tasks[id] != nil { continue }
            return id
        }
        return nil
    }

    private func runPrefetchWorker() async {
        let startGeneration = generation
        while startGeneration == generation, !Task.isCancelled {
            guard let id = dequeuePrefetch() else { break }
            _ = await lookup(id)
        }
        guard startGeneration == generation else { return }
        activePrefetchWorkers = max(0, activePrefetchWorkers - 1)
        if !pendingPrefetch.isEmpty, activePrefetchWorkers < maxConcurrentPrefetch {
            startPrefetchWorkersIfNeeded()
        }
    }

    /// Awaits the branding for a video, fetching it when needed (watch page).
    func branding(videoID: String) async -> DeArrowBranding? {
        if let entry = entries[videoID] {
            switch entry.state {
            case .found(let branding): return branding
            case .miss: return nil
            case .idle, .pending: break
            }
        }
        return await lookup(videoID)
    }

    /// Forgets every cached answer; visible cards re-request lookups when the
    /// UI refreshes. In-flight requests are discarded and existing per-video
    /// entries are reset so views fall back to the original title/thumbnail.
    func clear() {
        generation += 1
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        pendingPrefetch.removeAll()
        pendingSet.removeAll()
        activePrefetchWorkers = 0
        for entry in entries.values {
            entry.state = .idle
        }
        entries.removeAll()
        entryStamps.removeAll()
        cachedCount = 0
        missCount = 0
    }

    private func lookup(_ id: String) async -> DeArrowBranding? {
        if let existing = entries[id] {
            switch existing.state {
            case .found(let branding): return branding
            case .miss: return nil
            case .idle, .pending: break
            }
        }
        if let task = tasks[id] {
            let startGeneration = generation
            let outcome = await task.value
            guard startGeneration == generation else { return nil }
            if case .found(let branding) = outcome { return branding }
            return nil
        }
        let entry = entry(for: id)
        let startGeneration = generation
        let session = self.session
        entry.state = .pending
        let task = Task<LookupOutcome, Never> {
            await Self.fetchBranding(videoID: id, session: session)
        }
        tasks[id] = task
        let outcome = await task.value
        // clear() ran while the request was in flight: drop the stale answer.
        guard startGeneration == generation else { return nil }
        if tasks[id] == task { tasks[id] = nil }
        switch outcome {
        case .found(let branding):
            entry.state = .found(branding)
            cachedCount += 1
            touch(id)
            trimEntriesToMax(keeping: id)
            return branding
        case .none:
            entry.state = .miss
            missCount += 1
            touch(id)
            trimEntriesToMax(keeping: id)
            return nil
        case .failed:
            if case .pending = entry.state { entry.state = .idle }
            return nil
        }
    }

    // MARK: Network & parsing

    nonisolated static func fetchBranding(videoID: String, session: URLSession = .shared) async -> LookupOutcome {
        let prefix = SponsorBlockService.hashPrefix(videoID)
        guard let url = URL(string: "https://sponsor.ajay.app/api/branding/\(prefix)") else { return .failed }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 404 { return .none }
        guard (200..<300).contains(http.statusCode),
              let json = try? JSONValue.parse(data) else { return .failed }
        guard let entry = json[videoID] else { return .none }
        if let branding = parseBranding(entry) { return .found(branding) }
        return .none
    }

    /// The best community branding in a DeArrow entry, or nil when the entry
    /// offers neither a usable title nor a usable frame.
    nonisolated static func parseBranding(_ entry: JSONValue) -> DeArrowBranding? {
        var branding = DeArrowBranding()
        let titles = entry["titles"]?.arrayValue ?? []
        if let chosen = titles.first(where: { candidate in
            let original = candidate["original"]?.boolValue ?? false
            let locked = candidate["locked"]?.boolValue ?? false
            let votes = candidate["votes"]?.intValue ?? 0
            return !original && (locked || votes >= 0)
        }), let raw = chosen["title"]?.stringValue {
            // DeArrow escapes ">" as a placeholder for formatting; strip it.
            let title = raw.replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { branding.title = title }
        }
        branding.thumbnailTime = thumbnailTime(entry)
        return branding.title != nil || branding.thumbnailTime != nil ? branding : nil
    }

    nonisolated static func thumbnailTime(_ entry: JSONValue) -> Double? {
        var ranked = (entry["thumbnails"]?.arrayValue ?? []).filter {
            ($0["votes"]?.intValue ?? 0) >= 0 || ($0["locked"]?.boolValue ?? false)
        }
        ranked.sort { lhs, rhs in
            let lLocked = lhs["locked"]?.boolValue ?? false
            let rLocked = rhs["locked"]?.boolValue ?? false
            if lLocked != rLocked { return lLocked }
            return (lhs["votes"]?.intValue ?? 0) > (rhs["votes"]?.intValue ?? 0)
        }
        if let best = ranked.first, best["original"]?.boolValue == true { return nil }
        func usable(_ time: Double) -> Bool { time.isFinite && time >= 1 }
        if let submitted = ranked
            .filter({ $0["original"]?.boolValue != true })
            .compactMap({ $0["timestamp"]?.doubleValue })
            .first(where: usable) {
            return submitted
        }
        if let random = entry["randomTime"]?.doubleValue, let duration = entry["videoDuration"]?.doubleValue {
            let time = random * duration
            return usable(time) ? time : nil
        }
        return nil
    }

    nonisolated static func thumbnailURL(videoID: String, time: Double) -> String {
        "https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=\(videoID)&time=\(time)"
    }

    // MARK: Display resolution

    /// The title to show in cards and lists, after DeArrow replacement when enabled.
    nonisolated static func resolvedTitle(original: String, branding: DeArrowBranding?, settings: AppSettingsData) -> String {
        guard settings.dearrowTitles, let title = branding?.title, !title.isEmpty else { return original }
        return title
    }

    /// The thumbnail to load, plus YouTube's original as a fallback for when
    /// the DeArrow thumbnail service has no frame for the video.
    nonisolated static func resolvedThumbnail(original: String, videoID: String, branding: DeArrowBranding?, settings: AppSettingsData) -> (url: String, fallback: String?) {
        guard settings.dearrowThumbnails, let time = branding?.thumbnailTime else { return (original, nil) }
        return (thumbnailURL(videoID: videoID, time: time), original.isEmpty ? nil : original)
    }

    /// Title for a video in the UI, honoring the DeArrow settings and cache.
    /// Reads the per-video entry so only that video's views observe changes.
    static func displayTitle(for video: VideoItem, settings: AppSettingsData) -> String {
        guard settings.dearrowTitles else { return video.title }
        let entry = shared.entry(for: video.id)
        return resolvedTitle(original: video.title, branding: entry.branding, settings: settings)
    }

    /// Thumbnail URL (with a fallback) for a video in the UI.
    static func thumbnailSource(for video: VideoItem, settings: AppSettingsData) -> (url: String, fallback: String?) {
        guard settings.dearrowThumbnails else { return (video.thumbnail, nil) }
        let entry = shared.entry(for: video.id)
        return resolvedThumbnail(original: video.thumbnail, videoID: video.id, branding: entry.branding, settings: settings)
    }
}

// MARK: - Return YouTube Dislike

enum RYDService {
    static func votes(videoID: String) async throws -> RYDVotes {
        let json = try await InnerTubeClient.shared.getJSON("https://returnyoutubedislikeapi.com/votes?videoId=\(SponsorBlockService.percentEncode(videoID))")
        let likes = json["likes"]?.intValue ?? 0
        let dislikes = json["dislikes"]?.intValue ?? 0
        let views = json["viewCount"]?.intValue ?? 0
        guard likes != 0 || dislikes != 0 || views != 0 else {
            throw APIError.message("Return YouTube Dislike has no counts for this video yet.")
        }
        return RYDVotes(likes: likes, dislikes: dislikes, rating: json["rating"]?.doubleValue ?? 0)
    }
}

// MARK: - Channel RSS feeds

enum RSSService {
    static func channelFeed(channelID: String) async throws -> (channelName: String, videos: [VideoItem]) {
        let url = "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)"
        let xml = try await InnerTubeClient.shared.getText(url)
        let delegate = RSSParserDelegate()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        parser.parse()
        let formatter = ISO8601DateFormatter()
        let now = Date()
        let videos: [VideoItem] = delegate.entries.compactMap { entry in
            guard let id = entry.videoID, !id.isEmpty else { return nil }
            let timestamp = entry.published.flatMap { formatter.date(from: $0) }.map { Int($0.timeIntervalSince1970) }
            return VideoItem(
                id: id,
                title: JSONHelpers.oneLine(entry.title),
                channelName: JSONHelpers.oneLine(delegate.channelTitle),
                channelID: channelID,
                thumbnail: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg",
                viewsText: entry.views.map { "\(TimeFormat.compactNumber($0)) views" },
                publishedText: timestamp.map { TimeFormat.relativeFromTimestamp($0, now: now) },
                publishedTimestamp: timestamp,
                isShort: entry.link?.contains("/shorts/") ?? false
            )
        }
        return (JSONHelpers.oneLine(delegate.channelTitle), videos)
    }
}

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    struct Entry {
        var videoID: String?
        var title = ""
        var published: String?
        var views: Int?
        var link: String?
    }

    var channelTitle = ""
    var entries: [Entry] = []
    private var insideEntry = false
    private var current = Entry()
    private var currentElement: String?
    private var currentText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "entry" {
            insideEntry = true
            current = Entry()
            currentElement = nil
            currentText = ""
            return
        }
        if insideEntry {
            currentElement = elementName
            currentText = ""
            if elementName == "media:statistics" { current.views = attributeDict["views"].flatMap(Int.init) }
            if elementName == "link" { current.link = attributeDict["href"] }
        } else if elementName == "title" {
            currentElement = elementName
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentElement != nil else { return }
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer {
            if elementName == currentElement { currentElement = nil }
        }
        if elementName == "entry" {
            entries.append(current)
            insideEntry = false
            return
        }
        guard elementName == currentElement else { return }
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if insideEntry {
            switch elementName {
            case "yt:videoId": current.videoID = text
            case "title": current.title = text
            case "published": current.published = text
            default: break
            }
        } else if elementName == "title" {
            channelTitle = text
        }
    }
}

// MARK: - Concurrency helpers

/// Runs `operation` on a limited number of concurrent tasks while preserving input order.
func concurrentMap<T: Sendable, R: Sendable>(_ items: [T], limit: Int = 8, _ operation: @escaping @Sendable (T) async -> R) async -> [R] {
    guard !items.isEmpty else { return [] }
    let maxWorkers = max(1, min(limit, items.count))
    return await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var nextIndex = 0
        for _ in 0..<maxWorkers {
            if Task.isCancelled {
                group.cancelAll()
                break
            }
            let index = nextIndex
            nextIndex += 1
            let item = items[index]
            group.addTask { (index, await operation(item)) }
        }
        while let (index, value) = await group.next() {
            results[index] = value
            if Task.isCancelled {
                group.cancelAll()
                break
            }
            if nextIndex < items.count {
                let index = nextIndex
                nextIndex += 1
                let item = items[index]
                group.addTask { (index, await operation(item)) }
            }
        }
        return results.compactMap { $0 }
    }
}

func concurrentCompactMap<T: Sendable, R: Sendable>(_ items: [T], limit: Int = 8, _ operation: @escaping @Sendable (T) async -> R?) async -> [R] {
    let optionals = await concurrentMap(items, limit: limit, operation)
    return optionals.compactMap { $0 }
}
