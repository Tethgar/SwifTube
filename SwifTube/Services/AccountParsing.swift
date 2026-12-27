import CryptoKit
import Foundation

// MARK: - Account models

struct AccountInfo: Codable, Hashable, Sendable {
    var name: String
    var handle: String?
    var avatar: String?
}

/// A saved Google sign-in (TV OAuth grant + profile). Stored in the macOS Keychain.
struct StoredAccount: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Int
    var account: AccountInfo
}

/// A YouTube web session captured by browser sign-in: the youtube.com cookies
/// plus the profile they belong to. Persisted with the other accounts so the
/// sign-in survives app restarts.
struct BrowserAccount: Codable, Equatable, Sendable {
    var cookies: [String: String]
    var account: AccountInfo
}

/// Step 1 of YouTube's TV device sign-in flow.
struct DeviceCode: Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let interval: Int
    let expiresIn: Int

    static let activateURL = "https://www.youtube.com/activate"
    static let manualURLText = "youtube.com/activate"

    /// YouTube's own activation page with the code already filled in, so the
    /// user only picks an account and allows access.
    var signInURL: URL {
        var components = URLComponents(string: Self.activateURL) ?? URLComponents()
        components.queryItems = [URLQueryItem(name: "user_code", value: userCode)]
        return components.url ?? URL(string: Self.activateURL)!
    }
}

enum LoginPollResult: Sendable {
    case pending
    case slowDown
    case approved(LoginGrant)
}

struct LoginGrant: Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Int
    let account: AccountInfo

    var stored: StoredAccount {
        StoredAccount(accessToken: accessToken, refreshToken: refreshToken, expiresAt: expiresAt, account: account)
    }
}

/// What a subscriptions sync did to the local list, mirroring upstream's
/// `AccountSubscriptions`: the previous account's channels leave the local
/// list on an account switch, except channels followed locally before.
struct AccountSubscriptionsRecord: Codable, Equatable, Sendable {
    var account: String
    var channels: [String]
    var local: [String]
}

/// One entry of the account's YouTube watch history.
struct RemoteHistoryEntry: Equatable, Sendable {
    var video: VideoItem
    var progress: Double?
    var progressPrecision: Double = 1
    var removalToken: String?
    /// Local start-of-day (unix seconds) resolved from YouTube's history
    /// section header ("Today", "Yesterday", weekday, "Dec 16"). Nil when the
    /// response has no date sections (legacy layouts).
    var watchedDay: Int? = nil
    /// Non-nil when the source header only identified a week or month.
    var watchedPrecision: HistoryDatePrecision? = nil
    /// Raw section text used when a header could not be mapped to a calendar
    /// period; such entries are still marked imported instead of falling back
    /// to a fabricated relative timestamp.
    var importedDateLabel: String? = nil
}

struct RemoteHistorySectionDate: Equatable, Sendable {
    let day: Int
    let precision: HistoryDatePrecision?
    let customLabel: String?
}

struct RemoteHistoryPage: Sendable {
    var entries: [RemoteHistoryEntry] = []
    var continuation: String?
    /// The date section active at the end of this page. Continuation pages can
    /// begin with raw video items when YouTube splits a day across pages, so
    /// the next page continues from this day instead of losing the label.
    var trailingWatchedDay: Int? = nil
    var trailingPrecision: HistoryDatePrecision? = nil
    var trailingDateLabel: String? = nil
}

/// One like/dislike action reported to the account.
enum LikeKind: String, Sendable {
    case like
    case dislike
    case remove = "removelike"
}

// MARK: - Pure parsing & planning

/// Pure helpers for the account port of upstream `src/api/auth.rs` and
/// `src/api/history.rs`. Everything here is network-free so it can be unit tested.
enum AccountParsing {
    // Public OAuth client of the YouTube TV app (same constants as upstream).
    static let clientID = "861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com"
    static let clientSecret = "SboVhoG9s0rNafixCSGGKXAT"
    static let scope = "http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content"
    static let tvVersion = "7.20251120.13.00"
    static let tvUserAgent = "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)"
    /// Older TV app build accepted by playback & watch-history reporting.
    static let tvPlaybackVersion = "5.20251120"
    static let tvPlaybackUserAgent = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"

    // MARK: Sign-in flow

    static func parseDeviceCode(_ value: JSONValue) -> DeviceCode? {
        guard let device = value["device_code"]?.stringValue, !device.isEmpty,
              let user = value["user_code"]?.stringValue, !user.isEmpty else { return nil }
        return DeviceCode(
            deviceCode: device,
            userCode: user,
            interval: value["interval"]?.intValue ?? 5,
            expiresIn: value["expires_in"]?.intValue ?? 1800
        )
    }

