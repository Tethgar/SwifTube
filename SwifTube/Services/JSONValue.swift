import CoreFoundation
import Foundation

/// A lightweight, schema-free JSON tree for YouTube's deeply nested and
/// frequently changing Innertube responses.
enum JSONValue: Decodable, Hashable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    static func parse(_ data: Data) throws -> JSONValue {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try convert(object)
    }

    private static func convert(_ value: Any) throws -> JSONValue {
        if value is NSNull { return .null }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(number.doubleValue)
        }
        if let string = value as? String { return .string(string) }
        if let array = value as? [Any] {
            return .array(try array.map { try convert($0) })
        }
        if let object = value as? [String: Any] {
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(object.count)
            for (key, child) in object {
                out[key] = try convert(child)
            }
            return .object(out)
        }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported JSON value"))
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let array) = self, array.indices.contains(index) { return array[index] }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let object) = self { return object }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let array) = self { return array }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .number(let value):
            guard value.isFinite, value >= Double(Int.min), value < Double(Int.max) else { return nil }
            return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        case .string(let value): return value == "true" || value == "1"
        default: return nil
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// JSON-pointer style lookup, e.g. `"/contents/twoColumnWatchNextResults"`.
    func pointer(_ path: String) -> JSONValue? {
        var current = self
        for rawPart in path.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(rawPart)
            if let index = Int(part), let next = current[index] {
                current = next
            } else if let next = current[part] {
                current = next
            } else {
                return nil
            }
        }
        return current
    }

    /// Depth-first search for the first value stored under `key`.
    func find(_ key: String) -> JSONValue? {
        switch self {
        case .object(let object):
            if let direct = object[key] { return direct }
            for value in object.values {
                if let found = value.find(key) { return found }
            }
        case .array(let array):
            for value in array {
                if let found = value.find(key) { return found }
            }
        default:
            break
        }
        return nil
    }

    /// Every value stored under `key`, in document order.
    func findAll(_ key: String) -> [JSONValue] {
        var out: [JSONValue] = []
        collectAll(key, into: &out)
        return out
    }

    private func collectAll(_ key: String, into out: inout [JSONValue]) {
        switch self {
        case .object(let object):
            for (k, value) in object {
                if k == key {
                    out.append(value)
                } else {
                    value.collectAll(key, into: &out)
                }
            }
        case .array(let array):
            for value in array { value.collectAll(key, into: &out) }
        default:
            break
        }
    }

    /// Extracts text from a string, `{simpleText}`, `{runs:[{text}]}` or `{content}`.
    var text: String {
        switch self {
        case .string(let value): return value
        case .object(let object):
            if let s = object["simpleText"]?.stringValue { return s }
            if let runs = object["runs"]?.arrayValue {
                return runs.compactMap { $0["text"]?.stringValue }.joined()
            }
            if let s = object["content"]?.stringValue { return s }
            return ""
        default: return ""
        }
    }
}

// MARK: - Shared parsing helpers

enum JSONHelpers {
    /// Renderers that only ever hold ads or paid promotions.
    static let adRenderers: Set<String> = [
        "adSlotRenderer", "inFeedAdLayoutRenderer", "adSlotAndLayoutMetadata", "promotedVideoRenderer",
        "compactPromotedVideoRenderer", "promotedSparklesWebRenderer", "promotedSparklesTextSearchRenderer",
        "searchPyvRenderer", "bannerPromoRenderer", "statementBannerRenderer", "brandVideoShelfRenderer",
        "brandVideoSingletonRenderer", "videoMastheadAdV3Renderer", "mastheadAdV4Renderer",
        "primetimePromoRenderer", "playerLegacyDesktopWatchAdsRenderer", "adBreakServiceRenderer",
        "displayAdRenderer", "actionCompanionAdRenderer", "feedAdMetadataViewModel",
    ]

    static let adMarkers: Set<String> = [
        "adSlotLoggingData", "adLayoutLoggingData", "adClientParams", "adVideoId", "promotedVideoRenderer",
    ]

