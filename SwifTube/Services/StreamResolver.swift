import Foundation
import os

/// Pure helpers for the signed-in yt-dlp playback fallback.
enum YtDlpStreamOutput {
    static func cookieFileContents(cookies: [String: String]) -> String {
        var text = "# Netscape HTTP Cookie File\n"
        for (name, value) in cookies.sorted(by: { $0.key < $1.key }) {
            text += ".youtube.com\tTRUE\t/\tTRUE\t2147483647\t\(name)\t\(value)\n"
        }
        return text
    }

    static func writeCookieFile(cookies: [String: String], in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = directory.appendingPathComponent("swiftube-cookies-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(
            atPath: url.path, contents: Data(cookieFileContents(cookies: cookies).utf8),
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw APIError.message("Signed in (yt-dlp): could not prepare session cookies")
        }
        return url
    }

    static func arguments(cookiePath: String, videoID: String) -> [String] {
        [
            "--cookies", cookiePath,
            "--no-warnings", "--no-playlist", "--no-color",
            "-f", "b[ext=mp4][vcodec^=avc1]/b[ext=mp4]/b",
            "--print", "%(width)s", "--print", "%(height)s", "--print", "%(fps)s", "--print", "%(url)s",
            "https://www.youtube.com/watch?v=\(videoID)",
        ]
    }

    static func parse(_ output: String) -> (url: String, width: Int, height: Int, fps: Int)? {
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let url = lines.first(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }),
              !url.isEmpty else { return nil }
        let width = !lines.isEmpty ? Int(lines[0]) ?? 0 : 0
        let height = lines.count > 1 ? Int(lines[1]) ?? 0 : 0
        let fps = lines.count > 2 ? Int(Double(lines[2]).map { $0.rounded() } ?? 0) : 0
        return (url, width, height, fps)
    }
}

/// Resolves a video to a playable HLS manifest using YouTube's Apple clients
/// (visionOS first, then iOS). AVPlayer plays these manifests natively with
/// adaptive quality, separate audio renditions and live streams.
final class StreamResolver: @unchecked Sendable {
    static let shared = StreamResolver()

    private static let visionVersion = "1.02"
    private static let visionUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let iosVersion = "20.10.4"
    private static let iosUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let androidVersion = "20.10.38"
    private static let androidUA = "com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip"

    private let session: URLSession
    private struct VisitorState: Sendable {
        var web: String?
        var ios: String?
    }