    enum PollOutcome: Equatable, Sendable {
        case pending
        case slowDown
        case expired
        case accessDenied
        case failed(String)
    }

    /// Nil when the token endpoint returned a grant instead of an error.
    static func parsePollOutcome(_ value: JSONValue) -> PollOutcome? {
        guard let error = value["error"]?.stringValue else { return nil }
        switch error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "expired_token": return .expired
        case "access_denied": return .accessDenied
        default: return .failed(error)
        }
    }

    static func parseTokens(_ value: JSONValue, now: Int) -> (accessToken: String, refreshToken: String, expiresAt: Int)? {
        guard let access = value["access_token"]?.stringValue, !access.isEmpty,
              let refresh = value["refresh_token"]?.stringValue, !refresh.isEmpty else { return nil }
        let expiresIn = value["expires_in"]?.intValue ?? 3600
        return (access, refresh, now + expiresIn - 60)
    }

    /// Profile from `account/accounts_list` (`accountItem` / `accountItemRenderer`).
    static func parseAccountInfo(_ response: JSONValue) -> AccountInfo {
        let item = response.find("accountItem") ?? response.find("accountItemRenderer") ?? response
        let name = JSONHelpers.optText(item["accountName"]).map(JSONHelpers.oneLine).flatMap { $0.isEmpty ? nil : $0 } ?? "YouTube account"
        let handle = JSONHelpers.optText(item["channelHandle"]).flatMap { $0.isEmpty ? nil : $0 }
        let avatar = JSONHelpers.bestThumb(item["accountPhoto"])
        return AccountInfo(name: name, handle: handle, avatar: avatar)
    }

    /// Two TV grants belong to the same channel when they share a handle, or a
    /// name without handles; brand accounts with the same name stay apart.
    static func sameAccount(_ a: StoredAccount, _ b: StoredAccount) -> Bool {
        if !a.refreshToken.isEmpty, a.refreshToken == b.refreshToken { return true }
        return sameAccountInfo(a.account, b.account)
    }

    static func sameAccountInfo(_ x: AccountInfo, _ y: AccountInfo) -> Bool {
        if let h1 = x.handle, !h1.isEmpty, let h2 = y.handle, !h2.isEmpty { return h1 == h2 }
        if (x.handle ?? "").isEmpty, (y.handle ?? "").isEmpty { return !x.name.isEmpty && x.name == y.name }
        return false
    }

    /// Regular long-form videos of an account feed. Mirrors upstream
    /// `web::long_videos`: Shorts shelf items carry no channel or runtime, so
    /// they must not be flattened into the normal video grid; channelless and
    /// duplicate entries are dropped as well.
    static func longVideos(_ page: FeedPage) -> FeedPage {
        var seen = Set<String>()
        var out = page
        out.items = page.items.compactMap { item -> FeedItem? in
            guard let raw = item.video, !raw.isShort, !raw.channelName.isEmpty,
                  seen.insert(raw.id).inserted else { return nil }
            var video = raw
            if video.publishedTimestamp == nil, let text = video.publishedText {
                video.publishedTimestamp = TimeFormat.parseRelativeTime(text)
            }
            return .video(video)
        }
        return out
    }

    // MARK: Browser sign-in

    static let webOrigin = "https://www.youtube.com"

    /// A browser session is signed in when YouTube's auth cookies are present.
    static func hasBrowserLogin(_ cookies: [String: String]) -> Bool {
        let hasAuth = !(cookies["SAPISID"] ?? "").isEmpty || !(cookies["__Secure-3PAPISID"] ?? "").isEmpty
        let hasSession = !(cookies["SID"] ?? "").isEmpty || !(cookies["__Secure-3PSID"] ?? "").isEmpty
        return hasAuth && hasSession
    }

    static func cookieHeader(_ cookies: [String: String]) -> String {
        cookies.sorted { $0.key < $1.key }.compactMap { key, value in
            let isClean = { (s: String) in
                !s.contains(where: { $0 == "\r" || $0 == "\n" || $0 == ";" || $0 == "\0" })
            }
            guard !key.isEmpty, isClean(key), isClean(value) else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
    }

    /// Google's SAPISIDHASH authorization scheme used by youtube.com's own web
    /// client, derived from the cookies so no password is involved.
    static func sapisidAuthorization(cookies: [String: String], origin: String = webOrigin,
                                     now: Int64 = Int64(Date().timeIntervalSince1970)) -> String? {
        let pairs: [(String, String)] = [
            ("SAPISIDHASH", "SAPISID"),
            ("SAPISID1PHASH", "__Secure-1PAPISID"),
            ("SAPISID3PHASH", "__Secure-3PAPISID"),
        ]
        var parts: [String] = []
        for (scheme, name) in pairs {
            var value = cookies[name]
            if (value ?? "").isEmpty, name == "SAPISID" { value = cookies["__Secure-3PAPISID"] }
            guard let value, !value.isEmpty else { continue }
            let input = "\(now) \(value) \(origin)"
            let digest = Insecure.SHA1.hash(data: Data(input.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            parts.append("\(scheme) \(now)_\(hex)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func webAuthHeaders(cookies: [String: String], origin: String = webOrigin,
                               now: Int64 = Int64(Date().timeIntervalSince1970)) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": InnerTubeClient.browserUA,
            "Cookie": cookieHeader(cookies),
            "X-Origin": origin,
            "Referer": "\(origin)/",
            "X-Goog-AuthUser": "0",
            "X-Youtube-Bootstrap-Logged-In": "true",
        ]
        if let authorization = sapisidAuthorization(cookies: cookies, origin: origin, now: now) {
            headers["Authorization"] = authorization
        }
        return headers
    }

    /// Profile from the web `account/account_menu` response.
    static func parseWebAccountInfo(_ response: JSONValue) -> AccountInfo? {
        guard let header = response.find("activeAccountHeaderRenderer") else { return nil }
        let handle = JSONHelpers.optText(header["channelHandle"]).map(JSONHelpers.oneLine).flatMap { $0.isEmpty ? nil : $0 }
        let name = JSONHelpers.optText(header["accountName"]).map(JSONHelpers.oneLine).flatMap { $0.isEmpty ? nil : $0 } ?? handle
        guard let name else { return nil }
        let avatar = JSONHelpers.bestThumb(header["accountPhoto"])
        return AccountInfo(name: name, handle: handle, avatar: avatar)
    }

    /// Stable per-session identity for browser accounts, used to drop
    /// background results when the active account changes in the meantime.
    static func browserIdentity(_ browser: BrowserAccount) -> String {
        let cookie = browser.cookies["SAPISID"] ?? browser.cookies["__Secure-3PAPISID"] ?? ""
        return "browser:" + (cookie.isEmpty ? (accountKey(for: browser.account) ?? "") : cookie)
    }

    /// Client context so YouTube's date-section grouping (for example the
    /// History "Today" / "Yesterday" headings) uses the same local timezone as
    /// the app instead of UTC.
    static func timeZoneContextFields(timeZone: TimeZone = .autoupdatingCurrent,
                                      now: Date = Date()) -> [String: Any] {
        [
            "timeZone": timeZone.identifier,
            "utcOffsetMinutes": timeZone.secondsFromGMT(for: now) / 60,
        ]
    }

    // MARK: Search history

    static func parseSuggestedSearches(_ value: JSONValue) -> [String] {
        guard let list = value[1]?.arrayValue else { return [] }
        var out: [String] = []
        for entry in list {
            let text = entry[0]?.stringValue ?? entry.stringValue
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append(text)
        }
        return out
    }

    /// Parses the suggestions endpoint text, tolerating JSONP wrappers that web
    /// clients may place around the JSON array.
    static func parseSuggestedSearchesResponse(_ text: String) -> [String] {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let value = try? JSONValue.parse(Data(text[start...end].utf8)) else { return [] }
        return parseSuggestedSearches(value)
    }

    // MARK: Subscriptions

    /// Pulls a "UC…" channel id out of base64 protobuf browse params.
    static func channelIDFromParams(_ raw: String) -> String? {
        var params = raw.replacingOccurrences(of: "%3D", with: "=").replacingOccurrences(of: "%3d", with: "=")
        while params.hasSuffix("=") { params.removeLast() }
        var base64 = params.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        // Params are opaque protobuf bytes: decode leniently so binary fields
        // around the channel id never make the whole list unreadable.
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "UC") else { return nil }
        let candidate = String(text[range.lowerBound...].prefix(24))
        guard candidate.count == 24, candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return candidate
    }

    /// Channels the account follows, from the per-channel tabs of the TV
    /// subscriptions page (`browse FEsubscriptions`).
    static func parseSubscribedChannels(_ response: JSONValue) -> [ChannelItem] {
        var out: [ChannelItem] = []
        var seen = Set<String>()
        for tab in response.findAll("tabRenderer") {
            guard let endpoint = tab.pointer("/endpoint/browseEndpoint") ?? tab.find("browseEndpoint") else { continue }
            let id: String?
            if let browse = endpoint["browseId"]?.stringValue, browse.hasPrefix("UC") {
                id = browse
            } else if let params = endpoint["params"]?.stringValue {
                id = channelIDFromParams(params)
            } else {
                id = nil
            }
            guard let id, seen.insert(id).inserted else { continue }
            let name = JSONHelpers.oneLine(tab["title"]?.text ?? "")
            let avatar = JSONHelpers.bestThumb(tab["thumbnail"])
            out.append(ChannelItem(id: id, name: name, avatar: avatar))
        }
        return out
    }

    /// What a subscriptions sync does to the local list: the previous account's
    /// channels that the current account doesn't follow go, unless they were
    /// followed locally before that account synced. `subscribed` is the local
    /// list as it stands before this sync.
    static func planAccountSwitch(previous: AccountSubscriptionsRecord?, account: String, current: [String],
                                  subscribed: (String) -> Bool) -> (remove: [String], record: AccountSubscriptionsRecord) {
        var channels = current
        var remove: [String] = []
        let currentSet = Set(current)
        let local: [String]
        if let prev = previous, prev.account != account {
            let prevChannels = Set(prev.channels)
            let prevLocal = Set(prev.local)
            remove = prev.channels.filter { !currentSet.contains($0) && !prevLocal.contains($0) }
            local = current.filter { subscribed($0) && (!prevChannels.contains($0) || prevLocal.contains($0)) }
        } else if let prev = previous {
            var present = currentSet
            for channel in prev.channels where subscribed(channel) && present.insert(channel).inserted {
                channels.append(channel)
            }
            local = prev.local.filter { present.contains($0) }
        } else {
            local = current.filter { subscribed($0) }
        }
        return (remove, AccountSubscriptionsRecord(account: account, channels: channels, local: local))
    }

    // MARK: Account playlists

    static func parseAccountPlaylists(_ response: JSONValue) -> [PlaylistItem] {
        var out: [PlaylistItem] = []
        for tile in response.findAll("tileRenderer") {
            guard tile["contentType"]?.stringValue == "TILE_CONTENT_TYPE_PLAYLIST",
                  let id = tile["contentId"]?.stringValue, !out.contains(where: { $0.id == id }) else { continue }
            let metadata = tile.pointer("/metadata/tileMetadataRenderer")
            let title = JSONHelpers.oneLine(JSONHelpers.optText(metadata?["title"]) ?? "")
            var parts: [String] = []
            for line in metadata?.findAll("lineItemRenderer") ?? [] {
                guard let text = JSONHelpers.optText(line["text"]), text.trimmingCharacters(in: .whitespaces) != "•" else { continue }
                parts.append(text)
            }
            let thumbnail = JSONHelpers.bestThumb(tile.pointer("/header/tileHeaderRenderer/thumbnail"))
            out.append(PlaylistItem(
                id: id,
                title: title,
                thumbnail: thumbnail,
                channelName: nil,
                channelID: nil,
                videoCountText: parts.isEmpty ? nil : parts.joined(separator: " • "),
                firstVideoID: nil
            ))
        }
        // Web sessions return the same playlists as lockup view models.
        for item in InnerTubeParser.collectItems(response).items {
            if case .playlist(let playlist) = item, !out.contains(where: { $0.id == playlist.id }) {
                out.append(playlist)
            }
        }
        return out
    }

    /// A playlist as the signed-in account sees it (works for private/unlisted
    /// ones such as Watch later and Liked videos).
    static func parseAccountPlaylistPage(_ response: JSONValue, playlistID: String) -> PlaylistPage {
        guard response.find("entityMetadataRenderer") != nil else {
            return InnerTubeParser.parsePlaylistPage(response, playlistID: playlistID)
        }
        let page = InnerTubeParser.collectItems(response)
        let videos = page.items.compactMap(\.video)
        var info = PlaylistItem(id: playlistID)
        if let metadata = response.find("entityMetadataRenderer") {
            info.title = JSONHelpers.oneLine(JSONHelpers.optText(metadata["title"]) ?? "")
            let parts: [String] = metadata.findAll("lineItemRenderer").compactMap { line in
                guard let text = JSONHelpers.optText(line["text"]), text.trimmingCharacters(in: .whitespaces) != "•" else { return nil }
                return text
            }
            if let count = parts.first(where: { $0.lowercased().contains("video") }) {
                info.videoCountText = count
            }
            if let owner = parts.first(where: { !$0.lowercased().contains("video") }) {
                info.channelName = owner
            }
        }
        info.thumbnail = videos.first?.thumbnail
        info.firstVideoID = videos.first?.id
        return PlaylistPage(info: info, description: nil, videos: videos, continuation: page.continuation)
    }

    static func parsePlaylistsContaining(_ response: JSONValue) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for option in response.findAll("playlistAddToOptionRenderer") {
            guard let id = option["playlistId"]?.stringValue else { continue }
            out[id] = option["containsSelectedVideos"]?.stringValue == "ALL"
        }
        return out
    }

    // MARK: Watch history

    static func parseHistoryPage(_ response: JSONValue, now: Date = Date(),
                                 calendar: Calendar = .current,
                                 carriedWatchedDay: Int? = nil,
                                 carriedPrecision: HistoryDatePrecision? = nil,
                                 carriedDateLabel: String? = nil) -> RemoteHistoryPage {
        var page = RemoteHistoryPage()
        var continuation: String?
        var seen = Set<String>()
        var activeDay = carriedWatchedDay
        var activePrecision = carriedPrecision
        var activeDateLabel = carriedDateLabel

        func append(_ video: VideoItem, node: JSONValue, watchedDay: Int?,
                    precision: HistoryDatePrecision?, dateLabel: String?) {
            guard seen.insert(video.id).inserted else { return }
            let (position, progressPrecision) = historyPosition(video, node: node)
            page.entries.append(RemoteHistoryEntry(
                video: video,
                progress: position,
                progressPrecision: progressPrecision,
                removalToken: JSONHelpers.feedbackToken(node, icons: ["DELETE", "REMOVE_FROM_HISTORY"]),
                watchedDay: watchedDay,
                watchedPrecision: precision,
                importedDateLabel: dateLabel
            ))
        }

        func consumeSectionItems(_ items: [JSONValue]) {
            for item in items {
                if let section = item["itemSectionRenderer"] {
                    if let label = historySectionLabel(section["header"]) {
                        let resolved = historySectionDate(
                            for: label,
                            now: now,
                            calendar: calendar,
                            previousDay: activeDay
                        )
                        activeDay = resolved?.day
                        activePrecision = resolved?.precision
                        activeDateLabel = resolved?.customLabel
                    }
                    var token = continuation
                    walkHistory(section["contents"] ?? .null, &token) { video, node in
                        append(video, node: node, watchedDay: activeDay,
                               precision: activePrecision, dateLabel: activeDateLabel)
                    }
                    continuation = token
                } else {
                    var token = continuation
                    walkHistory(item, &token) { video, node in
                        append(video, node: node, watchedDay: activeDay,
                               precision: activePrecision, dateLabel: activeDateLabel)
                    }
                    continuation = token
                }
            }
        }

        var handledStructuredSections = false
        for tab in response.pointer("/contents/twoColumnBrowseResultsRenderer/tabs")?.arrayValue ?? [] {
            guard let sections = tab.pointer("/tabRenderer/content/sectionListRenderer/contents")?.arrayValue else { continue }
            handledStructuredSections = true
            consumeSectionItems(sections)
        }
        for key in ["onResponseReceivedActions", "onResponseReceivedCommands"] {
            for command in response[key]?.arrayValue ?? [] {
                if let items = command.pointer("/appendContinuationItemsAction/continuationItems")?.arrayValue
                    ?? command.pointer("/reloadContinuationItemsCommand/continuationItems")?.arrayValue {
                    handledStructuredSections = true
                    consumeSectionItems(items)
                }
            }
        }
        if !handledStructuredSections {
            // Legacy/flat history layouts without dated item sections. A
            // carried day from a previous structured page still applies.
            walkHistory(response, &continuation) { video, node in
                append(video, node: node, watchedDay: activeDay,
                       precision: activePrecision, dateLabel: activeDateLabel)
            }
        }
        let fallbackBase = calendar.date(byAdding: .day, value: -8, to: calendar.startOfDay(for: now)) ?? now
        let fallbackDay = Int(calendar.startOfDay(for: fallbackBase).timeIntervalSince1970)
        var assignedFallback = false
        for index in page.entries.indices where page.entries[index].watchedDay == nil {
            page.entries[index].watchedDay = fallbackDay
            page.entries[index].watchedPrecision = nil
            page.entries[index].importedDateLabel = "on an earlier date"
            assignedFallback = true
        }
        if activeDay == nil, assignedFallback {
            activeDay = fallbackDay
            activePrecision = nil
            activeDateLabel = "on an earlier date"
        }
        page.continuation = continuation
        page.trailingWatchedDay = activeDay
        page.trailingPrecision = activePrecision
        page.trailingDateLabel = activeDateLabel
        return page
    }

    /// Reads the date heading above a YouTube history section
    /// (`itemSectionHeaderRenderer.title`).
    private static func historySectionLabel(_ header: JSONValue?) -> String? {
        guard let header else { return nil }
        let title = header.pointer("/itemSectionHeaderRenderer/title")
            ?? header.pointer("/title")
        let text = JSONHelpers.oneLine(title?.text ?? "")
        return text.isEmpty ? nil : text
    }

    private static let historyMonths: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]

    /// Resolves a YouTube history section heading to an anchor day plus either
    /// a week/month precision (display text is derived relative to "now" so
    /// "this week" ages into "last week" and then a dated week) or an honest
    /// raw-label fallback for unrecognized headers. Unrecognized headers never
    /// collapse into the legacy fake "one hour ago" import path.
    static func historySectionDate(for label: String, now: Date = Date(),
                                   calendar: Calendar = .current,
                                   previousDay: Int? = nil) -> RemoteHistorySectionDate? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        if let day = historyDayStart(for: label, now: now, calendar: calendar) {
            return RemoteHistorySectionDate(day: day, precision: nil, customLabel: nil)
        }
        let lower = trimmed.lowercased()

        func dayOffset(_ days: Int) -> Int? {
            calendar.date(byAdding: .day, value: days, to: today)
                .map { Int(calendar.startOfDay(for: $0).timeIntervalSince1970) }
        }
        // YouTube's week buckets are the ISO Monday of the current/previous
        // calendar week, matching its weekday-name group headings.
        let daysSinceMonday = (calendar.component(.weekday, from: today) + 5) % 7
        if lower == "this week" {
            return dayOffset(-daysSinceMonday).map {
                RemoteHistorySectionDate(day: $0, precision: .week, customLabel: nil)
            }
        }
        if lower == "last week" {
            return dayOffset(-daysSinceMonday - 7).map {
                RemoteHistorySectionDate(day: $0, precision: .week, customLabel: nil)
            }
        }
        if let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) {
            if lower == "this month" {
                return RemoteHistorySectionDate(
                    day: Int(calendar.startOfDay(for: monthStart).timeIntervalSince1970),
                    precision: .month,
                    customLabel: nil
                )
            }
            if lower == "last month",
               let previousMonthStart = calendar.date(byAdding: .month, value: -1, to: monthStart) {
                return RemoteHistorySectionDate(
                    day: Int(calendar.startOfDay(for: previousMonthStart).timeIntervalSince1970),
                    precision: .month,
                    customLabel: nil
                )
            }
        }

        // Month + year buckets such as "December 2024" (older history only
        // shows the month and year), or a bare month name. Anchor at the month
        // start so months sort chronologically and stay below newer buckets.
        let tokens = trimmed
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "." || $0 == "/" || $0 == "-" })
            .map { String($0).lowercased() }
        if let monthToken = tokens.first(where: { historyMonths[$0] != nil }),
           let month = historyMonths[monthToken] {
            let numbers = tokens.compactMap { Int($0) }
            let explicitYear = numbers.first { $0 >= 1000 && $0 <= 9999 }
            let hasUnexpectedNumbers = numbers.contains { !($0 >= 1000 && $0 <= 9999) }
            if !hasUnexpectedNumbers {
                let currentYear = calendar.component(.year, from: now)
                let currentMonth = calendar.component(.month, from: now)
                let year = explicitYear ?? (month <= currentMonth ? currentYear : currentYear - 1)
                if let monthStart = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                    return RemoteHistorySectionDate(
                        day: Int(calendar.startOfDay(for: monthStart).timeIntervalSince1970),
                        precision: .month,
                        customLabel: nil
                    )
                }
            }
        }

        // Unknown section text: still import it as an honest, imported row
        // anchored one day older than the previous known section (or roughly a
        // week ago when it is the first section).
        let anchorBase: Date
        if let previousDay {
            anchorBase = calendar.date(byAdding: .day, value: -1,
                                       to: Date(timeIntervalSince1970: TimeInterval(previousDay))) ?? today
        } else {
            anchorBase = calendar.date(byAdding: .day, value: -8, to: today) ?? today
        }
        let normalized = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        return RemoteHistorySectionDate(
            day: Int(calendar.startOfDay(for: anchorBase).timeIntervalSince1970),
            precision: nil,
            customLabel: normalized
        )
    }

    /// Resolves YouTube history's day headings ("Today", "Yesterday",
    /// weekdays, "Dec 16", optionally with a year) to the local start of that
    /// day. YouTube only exposes day-level history dates, not watch times.
    static func historyDayStart(for label: String, now: Date = Date(),
                                calendar: Calendar = .current) -> Int? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let today = calendar.startOfDay(for: now)
        if lower == "today" {
            return Int(today.timeIntervalSince1970)
        }
        if lower == "yesterday" {
            return calendar.date(byAdding: .day, value: -1, to: today)
                .map { Int(calendar.startOfDay(for: $0).timeIntervalSince1970) }
        }
        let weekdays: [String: Int] = [
            "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3,
            "wednesday": 4, "wed": 4, "thursday": 5, "thu": 5, "thur": 5, "thurs": 5,
            "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
        ]
        if let target = weekdays[lower] {
            let current = calendar.component(.weekday, from: today)
            var daysBack = (current - target + 7) % 7
            if daysBack == 0 { daysBack = 7 }
            return calendar.date(byAdding: .day, value: -daysBack, to: today)
                .map { Int(calendar.startOfDay(for: $0).timeIntervalSince1970) }
        }
        let tokens = trimmed
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "." || $0 == "/" || $0 == "-" })
            .map { rawToken -> String in
                let token = rawToken.lowercased()
                guard token.count >= 3 else { return token }
                for suffix in ["st", "nd", "rd", "th"] where token.hasSuffix(suffix) {
                    let numberPart = token.dropLast(2)
                    if !numberPart.isEmpty, numberPart.allSatisfy(\.isNumber) {
                        return String(numberPart)
                    }
                }
                return token
            }
        // Year-first or day-first numeric dates ("2024-12-16", "16/12/2024").
        let dateNumbers = tokens.compactMap(Int.init)
        if dateNumbers.count == 3, !tokens.contains(where: { historyMonths[$0] != nil }) {
            let a = dateNumbers[0], b = dateNumbers[1], c = dateNumbers[2]
            let yearFirst = a >= 1000 && (1...12).contains(b) && (1...31).contains(c)
            let dayFirst = (1...31).contains(a) && (1...12).contains(b) && c >= 1000
            if yearFirst || dayFirst {
                let year = yearFirst ? a : c
                let month = b
                let day = yearFirst ? c : a
                if let raw = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                   calendar.component(.month, from: raw) == month,
                   calendar.component(.day, from: raw) == day {
                    return Int(calendar.startOfDay(for: raw).timeIntervalSince1970)
                }
            }
        }
        guard tokens.count >= 2,
              let monthIndex = tokens.firstIndex(where: { historyMonths[$0] != nil }),
              let month = historyMonths[tokens[monthIndex]] else { return nil }
        let numericTokens = tokens.enumerated().compactMap { index, token -> (Int, Int)? in
            guard index != monthIndex, let value = Int(token) else { return nil }
            return (index, value)
        }
        let explicitYear = numericTokens.first { $0.1 >= 1000 && $0.1 <= 9999 }.map { $0.1 }
        let day = numericTokens.first { $0.1 >= 1 && $0.1 <= 31 && $0.1 != explicitYear }.map { $0.1 }
        guard let day else { return nil }
        let currentYear = calendar.component(.year, from: now)
        let components = DateComponents(year: explicitYear ?? currentYear, month: month, day: day)
        guard let raw = calendar.date(from: components),
              calendar.component(.month, from: raw) == month,
              calendar.component(.day, from: raw) == day else { return nil }
        var resolved = calendar.startOfDay(for: raw)
        if explicitYear == nil, resolved > today,
           let previousYear = calendar.date(byAdding: .year, value: -1, to: resolved) {
            resolved = calendar.startOfDay(for: previousYear)
        }
        return Int(resolved.timeIntervalSince1970)
    }

    private static let historySkippedSections: Set<String> = [
        "frameworkUpdates", "topbar", "header", "engagementPanels", "playerOverlays", "endScreen",
    ]

    private static func walkHistory(_ value: JSONValue, _ continuation: inout String?, _ visit: (VideoItem, JSONValue) -> Void) {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if JSONHelpers.adRenderers.contains(key) { continue }
                switch key {
                case "videoRenderer", "compactVideoRenderer", "gridVideoRenderer", "playlistVideoRenderer":
                    if let video = InnerTubeParser.parseVideoRenderer(child) { visit(video, child) }
                case "tileRenderer":
                    if let video = InnerTubeParser.parseTile(child) { visit(video, child) }
                case "reelItemRenderer":
                    if let video = InnerTubeParser.parseReelItem(child) { visit(video, child) }
                case "lockupViewModel":
                    if case .video(let video)? = InnerTubeParser.parseLockup(child) { visit(video, child) }
                case "nextContinuationData":
                    if let token = child["continuation"]?.stringValue, !token.isEmpty { continuation = token }
                case "continuationItemRenderer":
                    if let token = InnerTubeParser.continuationToken(child), !token.isEmpty { continuation = token }
                case "menu":
                    continue
                default:
                    if historySkippedSections.contains(key) { continue }
                    walkHistory(child, &continuation, visit)
                }
            }
        case .array(let array):
            for child in array { walkHistory(child, &continuation, visit) }
        default:
            break
        }
    }

    /// Exact progress from a `watchEndpoint.startTimeSeconds`, otherwise an
    /// approximate position from the resume-progress bar percentage.
    static func historyPosition(_ video: VideoItem, node: JSONValue) -> (seconds: Double?, precision: Double) {
        for endpoint in node.findAll("watchEndpoint") where endpoint["videoId"]?.stringValue == video.id {
            if let raw = endpoint["startTimeSeconds"]?.doubleValue, raw.isFinite, raw >= 0 {
                if let duration = video.durationSeconds, duration > 0, raw > Double(duration) { break }
                return (raw, 1)
            }
        }
        guard let duration = video.durationSeconds, duration > 0 else { return (nil, 1) }
        let percent = node.find("thumbnailOverlayResumePlaybackRenderer")?["percentDurationWatched"]?.doubleValue
            ?? node.find("thumbnailOverlayProgressBarViewModel")?["startPercent"]?.doubleValue
        guard let percent, (0...100).contains(percent) else { return (nil, 1) }
        return (Double(duration) * percent / 100.0, max(Double(duration) / 100.0, 1))
    }

    /// The account identifier used by the subscriptions record.
    static func accountKey(for info: AccountInfo?) -> String? {
        guard let info else { return nil }
        if let handle = info.handle, !handle.isEmpty { return handle }
        return info.name.isEmpty ? nil : info.name
    }

    // MARK: Watch-history reporting

    /// Which YouTube player/client the watchtime pings imitate. TV reports use
    /// the TVHTML5 OAuth client; browser-session accounts use the web client
    /// with their YouTube cookies.
    enum WatchHistoryClient: Sendable, Equatable {
        case tv
        case web
    }

    /// The base stats URL from the player response with the fields YouTube's
    /// own player adds merged in (existing keys replaced, never repeated).
    static func statsPingURL(base: String, cpn: String, length: Double, elapsed: Double,
                             fields: [(String, String)],
                             client: WatchHistoryClient = .tv,
                             clientVersion: String = InnerTubeClient.webVersion) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        var items = components.queryItems ?? []
        var added: [(String, String)] = [
            ("ver", "2"),
            ("cpn", cpn),
        ]
        switch client {
        case .tv:
            added.append(contentsOf: [
                ("c", "TVHTML5"),
                ("cver", tvPlaybackVersion),
                ("cplayer", "UNIPLAYER"),
                ("cplatform", "TV"),
                ("cos", "Tizen"),
                ("cosver", "2.4.0"),
            ])
        case .web:
            added.append(contentsOf: [
                ("c", "WEB"),
                ("cver", clientVersion),
                ("cplayer", "UNIPLAYER"),
                ("cplatform", "DESKTOP"),
                ("cos", "Windows"),
                ("cosver", "10.0"),
                ("cbr", "Chrome"),
                ("cbrver", "140.0.0.0"),
            ])
        }
        added.append(contentsOf: [
            ("fs", "0"),
            ("volume", "100"),
            ("muted", "0"),
            ("lact", "1200"),
            ("len", String(format: "%.3f", length)),
            ("rt", String(format: "%.3f", elapsed)),
        ])
        added.append(contentsOf: fields)
        for (key, value) in added {
            if let index = items.firstIndex(where: { $0.name == key }) {
                items[index].value = value
                var scan = items.count - 1
                while scan > index {
                    if items[scan].name == key { items.remove(at: scan) }
                    scan -= 1
                }
            } else {
                items.append(URLQueryItem(name: key, value: value))
            }
        }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }

    /// Stats pings use the desktop Chrome profile matching the WEB stats
    /// fields (`cbr`, `cos=Windows`), independent of the API client's Mac UA.
    static let webStatsUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

    /// Extracts the live WEB client version from an embed page's ytcfg.
    static func parseWebClientVersion(_ html: String) -> String? {
        firstMatch(#""INNERTUBE_CLIENT_VERSION"\s*:\s*"(\d+\.\d+(?:\.\d+)*)""#, in: html)
    }

    /// Extracts the player `base.js` URL from an embed page, resolved against
    /// youtube.com and restricted to YouTube's own HTTPS player script path.
    static func parseWebPlayerScriptURL(_ html: String) -> String? {
        guard let raw = firstMatch(#""jsUrl"\s*:\s*"([^"]+)""#, in: html) else { return nil }
        let unescaped = raw.replacingOccurrences(of: "\\/", with: "/")
        guard let url = URL(string: unescaped, relativeTo: URL(string: webOrigin)),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com"),
              url.path.contains("/s/player/"), url.path.hasSuffix("/base.js") else { return nil }
        return url.absoluteString
    }

    /// Extracts `signatureTimestamp:<digits>` from YouTube's player JS.
    static func parseSignatureTimestamp(_ js: String) -> Int? {
        firstMatch(#"signatureTimestamp\s*[:=]\s*(\d+)"#, in: js).flatMap(Int.init)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
