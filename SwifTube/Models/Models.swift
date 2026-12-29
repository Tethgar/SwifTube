import Foundation

// MARK: - Feed items

struct VideoItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String = ""
    var channelName: String = ""
    var channelID: String?
    var channelAvatar: String?
    var thumbnail: String = ""
    var durationText: String?
    var durationSeconds: Int?
    var viewsText: String?
    var publishedText: String?
    var publishedTimestamp: Int?
    var descriptionSnippet: String?
    var isLive: Bool = false
    var isShort: Bool = false
    var isUpcoming: Bool = false
    var playlistID: String?
    var isMembersOnly: Bool = false

    init(
        id: String,
        title: String = "",
        channelName: String = "",
        channelID: String? = nil,
        channelAvatar: String? = nil,
        thumbnail: String = "",
        durationText: String? = nil,
        durationSeconds: Int? = nil,
        viewsText: String? = nil,
        publishedText: String? = nil,
        publishedTimestamp: Int? = nil,
        descriptionSnippet: String? = nil,
        isLive: Bool = false,
        isShort: Bool = false,
        isUpcoming: Bool = false,
        playlistID: String? = nil,
        isMembersOnly: Bool = false
    ) {
        self.id = id
        self.title = title
        self.channelName = channelName
        self.channelID = channelID
        self.channelAvatar = channelAvatar
        self.thumbnail = thumbnail
        self.durationText = durationText
        self.durationSeconds = durationSeconds
        self.viewsText = viewsText
        self.publishedText = publishedText
        self.publishedTimestamp = publishedTimestamp
        self.descriptionSnippet = descriptionSnippet
        self.isLive = isLive
        self.isShort = isShort
        self.isUpcoming = isUpcoming
        self.playlistID = playlistID
        self.isMembersOnly = isMembersOnly
    }

    /// Derived from the video id when YouTube did not send a thumbnail URL.
    static func fallbackThumbnail(for id: String) -> String {
        "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
    }

    var watchURL: URL? {
        URL(string: "https://www.youtube.com/watch?v=\(id)")
    }
}

struct ChannelItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String = ""
    var avatar: String?
    var handle: String?
    var subscribersText: String?
    var videoCountText: String?
    var description: String?

    init(
        id: String,
        name: String = "",
        avatar: String? = nil,
        handle: String? = nil,
        subscribersText: String? = nil,
        videoCountText: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.handle = handle
        self.subscribersText = subscribersText
        self.videoCountText = videoCountText
        self.description = description
    }
}

struct PlaylistItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String = ""
    var thumbnail: String?
    var channelName: String?
    var channelID: String?
    var videoCountText: String?
    var firstVideoID: String?
}

/// Maps the sidebar's built-in shortcuts to the signed-in account's YouTube
/// playlists. Watch later has the fixed YouTube id `WL`; Favorites is an
/// account playlist whose id can vary (`FL…` for legacy accounts), so it is
/// resolved from the account's playlist list.
enum AccountPlaylistShortcut {
    static let watchLaterID = "WL"
    static let likedVideosID = "LL"

    static func favoritesID(in playlists: [PlaylistItem]) -> String? {
        if let legacy = playlists.first(where: { !$0.id.isEmpty && $0.id.hasPrefix("FL") }) {
            return legacy.id
        }
        return playlists.first { playlist in
            guard !playlist.id.isEmpty,
                  playlist.id != watchLaterID,
                  playlist.id != likedVideosID else { return false }
            return playlist.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare("Favorites") == .orderedSame
        }?.id
    }
}

enum FeedItem: Hashable, Identifiable, Sendable {
    case video(VideoItem)
    case channel(ChannelItem)
    case playlist(PlaylistItem)

    var id: String {
        switch self {
        case .video(let v): return "v-\(v.id)"
        case .channel(let c): return "c-\(c.id)"
        case .playlist(let p): return "p-\(p.id)"
        }
    }

    var video: VideoItem? {
        if case .video(let v) = self { return v }
        return nil
    }
}

struct FeedChip: Hashable, Identifiable, Sendable {
    var title: String
    var token: String? = nil
    var selected = false
    /// Set only for the static Explore fallback chips when YouTube does not send
    /// a personalized feed-filter bar.
    var channelID: String? = nil

