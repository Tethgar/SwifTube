import Foundation

/// Parsers that turn Innertube JSON into SwifTube's models. The traversal rules
/// mirror the original Stream Tube client: ads are skipped at the renderer
/// level, and both the classic (`videoRenderer`) and newer (`lockupViewModel`)
/// layouts are understood.
enum InnerTubeParser {

    // MARK: - Generic item collection

    private static let skippedSections: Set<String> = [
        "frameworkUpdates", "topbar", "header", "engagementPanels", "playerOverlays", "menu",
        "endScreen", "onResponseReceivedCommands",
    ]

    static let videoKeys: Set<String> = [
        "videoRenderer", "compactVideoRenderer", "gridVideoRenderer", "playlistVideoRenderer",
        "playlistPanelVideoRenderer", "videoWithContextRenderer",
    ]

    private static let playlistKeys: Set<String> = [
        "playlistRenderer", "gridPlaylistRenderer", "radioRenderer", "compactPlaylistRenderer", "gridShowRenderer",
    ]

    static func defaultThumbnail(_ id: String) -> String {
        "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
    }

    static func collectItems(_ root: JSONValue) -> FeedPage {
        var page = FeedPage()
        page.chips = parseFeedChips(root)
        walk(root, into: &page)
        return page
    }

    /// Personalized topic filters from the official home feed
    /// (`feedFilterChipBarRenderer` / `chipCloudRenderer`). Supports both the
    /// classic `chipCloudChipRenderer` shape and the newer `chipViewModel`
    /// model, and ignores non-navigation chips such as "Custom feed".
    static func parseFeedChips(_ root: JSONValue) -> [FeedChip] {
        var nodes: [JSONValue] = []
        let containerKeys = ["feedFilterChipBarRenderer", "chipCloudRenderer", "chipCloudViewModel", "chipBarViewModel"]
        var foundContainer = false
        for key in containerKeys {
            let containers = root.findAll(key)
            if !containers.isEmpty { foundContainer = true }
            for container in containers {
                collectChipNodes(container, into: &nodes)
            }
        }
        if !foundContainer {
            collectChipNodes(root, into: &nodes)
        }

        var chips: [FeedChip] = []
        var seenTitles = Set<String>()
        for node in nodes {
            guard let chip = parseFeedChip(node),
                  !chip.title.isEmpty,
                  seenTitles.insert(chip.title).inserted else { continue }
            chips.append(chip)
        }
        return chips
    }

    private static func collectChipNodes(_ value: JSONValue, into out: inout [JSONValue]) {
        switch value {
        case .object(let object):
            var matched = false
            for key in ["chipCloudChipRenderer", "chipViewModel", "chipCloudChipViewModel"] {
                if let child = object[key] {
                    out.append(child)
                    matched = true
                }
            }
            if !matched {
                for (key, child) in object where key.lowercased().contains("chip") {
                    if parseFeedChip(child) != nil {
                        out.append(child)
                        matched = true
                    }
                }
            }
            if !matched {
                for (_, child) in object {
                    collectChipNodes(child, into: &out)
                }
            }
        case .array(let array):
            for child in array {
                collectChipNodes(child, into: &out)
            }
        default:
            break
        }
    }

