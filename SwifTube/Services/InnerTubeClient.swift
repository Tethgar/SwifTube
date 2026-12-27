import Foundation
import os

enum APIError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case decoding(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "That address could not be opened."
        case .http(let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "YouTube answered with HTTP \(status)." : "YouTube answered with HTTP \(status): \(trimmed.prefix(160))"
        case .decoding(let detail): return "YouTube's answer could not be read: \(detail)"
        case .message(let detail): return detail
        }
    }
}

/// Anonymous Innertube client. Uses the same public web endpoints as youtube.com
/// and the original Stream Tube app.
final class InnerTubeClient: @unchecked Sendable {
    static let shared = InnerTubeClient()

    static let webVersion = "2.20261222.00.00"
    static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    static let videosTabParams = "EgZ2aWRlb3PyBgQKAjoA"
    static let shortsTabParams = "EgZzaG9ydHPyBgUKA5oBAA=="
    static let liveTabParams = "EgdzdHJlYW1z8gYECgJ6AA=="

    private let base = "https://www.youtube.com/youtubei/v1"
    let session: URLSession
    private let localeLock = OSAllocatedUnfairLock(initialState: (language: "en", region: "US"))

    var language: String {
        get { localeLock.withLock { $0.language } }
        set { localeLock.withLock { $0.language = newValue } }
    }