    var id: String { title }
}

struct FeedPage: Sendable {
    var items: [FeedItem] = []
    var continuation: String?
    var chips: [FeedChip] = []
}

// MARK: - Channel & playlist pages

struct ChannelTab: Hashable, Sendable {
    var title: String
    var kind: String
    var params: String?
    var selected: Bool
}

struct SortChip: Hashable, Sendable {
    var title: String
    var token: String
    var selected: Bool
}

struct ChannelPage: Sendable {
    var info: ChannelItem
    var banner: String?
    var tabs: [ChannelTab] = []
    var page = FeedPage()
    var sortChips: [SortChip] = []
}

struct PlaylistPage: Sendable {
    var info: PlaylistItem
    var description: String?
    var videos: [VideoItem] = []
    var continuation: String?
}

// MARK: - Watch page

struct Chapter: Hashable, Identifiable, Sendable {
    var title: String
    var start: Double
    var thumbnail: String?

    var id: String { "\(start)-\(title)" }

    var startText: String { TimeFormat.duration(start) }
}

struct WatchPlaylist: Sendable {
    var id: String
    var title: String
    var items: [VideoItem] = []
}

/// One bucket of YouTube's "Most replayed" heatmap. Times are in seconds and
/// `intensity` is normalized to 0...1.
struct HeatMarker: Hashable, Sendable {
    var start: Double
    var duration: Double
    var intensity: Double
}

struct WatchInfo: Sendable {
    var id: String
    var title: String = ""
    var viewsText: String = ""
    var dateText: String = ""
    var likesText: String?
    var description: String = ""
    var channel = ChannelItem(id: "")
    var chapters: [Chapter] = []
    var heatmap: [HeatMarker] = []
    var related: [VideoItem] = []
    var relatedContinuation: String?
    var commentsToken: String?
    var commentCountText: String?
    var commentsSortTopToken: String?
    var commentsSortNewToken: String?
    var isLive: Bool = false
    var playlist: WatchPlaylist?
}

struct Comment: Hashable, Identifiable, Sendable {
    var id: String
    var author: String = ""
    var authorID: String?
    var authorAvatar: String?
    var text: String = ""
    var published: String = ""
    var likes: String = ""
    var replyCount: String = ""
    var repliesToken: String?
    var isCreator: Bool = false
    var isVerified: Bool = false
    var isPinned: Bool = false
    var hearted: Bool = false
    var imageURL: String?
    var imageAspectRatio: Double = 1
    var replies: [Comment] = []
}

struct CommentPage: Sendable {
    var comments: [Comment] = []
    var continuation: String?
    var countText: String?
    var sortTopToken: String?
    var sortNewToken: String?
}

// MARK: - Streams & playback

struct VideoVariant: Hashable, Identifiable, Sendable {
    var id: String { url }
    var url: String
    var width: Int
    var height: Int
    var fps: Int
    var bandwidth: Int
    var codecs: String
    var label: String
    var isHDR: Bool
    /// Leading video codec identifier (for example `avc1`, `hvc1`, `av01`
    /// or `vp09`). Empty for older cached/direct entries.
    var videoCodec: String = ""
}

struct CaptionTrack: Hashable, Identifiable, Sendable {
    var id: String { "\(lang)-\(name)-\(auto)" }
    var lang: String
    var name: String
    var url: String
    var auto: Bool
}

struct CaptionCue: Hashable, Sendable {
    var start: Double
    var end: Double
    var text: String

    func contains(_ time: Double) -> Bool {
        time >= start && time < end
    }
}

/// One YouTube storyboard level (`playerStoryboardSpecRenderer.spec`). The
/// sprite sheets are static JPEG grids; the scrub bar crops a tile instead of
/// decoding video with a second AVPlayer.
struct StoryboardLevel: Hashable, Sendable {
    var baseURL: String
    var level: Int
    var tileWidth: Int
    var tileHeight: Int
    var frameCount: Int
    var columns: Int
    var rows: Int
    var intervalMs: Int
    var nameTemplate: String
    var signature: String

    var framesPerSheet: Int { max(1, columns * rows) }
    var sheetCount: Int {
        max(1, (max(1, frameCount) + framesPerSheet - 1) / framesPerSheet)
    }