    private static func parseFeedChip(_ chip: JSONValue) -> FeedChip? {
        let title = (JSONHelpers.optText(chip["text"]) ?? JSONHelpers.optText(chip["title"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.lowercased().contains("custom feed"),
              let token = chipContinuationToken(chip), !token.isEmpty else { return nil }
        let selected = chip["isSelected"]?.boolValue ?? chip["selected"]?.boolValue ?? false
        return FeedChip(title: title, token: token, selected: selected)
    }

    private static func chipContinuationToken(_ chip: JSONValue) -> String? {
        if let command = chip.find("continuationCommand") {
            if let token = command["token"]?.stringValue { return token }
            if let token = command["continuation"]?.stringValue { return token }
        }
        if let token = chip["tapCommand"]?.find("token")?.stringValue { return token }
        if let token = chip["navigationEndpoint"]?.find("token")?.stringValue { return token }
        return nil
    }

    private static func walk(_ value: JSONValue, into page: inout FeedPage) {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if JSONHelpers.adRenderers.contains(key) { continue }
                if videoKeys.contains(key) {
                    if let video = parseVideoRenderer(child) { page.items.append(.video(video)) }
                } else if key == "tileRenderer" {
                    if let video = parseTile(child) { page.items.append(.video(video)) }
                } else if key == "reelItemRenderer" {
                    if let video = parseReelItem(child) { page.items.append(.video(video)) }
                } else if key == "shortsLockupViewModel" {
                    if let video = parseShortsLockup(child) { page.items.append(.video(video)) }
                } else if key == "nextContinuationData" {
                    if let token = child["continuation"]?.stringValue { page.continuation = token }
                } else if key == "lockupViewModel" {
                    if let item = parseLockup(child) { page.items.append(item) }
                } else if key == "channelRenderer" || key == "gridChannelRenderer" {
                    if let channel = parseChannelRenderer(child) { page.items.append(.channel(channel)) }
                } else if playlistKeys.contains(key) {
                    if let playlist = parsePlaylistRenderer(child) { page.items.append(.playlist(playlist)) }
                } else if key == "continuationItemRenderer" {
                    if let token = continuationToken(child) { page.continuation = token }
                } else if key == "continuationItemViewModel" {
                    if let token = child["continuationCommand"]?.find("token")?.stringValue {
                        page.continuation = token
                    }
                } else if skippedSections.contains(key) {
                    continue
                } else {
                    walk(child, into: &page)
                }
            }
        case .array(let array):
            for child in array { walk(child, into: &page) }
        default:
            break
        }
    }

    static func continuationToken(_ value: JSONValue) -> String? {
        if let token = value.pointer("/continuationEndpoint/continuationCommand/token")?.stringValue { return token }
        if let token = value.pointer("/button/buttonRenderer/command/continuationCommand/token")?.stringValue { return token }
        return value.find("continuationCommand")?["token"]?.stringValue
    }

    // MARK: - Video renderers

    static func parseVideoRenderer(_ r: JSONValue) -> VideoItem? {
        guard !JSONHelpers.isAd(r), let id = r["videoId"]?.stringValue else { return nil }
        let title = JSONHelpers.oneLine(JSONHelpers.optText(r["title"]) ?? JSONHelpers.optText(r["headline"]) ?? "")
        let owner = r["ownerText"] ?? r["longBylineText"] ?? r["shortBylineText"]
        let channelName = JSONHelpers.oneLine(owner?.text ?? "")
        let channelID = owner?.pointer("/runs/0/navigationEndpoint/browseEndpoint/browseId")?.stringValue
        var durationText = JSONHelpers.optText(r["lengthText"])
        if durationText == nil {
            durationText = JSONHelpers.optText(r.findAll("thumbnailOverlayTimeStatusRenderer").first?["text"])
        }
        var isLive = durationText?.caseInsensitiveCompare("live") == .orderedSame
        if let badges = r["badges"]?.arrayValue {
            for badge in badges {
                let renderer = badge["metadataBadgeRenderer"] ?? badge
                let style = renderer["style"]?.stringValue ?? ""
                let label = JSONHelpers.optText(renderer["label"]) ?? ""
                if style.contains("LIVE") || label.caseInsensitiveCompare("live") == .orderedSame { isLive = true }
            }
        }
        let isUpcoming = r["upcomingEventData"] != nil && !r["upcomingEventData"]!.isNull
        let publishedText = JSONHelpers.optText(r["publishedTimeText"])
        let viewsText = JSONHelpers.optText(r["shortViewCountText"]) ?? JSONHelpers.optText(r["viewCountText"])
        let snippet = r.pointer("/detailedMetadataSnippets/0/snippetText")?.text
        let avatar = JSONHelpers.smallThumb(
            r.pointer("/channelThumbnailSupportedRenderers/channelThumbnailWithLinkRenderer/thumbnail") ?? r["channelThumbnail"]
        )
        let isShort = r.pointer("/navigationEndpoint/reelWatchEndpoint") != nil
        let thumbnail = JSONHelpers.bestThumb(r["thumbnail"]) ?? defaultThumbnail(id)
        return VideoItem(
            id: id,
            title: title,
            channelName: channelName,
            channelID: channelID,
            channelAvatar: avatar,
            thumbnail: thumbnail,
            durationText: isLive ? nil : durationText,
            durationSeconds: durationText.flatMap(TimeFormat.parseDuration),
            viewsText: viewsText,
            publishedText: publishedText,
            publishedTimestamp: TimeFormat.parseRelativeTime(publishedText),
            descriptionSnippet: (snippet?.isEmpty ?? true) ? nil : snippet,
            isLive: isLive,
            isShort: isShort,
            isUpcoming: isUpcoming,
            isMembersOnly: JSONHelpers.isMembersOnly(r)
        )
    }

    static func parseReelItem(_ r: JSONValue) -> VideoItem? {
        guard let id = r["videoId"]?.stringValue else { return nil }
        return VideoItem(
            id: id,
            title: JSONHelpers.oneLine(r["headline"]?.text ?? ""),
            thumbnail: "https://i.ytimg.com/vi/\(id)/oar2.jpg",
            viewsText: JSONHelpers.optText(r["viewCountText"]),
            isShort: true
        )
    }

    /// TV client tiles — the video cards of the signed-in Home and
    /// Subscriptions feeds (same rules as the upstream app's `parse_tile`).
    static func parseTile(_ t: JSONValue) -> VideoItem? {
        guard !JSONHelpers.isAd(t) else { return nil }
        let contentType = t["contentType"]?.stringValue ?? ""
        if !contentType.isEmpty, contentType != "TILE_CONTENT_TYPE_VIDEO" { return nil }
        guard let id = t["contentId"]?.stringValue ?? t.pointer("/onSelectCommand/watchEndpoint/videoId")?.stringValue else { return nil }
        guard let meta = t.pointer("/metadata/tileMetadataRenderer") else { return nil }
        let title = JSONHelpers.oneLine(JSONHelpers.optText(meta["title"]) ?? "")
        let images = t.pointer("/header/tileHeaderRenderer/thumbnail")
        let thumbnail = JSONHelpers.bestThumb(images) ?? defaultThumbnail(id)
        let overlays = t.findAll("thumbnailOverlayTimeStatusRenderer")
        let badge = overlays.first.flatMap { JSONHelpers.optText($0["text"]) }
        let isLive = overlays.contains { $0["style"]?.stringValue == "LIVE" }
        var parts: [String] = []
        var channelID: String?
        for line in meta["lines"]?.arrayValue ?? [] {
            for item in line.pointer("/lineRenderer/items")?.arrayValue ?? [] {
                let r = item["lineItemRenderer"] ?? item
                if channelID == nil {
                    channelID = r.find("browseEndpoint")?["browseId"]?.stringValue
                }
                let text = (JSONHelpers.optText(r["text"]) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " •"))
                if !text.isEmpty { parts.append(text) }
            }
        }
        if channelID == nil {
            channelID = t.findAll("browseEndpoint").compactMap { $0["browseId"]?.stringValue }.first { $0.hasPrefix("UC") }
        }
        let published = parts.first { part in
            let low = part.lowercased()
            return low.contains("ago") || low.contains("streamed") || TimeFormat.parseRelativeTime(part) != nil
        }
        let views = parts.first { part in
            let low = part.lowercased()
            return low.contains("view") || low.contains("watching")
        } ?? parts.dropFirst().first { part in
            part != published && (part.first?.isNumber ?? false)
        }
        let channelName = parts.first { $0 != views && $0 != published } ?? ""
        let durationText = badge.flatMap { TimeFormat.parseDuration($0) != nil ? $0 : nil }
        // Show tiles (podcasts/series) use their badge for episode count and
        // their two metadata lines for the latest episode and channel. Surface
        // that episode like the upstream player, pointing at the show playlist.
        let showPlaylist: String? = t.pointer("/onSelectCommand/browseEndpoint/browseId")?.stringValue
            .flatMap { $0.hasPrefix("VL") ? String($0.dropFirst(2)) : nil }
            ?? t.pointer("/onSelectCommand/watchEndpoint/playlistId")?.stringValue
                .flatMap { $0.hasPrefix("OL") ? $0 : nil }
        let isShow = showPlaylist != nil
        var finalTitle = title
        var finalChannelName = JSONHelpers.oneLine(channelName)
        var finalViews = views
        if isShow, parts.count == 2, views == nil, published == nil {
            let size = durationText == nil ? badge : nil
            finalViews = [title, size].compactMap { $0 }.joined(separator: " • ")
            finalTitle = parts[0]
            finalChannelName = JSONHelpers.oneLine(parts[1])
        }
        return VideoItem(
            id: id,
            title: finalTitle,
            channelName: finalChannelName,
            channelID: channelID,
            thumbnail: thumbnail,
            durationText: durationText,
            durationSeconds: durationText.flatMap(TimeFormat.parseDuration),
            viewsText: finalViews,
            publishedText: published,
            publishedTimestamp: published.flatMap { TimeFormat.parseRelativeTime($0) },
            isLive: isLive,
            playlistID: showPlaylist,
            isMembersOnly: JSONHelpers.isMembersOnly(t)
        )
    }