    private let cache = StreamCache()
    private let visitorLock = OSAllocatedUnfairLock(initialState: VisitorState())
    private var language = "en"
    private var region = "US"

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        session = URLSession(configuration: configuration)
    }

    func updateLocale(language: String, region: String) {
        self.language = language
        self.region = region
    }

    struct PlayerClient {
        var label: String
        var source: String
        var clientName: String
        var clientVersion: String
        var clientID: String
        var userAgent: String
        var baseClient: [String: Any]
        var usesVisitor: Bool
    }

    private static let visionClient = PlayerClient(
        label: "visionOS", source: "visionos", clientName: "VISIONOS", clientVersion: visionVersion,
        clientID: "101", userAgent: visionUA,
        baseClient: [
            "clientName": "VISIONOS", "clientVersion": visionVersion, "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471",
        ],
        usesVisitor: true
    )

    private static let iosClient = PlayerClient(
        label: "iOS", source: "ios", clientName: "IOS", clientVersion: iosVersion,
        clientID: "5", userAgent: iosUA,
        baseClient: [
            "clientName": "IOS", "clientVersion": iosVersion, "deviceMake": "Apple",
            "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82",
        ],
        usesVisitor: false
    )

    // MARK: - Public API

    func resolve(videoID: String, auth: PlaybackAuth? = nil, ytDlpPath: String? = nil) async throws -> StreamInfo {
        if let cached = await cache.get(videoID) { return cached }

        var errors: [String] = []
        var attempts: [(String, () async throws -> StreamInfo)] = [
            ("visionOS", { try await self.hlsClient(videoID: videoID, client: Self.visionClient) }),
            ("iOS", { try await self.hlsClient(videoID: videoID, client: Self.iosClient) }),
        ]
        // Signed-in accounts play videos that refuse anonymous callers (age
        // checks, "confirm you're not a bot") through their own session.
        if let auth {
            switch auth {
            case .browser(let cookies):
                if let ytDlpPath {
                    attempts.append(("Signed in (yt-dlp)", {
                        try await self.signedInYtDlpClient(videoID: videoID, cookies: cookies, executable: ytDlpPath)
                    }))
                }
            case .tv(let token):
                attempts.append(("TV", {
                    try await self.signedInTVClient(videoID: videoID, token: token)
                }))
            }
        }
        attempts.append(("Android", { try await self.androidClient(videoID: videoID) }))
        for (label, attempt) in attempts {
            do {
                let info = try await attempt()
                await cache.put(videoID, info: info)
                return info
            } catch {
                errors.append("\(label): \(error.localizedDescription)")
            }
        }
        throw APIError.message("Could not find a playable stream.\n" + errors.joined(separator: "\n"))
    }

    // MARK: - Apple HLS clients

    private func fetchVisitorID() async -> String? {
        if let cached = visitorLock.withLock({ $0.web }) { return cached }
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": InnerTubeClient.webVersion, "hl": "en", "gl": "US"]],
        ]
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(InnerTubeClient.browserUA, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await session.data(for: request),
              let json = try? JSONValue.parse(data),
              let visitor = json.pointer("/responseContext/visitorData")?.stringValue else { return nil }
        visitorLock.withLock { $0.web = visitor }
        return visitor
    }

    private func playerCall(client: PlayerClient, visitorID: String?, videoID: String) async throws -> JSONValue {
        var clientContext = client.baseClient
        clientContext["userAgent"] = client.userAgent
        clientContext["hl"] = language
        clientContext["gl"] = region
        if let visitorID, !visitorID.isEmpty { clientContext["visitorData"] = visitorID }
        let payload: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": clientContext],
        ]
        var headers = [
            "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": client.clientID,
            "X-YouTube-Client-Version": client.clientVersion,
            "Origin": "https://www.youtube.com",
        ]
        if let visitorID, !visitorID.isEmpty { headers["X-Goog-Visitor-Id"] = visitorID }
        let response = try await InnerTubeClient.shared.post(
            endpoint: "player", payload: payload, headers: headers, session: session
        )
        if let error = Self.playabilityError(response, label: client.label) { throw error }
        return response
    }

    private func hlsClient(videoID: String, client: PlayerClient) async throws -> StreamInfo {
        var response: JSONValue?
        if client.usesVisitor {
            let visitor = await fetchVisitorID() ?? ""
            response = try await playerCall(client: client, visitorID: visitor, videoID: videoID)
        } else {
            var kept = visitorLock.withLock { $0.ios } ?? ""
            for attempt in 0..<4 {
                let visitor = attempt % 2 == 0 ? kept : ""
                let candidate = try await playerCall(client: client, visitorID: visitor, videoID: videoID)
                response = candidate
                if candidate.pointer("/streamingData/hlsManifestUrl")?.stringValue != nil {
                    if visitor.isEmpty, let newVisitor = candidate.pointer("/responseContext/visitorData")?.stringValue {
                        visitorLock.withLock { $0.ios = newVisitor }
                    }
                    break
                }
                if !kept.isEmpty, attempt >= 2 {
                    visitorLock.withLock { $0.ios = nil }
                    kept = ""
                }
            }
        }
        guard let response else { throw APIError.message("\(client.label): no player response") }
        return try await hlsStreamInfo(
            from: response, videoID: videoID, label: client.label,
            userAgent: client.userAgent, source: client.source
        )
    }

    private func hlsStreamInfo(from response: JSONValue, videoID: String, label: String,
                               userAgent: String, source: String) async throws -> StreamInfo {
        guard let hlsURL = response.pointer("/streamingData/hlsManifestUrl")?.stringValue,
              !hlsURL.isEmpty else {
            throw APIError.message("\(label): no HLS manifest")
        }
        let details = Self.playerDetails(from: response, fallbackID: videoID)
        let master = try await fetchMaster(hlsURL, userAgent: userAgent)
        let variants = Self.parseVariants(master, masterURL: hlsURL)
        guard !variants.isEmpty || isLiveManifest(master) else {
            throw APIError.message("\(label): empty HLS manifest")
        }
        return StreamInfo(
            videoID: videoID,
            title: details.title,
            author: details.author,
            channelID: details.channelID,
            lengthSeconds: details.lengthSeconds,
            description: details.description,
            isLive: details.isLive,
            hlsURL: hlsURL,
            variants: variants,
            captions: details.captions,
            originalLanguage: details.originalLanguage,
            source: source
        )
    }

    // MARK: - Signed-in clients

    /// Browser-sign-in fallback. YouTube refuses age-restricted videos to
    /// anonymous callers, and its Apple clients do not accept website cookies.
    /// yt-dlp can use the same browser cookies to solve the player challenge and
    /// hand back a direct muxed MP4 URL that AVPlayer opens. The cookie file is
    /// temporary, private to this process, and removed as soon as it returns.
    private func signedInYtDlpClient(videoID: String, cookies: [String: String], executable: String) async throws -> StreamInfo {
        let label = "Signed in (yt-dlp)"
        let cookieURL = try YtDlpStreamOutput.writeCookieFile(cookies: cookies)
        defer { try? FileManager.default.removeItem(at: cookieURL) }

        let output = try await runProcess(
            executable: executable,
            arguments: YtDlpStreamOutput.arguments(cookiePath: cookieURL.path, videoID: videoID),
            label: label
        )
        guard let parsed = YtDlpStreamOutput.parse(output) else {
            throw APIError.message("\(label): no playable stream returned")
        }
        let quality = Self.qualityClass(width: parsed.width, height: parsed.height)
        let variant = VideoVariant(
            url: parsed.url, width: parsed.width, height: parsed.height, fps: parsed.fps,
            bandwidth: 0, codecs: "avc1", label: "\(quality)p", isHDR: false
        )
        return StreamInfo(
            videoID: videoID, title: "", author: "", channelID: "",
            lengthSeconds: 0, description: "", isLive: false,
            hlsURL: parsed.url, variants: [variant], captions: [], originalLanguage: nil,
            source: "yt-dlp-account"
        )
    }

    private static func readAll(_ pipe: Pipe) -> Data {
        var data = Data()
        let handle = pipe.fileHandleForReading
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 65_536)
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data
    }

    /// Runs yt-dlp while draining both pipes concurrently, with a bounded
    /// timeout and cancellation: navigating away terminates the child instead
    /// of leaving it holding the temporary cookie file.
    private func runProcess(executable: String, arguments: [String], label: String,
                            timeout: TimeInterval = 30) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let termination = ProcessTerminationWaiter()
        process.terminationHandler = { finished in
            termination.complete(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            throw APIError.message("\(label): \(error.localizedDescription)")
        }
        let outputReader = Task.detached { Self.readAll(outputPipe) }
        let errorReader = Task.detached { Self.readAll(errorPipe) }
        let handle = ProcessTerminateHandle(process)
        do {
            let status = try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Int32.self) { group in
                    group.addTask { await termination.wait() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(timeout))
                        handle.terminate()
                        throw APIError.message("\(label): timed out")
                    }
                    guard let status = try await group.next() else {
                        throw APIError.message("\(label): no exit status")
                    }
                    group.cancelAll()
                    if Task.isCancelled { throw CancellationError() }
                    return status
                }
            } onCancel: {
                handle.terminate()
            }
            let outputData = await outputReader.value
            let errorData = await errorReader.value
            if status == 0 {
                return String(data: outputData, encoding: .utf8) ?? ""
            }
            let errorText = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = errorText.isEmpty
                ? "yt-dlp exited with status \(status)"
                : String(errorText.prefix(300))
            throw APIError.message("\(label): \(detail)")
        } catch {
            handle.terminate()
            throw error
        }
    }

    /// TV device sign-ins authenticate the TVHTML5 player with a bearer token.
    /// It is the client that accepts the TV grant; its response may carry an
    /// HLS manifest or a muxed format that AVPlayer can open directly.
    private func signedInTVClient(videoID: String, token: String) async throws -> StreamInfo {
        let label = "TV"
        let version = AccountParsing.tvPlaybackVersion
        let userAgent = AccountParsing.tvPlaybackUserAgent
        let payload: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": [
                "clientName": "TVHTML5", "clientVersion": version,
                "deviceMake": "Samsung", "deviceModel": "UKS9800",
                "osName": "Tizen", "osVersion": "2.4.0", "userAgent": userAgent,
                "hl": language, "gl": region,
            ]],
        ]
        let headers = [
            "User-Agent": userAgent,
            "Authorization": "Bearer \(token)",
            "X-YouTube-Client-Name": "7",
            "X-YouTube-Client-Version": version,
            "Origin": "https://www.youtube.com",
        ]
        let response = try await InnerTubeClient.shared.post(
            endpoint: "player", payload: payload, headers: headers, session: session
        )
        if let error = Self.playabilityError(response, label: label) { throw error }
        if response.pointer("/streamingData/hlsManifestUrl")?.stringValue != nil {
            return try await hlsStreamInfo(
                from: response, videoID: videoID, label: label,
                userAgent: userAgent, source: "tv-account"
            )
        }
        let details = Self.playerDetails(from: response, fallbackID: videoID)
        var best: (url: String, width: Int, height: Int, fps: Int, bitrate: Int)?
        for format in response.pointer("/streamingData/formats")?.arrayValue ?? [] {
            guard let url = format["url"]?.stringValue, !url.isEmpty else { continue }
            guard (format["mimeType"]?.stringValue ?? "").contains("mp4") else { continue }
            let height = format["height"]?.intValue ?? 0
            let bitrate = format["bitrate"]?.intValue ?? 0
            let candidate = (url, format["width"]?.intValue ?? 0, height,
                             format["fps"]?.intValue ?? 0, bitrate)
            if let current = best {
                if (candidate.2, candidate.4) > (current.height, current.bitrate) { best = candidate }
            } else {
                best = candidate
            }
        }
        guard let best else { throw APIError.message("\(label): no playable format") }
        let quality = Self.qualityClass(width: best.width, height: best.height)
        let variant = VideoVariant(
            url: best.url, width: best.width, height: best.height, fps: best.fps,
            bandwidth: best.bitrate, codecs: "avc1", label: "\(quality)p", isHDR: false
        )
        return StreamInfo(
            videoID: videoID, title: details.title, author: details.author,
            channelID: details.channelID, lengthSeconds: details.lengthSeconds,
            description: details.description, isLive: details.isLive,
            hlsURL: best.url, variants: [variant], captions: details.captions,
            originalLanguage: details.originalLanguage, source: "tv-account"
        )
    }

    private func fetchMaster(_ urlString: String, userAgent: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode, "HLS manifest")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func isLiveManifest(_ master: String) -> Bool {
        master.contains("#EXT-X-STREAM-INF") || master.contains("#EXT-X-TARGETDURATION")
    }

    // MARK: - Android fallback (progressive muxed file)

    private func androidClient(videoID: String) async throws -> StreamInfo {
        let visitor = await fetchVisitorID() ?? ""
        let payload: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": [
                "clientName": "ANDROID", "clientVersion": Self.androidVersion, "androidSdkVersion": 30,
                "osName": "Android", "osVersion": "11", "hl": language, "gl": region, "visitorData": visitor,
            ]],
        ]
        let headers = [
            "User-Agent": Self.androidUA, "X-YouTube-Client-Name": "3", "X-YouTube-Client-Version": Self.androidVersion,
            "X-Goog-Visitor-Id": visitor,
        ]
        let response = try await InnerTubeClient.shared.post(endpoint: "player", payload: payload, headers: headers, session: session)
        if let error = Self.playabilityError(response, label: "Android") { throw error }
        let details = Self.playerDetails(from: response, fallbackID: videoID)
        let formats = response.pointer("/streamingData/formats")?.arrayValue ?? []
        var best: (url: String, width: Int, height: Int, fps: Int, bitrate: Int, mime: String)?
        for format in formats {
            guard let url = format["url"]?.stringValue, !url.isEmpty else { continue }
            let mime = format["mimeType"]?.stringValue ?? ""
            guard mime.contains("mp4") else { continue }
            let height = format["height"]?.intValue ?? 0
            let bitrate = format["bitrate"]?.intValue ?? 0
            if let current = best {
                if (height, bitrate) > (current.height, current.bitrate) {
                    best = (url, format["width"]?.intValue ?? 0, height, format["fps"]?.intValue ?? 0, bitrate, mime)
                }
            } else {
                best = (url, format["width"]?.intValue ?? 0, height, format["fps"]?.intValue ?? 0, bitrate, mime)
            }
        }
        guard let best else { throw APIError.message("Android: no playable muxed format") }
        let label = "\(Self.qualityClass(width: best.width, height: best.height))p"
        let variant = VideoVariant(
            url: best.url, width: best.width, height: best.height, fps: best.fps, bandwidth: best.bitrate,
            codecs: "avc1", label: label, isHDR: false
        )
        return StreamInfo(
            videoID: videoID, title: details.title, author: details.author, channelID: details.channelID,
            lengthSeconds: details.lengthSeconds, description: details.description, isLive: details.isLive,
            hlsURL: best.url, variants: [variant], captions: details.captions,
            originalLanguage: details.originalLanguage, source: "android"
        )
    }

    // MARK: - Parser helpers

    private static func playabilityError(_ response: JSONValue, label: String?) -> APIError? {
        let status = response.pointer("/playabilityStatus/status")?.stringValue ?? ""
        if status == "OK" { return nil }
        let reason = response.pointer("/playabilityStatus/reason")?.stringValue ?? ""
        let detail: String
        if reason.isEmpty { detail = status }
        else if status.isEmpty || reason.caseInsensitiveCompare(status) == .orderedSame { detail = reason }
        else { detail = "\(reason) (\(status))" }
        if let label { return .message("\(label): \(detail)") }
        return .message(detail)
    }

    struct PlayerDetails {
        var title = ""
        var author = ""
        var channelID = ""
        var lengthSeconds = 0
        var description = ""
        var isLive = false
        var captions: [CaptionTrack] = []
        var originalLanguage: String?
    }

    static func playerDetails(from response: JSONValue, fallbackID: String) -> PlayerDetails {
        let details = response["videoDetails"] ?? .null
        var out = PlayerDetails()
        out.title = details["title"]?.stringValue ?? ""
        out.author = details["author"]?.stringValue ?? ""
        out.channelID = details["channelId"]?.stringValue ?? ""
        out.lengthSeconds = Int(details["lengthSeconds"]?.stringValue ?? "") ?? details["lengthSeconds"]?.intValue ?? 0
        out.description = details["shortDescription"]?.stringValue ?? ""
        out.isLive = details["isLive"]?.boolValue ?? false
        var seen = Set<String>()
        for track in response.pointer("/captions/playerCaptionsTracklistRenderer/captionTracks")?.arrayValue ?? [] {
            guard var base = track["baseUrl"]?.stringValue, !base.isEmpty else { continue }
            let lang = track["languageCode"]?.stringValue ?? ""
            if let range = base.range(of: "&fmt=srv3") { base.removeSubrange(range) }
            let name = track["name"]?.text ?? lang
            let auto = track["kind"]?.stringValue == "asr"
            let id = "\(lang)-\(name)-\(auto)"
            guard seen.insert(id).inserted else { continue }
            out.captions.append(CaptionTrack(lang: lang, name: name, url: base + "&fmt=vtt", auto: auto))
        }
        if out.captions.isEmpty {
            out.originalLanguage = nil
        }
        return out
    }

    static func qualityClass(width: Int, height: Int) -> Int {
        let ladder = [144, 240, 360, 480, 720, 1080, 1440, 2160, 4320]
        let short = min(width, height)
        let long = max(width, height)
        let equivalent = width == 0 ? height : max(short, long * 9 / 16)
        return ladder.min { abs($0 - equivalent) < abs($1 - equivalent) } ?? equivalent
    }

    static func isHDRCodecs(_ codecs: String) -> Bool {
        codecs.lowercased().split(separator: ",").contains { raw in
            let c = raw.trimmingCharacters(in: .whitespaces)
            if c.hasPrefix("vp9.2") || c.hasPrefix("vp09.02") { return true }
            if c.hasPrefix("av01") {
                let parts = c.split(separator: ".", omittingEmptySubsequences: false)
                return parts.count > 3 && parts[3] == "10"
            }
            return false
        }
    }

    private static func attribute(_ line: String, _ key: String) -> String? {
        guard let range = line.range(of: "\(key)=") else { return nil }
        var rest = line[range.upperBound...]
        if rest.hasPrefix("\"") {
            rest = rest.dropFirst()
            return String(rest.prefix { $0 != "\"" })
        }
        return String(rest.prefix { $0 != "," })
    }

    /// Parses the variants of an HLS master playlist, keeping one entry per
    /// quality (preferring SDR, then the higher bitrate).
    static func parseVariants(_ master: String, masterURL: String) -> [VideoVariant] {
        var lines = master.components(separatedBy: .newlines)[...]
        var out: [VideoVariant] = []
        while let line = lines.popFirst() {
            guard line.hasPrefix("#EXT-X-STREAM-INF") else { continue }
            guard let rawURL = lines.popFirst() else { break }
            let urlString = rawURL.trimmingCharacters(in: .whitespaces)
            guard !urlString.isEmpty, !urlString.hasPrefix("#") else { continue }
            let resolved: String
            if let base = URL(string: masterURL), let url = URL(string: urlString, relativeTo: base) {
                resolved = url.absoluteString
            } else {
                resolved = urlString
            }
            let resolution = attribute(line, "RESOLUTION") ?? ""
            let parts = resolution.split(separator: "x")
            let width = parts.count == 2 ? Int(parts[0]) ?? 0 : 0
            let height = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
            let fps = Int(Double(attribute(line, "FRAME-RATE") ?? "") ?? 0)
            let bandwidth = Int(attribute(line, "BANDWIDTH") ?? "") ?? 0
            let codecs = attribute(line, "CODECS") ?? ""
            let quality = qualityClass(width: width, height: height)
            let variant = VideoVariant(
                url: resolved, width: width, height: height, fps: fps, bandwidth: bandwidth,
                codecs: codecs, label: "\(quality)p\(fps > 30 ? "\(fps)" : "")",
                isHDR: isHDRCodecs(codecs)
            )
            if let index = out.firstIndex(where: { qualityClass(width: $0.width, height: $0.height) == quality && $0.fps == fps }) {
                let old = out[index]
                let newIsBetter: Bool
                if variant.isHDR != old.isHDR {
                    newIsBetter = !variant.isHDR
                } else {
                    newIsBetter = variant.bandwidth > old.bandwidth
                }
                if newIsBetter { out[index] = variant }
            } else {
                out.append(variant)
            }
        }
        return out.sorted {
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.fps != $1.fps { return $0.fps > $1.fps }
            return $0.bandwidth > $1.bandwidth
        }
    }
}

