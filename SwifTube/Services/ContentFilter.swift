import Foundation

/// Applies the user's distraction-free and keyword filters to any video list.
enum ContentFilter {
    private struct Criteria {
        let hideShorts: Bool
        let hideLive: Bool
        let hideUpcoming: Bool
        let hideMembersOnly: Bool
        let hideWatched: Bool
        let keywords: [String]
        let watched: Set<String>

        init(settings: AppSettingsData, watched: Set<String>) {
            hideShorts = settings.hideShorts
            hideLive = settings.hideLive
            hideUpcoming = settings.hideUpcoming
            hideMembersOnly = settings.hideMembersOnly
            hideWatched = settings.hideWatched
            var lowered: [String] = []
            lowered.reserveCapacity(settings.blockedKeywords.count)
            for raw in settings.blockedKeywords {
                let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !keyword.isEmpty { lowered.append(keyword) }
            }
            keywords = lowered
            self.watched = watched
        }
    }

    private static func allows(_ video: VideoItem, criteria: Criteria) -> Bool {
        if criteria.hideShorts, video.isShort { return false }
        if criteria.hideLive, video.isLive { return false }
        if criteria.hideUpcoming, video.isUpcoming { return false }
        if criteria.hideMembersOnly, video.isMembersOnly { return false }
        if criteria.hideWatched, criteria.watched.contains(video.id) { return false }
        if !criteria.keywords.isEmpty {
            let title = video.title.lowercased()
            let channel = video.channelName.lowercased()
            for keyword in criteria.keywords {
                if title.contains(keyword) || channel.contains(keyword) { return false }
            }
        }
        return true
    }

    static func allows(_ video: VideoItem, settings: AppSettingsData, watched: Set<String>) -> Bool {
        allows(video, criteria: Criteria(settings: settings, watched: watched))
    }

    static func filter(_ videos: [VideoItem], settings: AppSettingsData, watched: Set<String>) -> [VideoItem] {
        let criteria = Criteria(settings: settings, watched: watched)
        return videos.filter { allows($0, criteria: criteria) }
    }

    static func filter(_ items: [FeedItem], settings: AppSettingsData, watched: Set<String>) -> [FeedItem] {
        let criteria = Criteria(settings: settings, watched: watched)
        return items.filter { item in
            switch item {
            case .video(let video): return allows(video, criteria: criteria)
            case .channel, .playlist: return true
            }
        }
    }

    /// Removes duplicate videos while preserving order.
    static func dedupe(_ videos: [VideoItem]) -> [VideoItem] {
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    /// Newest first, with one busy channel not dominating the first screen.
    static func spreadByChannel(_ videos: [VideoItem], maxPerChannel: Int = 3) -> [VideoItem] {
        var counts: [String: Int] = [:]
        var primary: [VideoItem] = []
        var overflow: [VideoItem] = []
        for video in videos {
            let key = video.channelID ?? video.channelName
            let count = counts[key, default: 0]
            if count < maxPerChannel {
                primary.append(video)
                counts[key] = count + 1
            } else {
                overflow.append(video)
            }
        }
        return primary + overflow
    }
}