    static func parseShortsLockup(_ r: JSONValue) -> VideoItem? {
        var id = r.pointer("/onTap/innertubeCommand/reelWatchEndpoint/videoId")?.stringValue
        if id == nil, let entity = r["entityId"]?.stringValue {
            id = entity.replacingOccurrences(of: "shorts-shelf-item-", with: "")
        }
        guard let id else { return nil }
        let title = r.pointer("/overlayMetadata/primaryText/content")?.stringValue ?? ""
        var views = r.pointer("/overlayMetadata/secondaryText/content")?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if views?.isEmpty != false {
            let parts = (r.pointer("/overlayMetadata/secondRow/metadataParts")?.arrayValue ?? []).compactMap { part -> String? in
                let text = part.pointer("/text/content")?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
                return text.isEmpty ? nil : text
            }
            views = parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        let thumb = JSONHelpers.bestThumb(r["thumbnail"]) ?? "https://i.ytimg.com/vi/\(id)/oar2.jpg"
        return VideoItem(id: id, title: title, thumbnail: thumb, viewsText: views, isShort: true)
    }

    static func parseLockup(_ l: JSONValue) -> FeedItem? {
        guard !JSONHelpers.isAd(l), let id = l["contentId"]?.stringValue else { return nil }
        let contentType = l["contentType"]?.stringValue ?? ""
        guard let meta = l.pointer("/metadata/lockupMetadataViewModel") else { return nil }
        let title = JSONHelpers.oneLine(meta.pointer("/title/content")?.stringValue ?? "")
        let thumbViewModel = l.pointer("/contentImage/thumbnailViewModel")
            ?? l.pointer("/contentImage/collectionThumbnailViewModel/primaryThumbnail/thumbnailViewModel")
        let images = thumbViewModel?["image"]
        let thumbnail = JSONHelpers.bestThumb(images)
        let badges = thumbViewModel?.findAll("thumbnailBadgeViewModel").compactMap { badge -> String? in
            let text = badge["text"]?.stringValue ?? badge["text"]?.text ?? ""
            return text.isEmpty ? nil : text
        } ?? []

        var channelName: String?
        var channelID: String?
        var views: String?
        var published: String?
        var others: [String] = []

        if let rows = meta.pointer("/metadata/contentMetadataViewModel/metadataRows")?.arrayValue {
            for row in rows {
                for part in row["metadataParts"]?.arrayValue ?? [] {
                    guard let text = part.pointer("/text/content")?.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { continue }
                    let browse = part.find("browseEndpoint")?["browseId"]?.stringValue
                    let low = text.lowercased()
                    if let browse, browse.hasPrefix("UC") {
                        channelName = text
                        channelID = browse
                    } else if low.contains("view") || low.contains("watching") || low.contains("waiting") {
                        views = text
                    } else if low.contains("ago") || low.contains("streamed") || low.contains("premiere") || low.contains("scheduled") {
                        published = text
                    } else {
                        others.append(text)
                    }
                }
            }
        }

        if channelID == nil {
            channelID = meta.pointer("/image/decoratedAvatarViewModel/rendererContext/commandContext/onTap/innertubeCommand/browseEndpoint/browseId")?.stringValue
        }
        let avatar = JSONHelpers.smallThumb(meta.pointer("/image/decoratedAvatarViewModel/avatar/avatarViewModel/image"))
        if channelID == nil {
            channelID = l.findAll("browseEndpoint").compactMap { $0["browseId"]?.stringValue }.first { $0.hasPrefix("UC") }
        }
        if channelName == nil { channelName = others.first }

        switch contentType {
        case "LOCKUP_CONTENT_TYPE_VIDEO", "LOCKUP_CONTENT_TYPE_MUSIC", "LOCKUP_CONTENT_TYPE_SHORT":
            let isShort = contentType == "LOCKUP_CONTENT_TYPE_SHORT"
            let isLive = badges.contains { $0.caseInsensitiveCompare("live") == .orderedSame }
            let isUpcoming = badges.contains { $0.caseInsensitiveCompare("upcoming") == .orderedSame }
            let durationText = badges.first { TimeFormat.parseDuration($0) != nil }
            if published == nil { published = others.first { TimeFormat.parseRelativeTime($0) != nil } }
            if views == nil {
                views = others.first { candidate in
                    guard candidate != published, candidate != channelName, let first = candidate.first else { return false }
                    return first.isNumber
                }
            }
            if let v = views, v.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," || "KMB".contains($0) }) {
                views = "\(v) views"
            }
            return .video(VideoItem(
                id: id,
                title: title,
                channelName: JSONHelpers.oneLine(channelName ?? ""),
                channelID: channelID,
                channelAvatar: avatar,
                thumbnail: thumbnail ?? defaultThumbnail(id),
                durationText: durationText,
                durationSeconds: durationText.flatMap(TimeFormat.parseDuration),
                viewsText: views,
                publishedText: published,
                publishedTimestamp: TimeFormat.parseRelativeTime(published),
                isLive: isLive,
                isShort: isShort,
                isUpcoming: isUpcoming,
                isMembersOnly: JSONHelpers.isMembersOnly(l)
            ))
        case "LOCKUP_CONTENT_TYPE_PLAYLIST", "LOCKUP_CONTENT_TYPE_PODCAST", "LOCKUP_CONTENT_TYPE_ALBUM",
             "LOCKUP_CONTENT_TYPE_COURSE", "LOCKUP_CONTENT_TYPE_SHOW":
            let firstVideo = l.find("watchEndpoint")?["videoId"]?.stringValue
            return .playlist(PlaylistItem(
                id: id,
                title: title,
                thumbnail: thumbnail,
                channelName: channelName.map(JSONHelpers.oneLine),
                channelID: channelID,
                videoCountText: badges.first,
                firstVideoID: firstVideo
            ))
        default:
            return nil
        }
    }