    var region: String {
        get { localeLock.withLock { $0.region } }
        set { localeLock.withLock { $0.region = newValue } }
    }

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpAdditionalHeaders = ["User-Agent": Self.browserUA]
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.urlCache = URLCache.shared
        configuration.requestCachePolicy = .useProtocolCachePolicy
        session = URLSession(configuration: configuration)
    }

    func updateLocale(language: String, region: String) {
        localeLock.withLock { $0 = (language, region) }
    }

    func currentLocale() -> (language: String, region: String) {
        localeLock.withLock { $0 }
    }

    // MARK: - Low-level requests

    static func makeWebContext(language: String, region: String,
                               timeZone: TimeZone = .autoupdatingCurrent) -> [String: Any] {
        var client: [String: Any] = [
            "clientName": "WEB",
            "clientVersion": Self.webVersion,
            "hl": language,
            "gl": region,
        ]
        client.merge(AccountParsing.timeZoneContextFields(timeZone: timeZone)) { _, new in new }
        return ["client": client]
    }

    private func webContext(language: String? = nil) -> [String: Any] {
        let locale = currentLocale()
        return Self.makeWebContext(language: language ?? locale.language, region: locale.region)
    }

    func call(_ endpoint: String, body: sending [String: Any], headers: [String: String] = [:],
              session: URLSession? = nil, language: String? = nil) async throws -> JSONValue {
        var payload = body
        payload["context"] = webContext(language: language)
        var requestHeaders = headers
        if requestHeaders["X-YouTube-Client-Name"] == nil {
            requestHeaders["X-YouTube-Client-Name"] = "1"
            requestHeaders["X-YouTube-Client-Version"] = Self.webVersion
        }
        requestHeaders["Origin"] = requestHeaders["Origin"] ?? "https://www.youtube.com"
        return try await post(endpoint: endpoint, payload: payload, headers: requestHeaders,
                              session: session ?? self.session)
    }

    func post(endpoint: String, payload: sending [String: Any], headers: [String: String], session: URLSession? = nil) async throws -> JSONValue {
        guard let url = URL(string: "\(base)/\(endpoint)?prettyPrint=false") else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await (session ?? self.session).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.message("No response from YouTube.") }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        do {
            return try JSONValue.parse(data)
        } catch {
            throw APIError.decoding(error.localizedDescription)
        }
    }

    func getText(_ urlString: String, headers: [String: String] = [:], session: URLSession? = nil) async throws -> String {
        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await (session ?? self.session).data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func getJSON(_ urlString: String) async throws -> JSONValue {
        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONValue.parse(data)
    }

    // MARK: - Search & suggestions

    func search(_ query: String, filter: SearchFilter = SearchFilter()) async throws -> FeedPage {
        var body: [String: Any] = ["query": query]
        if let params = filter.encode() { body["params"] = params }
        let response = try await call("search", body: body)
        return InnerTubeParser.collectItems(response)
    }

    func searchContinue(_ token: String) async throws -> FeedPage {
        let response = try await call("search", body: ["continuation": token])
        var page = InnerTubeParser.collectItems(response)
        // Search continuations arrive as append commands, which collectItems skips.
        for command in response["onResponseReceivedCommands"]?.arrayValue ?? [] {
            guard let items = command.pointer("/appendContinuationItemsAction/continuationItems") else { continue }
            let appended = InnerTubeParser.collectItems(.object(["contents": items]))
            page.items.append(contentsOf: appended.items)
            if let next = appended.continuation { page.continuation = next }
        }
        return page
    }

    func suggestions(_ query: String) async throws -> [String] {
        let locale = currentLocale()
        var ytComponents = URLComponents(string: "https://suggestqueries-clients6.youtube.com/complete/search")
        ytComponents?.queryItems = [
            URLQueryItem(name: "client", value: "youtube"),
            URLQueryItem(name: "ds", value: "yt"),
            URLQueryItem(name: "hl", value: locale.language),
            URLQueryItem(name: "gl", value: locale.region),
            URLQueryItem(name: "q", value: query),
        ]
        if let ytURL = ytComponents?.url?.absoluteString,
           let text = try? await getText(ytURL),
           let list = Self.parseSuggestionsJSONP(text), !list.isEmpty {
            return list
        }
        var fallbackComponents = URLComponents(string: "https://suggestqueries.google.com/complete/search")
        fallbackComponents?.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "ds", value: "yt"),
            URLQueryItem(name: "hl", value: locale.language),
            URLQueryItem(name: "gl", value: locale.region),
            URLQueryItem(name: "q", value: query),
        ]
        guard let fallback = fallbackComponents?.url?.absoluteString else { throw APIError.invalidURL }
        let value = try await getJSON(fallback)
        return value[1]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    static func parseSuggestionsJSONP(_ text: String) -> [String]? {
        guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close else { return nil }
        let inner = String(text[text.index(after: open)..<close])
        guard let data = inner.data(using: .utf8), let value = try? JSONValue.parse(data) else { return nil }
        return value[1]?.arrayValue?.compactMap { entry in
            entry[0]?.stringValue ?? entry.stringValue
        }
    }

    // MARK: - Browse

    func browse(_ browseID: String, params: String? = nil) async throws -> JSONValue {
        var body: [String: Any] = ["browseId": browseID]
        if let params { body["params"] = params }
        return try await call("browse", body: body)
    }

    func browseContinue(_ token: String) async throws -> FeedPage {
        let response = try await call("browse", body: ["continuation": token])
        return InnerTubeParser.collectItems(response)
    }

    func explore(channelID: String) async throws -> FeedPage {
        let response = try await browse(channelID)
        return InnerTubeParser.collectItems(response)
    }

    func channel(_ channelID: String, tabParams: String? = nil) async throws -> ChannelPage {
        let response = try await browse(channelID, params: tabParams)
        return InnerTubeParser.parseChannelPage(response, channelID: channelID)
    }

    func playlist(_ playlistID: String) async throws -> PlaylistPage {
        let response = try await browse("VL\(playlistID)")
        return InnerTubeParser.parsePlaylistPage(response, playlistID: playlistID)
    }

    func playlistContinue(_ token: String) async throws -> (videos: [VideoItem], continuation: String?) {
        let page = try await browseContinue(token)
        return (page.items.compactMap(\.video), page.continuation)
    }

    // MARK: - Resolve URLs

    func resolveURL(_ url: String) async throws -> InnerTubeParser.ResolvedURL {
        let response = try await call("navigation/resolve_url", body: ["url": url])
        guard let endpoint = response["endpoint"] else { throw APIError.message("That YouTube link could not be resolved.") }
        if let browse = endpoint.pointer("/browseEndpoint/browseId")?.stringValue {
            if browse.hasPrefix("VL") { return .playlist(String(browse.dropFirst(2))) }
            return .channel(browse)
        }
        if let video = endpoint.pointer("/watchEndpoint/videoId")?.stringValue {
            if let playlist = endpoint.pointer("/watchEndpoint/playlistId")?.stringValue, JSONHelpers.isBrowseID(playlist) {
                return .videoInPlaylist(videoID: video, playlistID: playlist)
            }
            return .video(video)
        }
        throw APIError.message("That YouTube link is not a video, channel or playlist.")
    }

    // MARK: - Watch page, related, comments

    func watchNext(videoID: String, playlistID: String? = nil, includeChannelFallback: Bool = false) async throws -> WatchInfo {
        var body: [String: Any] = ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]
        if let playlistID { body["playlistId"] = playlistID }
        let response = try await call("next", body: body)
        var info = InnerTubeParser.parseWatchInfo(response, videoID: videoID, requestedPlaylistID: playlistID)
        if includeChannelFallback, info.related.isEmpty, !info.channel.id.isEmpty {
            if let uploads = try? await channel(info.channel.id, tabParams: Self.videosTabParams) {
                info.related = uploads.page.items.compactMap(\.video).filter { $0.id != videoID }
            }
        }
        return info
    }

    func relatedContinue(_ token: String) async throws -> FeedPage {
        let response = try await call("next", body: ["continuation": token])
        return InnerTubeParser.collectItems(response)
    }

    func comments(_ token: String) async throws -> CommentPage {
        let response = try await call("next", body: ["continuation": token])
        return InnerTubeParser.parseComments(response)
    }

    // MARK: - Shorts

    func shortsFeed(
        token: String? = nil,
        seed: String? = nil,
        authorizedCall: (@Sendable (String, sending [String: Any]) async throws -> JSONValue)? = nil
    ) async throws -> (items: [VideoItem], continuation: String?) {
        let personal = authorizedCall != nil
        func request(_ endpoint: String, _ body: sending [String: Any]) async throws -> JSONValue {
            if let authorizedCall { return try await authorizedCall(endpoint, body) }
            return try await call(endpoint, body: body)
        }

        var sequence: String
        if let token, !token.isEmpty {
            sequence = token
        } else if let seed, !seed.isEmpty, !personal {
            // protobuf { 1: seed }, base64url encoded
            var bytes: [UInt8] = [0x0a, UInt8(min(seed.utf8.count, 127))]
            bytes.append(contentsOf: Array(seed.utf8.prefix(127)))
            sequence = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        } else {
            let response = try await request("reel/reel_item_watch", [
                "params": "CA8%3D", "disablePlayerResponse": true, "inputType": "REEL_WATCH_INPUT_TYPE_SEEDLESS",
            ])
            guard let seedContinuation = response["sequenceContinuation"]?.stringValue else {
                throw APIError.message("YouTube did not return a Shorts sequence.")
            }
            if let first = response.pointer("/replacementEndpoint/reelWatchEndpoint/videoId")?.stringValue, !first.isEmpty {
                let item = VideoItem(id: first, thumbnail: "https://i.ytimg.com/vi/\(first)/oar2.jpg", isShort: true)
                return ([item], seedContinuation)
            }
            sequence = seedContinuation
        }

        let response = try await request("reel/reel_watch_sequence", ["sequenceParams": sequence])
        var seen = Set<String>()
        var items: [VideoItem] = []
        for entry in response["entries"]?.arrayValue ?? [] {
            guard let id = entry.pointer("/command/reelWatchEndpoint/videoId")?.stringValue, seen.insert(id).inserted else { continue }
            items.append(VideoItem(id: id, thumbnail: "https://i.ytimg.com/vi/\(id)/oar2.jpg", isShort: true))
        }
        let continuation = response.pointer("/continuationEndpoint/continuationCommand/token")?.stringValue
        return (items, continuation)
    }
}
