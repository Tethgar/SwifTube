import Foundation

/// Reports playback to the signed-in account's YouTube watch history the way
/// YouTube's own TV player does (ported from upstream `src/api/web/reporting.rs`
/// for the TV sign-in): a playback ping at start, watchtime pings as playback
/// progresses or pauses, and a final ping when playback stops. Reporting is
/// best-effort and silently does nothing when signed out or offline.
@MainActor
final class WatchHistoryReporter {
    private struct Watch {
        let identity: String
        let videoID: String
        let playbackURL: String
        let watchtimeURL: String
        let cpn: String
        let length: Double
        let startedAt: Date
        var lastPingAt: Date
        var lastPosition: Double
        var pings: Int
        var playing: Bool
    }

    private let account: AccountManager
    private var watch: Watch?
    private var startTask: Task<Void, Never>?

    init(account: AccountManager = .shared) {
        self.account = account
    }

    var activeVideoID: String? { watch?.videoID }

    /// Starts reporting a playback of `videoID` from `position` seconds.
    func start(videoID: String, at position: Double) {
        startTask?.cancel()
        watch = nil
        guard account.isSignedIn, let identity = account.activeIdentity else { return }
        startTask = Task { [weak self] in
            await self?.begin(videoID: videoID, at: max(0, position), identity: identity)
        }
    }

    private func begin(videoID: String, at position: Double, identity: String) async {
        guard account.activeIdentity == identity, let token = await account.accessToken() else { return }
        guard account.activeIdentity == identity,
              let response = try? await account.tvPlaybackPlayerResponse(videoID: videoID, token: token) else { return }
        guard !Task.isCancelled, watch == nil, account.activeIdentity == identity else { return }
        func trackingURL(_ key: String) -> String? {
            guard let raw = response.pointer("/playbackTracking/\(key)/baseUrl")?.stringValue, !raw.isEmpty else { return nil }
            // Tracking URLs come back on s.youtube.com; www answers the same
            // endpoints and is where the TV client's pings are accepted.
            return raw.replacingOccurrences(of: "https://s.youtube.com/", with: "https://www.youtube.com/")
        }
        guard let playback = trackingURL("videostatsPlaybackUrl"), let watchtime = trackingURL("videostatsWatchtimeUrl") else { return }
        let length = response.pointer("/videoDetails/lengthSeconds")?.doubleValue ?? 0
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let cpn = String((0..<16).map { _ in alphabet.randomElement() ?? "A" })
        let now = Date()
        var fresh = Watch(identity: identity, videoID: videoID, playbackURL: playback, watchtimeURL: watchtime,
                          cpn: cpn, length: length, startedAt: now, lastPingAt: now, lastPosition: position,
                          pings: 0, playing: true)
        let fields: [(String, String)] = [
            ("cmt", String(format: "%.3f", position)),
            ("rtn", "0"),
            ("state", "playing"),
        ]
        guard await send(&fresh, base: playback, fields: fields) else { return }
        guard !Task.isCancelled, account.activeIdentity == identity else { return }
        watch = fresh
    }

    /// Progress ticks from the player. Reports at 10, 20 and 30 seconds, then
    /// every 40 seconds; `force` reports immediately (play/pause changes).
    func progress(videoID: String, position: Double, playing: Bool, force: Bool) {
        guard var current = watch, current.videoID == videoID, position.isFinite, position >= 0 else { return }
        let elapsed = Date().timeIntervalSince(current.lastPingAt)
        let due = elapsed >= (current.pings < 3 ? 10 : 40)
        guard force || due || playing != current.playing else { return }
        let fields = reportFields(&current, position: position, playing: playing, last: false)
        let base = current.watchtimeURL
        let identity = current.identity
        watch = current
        Task { [weak self] in
            guard let self, self.watch?.videoID == videoID, self.watch?.identity == identity,
                  self.account.activeIdentity == identity else { return }
            var report = current
            _ = await self.send(&report, base: base, fields: fields)
        }
    }

    /// Final report when playback stops or another video loads.
    func stop(videoID: String, position: Double) {
        startTask?.cancel()
        guard var current = watch, current.videoID == videoID else {
            watch = nil
            return
        }
        watch = nil
        let fields = reportFields(&current, position: position.isFinite ? position : current.lastPosition, playing: false, last: true)
        let base = current.watchtimeURL
        let identity = current.identity
        Task { [weak self] in
            guard let self, self.account.activeIdentity == identity else { return }
            var w = current
            _ = await self.send(&w, base: base, fields: fields)
        }
    }

    /// Drops the current playback without a final report (account changed).
    func cancel() {
        startTask?.cancel()
        watch = nil
    }

    private func reportFields(_ watch: inout Watch, position: Double, playing: Bool, last: Bool) -> [(String, String)] {
        let cmt = position
        let st = (cmt >= watch.lastPosition && cmt - watch.lastPosition < 120) ? watch.lastPosition : cmt
        let rtn = max(1, Date().timeIntervalSince(watch.startedAt))
        var fields: [(String, String)] = [
            ("cmt", String(format: "%.3f", cmt)),
            ("st", String(format: "%.3f", st)),
            ("et", String(format: "%.3f", cmt)),
            ("state", playing ? "playing" : "paused"),
            ("rtn", String(format: "%.0f", rtn)),
            ("rti", String(format: "%.0f", rtn)),
            ("idpj", "-1"),
            ("ldpj", "-1"),
        ]
        if last { fields.append(("final", "1")) }
        watch.lastPingAt = Date()
        watch.playing = playing
        watch.lastPosition = cmt
        watch.pings += 1
        return fields
    }

    private func send(_ watch: inout Watch, base: String, fields: [(String, String)]) async -> Bool {
        guard account.activeIdentity == watch.identity, let token = await account.accessToken() else { return false }
        let elapsed = Date().timeIntervalSince(watch.startedAt)
        guard let url = AccountParsing.statsPingURL(base: base, cpn: watch.cpn, length: watch.length,
                                                    elapsed: elapsed, fields: fields) else { return false }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://www.youtube.com/watch?v=\(watch.videoID)", forHTTPHeaderField: "Referer")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        for attempt in 0..<2 {
            guard let (_, response) = try? await account.networkSession.data(for: request) else {
                if attempt == 0 { continue }
                return false
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return true }
            if attempt == 0, (500..<600).contains(status) { continue }
            return false
        }
        return false
    }
}
