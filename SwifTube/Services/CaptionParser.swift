import Foundation

/// Parses WebVTT caption tracks (the format YouTube's timedtext endpoint serves
/// with `fmt=vtt`) into plain-text cues for SwifTube's caption overlay.
enum CaptionParser {
    private static let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])

    private static let entityReplacements: [(String, String)] = [
        ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
        ("&apos;", "'"), ("&nbsp;", " "), ("&#x27;", "'"), ("&lrm;", ""), ("&rlm;", ""),
    ]

    static func parseVTT(_ text: String) -> [CaptionCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [CaptionCue] = []
        for rawBlock in blocks {
            let lines = rawBlock.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timing = lines[timingIndex]
            let parts = timing.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]),
                  let end = parseTime(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else { continue }
            let payload = lines[(timingIndex + 1)...]
            var pieces: [String] = []
            for line in payload {
                let stripped = stripTags(line)
                if stripped.isEmpty { continue }
                // Rolling captions repeat the previous line; keep only changes.
                if pieces.last != stripped { pieces.append(stripped) }
            }
            guard !pieces.isEmpty else { continue }
            let cueText = pieces.joined(separator: " ").replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
            guard !cueText.isEmpty else { continue }
            if let last = cues.last, last.text == cueText, abs(last.end - start) < 0.05 {
                cues[cues.count - 1].end = max(last.end, end)
            } else {
                cues.append(CaptionCue(start: start, end: end, text: cueText))
            }
        }
        return cues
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
        var s = text
        for (needle, value) in entityReplacements { s = s.replacingOccurrences(of: needle, with: value) }
        return s
    }

    /// "00:01:02.500" or "01:02.500" -> seconds.
    static func parseTime(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var seconds = 0.0
        for (index, part) in parts.enumerated() {
            let value = part.replacingOccurrences(of: ",", with: ".")
            guard let number = Double(value) else { return nil }
            if index == parts.count - 1 {
                seconds += number
            } else {
                seconds = (seconds + number) * 60
            }
        }
        return seconds
    }
}