    static func parseChannelRenderer(_ r: JSONValue) -> ChannelItem? {
        guard let id = r["channelId"]?.stringValue else { return nil }
        let a = JSONHelpers.optText(r["subscriberCountText"])
        let b = JSONHelpers.optText(r["videoCountText"])
        let handle: String?
        let subscribers: String?
        if let a, a.hasPrefix("@") {
            handle = a
            subscribers = b
        } else {
            handle = nil
            subscribers = a
        }
        return ChannelItem(
            id: id,
            name: JSONHelpers.oneLine(JSONHelpers.optText(r["title"]) ?? ""),
            avatar: JSONHelpers.bestThumb(r["thumbnail"]),
            handle: handle,
            subscribersText: subscribers,
            videoCountText: handle == nil ? b : nil,
            description: JSONHelpers.optText(r["descriptionSnippet"])
        )
    }

    static func parsePlaylistRenderer(_ r: JSONValue) -> PlaylistItem? {
        var id = r["playlistId"]?.stringValue
        if id == nil, let browse = r.pointer("/navigationEndpoint/browseEndpoint/browseId")?.stringValue, browse.hasPrefix("VL") {
            let stripped = String(browse.dropFirst(2))
            if !stripped.isEmpty { id = stripped }
        }
        guard let id else { return nil }
        let thumbnail = JSONHelpers.bestThumb(r["thumbnails"]?.arrayValue?.first)
            ?? JSONHelpers.bestThumb(r["thumbnail"])
            ?? JSONHelpers.bestThumb(r.pointer("/thumbnailRenderer/playlistVideoThumbnailRenderer/thumbnail"))
            ?? JSONHelpers.bestThumb(r.pointer("/thumbnailRenderer/showCustomThumbnailRenderer/thumbnail"))
        let owner = r["longBylineText"] ?? r["shortBylineText"]
        let count = JSONHelpers.optText(r["videoCountText"])
            ?? JSONHelpers.optText(r["videoCountShortText"])
            ?? JSONHelpers.optText(r.find("thumbnailOverlayBottomPanelRenderer")?["text"])
            ?? r["videoCount"].flatMap { value -> String? in
                if let count = value.stringValue { return "\(count) videos" }
                return nil
            }
        return PlaylistItem(
            id: id,
            title: JSONHelpers.oneLine(JSONHelpers.optText(r["title"]) ?? ""),
            thumbnail: thumbnail,
            channelName: owner.map { JSONHelpers.oneLine($0.text) },
            channelID: owner?.pointer("/runs/0/navigationEndpoint/browseEndpoint/browseId")?.stringValue,
            videoCountText: count,
            firstVideoID: r.pointer("/navigationEndpoint/watchEndpoint/videoId")?.stringValue
        )
    }