    func frameIndex(at seconds: Double) -> Int {
        guard frameCount > 0, intervalMs > 0 else { return 0 }
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let raw = Int((clamped * 1000 / Double(intervalMs)).rounded(.down))
        return min(max(raw, 0), frameCount - 1)
    }

    func sheetIndex(forFrame index: Int) -> Int {
        min(max(0, index) / framesPerSheet, sheetCount - 1)
    }

    func tileIndex(forFrame index: Int) -> Int {
        max(0, index) % framesPerSheet
    }

    func sheetURL(sheetIndex: Int) -> URL? {
        let sheet = min(max(0, sheetIndex), sheetCount - 1)
        let name = nameTemplate.replacingOccurrences(of: "$M", with: String(sheet))
        var value = baseURL
            .replacingOccurrences(of: "$L", with: String(level))
            .replacingOccurrences(of: "$N", with: name)
        if !signature.isEmpty {
            value += (value.contains("?") ? "&" : "?") + "sigh=" + signature
        }
        return URL(string: value)
    }

    /// Best storyboard level for the 192×108 scrub card: highest resolution
    /// at or below `maxTileWidth`, otherwise the smallest available level.
    static func preferred(from levels: [StoryboardLevel],
                          maxTileWidth: Int = 320) -> StoryboardLevel? {
        let valid = levels.filter {
            $0.tileWidth > 0 && $0.tileHeight > 0 && $0.frameCount > 0
                && $0.columns > 0 && $0.rows > 0 && $0.intervalMs > 0
                && $0.baseURL.contains("$L") && $0.baseURL.contains("$N")
        }
        guard !valid.isEmpty else { return nil }
        let capped = valid.filter { $0.tileWidth <= maxTileWidth }
        if let best = capped.max(by: {
            ($0.tileWidth * $0.tileHeight, $0.level) < ($1.tileWidth * $1.tileHeight, $1.level)
        }) {
            return best
        }
        return valid.min(by: {
            ($0.tileWidth * $0.tileHeight, $0.level) < ($1.tileWidth * $1.tileHeight, $1.level)
        })
    }
}

struct StreamInfo: Sendable {
    var videoID: String
    var title: String = ""
    var author: String = ""
    var channelID: String = ""
    var lengthSeconds: Int = 0
    var description: String = ""
    var isLive: Bool = false
    var hlsURL: String
    var variants: [VideoVariant] = []
    /// Normalized HLS master playlist text for HLS sources. Used to rebuild a
    /// smaller master (for HDR/SDR selection and codec workarounds) while
    /// keeping audio renditions intact.
    var masterPlaylist: String? = nil
    var captions: [CaptionTrack] = []
    var originalLanguage: String?
    var storyboards: [StoryboardLevel] = []
    var source: String
}

struct SponsorSegment: Hashable, Identifiable, Sendable {
    var uuid: String
    var category: String
    var action: String
    var start: Double
    var end: Double

    var id: String { uuid.isEmpty ? "\(category)-\(start)-\(end)" : uuid }
    var duration: Double { max(0, end - start) }
    var categoryName: String { SponsorCategory.displayName(for: category) }
    var colorHex: UInt32 { SponsorCategory.colorHex(for: category) }
}

struct RYDVotes: Sendable {
    var likes: Int
    var dislikes: Int
    var rating: Double
}

// MARK: - Local library

/// YouTube history sections sometimes identify only a week or month instead of
/// a single day. The stored anchor day orders the entry on the timeline while
/// the label is derived relative to the current date at render time.
enum HistoryDatePrecision: String, Codable, Hashable, Sendable {
    case week
    case month
}

struct HistoryEntry: Codable, Hashable, Identifiable, Sendable {
    var video: VideoItem
    var watchedAt: Int
    var progress: Double
    var duration: Double
    /// Imported entries only have day-level watch dates from YouTube history
    /// sections, so their row shows a day label instead of a fake relative hour.
    var isImported: Bool = false
    /// Exact timestamp of the most recent in-app watch, retained as a reference
    /// for resume/progress and for the local-history view even when the row is
    /// promoted to a YouTube-imported timeline entry.
    var localWatchedAt: Int? = nil
    /// Non-nil when the source section only identified a week or month.
    var importedPrecision: HistoryDatePrecision? = nil
    /// Raw section text used only when a header could not be mapped to a day,
    /// week, or month, so unsupported labels remain honest.
    var importedDateLabel: String? = nil

