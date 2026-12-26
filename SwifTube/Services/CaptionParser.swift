import Foundation

/// Parses WebVTT caption tracks (the format YouTube's timedtext endpoint serves
/// with `fmt=vtt`) into plain-text cues for SwifTube's caption overlay.
enum CaptionParser {
    private static let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
    private static let entityRegex = try? NSRegularExpression(pattern: "&(?:#x([0-9a-fA-F]+)|#([0-9]+)|([a-zA-Z]+));", options: [])
    private static let multiSpaceRegex = try? NSRegularExpression(pattern: " {2,}", options: [])

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "lrm": "", "rlm": "",
        "rsquo": "\u{2019}", "lsquo": "\u{2018}", "rdquo": "\u{201D}", "ldquo": "\u{201C}",
        "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}",
    ]

    static func parseVTT(_ text: String) -> [CaptionCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var blocks: [[String]] = []
        var current: [String] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            if rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    blocks.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(rawLine)
            }
        }
        if !current.isEmpty { blocks.append(current) }

        var cues: [CaptionCue] = []
        for lines in blocks {
            let firstTrimmed = lines[0].trimmingCharacters(in: .whitespaces)
            if firstTrimmed == "NOTE" || firstTrimmed.hasPrefix("NOTE ")
                || firstTrimmed == "STYLE" || firstTrimmed == "REGION"
                || firstTrimmed.hasPrefix("WEBVTT") {
                continue
            }
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timing = lines[timingIndex]
            let parts = timing.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]),
                  let endToken = parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
                  let end = parseTime(String(endToken)),
                  start.isFinite, end.isFinite, start >= 0, end > start else { continue }
            let payload = lines[(timingIndex + 1)...]
            var pieces: [String] = []
            for line in payload {
                let stripped = stripTags(line)
                if stripped.isEmpty { continue }
                // Rolling captions repeat the previous line; keep only changes.
                if pieces.last != stripped { pieces.append(stripped) }
            }
            guard !pieces.isEmpty else { continue }
            var cueText = pieces.joined(separator: " ")
            if let multiSpaceRegex {
                let range = NSRange(cueText.startIndex..., in: cueText)
                cueText = multiSpaceRegex.stringByReplacingMatches(in: cueText, range: range, withTemplate: " ")
            }
            cueText = cueText.trimmingCharacters(in: .whitespaces)
            guard !cueText.isEmpty else { continue }
            cues.append(CaptionCue(start: start, end: end, text: cueText))
        }
        cues.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        var merged: [CaptionCue] = []
        merged.reserveCapacity(cues.count)
        for cue in cues {
            if let last = merged.last, last.text == cue.text, abs(last.end - cue.start) < 0.05 {
                merged[merged.count - 1].end = max(last.end, cue.end)
            } else {
                merged.append(cue)
            }
        }
        return merged
    }

    static func stripTags(_ line: String) -> String {
        let withoutTags: String
        if let tagRegex {
            let range = NSRange(line.startIndex..., in: line)
            withoutTags = tagRegex.stringByReplacingMatches(in: line, options: [], range: range, withTemplate: "")
        } else {
            withoutTags = line.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
        return decodeEntities(withoutTags).trimmingCharacters(in: .whitespaces)
    }

    static func decodeEntities(_ text: String) -> String {
        guard let entityRegex, text.contains("&") else { return text }
        let ns = text as NSString
        let matches = entityRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard let fullRange = Range(match.range(at: 0), in: result) else { continue }
            let replacement: String?
            if match.range(at: 1).location != NSNotFound {
                let hex = ns.substring(with: match.range(at: 1))
                replacement = UInt32(hex, radix: 16).flatMap(UnicodeScalar.init).map(String.init)
            } else if match.range(at: 2).location != NSNotFound {
                let dec = ns.substring(with: match.range(at: 2))
                replacement = UInt32(dec, radix: 10).flatMap(UnicodeScalar.init).map(String.init)
            } else if match.range(at: 3).location != NSNotFound {
                let name = ns.substring(with: match.range(at: 3)).lowercased()
                replacement = namedEntities[name]
            } else {
                replacement = nil
            }
            if let replacement {
                result.replaceSubrange(fullRange, with: replacement)
            }
        }
        return result
    }

    /// "00:01:02.500" or "01:02.500" -> seconds.
    static func parseTime(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var seconds = 0.0
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty else { return nil }
            let value = part.replacingOccurrences(of: ",", with: ".")
            guard let number = Double(value), number.isFinite, number >= 0 else { return nil }
            let isLast = index == parts.count - 1
            if index > 0 && number >= 60 { return nil }
            if isLast {
                seconds += number
            } else {
                seconds = (seconds + number) * 60
            }
        }
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }
}