    // MARK: - Channel pages

    static func parseChannelPage(_ r: JSONValue, channelID: String) -> ChannelPage {
        var info = ChannelItem(id: channelID)
        if let md = r.pointer("/metadata/channelMetadataRenderer") {
            info.name = JSONHelpers.oneLine(md["title"]?.stringValue ?? "")
            info.description = md["description"]?.stringValue
            info.avatar = JSONHelpers.bestThumb(md["avatar"])
            if let externalID = md["externalId"]?.stringValue, !externalID.isEmpty { info.id = externalID }
            if let vanity = md["vanityChannelUrl"]?.stringValue {
                info.handle = vanity.split(separator: "/").last.map(String.init)
            }
        }
        var banner: String?
        if let ph = r.pointer("/header/pageHeaderRenderer/content/pageHeaderViewModel") {
            if info.name.isEmpty {
                info.name = JSONHelpers.oneLine(ph.pointer("/title/dynamicTextViewModel/text/content")?.stringValue ?? "")
            }
            if info.avatar == nil {
                info.avatar = JSONHelpers.bestThumb(ph.pointer("/image/decoratedAvatarViewModel/avatar/avatarViewModel/image"))
            }
            banner = JSONHelpers.bestThumb(ph.pointer("/banner/imageBannerViewModel/image"))
            if let rows = ph.pointer("/metadata/contentMetadataViewModel/metadataRows")?.arrayValue {
                for row in rows {
                    for part in row["metadataParts"]?.arrayValue ?? [] {
                        guard let text = part.pointer("/text/content")?.stringValue else { continue }
                        let low = text.lowercased()
                        if text.hasPrefix("@") { info.handle = text }
                        else if low.contains("subscriber") { info.subscribersText = text }
                        else if low.contains("video") { info.videoCountText = text }
                    }
                }
            }
        } else if let c4 = r.pointer("/header/c4TabbedHeaderRenderer") {
            banner = JSONHelpers.bestThumb(c4["banner"])
            info.subscribersText = JSONHelpers.optText(c4["subscriberCountText"])
            if let name = JSONHelpers.optText(c4["title"]), info.name.isEmpty { info.name = name }
            if info.avatar == nil { info.avatar = JSONHelpers.bestThumb(c4["avatar"]) }
        }

        // Some channel layouts put the avatar and banner under the legacy microformat.
        if info.avatar == nil {
            info.avatar = JSONHelpers.bestThumb(r.pointer("/microformat/microformatDataRenderer/thumbnail"))
        }

        var tabs: [ChannelTab] = []
        var page = FeedPage()
        var sortChips: [SortChip] = []
        if let rawTabs = r.pointer("/contents/twoColumnBrowseResultsRenderer/tabs")?.arrayValue {
            for tab in rawTabs {
                guard let tr = tab["tabRenderer"] ?? tab["expandableTabRenderer"] else { continue }
                let title = tr["title"]?.stringValue ?? ""
                let selected = tr["selected"]?.boolValue ?? false
                let params = tr["endpoint"]?.pointer("/browseEndpoint/params")?.stringValue
                if selected, let content = tr["content"] {
                    page = collectItems(content)
                    sortChips = parseSortChips(content)
                }
                if !title.isEmpty {
                    tabs.append(ChannelTab(title: title, kind: tabKind(tr, title: title), params: params, selected: selected))
                }
            }
        }
        // Header tabs in the newer page header layout.
        if tabs.isEmpty, let headerTabs = r.pointer("/header/pageHeaderRenderer/content/pageHeaderViewModel/tabs")?.arrayValue {
            for tab in headerTabs {
                let selected = tab["selected"]?.boolValue ?? false
                let title = tab["tabRenderer"]?.pointer("/content/contentMetadataViewModel/title/content")?.stringValue
                    ?? tab["tabRenderer"]?["title"]?.stringValue
                    ?? tab["title"]?.stringValue ?? ""
                let params = tab.find("browseEndpoint")?["params"]?.stringValue
                if !title.isEmpty {
                    tabs.append(ChannelTab(title: title, kind: tabKind(tab, title: title), params: params, selected: selected))
                }
            }
        }

        for index in page.items.indices {
            guard case .video(var video) = page.items[index] else { continue }
            if video.channelName.isEmpty { video.channelName = info.name }
            if video.channelID == nil { video.channelID = info.id }
            if video.channelAvatar == nil { video.channelAvatar = info.avatar }
            page.items[index] = .video(video)
        }

        return ChannelPage(info: info, banner: banner, tabs: tabs, page: page, sortChips: sortChips)
    }

    static func parseSortChips(_ content: JSONValue) -> [SortChip] {
        var out: [SortChip] = []
        for chip in content.findAll("chipViewModel") {
            let title = JSONHelpers.optText(chip["text"]) ?? ""
            guard !title.isEmpty, let token = chip["tapCommand"]?.find("token")?.stringValue else { continue }
            out.append(SortChip(title: title, token: token, selected: chip["selected"]?.boolValue ?? false))
        }
        if out.isEmpty {
            for chip in content.findAll("chipCloudChipRenderer") {
                let title = JSONHelpers.optText(chip["text"]) ?? ""
                guard !title.isEmpty,
                      let token = chip.pointer("/navigationEndpoint/continuationCommand/token")?.stringValue else { continue }
                out.append(SortChip(title: title, token: token, selected: chip["isSelected"]?.boolValue ?? false))
            }
        }
        return out
    }