    static func isAd(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if adRenderers.contains(key) || adMarkers.contains(key) { return true }
                if key == "style" || key == "badgeStyle" {
                    if let s = child.stringValue, s == "BADGE_STYLE_TYPE_AD" || s == "BADGE_STYLE_TYPE_AD_INFO" { return true }
                }
                if key == "iconType", child.stringValue == "AD_BADGE" { return true }
                if isAd(child) { return true }
            }
        case .array(let array):
            return array.contains(where: isAd)
        default:
            break
        }
        return false
    }

    static func isMembersOnly(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let object):
            for (key, child) in object {
                if key == "style" || key == "badgeStyle" {
                    if let s = child.stringValue, s == "BADGE_MEMBERS_ONLY" || s == "BADGE_STYLE_TYPE_MEMBERS_ONLY" { return true }
                }
                if isMembersOnly(child) { return true }
            }
        case .array(let array):
            return array.contains(where: isMembersOnly)
        default:
            break
        }
        return false
    }

    static func fixURL(_ url: String) -> String {
        url.hasPrefix("//") ? "https:\(url)" : url
    }

    static func limitAvatar(_ url: String) -> String {
        guard url.contains("yt3.ggpht.com") || url.contains("yt3.googleusercontent.com") else { return url }
        guard let range = url.range(of: "=s", options: .backwards) else { return url }
        let rest = url[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        if let n = Int(digits), n > 240 {
            return String(url[..<range.lowerBound]) + "=s240" + rest.dropFirst(digits.count)
        }
        return url
    }

    /// Largest thumbnail in `{thumbnails:[...]}` or `{sources:[...]}`, capped to
    /// a sensible resolution for Retina cards.
    static func bestThumb(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        let array = value["thumbnails"]?.arrayValue ?? value["sources"]?.arrayValue
        guard let array, !array.isEmpty else { return nil }
        let candidates = array.filter { ($0["width"]?.intValue ?? 0) >= 600 || ($0["height"]?.intValue ?? 0) >= 700 }
        let chosen = candidates.min { lhs, rhs in
            let lArea = (lhs["width"]?.intValue ?? 0) * max(lhs["height"]?.intValue ?? 0, 1)
            let rArea = (rhs["width"]?.intValue ?? 0) * max(rhs["height"]?.intValue ?? 0, 1)
            return lArea < rArea
        } ?? array.max { ($0["width"]?.intValue ?? 0) < ($1["width"]?.intValue ?? 0) }
        guard let url = chosen?["url"]?.stringValue else { return nil }
        return limitAvatar(fixURL(url))
    }

    static func compactThumb(_ value: JSONValue?) -> String? {
        guard let array = value?["thumbnails"]?.arrayValue ?? value?["sources"]?.arrayValue else { return nil }
        let best = array.compactMap { item -> (Int, String)? in
            guard let width = item["width"]?.intValue, let url = item["url"]?.stringValue else { return nil }
            return (width, url)
        }.filter { (320...480).contains($0.0) }.min { abs($0.0 - 336) < abs($1.0 - 336) }
        return best.map { fixURL($0.1) }
    }

    static func smallThumb(_ value: JSONValue?) -> String? {
        guard let array = value?["thumbnails"]?.arrayValue ?? value?["sources"]?.arrayValue else { return nil }
        guard let url = array.first?["url"]?.stringValue else { return nil }
        return fixURL(url)
    }

    static func optText(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        let text = value.text
        return text.isEmpty ? nil : text
    }

    /// Collapses line breaks and trims surrounding whitespace.
    static func oneLine(_ text: String) -> String {
        if !text.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            return text.trimmingCharacters(in: .whitespaces)
        }
        let components = text.components(separatedBy: .newlines)
        return components.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func isVideoID(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isBrowseID(_ id: String) -> Bool {
        (2...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// First value under `key` whose `iconType` or `imageName` is in `icons`.
    static func feedbackToken(_ value: JSONValue, icons: [String]) -> String? {
        var items = value.findAll("menuServiceItemRenderer")
        items.append(contentsOf: value.findAll("listItemViewModel"))
        for item in items {
            let icon = item.find("iconType")?.stringValue ?? item.find("imageName")?.stringValue
            guard let icon, icons.contains(icon) else { continue }
            if let token = item.find("feedbackEndpoint")?["feedbackToken"]?.stringValue { return token }
        }
        return nil
    }
}
