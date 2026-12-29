import AVFoundation
import CryptoKit
import Darwin
import Foundation
import VideoToolbox
import os

/// Pure helpers for the signed-in yt-dlp playback fallback.
enum YtDlpStreamOutput {
    static func cookieFileContents(cookies: [String: String]) -> String {
        var text = "# Netscape HTTP Cookie File\n"
        for (name, value) in cookies.sorted(by: { $0.key < $1.key }) {
            let isClean = { (s: String) in
                !s.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == "\0" })
            }
            guard !name.isEmpty, isClean(name), isClean(value) else { continue }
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
            "--print", "%(width)s", "--print", "%(height)s", "--print", "%(fps)s",
            "--print", "%(dynamic_range)s", "--print", "%(vcodec)s", "--print", "%(url)s",
            "--",
            "https://www.youtube.com/watch?v=\(videoID)",
        ]
    }

    static func parse(_ output: String) -> (url: String, width: Int, height: Int, fps: Int,
                                            dynamicRange: String, codec: String)? {
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let urlIndex = lines.firstIndex(where: { $0.hasPrefix("http://") || $0.hasPrefix("https://") }),
              !lines[urlIndex].isEmpty else { return nil }
        let meta = Array(lines[..<urlIndex])
        let width = meta.count > 0 ? Int(meta[0]) ?? 0 : 0
        let height = meta.count > 1 ? Int(meta[1]) ?? 0 : 0
        let fps = meta.count > 2 ? Int(Double(meta[2]).map { $0.rounded() } ?? 0) : 0
        // Newer output includes dynamic range and codec before the URL. Older
        // four-line output (width, height, fps, URL) remains accepted.
        let dynamicRange = meta.count > 3 ? meta[3] : ""
        let codec = meta.count > 4 ? meta[4] : ""
        return (lines[urlIndex], width, height, fps, dynamicRange, codec)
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
    private let localeLock = OSAllocatedUnfairLock(initialState: (language: "en", region: "US"))
    private let processQueue = DispatchQueue(label: "com.swiftube.streamresolver.pipes", qos: .utility, attributes: .concurrent)

    static let cachedAV1Supported: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    private static let uriRegex = try? NSRegularExpression(pattern: #"URI="([^"]*)""#)
    private static let maxProcessOutputBytes = 2 * 1024 * 1024

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        session = URLSession(configuration: configuration)
    }

    func updateLocale(language: String, region: String) {
        localeLock.withLock { $0 = (language, region) }
    }

    private func currentLocale() -> (language: String, region: String) {
        localeLock.withLock { $0 }
    }

    func clearCache() async {
        await cache.clear()
    }

    struct PlayerClient: @unchecked Sendable {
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

    private func cacheKey(videoID: String, auth: PlaybackAuth?, preferHDR: Bool) -> String {
        let locale = currentLocale()
        let authTag: String
        if let auth {
            let raw: String
            switch auth {
            case .tv(let token): raw = "tv:\(token)"
            case .browser(let cookies):
                let id = cookies.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ";")
                raw = "web:\(id)"
            }
            let digest = SHA256.hash(data: Data(raw.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            authTag = digest
        } else {
            authTag = "anon"
        }
        let hdrTag = preferHDR && AVPlayer.eligibleForHDRPlayback ? "hdr" : "sdr"
        return "\(videoID)|\(authTag)|\(locale.language)-\(locale.region)|\(hdrTag)"
    }

    func resolve(videoID: String, auth: PlaybackAuth? = nil, ytDlpPath: String? = nil,
                 preferHDR: Bool = true, forceRefresh: Bool = false) async throws -> StreamInfo {
        let key = cacheKey(videoID: videoID, auth: auth, preferHDR: preferHDR)
        if forceRefresh {
            await cache.remove(videoID)
        } else if let cached = await cache.get(key) {
            return cached
        }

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
                    try await self.signedInTVClient(videoID: videoID, token: token,
                                                     preferHDR: preferHDR)
                }))
            }
        }
        attempts.append(("Android", { try await self.androidClient(videoID: videoID, preferHDR: preferHDR) }))
        for (label, attempt) in attempts {
            try Task.checkCancellation()
            do {
                let info = try await attempt()
                await cache.put(key, info: info)
                return info
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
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
        let locale = currentLocale()
        var clientContext = client.baseClient
        clientContext["userAgent"] = client.userAgent
        clientContext["hl"] = locale.language
        clientContext["gl"] = locale.region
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
            do {
                response = try await playerCall(client: client, visitorID: visitor, videoID: videoID)
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                if !visitor.isEmpty {
                    visitorLock.withLock { $0.web = nil }
                    response = try await playerCall(client: client, visitorID: "", videoID: videoID)
                } else {
                    throw error
                }
            }
        } else {
            var kept = visitorLock.withLock { $0.ios } ?? ""
            let maxAttempts = kept.isEmpty ? 1 : 2
            for attempt in 0..<maxAttempts {
                try Task.checkCancellation()
                let visitor = attempt == 0 ? kept : ""
                do {
                    let candidate = try await playerCall(client: client, visitorID: visitor, videoID: videoID)
                    response = candidate
                    if candidate.pointer("/streamingData/hlsManifestUrl")?.stringValue != nil {
                        if visitor.isEmpty, let newVisitor = candidate.pointer("/responseContext/visitorData")?.stringValue {
                            visitorLock.withLock { $0.ios = newVisitor }
                        }
                        break
                    }
                    if !kept.isEmpty {
                        visitorLock.withLock { $0.ios = nil }
                        kept = ""
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        throw error
                    }
                    if !visitor.isEmpty {
                        visitorLock.withLock { $0.ios = nil }
                        kept = ""
                        continue
                    }
                    throw error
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
        if !variants.isEmpty, !variants.contains(where: { Self.isVariantPlayable($0) }) {
            throw APIError.message("\(label): no HDR/SDR variants playable on this Mac")
        }
        guard !variants.isEmpty || isLiveManifest(master) else {
            throw APIError.message("\(label): empty HLS manifest")
        }
        let normalizedMaster = variants.isEmpty
            ? nil
            : Self.normalizedMasterPlaylist(master, baseURL: hlsURL)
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
            masterPlaylist: normalizedMaster,
            captions: details.captions,
            originalLanguage: details.originalLanguage,
            storyboards: details.storyboards,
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
        guard JSONHelpers.isVideoID(videoID) else {
            throw APIError.message("\(label): invalid video ID")
        }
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
        let rawCodec = parsed.codec.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCodec = (rawCodec.caseInsensitiveCompare("NA") == .orderedSame || rawCodec.caseInsensitiveCompare("none") == .orderedSame) ? "" : rawCodec
        let codec = Self.videoCodec(fromCodecString: normalizedCodec)
        let isHDR = Self.isHDRMetadata(dynamicRange: parsed.dynamicRange, codecs: normalizedCodec)
        let variant = VideoVariant(
            url: parsed.url, width: parsed.width, height: parsed.height, fps: parsed.fps,
            bandwidth: 0, codecs: codec.isEmpty ? "avc1" : codec,
            label: "\(quality)p\(isHDR ? " HDR" : "")", isHDR: isHDR,
            videoCodec: codec
        )
        guard Self.isVariantPlayable(variant) else {
            throw APIError.message("\(label): codec \(codec) is not playable on this Mac")
        }
        return StreamInfo(
            videoID: videoID, title: "", author: "", channelID: "",
            lengthSeconds: 0, description: "", isLive: false,
            hlsURL: parsed.url, variants: [variant], captions: [], originalLanguage: nil,
            source: "yt-dlp-account"
        )
    }

    private static func readAll(_ pipe: Pipe, maxBytes: Int = StreamResolver.maxProcessOutputBytes) -> Data {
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
            if data.count < maxBytes {
                let remaining = maxBytes - data.count
                data.append(chunk.prefix(remaining))
            }
        }
        return data
    }

    /// Runs yt-dlp while draining both pipes on dedicated queues with locked
    /// lifecycle state, SIGTERM -> SIGKILL escalation, and cancellation support.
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
        let handle = ProcessTerminateHandle(process)
        process.terminationHandler = { finished in
            handle.markExited()
            termination.complete(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            try? outputPipe.fileHandleForReading.close()
            try? errorPipe.fileHandleForReading.close()
            throw APIError.message("\(label): \(error.localizedDescription)")
        }

        let outputBox = ProcessOutputBox()
        let errorBox = ProcessOutputBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        processQueue.async {
            outputBox.set(Self.readAll(outputPipe))
            try? outputPipe.fileHandleForReading.close()
            readGroup.leave()
        }
        readGroup.enter()
        processQueue.async {
            errorBox.set(Self.readAll(errorPipe))
            try? errorPipe.fileHandleForReading.close()
            readGroup.leave()
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            handle.terminateWithEscalation()
        }
        defer {
            timeoutTask.cancel()
        }

        let status = await withTaskCancellationHandler {
            await termination.wait()
        } onCancel: {
            handle.terminateWithEscalation()
        }

        timeoutTask.cancel()
        let timedOut = handle.didTerminate && !Task.isCancelled

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            readGroup.notify(queue: processQueue) { continuation.resume() }
        }

        if Task.isCancelled { throw CancellationError() }
        if timedOut { throw APIError.message("\(label): timed out") }

        let outputData = outputBox.get()
        let errorData = errorBox.get()
        if status == 0 {
            return String(decoding: outputData, as: UTF8.self)
        }
        let errorText = String(decoding: errorData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = errorText.isEmpty
            ? "yt-dlp exited with status \(status)"
            : String(errorText.prefix(300))
        throw APIError.message("\(label): \(detail)")
    }

    /// TV device sign-ins authenticate the TVHTML5 player with a bearer token.
    /// It is the client that accepts the TV grant; its response may carry an
    /// HLS manifest or a muxed format that AVPlayer can open directly.
    private func signedInTVClient(videoID: String, token: String, preferHDR: Bool) async throws -> StreamInfo {
        let label = "TV"
        let version = AccountParsing.tvPlaybackVersion
        let userAgent = AccountParsing.tvPlaybackUserAgent
        let locale = currentLocale()
        let payload: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": [
                "clientName": "TVHTML5", "clientVersion": version,
                "deviceMake": "Samsung", "deviceModel": "UKS9800",
                "osName": "Tizen", "osVersion": "2.4.0", "userAgent": userAgent,
                "hl": locale.language, "gl": locale.region,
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
        var best: (url: String, width: Int, height: Int, fps: Int, bitrate: Int,
                   codec: String, isHDR: Bool, hdrRank: Int)?
        for format in response.pointer("/streamingData/formats")?.arrayValue ?? [] {
            guard let url = format["url"]?.stringValue, !url.isEmpty else { continue }
            let mime = format["mimeType"]?.stringValue ?? ""
            guard mime.lowercased().hasPrefix("video/mp4") else { continue }
            let width = format["width"]?.intValue ?? 0
            let height = format["height"]?.intValue ?? 0
            let fps = format["fps"]?.intValue ?? 0
            let bitrate = format["bitrate"]?.intValue ?? 0
            let codec = Self.videoCodec(fromMimeType: mime)
            let hdr = Self.isHDRFormat(format)
            let probe = VideoVariant(url: url, width: width, height: height, fps: fps,
                                     bandwidth: bitrate, codecs: codec, label: "", isHDR: hdr,
                                     videoCodec: codec)
            // Never pick an HDR format this Mac cannot decode or that targets
            // an SDR display when an SDR muxed alternative exists.
            guard Self.isVariantPlayable(probe) else { continue }
            let hdrRank = hdr ? (preferHDR && AVPlayer.eligibleForHDRPlayback ? 1 : -1) : 0
            let candidate = (url, width, height, fps, bitrate, codec, hdr, hdrRank)
            if let current = best {
                let rank = (candidate.7, candidate.2, candidate.4)
                let oldRank = (current.hdrRank, current.height, current.bitrate)
                if rank > oldRank { best = candidate }
            } else {
                best = candidate
            }
        }
        guard let best else { throw APIError.message("\(label): no playable format") }
        let quality = Self.qualityClass(width: best.width, height: best.height)
        let variant = VideoVariant(
            url: best.url, width: best.width, height: best.height, fps: best.fps,
            bandwidth: best.bitrate, codecs: best.codec.isEmpty ? "avc1" : best.codec,
            label: "\(quality)p\(best.isHDR ? " HDR" : "")", isHDR: best.isHDR,
            videoCodec: best.codec
        )
        return StreamInfo(
            videoID: videoID, title: details.title, author: details.author,
            channelID: details.channelID, lengthSeconds: details.lengthSeconds,
            description: details.description, isLive: details.isLive,
            hlsURL: best.url, variants: [variant], captions: details.captions,
            originalLanguage: details.originalLanguage,
            storyboards: details.storyboards, source: "tv-account"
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
        master.contains("#EXT-X-TARGETDURATION") || master.contains("#EXTINF")
    }

    // MARK: - Android fallback (progressive muxed file)

    private func androidClient(videoID: String, preferHDR: Bool) async throws -> StreamInfo {
        let visitor = await fetchVisitorID() ?? ""
        let locale = currentLocale()
        let payload: [String: Any] = [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "context": ["client": [
                "clientName": "ANDROID", "clientVersion": Self.androidVersion, "androidSdkVersion": 30,
                "osName": "Android", "osVersion": "11", "hl": locale.language, "gl": locale.region, "visitorData": visitor,
            ]],
        ]
        var headers = [
            "User-Agent": Self.androidUA, "X-YouTube-Client-Name": "3", "X-YouTube-Client-Version": Self.androidVersion,
        ]
        if !visitor.isEmpty { headers["X-Goog-Visitor-Id"] = visitor }
        let response = try await InnerTubeClient.shared.post(endpoint: "player", payload: payload, headers: headers, session: session)
        if let error = Self.playabilityError(response, label: "Android") { throw error }
        let details = Self.playerDetails(from: response, fallbackID: videoID)
        let formats = response.pointer("/streamingData/formats")?.arrayValue ?? []
        var best: (url: String, width: Int, height: Int, fps: Int, bitrate: Int, mime: String,
                   codec: String, isHDR: Bool, hdrRank: Int)?
        for format in formats {
            guard let url = format["url"]?.stringValue, !url.isEmpty else { continue }
            let mime = format["mimeType"]?.stringValue ?? ""
            guard mime.lowercased().hasPrefix("video/mp4") else { continue }
            let width = format["width"]?.intValue ?? 0
            let height = format["height"]?.intValue ?? 0
            let fps = format["fps"]?.intValue ?? 0
            let bitrate = format["bitrate"]?.intValue ?? 0
            let codec = Self.videoCodec(fromMimeType: mime)
            let hdr = Self.isHDRFormat(format)
            let probe = VideoVariant(url: url, width: width, height: height, fps: fps,
                                     bandwidth: bitrate, codecs: codec, label: "", isHDR: hdr,
                                     videoCodec: codec)
            guard Self.isVariantPlayable(probe) else { continue }
            let hdrRank = hdr ? (preferHDR && AVPlayer.eligibleForHDRPlayback ? 1 : -1) : 0
            let candidate = (url, width, height, fps, bitrate, mime, codec, hdr, hdrRank)
            if let current = best {
                let rank = (candidate.8, candidate.2, candidate.4)
                let oldRank = (current.hdrRank, current.height, current.bitrate)
                if rank > oldRank { best = candidate }
            } else {
                best = candidate
            }
        }
        guard let best else { throw APIError.message("Android: no playable muxed format") }
        let label = "\(Self.qualityClass(width: best.width, height: best.height))p\(best.isHDR ? " HDR" : "")"
        let variant = VideoVariant(
            url: best.url, width: best.width, height: best.height, fps: best.fps, bandwidth: best.bitrate,
            codecs: best.codec.isEmpty ? "avc1" : best.codec, label: label, isHDR: best.isHDR,
            videoCodec: best.codec
        )
        return StreamInfo(
            videoID: videoID, title: details.title, author: details.author, channelID: details.channelID,
            lengthSeconds: details.lengthSeconds, description: details.description, isLive: details.isLive,
            hlsURL: best.url, variants: [variant], captions: details.captions,
            originalLanguage: details.originalLanguage,
            storyboards: details.storyboards, source: "android"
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
        var storyboards: [StoryboardLevel] = []
    }

    static func parseStoryboards(from response: JSONValue) -> [StoryboardLevel] {
        guard let spec = response.pointer("/storyboards/playerStoryboardSpecRenderer/spec")?.stringValue,
              !spec.isEmpty else { return [] }
        return parseStoryboardSpec(spec)
    }

    static func parseStoryboardSpec(_ spec: String) -> [StoryboardLevel] {
        let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return [] }
        let base = parts[0]
        guard base.contains("$L"), base.contains("$N") else { return [] }
        var levels: [StoryboardLevel] = []
        for (index, raw) in parts.dropFirst().enumerated() {
            let fields = raw.split(separator: "#", maxSplits: 7, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8,
                  let width = Int(fields[0]), let height = Int(fields[1]),
                  let count = Int(fields[2]), let columns = Int(fields[3]),
                  let rows = Int(fields[4]), let interval = Int(fields[5]),
                  width > 0, height > 0, count > 0, columns > 0, rows > 0, interval > 0 else { continue }
            let name = fields[6]
            guard !name.isEmpty else { continue }
            levels.append(StoryboardLevel(
                baseURL: base, level: index, tileWidth: width, tileHeight: height,
                frameCount: count, columns: columns, rows: rows, intervalMs: interval,
                nameTemplate: name, signature: fields[7]
            ))
        }
        return levels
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
        out.storyboards = parseStoryboards(from: response)
        var seen = Set<String>()
        for track in response.pointer("/captions/playerCaptionsTracklistRenderer/captionTracks")?.arrayValue ?? [] {
            guard let base = track["baseUrl"]?.stringValue, !base.isEmpty else { continue }
            let lang = track["languageCode"]?.stringValue ?? ""
            let captionURL: String
            if var components = URLComponents(string: base) {
                var items = (components.queryItems ?? []).filter { $0.name.lowercased() != "fmt" }
                items.append(URLQueryItem(name: "fmt", value: "vtt"))
                components.queryItems = items
                captionURL = components.url?.absoluteString ?? (base + "&fmt=vtt")
            } else {
                captionURL = base + "&fmt=vtt"
            }
            let name = track["name"]?.text ?? lang
            let auto = track["kind"]?.stringValue == "asr"
            let id = "\(lang)-\(name)-\(auto)"
            guard seen.insert(id).inserted else { continue }
            out.captions.append(CaptionTrack(lang: lang, name: name, url: captionURL, auto: auto))
        }
        return out
    }

    static func qualityClass(width: Int, height: Int) -> Int {
        guard width > 0 || height > 0 else { return 0 }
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
            if c.hasPrefix("dvh1") || c.hasPrefix("dvhe") || c.hasPrefix("dav1")
                || c.hasPrefix("dva1") || c.hasPrefix("dvav") { return true }
            if c.hasPrefix("av01") {
                let parts = c.split(separator: ".", omittingEmptySubsequences: false)
                return parts.count > 3 && parts[3] == "10"
            }
            return false
        }
    }

    static func isHDRMetadata(dynamicRange: String, qualityLabel: String = "", codecs: String = "") -> Bool {
        let range = dynamicRange.uppercased()
        if range.contains("HDR") || range.contains("HLG") || range.contains("DOLBY") || range.hasPrefix("DV") { return true }
        if qualityLabel.uppercased().contains("HDR") { return true }
        return isHDRCodecs(codecs)
    }

    /// Detects HDR from a YouTube format object using both its explicit
    /// dynamic-range metadata and codec/transfer hints.
    static func isHDRFormat(_ format: JSONValue) -> Bool {
        let dynamicRange = format["dynamicRange"]?.stringValue ?? ""
        let quality = format["qualityLabel"]?.stringValue ?? ""
        let mimeCodec = videoCodec(fromMimeType: format["mimeType"]?.stringValue ?? "")
        let codec = mimeCodec.isEmpty ? (format["vcodec"]?.stringValue ?? "") : mimeCodec
        if isHDRMetadata(dynamicRange: dynamicRange, qualityLabel: quality, codecs: codec) {
            return true
        }
        let transfer = format.pointer("/colorInfo/transferCharacteristics")?.stringValue?.uppercased() ?? ""
        return transfer.contains("2084") || transfer.contains("B67")
    }

    /// Returns the leading non-audio codec identifier from an HLS `CODECS`
    /// list (for example `vp09.02.51.10`), or an empty string when only audio
    /// codecs are present.
    static func videoCodec(fromCodecString codecs: String) -> String {
        for raw in codecs.split(separator: ",") {
            let c = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !c.isEmpty else { continue }
            if c.hasPrefix("mp4a") || c.hasPrefix("ac-3") || c.hasPrefix("ec-3")
                || c.hasPrefix("ac3") || c.hasPrefix("eac3") || c.hasPrefix("opus")
                || c.hasPrefix("vorbis") || c.hasPrefix("flac") || c.hasPrefix("alac")
                || c.hasPrefix("mp3") {
                continue
            }
            return c
        }
        return ""
    }

    static func videoCodec(fromMimeType mime: String) -> String {
        guard let range = mime.range(of: "codecs=") else { return "" }
        var rest = String(mime[range.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
        if let end = rest.firstIndex(of: "\"") { rest = String(rest[..<end]) }
        return videoCodec(fromCodecString: rest)
    }

    /// First macOS release whose AVFoundation pipeline decodes VP9/VP9.2
    /// streams. Older systems only receive AVC/HEVC/AV1 variants.
    static let vp9PlaybackMinimumMajorVersion = 27

    static func isCodecPlayable(_ codec: String,
                                osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                av1Supported: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) -> Bool {
        let c = codec.lowercased()
        if c.isEmpty { return true }
        if c.hasPrefix("vp09") || c.hasPrefix("vp9") {
            return osVersion.majorVersion >= vp9PlaybackMinimumMajorVersion
        }
        if c.hasPrefix("av01") {
            return av1Supported
        }
        return true
    }

    /// Whether this Mac can actually decode a variant's video codec. HLS
    /// masters can advertise codecs AVFoundation cannot open (notably VP9 on
    /// older macOS releases and AV1 on pre-M3 hardware).
    static func isVariantPlayable(_ variant: VideoVariant,
                                  osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                  av1Supported: Bool = StreamResolver.cachedAV1Supported) -> Bool {
        let codec = variant.videoCodec.isEmpty
            ? videoCodec(fromCodecString: variant.codecs)
            : variant.videoCodec
        return isCodecPlayable(codec, osVersion: osVersion, av1Supported: av1Supported)
    }

    struct PlaybackVariantSelection: Equatable {
        var variants: [VideoVariant]
        var selectedVariantID: String?
        var isHDR: Bool
    }

    /// Maps a manual quality pick onto a freshly resolved stream. Refreshed
    /// manifests contain new signed URLs, so match by the rendition's format
    /// rather than its expired URL.
    static func matchingVariant(for previous: VideoVariant?, in variants: [VideoVariant]) -> VideoVariant? {
        guard let previous else { return nil }
        let playable = variants.filter { isVariantPlayable($0) }
        if let exact = playable.first(where: {
            $0.height == previous.height
                && $0.fps == previous.fps
                && $0.isHDR == previous.isHDR
                && $0.videoCodec.caseInsensitiveCompare(previous.videoCodec) == .orderedSame
        }) {
            return exact
        }
        guard let sameQuality = playable.filter({
            $0.height == previous.height && $0.isHDR == previous.isHDR
        }).max(by: { $0.bandwidth < $1.bandwidth }) else { return nil }
        return sameQuality
    }

    /// Chooses the playable variant pool for Auto/manual playback. Auto uses
    /// HDR-only variants when HDR is enabled, the display is HDR-capable and
    /// at least one decodable HDR rendition exists; otherwise it uses SDR (or
    /// falls back to HDR when a stream only offers HDR). An explicit manual
    /// pick returns that single variant, and an optional default-quality cap
    /// narrows the adaptive pool to at most the requested height.
    static func selectPlaybackVariants(_ allVariants: [VideoVariant],
                                       manual: VideoVariant?,
                                       preferHDR: Bool,
                                       hdrDisplayEligible: Bool,
                                       defaultQualityHeight: Int = 0,
                                       respectDefaultQuality: Bool = false,
                                       osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                       av1Supported: Bool = StreamResolver.cachedAV1Supported) -> PlaybackVariantSelection? {
        let playable = allVariants.filter { isVariantPlayable($0, osVersion: osVersion, av1Supported: av1Supported) }
        var pool: [VideoVariant] = []
        var selectedID: String?

        if let manual {
            guard isVariantPlayable(manual, osVersion: osVersion, av1Supported: av1Supported) else { return nil }
            pool = [manual]
            selectedID = manual.url
        } else {
            let hdr = playable.filter { $0.isHDR }
            let sdr = playable.filter { !$0.isHDR }
            let useHDR = preferHDR && hdrDisplayEligible && !hdr.isEmpty
            pool = useHDR ? hdr : (!sdr.isEmpty ? sdr : hdr)
            if respectDefaultQuality, defaultQualityHeight > 0 {
                let capped = pool.filter { qualityClass(width: $0.width, height: $0.height) <= defaultQualityHeight }
                if let best = capped.max(by: {
                    let lq = qualityClass(width: $0.width, height: $0.height)
                    let rq = qualityClass(width: $1.width, height: $1.height)
                    if lq != rq { return lq < rq }
                    if $0.fps != $1.fps { return $0.fps < $1.fps }
                    return $0.bandwidth < $1.bandwidth
                }) {
                    pool = capped
                    selectedID = best.url
                } else if let lowest = pool.min(by: {
                    qualityClass(width: $0.width, height: $0.height) < qualityClass(width: $1.width, height: $1.height)
                }) {
                    // Nothing fits under the ceiling: use the closest (lowest)
                    // rendition instead of letting the uncapped pool play above it.
                    pool = [lowest]
                    selectedID = lowest.url
                }
            }
        }
        return PlaybackVariantSelection(variants: pool,
                                        selectedVariantID: selectedID,
                                        isHDR: pool.contains { $0.isHDR })
    }

    private static func codecPriority(_ codec: String) -> Int {
        let c = codec.lowercased()
        if c.hasPrefix("hvc1") || c.hasPrefix("hev1") { return 4 }
        if c.hasPrefix("avc1") || c.hasPrefix("avc3") { return 3 }
        if c.hasPrefix("av01") { return 2 }
        if c.hasPrefix("vp09") || c.hasPrefix("vp9") { return 1 }
        return 0
    }

    private static func attribute(_ line: String, _ key: String) -> String? {
        let body: Substring
        if let colon = line.firstIndex(of: ":") {
            body = line[line.index(after: colon)...]
        } else {
            body = line[...]
        }
        for pair in splitAttributes(String(body)) {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let name = pair[..<equals].trimmingCharacters(in: .whitespaces)
            guard name == key else { continue }
            var value = pair[pair.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value.removeFirst()
                value.removeLast()
            } else if value.hasPrefix("\"") {
                value.removeFirst()
            }
            return value
        }
        return nil
    }

    /// Parses the variants of an HLS master playlist, keeping one entry per
    /// quality, frame rate and dynamic range (SDR and HDR are both kept). HDR
    /// labels include an `HDR` suffix so the quality menu can distinguish
    /// them from the SDR rendition at the same resolution.
    static func parseVariants(_ master: String, masterURL: String,
                              osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                              av1Supported: Bool = StreamResolver.cachedAV1Supported) -> [VideoVariant] {
        var lines = master.components(separatedBy: .newlines)[...]
        var out: [VideoVariant] = []
        while let line = lines.popFirst() {
            guard line.hasPrefix("#EXT-X-STREAM-INF") else { continue }
            var urlString = ""
            while let first = lines.first {
                let trimmed = first.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#EXT-X-STREAM-INF") { break }
                _ = lines.popFirst()
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                urlString = trimmed
                break
            }
            guard !urlString.isEmpty else { continue }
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
            let rawFPS = Double(attribute(line, "FRAME-RATE") ?? "") ?? 0
            let fps = (rawFPS.isFinite && rawFPS >= 0 && rawFPS < Double(Int.max)) ? Int(rawFPS.rounded()) : 0
            let bandwidth = Int(attribute(line, "BANDWIDTH") ?? "") ?? 0
            let codecs = attribute(line, "CODECS") ?? ""
            let videoRange = (attribute(line, "VIDEO-RANGE") ?? "").uppercased()
            let supplemental = attribute(line, "SUPPLEMENTAL-CODECS") ?? ""
            let isHDR: Bool
            if videoRange == "PQ" || videoRange == "HLG" {
                isHDR = true
            } else if videoRange == "SDR" {
                isHDR = false
            } else {
                isHDR = isHDRCodecs(codecs) || isHDRCodecs(supplemental)
            }
            let codec = videoCodec(fromCodecString: codecs)
            let quality = qualityClass(width: width, height: height)
            let baseLabel = "\(quality)p\(fps > 30 ? "\(fps)" : "")"
            let variant = VideoVariant(
                url: resolved, width: width, height: height, fps: fps, bandwidth: bandwidth,
                codecs: codecs, label: isHDR ? "\(baseLabel) HDR" : baseLabel,
                isHDR: isHDR, videoCodec: codec
            )
            if let index = out.firstIndex(where: {
                qualityClass(width: $0.width, height: $0.height) == quality
                    && $0.fps == fps && $0.isHDR == isHDR
            }) {
                let old = out[index]
                let newPlayable = isVariantPlayable(variant, osVersion: osVersion, av1Supported: av1Supported)
                let oldPlayable = isVariantPlayable(old, osVersion: osVersion, av1Supported: av1Supported)
                let newIsBetter: Bool
                if newPlayable != oldPlayable {
                    // Never let an undecodable codec displace a decodable one
                    // at the same quality/frame rate/dynamic range.
                    newIsBetter = newPlayable
                } else {
                    let newPriority = codecPriority(codec)
                    let oldPriority = codecPriority(old.videoCodec)
                    if newPriority != oldPriority {
                        newIsBetter = newPriority > oldPriority
                    } else {
                        newIsBetter = variant.bandwidth > old.bandwidth
                    }
                }
                if newIsBetter { out[index] = variant }
            } else {
                out.append(variant)
            }
        }
        return out.sorted {
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.fps != $1.fps { return $0.fps > $1.fps }
            if $0.isHDR != $1.isHDR { return $0.isHDR && !$1.isHDR }
            return $0.bandwidth > $1.bandwidth
        }
    }

    // MARK: - Master playlist rewriting

    private static func resolveURL(_ value: String, baseURL: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if let absolute = URL(string: trimmed), absolute.scheme != nil { return absolute.absoluteString }
        guard let base = URL(string: baseURL),
              let resolved = URL(string: trimmed, relativeTo: base) else { return trimmed }
        return resolved.absoluteString
    }

    private static func resolvingURIs(in line: String, baseURL: String) -> String {
        guard let regex = uriRegex else { return line }
        let nsLine = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
        guard !matches.isEmpty else { return line }
        var result = line
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let value = nsLine.substring(with: match.range(at: 1))
            let resolved = resolveURL(value, baseURL: baseURL)
            if let range = Range(match.range(at: 1), in: result) {
                result.replaceSubrange(range, with: resolved)
            }
        }
        return result
    }

    /// Resolves relative variant and rendition URIs against the master URL so
    /// the playlist can later be served from an in-memory custom-scheme URL.
    static func normalizedMasterPlaylist(_ master: String, baseURL: String) -> String {
        var output: [String] = []
        for rawLine in master.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                output.append(resolvingURIs(in: line, baseURL: baseURL))
            } else {
                output.append(resolveURL(line, baseURL: baseURL))
            }
        }
        return output.joined(separator: "\n") + "\n"
    }

    private static func splitAttributes(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
            } else if character == "," && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// Removes a single attribute from an HLS tag while preserving quoted
    /// commas in the other attributes.
    static func removingAttribute(_ key: String, from line: String) -> String {
        guard let colon = line.firstIndex(of: ":") else { return line }
        let prefix = line[...colon]
        let attributes = String(line[line.index(after: colon)...])
        let kept = splitAttributes(attributes).filter { part in
            let name = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.lowercased() != key.lowercased()
        }
        return prefix + kept.joined(separator: ",")
    }

    /// Rebuilds a compact HLS master containing only the supplied variants and
    /// the audio/subtitle renditions they reference. VP9 variants lose their
    /// `CODECS` attribute because AVFoundation's master-playlist parser rejects
    /// `vp09` there even on systems whose media pipeline can decode it; the
    /// media playlist itself carries the VP9 sample descriptions.
    static func filteredMasterPlaylist(_ master: String, variants: [VideoVariant]) -> String? {
        guard !variants.isEmpty else { return nil }
        let selectedURLs = Set(variants.map(\.url))
        let variantByURL = Dictionary(variants.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let lines = master.components(separatedBy: .newlines)
        var mediaLines: [String] = []
        var streamLines: [(tag: String, url: String)] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MEDIA:") {
                mediaLines.append(line)
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                var next = index + 1
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty {
                    next += 1
                }
                if next < lines.count {
                    let urlLine = lines[next].trimmingCharacters(in: .whitespaces)
                    if selectedURLs.contains(urlLine), let variant = variantByURL[urlLine] {
                        let codec = variant.videoCodec.lowercased()
                        let tag: String
                        if codec.hasPrefix("vp09") || codec.hasPrefix("vp9") {
                            tag = removingAttribute("CODECS", from: line)
                        } else {
                            tag = line
                        }
                        streamLines.append((tag, urlLine))
                    }
                    index = next
                }
            }
            index += 1
        }
        guard !streamLines.isEmpty else { return nil }
        var output = ["#EXTM3U", "#EXT-X-INDEPENDENT-SEGMENTS"]
        output.append(contentsOf: mediaLines)
        for stream in streamLines {
            output.append(stream.tag)
            output.append(stream.url)
        }
        return output.joined(separator: "\n") + "\n"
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

private final class ProcessOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

private final class ProcessTerminateHandle: @unchecked Sendable {
    private let lock = NSLock()
    private weak var process: Process?
    private var exited = false
    private var terminated = false
    init(_ process: Process) { self.process = process }

    var didTerminate: Bool {
        lock.lock(); defer { lock.unlock() }
        return terminated
    }

    func markExited() {
        lock.lock()
        exited = true
        lock.unlock()
    }

    func terminateWithEscalation() {
        lock.lock()
        guard let process, !exited, !terminated else { lock.unlock(); return }
        terminated = true
        let pid = process.processIdentifier
        let running = process.isRunning
        lock.unlock()
        if running {
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillRunning = !self.exited && (self.process?.isRunning ?? false)
                self.lock.unlock()
                if stillRunning, pid > 0 { kill(pid, SIGKILL) }
            }
        }
    }
}

/// Thread-safe stream cache with a four-hour TTL (live manifests are never cached).
actor StreamCache {
    private var entries: [String: (info: StreamInfo, date: Date, expiresAt: Date)] = [:]
    private var order: [String] = []
    private let ttl: TimeInterval
    private let maxEntries: Int

    init(ttl: TimeInterval = 4 * 3600, maxEntries: Int = 128) {
        self.ttl = ttl
        self.maxEntries = max(1, maxEntries)
    }

    func get(_ key: String) -> StreamInfo? {
        guard let entry = entries[key] else { return nil }
        let now = Date()
        guard !entry.info.isLive, now < entry.expiresAt else {
            entries.removeValue(forKey: key)
            order.removeAll { $0 == key }
            return nil
        }
        return entry.info
    }

    /// Drops cached entries matching a videoID (or exact key) so stale signed URLs are never served again.
    func remove(_ videoIDOrKey: String) {
        let toRemove = entries.filter { key, entry in
            key == videoIDOrKey || entry.info.videoID == videoIDOrKey
        }.map(\.key)
        for key in toRemove {
            entries.removeValue(forKey: key)
        }
        if !toRemove.isEmpty {
            let removeSet = Set(toRemove)
            order.removeAll { removeSet.contains($0) }
        }
    }

    func clear() {
        entries.removeAll()
        order.removeAll()
    }

    private static func urlExpiryDate(for info: StreamInfo) -> Date? {
        var earliest: TimeInterval?
        let urls = [info.hlsURL] + info.variants.map(\.url)
        for urlString in urls {
            guard let components = URLComponents(string: urlString) else { continue }
            if let raw = components.queryItems?.first(where: { $0.name == "expire" })?.value,
               let ts = TimeInterval(raw), ts.isFinite, ts > 0 {
                earliest = earliest.map { min($0, ts) } ?? ts
            } else if let range = urlString.range(of: "/expire/") {
                let digits = urlString[range.upperBound...].prefix { $0.isNumber }
                if let ts = TimeInterval(digits), ts.isFinite, ts > 0 {
                    earliest = earliest.map { min($0, ts) } ?? ts
                }
            }
        }
        return earliest.map { Date(timeIntervalSince1970: $0 - 60) }
    }

    func put(_ key: String, info: StreamInfo) {
        guard !info.isLive else { return }
        let now = Date()
        if !entries.isEmpty {
            let expired = entries.filter { $0.value.expiresAt <= now }.map { $0.key }
            for id in expired { entries.removeValue(forKey: id) }
            if !expired.isEmpty {
                let expiredSet = Set(expired)
                order.removeAll { expiredSet.contains($0) }
            }
        }
        let defaultExpiry = now.addingTimeInterval(ttl)
        let expiresAt = Self.urlExpiryDate(for: info).map { min(defaultExpiry, $0) } ?? defaultExpiry
        guard expiresAt > now else { return }
        if entries[key] != nil {
            order.removeAll { $0 == key }
        }
        entries[key] = (info, now, expiresAt)
        order.append(key)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}