    static func tabKind(_ tab: JSONValue, title: String) -> String {
        if let url = tab.pointer("/endpoint/commandMetadata/webCommandMetadata/url")?.stringValue,
           let path = url.split(separator: "?").first?.split(separator: "/").last {
            let kind = String(path).lowercased()
            if !kind.isEmpty, !kind.hasPrefix("@"), !kind.hasPrefix("uc") { return kind }
        }
        switch title {
        case "Home": return "featured"
        case "Live": return "streams"
        default: return title.lowercased()
        }
    }

    // MARK: - Playlist pages

    static func parsePlaylistPage(_ r: JSONValue, playlistID: String) -> PlaylistPage {
        var page = collectItems(r["contents"] ?? .null)
        var info = PlaylistItem(id: playlistID)
        if let md = r.pointer("/metadata/playlistMetadataRenderer") {
            info.title = JSONHelpers.oneLine(md["title"]?.stringValue ?? "")
        }
        var description: String?
        if let header = r.pointer("/header/pageHeaderRenderer") {
            if info.title.isEmpty { info.title = JSONHelpers.oneLine(header["pageTitle"]?.stringValue ?? "") }
            for parts in header.findAll("metadataParts") {
                for part in parts.arrayValue ?? [] {
                    guard let text = part.pointer("/text/content")?.stringValue else { continue }
                    if let browse = part.find("browseEndpoint")?["browseId"]?.stringValue, browse.hasPrefix("UC") {
                        info.channelID = browse
                        info.channelName = text.hasPrefix("by ") ? String(text.dropFirst(3)) : text
                    } else if text.lowercased().contains("video") {
                        info.videoCountText = text
                    }
                }
            }
            description = header.find("descriptionPreviewViewModel")?.pointer("/description/content")?.stringValue
            if info.videoCountText == nil {
                info.videoCountText = JSONHelpers.optText(header.find("videoCountText"))
            }
        } else if let header = r.pointer("/header/playlistHeaderRenderer") {
            info.videoCountText = JSONHelpers.optText(header["numVideosText"])
            info.channelName = JSONHelpers.optText(header["ownerText"])
            description = JSONHelpers.optText(header["descriptionText"])
        }
        let videos = page.items.compactMap(\.video)
        info.thumbnail = videos.first?.thumbnail
        info.firstVideoID = videos.first?.id
        page.items = videos.map { .video($0) }
        return PlaylistPage(info: info, description: description, videos: videos, continuation: page.continuation)
    }

    // MARK: - Watch page