private final class ProcessTerminationWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    func complete(_ status: Int32) {
        lock.lock()
        guard self.status == nil else { lock.unlock(); return }
        self.status = status
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume(returning: status) }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let status {
                lock.unlock()
                continuation.resume(returning: status)
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

private final class ProcessTerminateHandle: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }

    func terminate() {
        if process.isRunning { process.terminate() }
    }
}

/// Thread-safe stream cache with a four-hour TTL (live manifests are never cached).
actor StreamCache {
    private var entries: [String: (info: StreamInfo, date: Date)] = [:]
    private var order: [String] = []
    private let ttl: TimeInterval
    private let maxEntries: Int

    init(ttl: TimeInterval = 4 * 3600, maxEntries: Int = 128) {
        self.ttl = ttl
        self.maxEntries = max(1, maxEntries)
    }

    func get(_ videoID: String) -> StreamInfo? {
        guard let entry = entries[videoID] else { return nil }
        guard !entry.info.isLive, Date().timeIntervalSince(entry.date) < ttl else {
            entries.removeValue(forKey: videoID)
            order.removeAll { $0 == videoID }
            return nil
        }
        return entry.info
    }

    func put(_ videoID: String, info: StreamInfo) {
        guard !info.isLive else { return }
        let now = Date()
        let cutoff = now.addingTimeInterval(-ttl)
        if entries.count > 0 {
            let expired = entries.filter { $0.value.date <= cutoff }.map { $0.key }
            for id in expired { entries.removeValue(forKey: id) }
            if !expired.isEmpty {
                let expiredSet = Set(expired)
                order.removeAll { expiredSet.contains($0) }
            }
        }
        if entries[videoID] != nil {
            order.removeAll { $0 == videoID }
        }
        entries[videoID] = (info, now)
        order.append(videoID)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}