    var id: String { video.id }
    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, progress / duration))
    }
}

struct LocalPlaylist: Codable, Hashable, Identifiable, Sendable {
    var id: Int64
    var name: String
    var systemKey: String?
    var createdAt: Int
    var items: [VideoItem] = []

    var isSystem: Bool { systemKey != nil }
}

struct DownloadRecord: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var videoID: String
    var title: String
    var channelName: String
    var quality: String
    var filePath: String
    var fileSize: Int64?
    var createdAt: Int
}

enum DownloadQuality: String, CaseIterable, Identifiable, Sendable {
    case best = "Best"
    case bestHDR = "Best (HDR)"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
    case audio = "Audio only (M4A)"

    var id: String { rawValue }

    /// Best single-file (muxed) format yt-dlp can fetch without ffmpeg.
    var muxedSelector: String {
        switch self {
        case .best: return "b[ext=mp4][vcodec^=avc1]/b[ext=mp4]/b"
        case .bestHDR: return "b[ext=mp4][dynamic_range^=HDR]/b[ext=mp4][dynamic_range^=HLG]/b[ext=mp4][vcodec^=avc1]/b[ext=mp4]/b"
        case .p1080: return "b[height<=1080][ext=mp4][vcodec^=avc1]/b[height<=1080][ext=mp4]/b[height<=1080]/b[ext=mp4]/b"
        case .p720: return "b[height<=720][ext=mp4][vcodec^=avc1]/b[height<=720][ext=mp4]/b[height<=720]/b[ext=mp4]/b"
        case .p480: return "b[height<=480][ext=mp4][vcodec^=avc1]/b[height<=480][ext=mp4]/b[height<=480]/b[ext=mp4]/b"
        case .audio: return "ba[ext=m4a]/ba"
        }
    }

    /// Adaptive video+audio selectors used when ffmpeg is installed for merging.
    var ffmpegSelector: String {
        switch self {
        case .best: return "bv*[ext=mp4][vcodec^=avc1]+ba[ext=m4a]/bv*+ba/b[ext=mp4]/b"
        case .bestHDR: return "bv*[dynamic_range^=HDR][ext=mp4]+ba[ext=m4a]/bv*[dynamic_range^=HDR]+ba/bv*[dynamic_range^=HLG][ext=mp4]+ba[ext=m4a]/bv*[dynamic_range^=HLG]+ba/bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/b"
        case .p1080: return "bv*[height<=1080][ext=mp4][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=1080]+ba/b[height<=1080][ext=mp4]/b[height<=1080]/b"
        case .p720: return "bv*[height<=720][ext=mp4][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=720]+ba/b[height<=720][ext=mp4]/b[height<=720]/b"
        case .p480: return "bv*[height<=480][ext=mp4][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=480]+ba/b[height<=480][ext=mp4]/b[height<=480]/b"
        case .audio: return "ba[ext=m4a]/ba"
        }
    }
}

// MARK: - Explore categories (same channels Stream Tube uses)

struct ExploreCategory: Hashable, Identifiable, Sendable {
    var name: String
    var channelID: String
    var symbol: String

    var id: String { channelID }

    static let all: [ExploreCategory] = [
        .init(name: "Music", channelID: "UC-9-kyTW8ZkZNDHQJ6FgpwQ", symbol: "music.note"),
        .init(name: "Gaming", channelID: "UCOpNcN46UbXVtpKMrmU4Abg", symbol: "gamecontroller"),
        .init(name: "News", channelID: "UCYfdidRxbB8Qhf0Nx7ioOYw", symbol: "newspaper"),
        .init(name: "Sports", channelID: "UCEgdi0XIXXZ-qJOFPf4JSKw", symbol: "sportscourt"),
        .init(name: "Live", channelID: "UC4R8DWoMoI7CAwX8_LjQHig", symbol: "dot.radiowaves.left.and.right"),
        .init(name: "Fashion & Beauty", channelID: "UCrpQ4p1Ql_hG8rKXIKM1MOQ", symbol: "tshirt"),
        .init(name: "Learning", channelID: "UCtFRv9O2AHqOZjjynzrv-xg", symbol: "lightbulb"),
    ]
}
