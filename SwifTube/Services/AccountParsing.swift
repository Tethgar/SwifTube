import CryptoKit
import Foundation

// MARK: - Account models

struct AccountInfo: Codable, Hashable, Sendable {
    var name: String
    var handle: String?
    var avatar: String?
}

/// A saved Google sign-in (TV OAuth grant + profile). Stored locally on disk.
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
}

struct RemoteHistoryPage: Sendable {
    var entries: [RemoteHistoryEntry] = []
    var continuation: String?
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

    // MARK: Browser sign-in

    static let webOrigin = "https://www.youtube.com"

    /// A browser session is signed in when YouTube's auth cookies are present.
    static func hasBrowserLogin(_ cookies: [String: String]) -> Bool {
        let hasAuth = !(cookies["SAPISID"] ?? "").isEmpty || !(cookies["__Secure-3PAPISID"] ?? "").isEmpty
        let hasSession = !(cookies["SID"] ?? "").isEmpty || !(cookies["__Secure-3PSID"] ?? "").isEmpty
        return hasAuth && hasSession
    }

    static func cookieHeader(_ cookies: [String: String]) -> String {
        cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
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
            if value == nil, name == "SAPISID" { value = cookies["__Secure-3PAPISID"] }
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

    static func parseHistoryPage(_ response: JSONValue) -> RemoteHistoryPage {
        var page = RemoteHistoryPage()
        var continuation: String?
        var seen = Set<String>()
        func collect(_ root: JSONValue) {
            walkHistory(root, &continuation) { item, node in
                guard seen.insert(item.id).inserted else { return }
                let (position, precision) = historyPosition(item, node: node)
                page.entries.append(RemoteHistoryEntry(
                    video: item,
                    progress: position,
                    progressPrecision: precision,
                    removalToken: JSONHelpers.feedbackToken(node, icons: ["DELETE", "REMOVE_FROM_HISTORY"])
                ))
            }
        }
        collect(response)
        // Continuations on history can arrive as append/reload commands.
        for command in response["onResponseReceivedCommands"]?.arrayValue ?? [] {
            if let items = command.pointer("/appendContinuationItemsAction/continuationItems")
                ?? command.pointer("/reloadContinuationItemsCommand/continuationItems") {
                collect(.object(["items": items]))
            }
        }
        page.continuation = continuation
        return page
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

    /// The base stats URL from the TV player response with the fields
    /// YouTube's own player adds merged in (existing keys replaced, never repeated).
    static func statsPingURL(base: String, cpn: String, length: Double, elapsed: Double,
                             fields: [(String, String)]) -> URL? {
        let parts = base.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts.first ?? "")
        var pairs: [(String, String)] = []
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") where !pair.isEmpty {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                pairs.append((String(kv[0]), kv.count > 1 ? String(kv[1]) : ""))
            }
        }
        var added: [(String, String)] = [
            ("ver", "2"),
            ("cpn", cpn),
            ("c", "TVHTML5"),
            ("cver", tvPlaybackVersion),
            ("cplayer", "UNIPLAYER"),
            ("cplatform", "TV"),
            ("cos", "Tizen"),
            ("cosver", "2.4.0"),
            ("fs", "0"),
            ("volume", "100"),
            ("muted", "0"),
            ("lact", "1200"),
            ("len", String(format: "%.3f", length)),
            ("rt", String(format: "%.3f", elapsed)),
        ]
        added.append(contentsOf: fields)
        for (key, value) in added {
            if let index = pairs.firstIndex(where: { $0.0 == key }) {
                pairs[index].1 = value
            } else {
                pairs.append((key, value))
            }
        }
        let query = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        return URL(string: query.isEmpty ? path : "\(path)?\(query)")
    }
}