    static func chaptersFromDescription(_ description: String) -> [Chapter] {
        var out: [Chapter] = []
        for rawLine in description.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let words = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            var timestampIndex: Int?
            var timestampSeconds: Int?
            for (index, word) in words.enumerated() {
                let cleaned = word.trimmingCharacters(in: CharacterSet(charactersIn: "()[]-–"))
                if cleaned.contains(":"), let seconds = TimeFormat.parseDuration(cleaned) {
                    timestampIndex = index
                    timestampSeconds = seconds
                    break
                }
                if index > 1 { break }
            }
            guard let index = timestampIndex, let seconds = timestampSeconds else { continue }
            let title = words.enumerated().filter { $0.offset != index }.map(\.element).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: "-–:| ").union(.whitespaces))
            out.append(Chapter(title: title, start: Double(seconds), thumbnail: nil))
        }
        if out.count >= 3, out.first?.start == 0 { return out }
        return []
    }

    static func parseWatchInfo(_ r: JSONValue, videoID: String, requestedPlaylistID: String?) -> WatchInfo {
        var info = WatchInfo(id: videoID)
        let results = r.pointer("/contents/twoColumnWatchNextResults") ?? .null

        if let primary = results.find("videoPrimaryInfoRenderer") {
            info.title = JSONHelpers.oneLine(JSONHelpers.optText(primary["title"]) ?? "")
            info.viewsText = primary.pointer("/viewCount/videoViewCountRenderer/viewCount")?.text ?? ""
            info.dateText = JSONHelpers.optText(primary["dateText"]) ?? ""
            info.isLive = primary.pointer("/viewCount/videoViewCountRenderer/isLive")?.boolValue ?? false
            if let like = primary.find("likeButtonViewModel"),
               let title = like.find("defaultButtonViewModel")?.pointer("/buttonViewModel/title")?.stringValue {
                info.likesText = title
            }
        }

        if let secondary = results.find("videoSecondaryInfoRenderer") {
            if let owner = secondary.pointer("/owner/videoOwnerRenderer") {
                info.channel.name = JSONHelpers.oneLine(JSONHelpers.optText(owner["title"]) ?? "")
                info.channel.id = owner.pointer("/navigationEndpoint/browseEndpoint/browseId")?.stringValue
                    ?? owner.pointer("/title/runs/0/navigationEndpoint/browseEndpoint/browseId")?.stringValue
                    ?? ""
                info.channel.avatar = JSONHelpers.bestThumb(owner["thumbnail"])
                info.channel.subscribersText = JSONHelpers.optText(owner["subscriberCountText"])
                if info.channel.name.isEmpty {
                    info.channel.name = JSONHelpers.oneLine(owner.pointer("/attributedTitle/content")?.stringValue ?? "")
                }
                if info.channel.id.isEmpty || info.channel.avatar == nil {
                    if let first = owner.findAll("listItemViewModel").first {
                        if info.channel.id.isEmpty {
                            info.channel.id = first.find("browseEndpoint")?["browseId"]?.stringValue ?? ""
                        }
                        if info.channel.subscribersText == nil,
                           let subtitle = first.pointer("/subtitle/content")?.stringValue {
                            info.channel.subscribersText = subtitle.split(separator: "•").dropFirst().first.map {
                                String($0).trimmingCharacters(in: .whitespaces)
                            }
                        }
                    }
                    if info.channel.avatar == nil,
                       let avatar = owner.pointer("/avatarStack/avatarStackViewModel/avatars/0/avatarViewModel/image/sources/0/url")?.stringValue {
                        info.channel.avatar = JSONHelpers.fixURL(avatar)
                    }
                }
            }
            if let attributed = secondary["attributedDescription"], let content = attributed["content"]?.stringValue {
                info.description = content
            } else {
                info.description = JSONHelpers.optText(secondary["description"]) ?? ""
            }
        }

        if let secondaryResults = results["secondaryResults"] {
            let related = collectItems(secondaryResults)
            info.related = related.items.compactMap(\.video)
            info.relatedContinuation = related.continuation
        }

        for section in results.findAll("itemSectionRenderer") where section["sectionIdentifier"]?.stringValue == "comment-item-section" {
            if let renderer = section.pointer("/contents/0/continuationItemRenderer") {
                info.commentsToken = continuationToken(renderer)
            }
        }

        if let panels = r["engagementPanels"],
           let submenu = panels.find("sortFilterSubMenuRenderer")?["subMenuItems"]?.arrayValue {
            let token: (Int) -> String? = { index in
                guard submenu.indices.contains(index) else { return nil }
                return submenu[index].pointer("/serviceEndpoint/continuationCommand/token")?.stringValue
            }
            info.commentsSortTopToken = token(0)
            info.commentsSortNewToken = token(1)
        }

        if let entry = results.find("commentsEntryPointHeaderRenderer") {
            info.commentCountText = JSONHelpers.optText(entry["commentCount"])
        }

        var chapters: [Chapter] = []
        for chapter in r.findAll("chapterRenderer") {
            let start = (chapter["timeRangeStartMillis"]?.doubleValue ?? 0) / 1000
            chapters.append(Chapter(
                title: JSONHelpers.oneLine(JSONHelpers.optText(chapter["title"]) ?? ""),
                start: start,
                thumbnail: JSONHelpers.bestThumb(chapter["thumbnail"])
            ))
        }
        if chapters.isEmpty {
            for marker in r.findAll("macroMarkersListItemRenderer") {
                guard let timeText = JSONHelpers.optText(marker["timeDescription"]),
                      let seconds = TimeFormat.parseDuration(timeText) else { continue }
                chapters.append(Chapter(
                    title: JSONHelpers.oneLine(JSONHelpers.optText(marker["title"]) ?? ""),
                    start: Double(seconds),
                    thumbnail: JSONHelpers.bestThumb(marker["thumbnail"])
                ))
            }
            chapters.sort { $0.start < $1.start }
            var seen = Set<Double>()
            chapters = chapters.filter { seen.insert($0.start).inserted }
        }
        if chapters.isEmpty { chapters = chaptersFromDescription(info.description) }
        info.chapters = chapters

        var heatmap: [HeatMarker] = []
        for list in r.findAll("macroMarkersListEntity") {
            guard let markersList = list["markersList"],
                  markersList["markerType"]?.stringValue == "MARKER_TYPE_HEATMAP" else { continue }
            for marker in markersList["markers"]?.arrayValue ?? [] {
                heatmap.append(HeatMarker(
                    start: (marker["startMillis"]?.doubleValue ?? 0) / 1000,
                    duration: (marker["durationMillis"]?.doubleValue ?? 0) / 1000,
                    intensity: marker["intensityScoreNormalized"]?.doubleValue ?? 0
                ))
            }
            break
        }
        info.heatmap = heatmap

        if let playlist = results.pointer("/playlist/playlist") {
            let page = collectItems(playlist["contents"] ?? .null)
            info.playlist = WatchPlaylist(
                id: playlist["playlistId"]?.stringValue ?? requestedPlaylistID ?? "",
                title: JSONHelpers.oneLine(playlist["title"]?.stringValue ?? ""),
                items: page.items.compactMap(\.video)
            )
        }
        return info
    }

    // MARK: - Comments

    static func parseComments(_ r: JSONValue) -> CommentPage {
        var page = CommentPage()
        var payloads: [String: JSONValue] = [:]
        var toolbarStates: [String: JSONValue] = [:]
        var surfaces: [String: JSONValue] = [:]

        for mutation in r.pointer("/frameworkUpdates/entityBatchUpdate/mutations")?.arrayValue ?? [] {
            let key = mutation["entityKey"]?.stringValue ?? ""
            guard let payload = mutation["payload"] else { continue }
            if let p = payload["commentEntityPayload"] { payloads[key] = p }
            else if let p = payload["engagementToolbarStateEntityPayload"] { toolbarStates[key] = p }
            else if let p = payload["commentSurfaceEntityPayload"] { surfaces[key] = p }
        }

        var lists: [JSONValue] = []
        for key in ["onResponseReceivedEndpoints", "onResponseReceivedActions"] {
            for endpoint in r[key]?.arrayValue ?? [] {
                for action in ["reloadContinuationItemsCommand", "appendContinuationItemsAction"] {
                    if let items = endpoint[action]?["continuationItems"]?.arrayValue { lists.append(contentsOf: items) }
                }
            }
        }

        for item in lists {
            if let header = item["commentsHeaderRenderer"] {
                page.countText = JSONHelpers.optText(header["countText"])
                if let items = header.pointer("/sortMenu/sortFilterSubMenuRenderer/subMenuItems")?.arrayValue {
                    page.sortTopToken = items.first?.pointer("/serviceEndpoint/continuationCommand/token")?.stringValue
                    page.sortNewToken = items.dropFirst().first?.pointer("/serviceEndpoint/continuationCommand/token")?.stringValue
                }
            }

            var viewModel: JSONValue?
            var thread: JSONValue?
            if let t = item["commentThreadRenderer"] {
                let vm = t["commentViewModel"]
                viewModel = vm?["commentViewModel"] ?? vm
                thread = t
            } else if let c = item["commentViewModel"] {
                viewModel = c
            }

            if let vm = viewModel, let key = vm["commentKey"]?.stringValue, let payload = payloads[key] {
                let props = payload["properties"] ?? .null
                let author = payload["author"] ?? .null
                let toolbar = payload["toolbar"] ?? .null
                let stateKey = vm["toolbarStateKey"]?.stringValue ?? ""
                let state = toolbarStates[stateKey]
                let heartState = state?["heartState"]?.stringValue ?? ""
                let hearted = heartState.contains("HEARTED") && !heartState.contains("UNHEARTED")
                let liked = state?["likeState"]?.stringValue == "TOOLBAR_LIKE_STATE_LIKED"
                let likedCount = toolbar["likeCountLiked"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
                let unlikedCount = toolbar["likeCountNotliked"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
                var repliesToken: String?
                if let contents = thread?.pointer("/replies/commentRepliesRenderer/contents")?.arrayValue {
                    repliesToken = contents.compactMap { $0["continuationItemRenderer"] }.first.flatMap(continuationToken)
                }
                var imageURL: String?
                var aspect: Double = 1
                if let surfaceKey = vm["commentSurfaceKey"]?.stringValue,
                   let attachment = surfaces[surfaceKey]?.pointer("/imageAttachmentViewModel/commentImageAttachmentViewModel") {
                    imageURL = attachment.pointer("/image/sources/0/url")?.stringValue
                    aspect = min(5, max(0.2, attachment["aspectRatio"]?.doubleValue ?? 1))
                }
                let comment = Comment(
                    id: props["commentId"]?.stringValue ?? UUID().uuidString,
                    author: author["displayName"]?.stringValue ?? "",
                    authorID: author["channelId"]?.stringValue,
                    authorAvatar: author["avatarThumbnailUrl"]?.stringValue,
                    text: props.pointer("/content/content")?.stringValue ?? "",
                    published: props["publishedTime"]?.stringValue ?? "",
                    likes: liked ? likedCount : unlikedCount,
                    replyCount: toolbar["replyCount"]?.stringValue ?? "",
                    repliesToken: repliesToken,
                    isCreator: author["isCreator"]?.boolValue ?? false,
                    isVerified: author["isVerified"]?.boolValue ?? false,
                    isPinned: vm["pinnedText"] != nil && !(vm["pinnedText"]?.isNull ?? true),
                    hearted: hearted,
                    imageURL: imageURL,
                    imageAspectRatio: aspect
                )
                page.comments.append(comment)
            }

            if let continuation = item["continuationItemRenderer"],
               let token = continuationToken(continuation), !token.isEmpty {
                page.continuation = token
            }
        }
        return page
    }

    // MARK: - URL parsing

    enum ResolvedURL: Equatable, Sendable {
        case video(String)
        case videoInPlaylist(videoID: String, playlistID: String)
        case channel(String)
        case playlist(String)
    }

    /// Fast local parse of common YouTube URL shapes before falling back to resolve_url.
    static func parseYouTubeURL(_ input: String) -> ResolvedURL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let candidate = text.contains("://") ? text : "https://\(text)"
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" else {
            return nil
        }

        func queryParam(_ name: String) -> String? {
            components.queryItems?.first(where: { $0.name == name })?.value
        }

        func resolvedVideo(_ id: String) -> ResolvedURL {
            if let list = queryParam("list"), JSONHelpers.isBrowseID(list) {
                return .videoInPlaylist(videoID: id, playlistID: list)
            }
            return .video(id)
        }

        let path = components.path
        if host == "youtu.be" {
            let segment = path.drop(while: { $0 == "/" }).prefix { $0 != "/" }
            let id = String(segment)
            if id.count == 11, JSONHelpers.isVideoID(id) { return resolvedVideo(id) }
            return nil
        }
        for marker in ["/shorts/", "/live/", "/embed/"] {
            if let range = path.range(of: marker) {
                let id = String(path[range.upperBound...].prefix { $0 != "/" })
                if id.count == 11, JSONHelpers.isVideoID(id) { return .video(id) }
            }
        }
        if let v = queryParam("v"), v.count == 11, JSONHelpers.isVideoID(v) { return resolvedVideo(v) }
        if let list = queryParam("list"), JSONHelpers.isBrowseID(list) { return .playlist(list) }
        if let range = path.range(of: "/channel/") {
            let id = String(path[range.upperBound...].prefix { $0 != "/" })
            if id.hasPrefix("UC"), JSONHelpers.isBrowseID(id) { return .channel(id) }
        }
        return nil
    }
}
