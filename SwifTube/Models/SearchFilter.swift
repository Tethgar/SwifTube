import Foundation

/// YouTube search filters. The values map onto the protobuf `sp` parameter
/// exactly like youtube.com and the original Stream Tube implementation.
struct SearchFilter: Equatable, Sendable {
    /// 0 relevance, 1 rating, 2 upload date, 3 view count
    var sort: Int = 0
    /// 0 any, 1 hour, 2 today, 3 week, 4 month, 5 year
    var date: Int = 0
    /// 0 any, 1 video, 2 channel, 3 playlist, 4 movie
    var kind: Int = 0
    /// 0 any, 1 short (<4m), 2 long (>20m), 3 medium (4–20m)
    var duration: Int = 0
    var hd = false
    var subtitles = false
    var creativeCommons = false
    var live = false
    var fourK = false
    var hdr = false

    var isDefault: Bool { self == SearchFilter() }

    /// Encodes the protobuf `sp` parameter.
    func encode() -> String? {
        guard !isDefault else { return nil }

        var filters: [UInt8] = []
        if date > 0 { Self.field(&filters, 1, UInt64(date)) }
        if kind > 0 { Self.field(&filters, 2, UInt64(kind)) }
        if duration > 0 { Self.field(&filters, 3, UInt64(duration)) }
        if hd { Self.field(&filters, 4, 1) }
        if subtitles { Self.field(&filters, 5, 1) }
        if creativeCommons { Self.field(&filters, 6, 1) }
        if live { Self.field(&filters, 8, 1) }
        if fourK { Self.field(&filters, 14, 1) }
        if hdr { Self.field(&filters, 25, 1) }

        var out: [UInt8] = []
        if sort > 0 { Self.field(&out, 1, UInt64(sort)) }
        if !filters.isEmpty {
            Self.varint(&out, (2 << 3) | 2)
            Self.varint(&out, UInt64(filters.count))
            out.append(contentsOf: filters)
        }
        return Data(out).base64EncodedString()
    }

    private static func varint(_ out: inout [UInt8], _ value: UInt64) {
        var v = value
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
    }

    private static func field(_ out: inout [UInt8], _ number: UInt64, _ value: UInt64) {
        varint(&out, number << 3)
        varint(&out, value)
    }
}

enum TimeFormat {
    /// "1:02:03" -> 3723
    static func parseDuration(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var total = 0
        for part in trimmed.split(separator: ":") {
            guard let n = Int(part.trimmingCharacters(in: .whitespaces)) else { return nil }
            total = total * 60 + n
        }
        return total
    }

    /// 3723 -> "1:02:03"
    static func duration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    /// 3723.4 -> "1:02:03"
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        return duration(Int(seconds.rounded(.down)))
    }

    /// "3 days ago" -> approximate unix timestamp. Handles the compact forms
    /// YouTube uses ("2mo ago", "17y ago", "Streamed 2 weeks ago").
    static func parseRelativeTime(_ text: String?, now: Date = Date()) -> Int? {
        guard let text else { return nil }
        return relativeSeconds(text).map { Int(now.timeIntervalSince1970) - $0 }
    }

    static func relativeSeconds(_ text: String) -> Int? {
        let lower = text.lowercased()
        let countWords = ["view", "vue", "aufruf", "visualiz", "vista", "weergave", "watching", "spectat", "zuschau",
                          "subscri", "abonn", "visning", "просмотр", "перегляд", "vizion"]
        if countWords.contains(where: lower.contains) { return nil }
        guard let start = lower.firstIndex(where: { $0.isASCII && $0.isNumber }) else { return nil }
        let rest = lower[start...]
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard let n = Int(digits), n >= 0 else { return nil }
        let after = rest.dropFirst(digits.count)
        if after.hasPrefix(".") || after.hasPrefix(",") { return nil }
        let attached = after.first.map { !$0.isWhitespace } ?? false
        var word = after.drop { $0.isWhitespace }
        if word.hasPrefix("de ") { word = word.dropFirst(3) }
        let unit = word.prefix { $0.isLetter }.lowercased()
        if unit.isEmpty || unit == "k" { return nil }
        if unit == "m" {
            if attached { return n * 60 }
            if lower.contains("il y a") { return n * 30 * 86_400 }
            return nil
        }
        if unit == "ay" { return n * 30 * 86_400 }
        let minute = 60, hour = 3600, day = 86_400
        // Most specific units first; generic single letters come last.
        let units: [([String], Int)] = [
            (["minggu"], 7 * day),
            (["hari", "ngày", "gün", "päiv", "nap", "døgn", "zi", "ден", "дн", "dzie", "ημέρ", "يوم", "أيام", "दिन", "วัน", "日", "天", "일"], day),
            (["jam", "giờ", "saat", "tunt", "tim", "hod", "ór", "час", "годин", "ώρ", "ساع", "घंट", "ชั", "時間", "小时", "小時", "시간"], hour),
            (["mo", "mois", "mes", "mês", "monat", "maand", "mies", "mån", "kuuk", "bulan", "tháng", "hónap", "lun", "měs",
              "месяц", "мес", "міс", "μήν", "شهر", "أشهر", "महीन", "माह", "เดือน", "か月", "ヶ月", "カ月", "个月", "個月", "개월"], 30 * day),
            (["min", "menit", "dak", "perc", "phút", "мин", "хвил", "λεπτ", "دق", "मिनट", "นาที", "分", "분"], minute),
            (["sem", "settiman", "woche", "week", "wk", "w", "tydz", "tyg", "veck", "uge", "uke", "viik", "hafta", "tuần", "hét",
              "týd", "săpt", "недел", "тиж", "εβδ", "أسبوع", "أسابيع", "सप्ताह", "हफ", "สัปดา", "週", "周", "주"], 7 * day),
            (["sec", "seg", "sek", "seconde", "secondo", "detik", "san", "giây", "másod", "сек", "δευτ", "ثان", "ثوان", "सेकंड", "วินาที", "秒", "초"], 1),
            (["s"], 1),
            (["h", "heure", "stund", "ora", "ore", "uur", "godz"], hour),
            (["d", "jour", "j", "tag", "giorn", "dag", "dzie"], day),
            (["y", "an", "añ", "jahr", "jaar", "ann", "rok", "lat", "år", "vuo", "év", "yıl", "tahun", "năm", "let", "год", "лет",
              "рік", "рок", "έτ", "سن", "वर", "साल", "ปี", "年", "년"], 365 * day),
            (["a"], 365 * day),
        ]
        for (prefixes, seconds) in units {
            for prefix in prefixes {
                if prefix == "s" || prefix == "a" {
                    if unit == prefix { return n * seconds }
                } else if unit.hasPrefix(prefix) {
                    return n * seconds
                }
            }
        }
        return nil
    }

    static func relativeFromTimestamp(_ timestamp: Int, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince1970) - timestamp)
        if delta < 60 { return "just now" }
        if delta < 3600 { let n = delta / 60; return "\(n) minute\(n == 1 ? "" : "s") ago" }
        if delta < 86_400 { let n = delta / 3600; return "\(n) hour\(n == 1 ? "" : "s") ago" }
        if delta < 7 * 86_400 { let n = delta / 86_400; return "\(n) day\(n == 1 ? "" : "s") ago" }
        if delta < 30 * 86_400 { let n = delta / (7 * 86_400); return "\(n) week\(n == 1 ? "" : "s") ago" }
        if delta < 365 * 86_400 { let n = delta / (30 * 86_400); return "\(n) month\(n == 1 ? "" : "s") ago" }
        let n = delta / (365 * 86_400)
        return "\(n) year\(n == 1 ? "" : "s") ago"
    }

    /// Watch-time label for the History list. Locally watched entries keep
    /// their exact relative timestamp; YouTube imports only expose a day or
    /// coarser date section, so labels are honest to that precision. Week and
    /// month buckets are re-derived relative to `now` so they age accurately
    /// instead of freezing phrases like "this week" forever.
    static func historyWatchedLabel(for timestamp: Int, isImported: Bool,
                                    importedPrecision: HistoryDatePrecision? = nil,
                                    importedDateLabel: String? = nil,
                                    now: Date = Date(), calendar: Calendar = .current) -> String {
        guard isImported else { return relativeFromTimestamp(timestamp, now: now) }
        if let importedDateLabel, !importedDateLabel.isEmpty {
            return importedDateLabel
        }
        if importedPrecision == .week {
            return historyWeekLabel(for: timestamp, now: now, calendar: calendar)
        }
        if importedPrecision == .month {
            return historyMonthLabel(for: timestamp, now: now, calendar: calendar)
        }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let startNow = calendar.startOfDay(for: now)
        let startDate = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: startDate, to: startNow).day ?? 0
        if days == 0 { return "today" }
        if days == 1 { return "yesterday" }
        if days > 1, days < 7 { return "\(days) days ago" }
        return historyDayLabel(for: timestamp, now: now, calendar: calendar)
    }

    private static func historyWeekLabel(for timestamp: Int, now: Date,
                                         calendar: Calendar) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let startNow = calendar.startOfDay(for: now)
        let startDate = calendar.startOfDay(for: date)
        let entryOffset = (calendar.component(.weekday, from: startDate) + 5) % 7
        let currentOffset = (calendar.component(.weekday, from: startNow) + 5) % 7
        guard let entryMonday = calendar.date(byAdding: .day, value: -entryOffset, to: startDate),
              let currentMonday = calendar.date(byAdding: .day, value: -currentOffset, to: startNow) else {
            return historyDayLabel(for: timestamp, now: now, calendar: calendar)
        }
        let weeks = (calendar.dateComponents([.day], from: entryMonday, to: currentMonday).day ?? 0) / 7
        if weeks == 0 { return "this week" }
        if weeks == 1 { return "last week" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: entryMonday) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "MMM d" : "MMM d, yyyy"
        return "the week of \(formatter.string(from: entryMonday))"
    }

    private static func historyMonthLabel(for timestamp: Int, now: Date,
                                          calendar: Calendar) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        guard let entryMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: date)),
              let currentMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) else {
            return historyDayLabel(for: timestamp, now: now, calendar: calendar)
        }
        let months = calendar.dateComponents([.month], from: entryMonth, to: currentMonth).month ?? 0
        if months == 0 { return "this month" }
        if months == 1 { return "last month" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "MMMM yyyy"
        return "in \(formatter.string(from: entryMonth))"
    }

    /// Day-level label used for history imported from YouTube, which only
    /// exposes dated sections ("Today", "Yesterday", weekday, "Dec 16") and
    /// not a precise watch time.
    static func historyDayLabel(for timestamp: Int, now: Date = Date(),
                                calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let startNow = calendar.startOfDay(for: now)
        let startDate = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: startDate, to: startNow).day ?? 0
        if days == 0 { return "today" }
        if days == 1 { return "yesterday" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if days > 1, days < 7 {
            formatter.dateFormat = "EEEE"
        } else {
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            formatter.dateFormat = sameYear ? "MMM d" : "MMM d, yyyy"
        }
        return formatter.string(from: date)
    }

    static func compactNumber(_ n: Int) -> String {
        switch n {
        case ..<1_000: return "\(n)"
        case 1_000..<1_000_000:
            let v = Double(n) / 1_000
            return v >= 100 ? String(format: "%.0fK", v) : String(format: "%.1fK", v).replacingOccurrences(of: ".0K", with: "K")
        default:
            let v = Double(n) / 1_000_000
            return v >= 100 ? String(format: "%.0fM", v) : String(format: "%.1fM", v).replacingOccurrences(of: ".0M", with: "M")
        }
    }

    /// "1.2M views" -> 1_200_000 (best effort, used only for display fallbacks).
    static func parseCount(_ text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        let numberPart = cleaned.prefix { $0.isNumber || $0 == "." }
        guard let number = Double(numberPart) else { return nil }
        let suffix = cleaned.dropFirst(numberPart.count).first.map { String($0).uppercased() } ?? ""
        let multiplier: Double = suffix == "K" ? 1e3 : suffix == "M" ? 1e6 : suffix == "B" ? 1e9 : 1
        return Int((number * multiplier).rounded())
    }
}

enum Regex {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var compiled: [String: NSRegularExpression] = [:]

        func regex(for pattern: String) -> NSRegularExpression? {
            lock.lock()
            defer { lock.unlock() }
            if let existing = compiled[pattern] { return existing }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            if compiled.count > 256 { compiled.removeAll(keepingCapacity: true) }
            compiled[pattern] = regex
            return regex
        }
    }

    private static let cache = Cache()

    static func firstMatch(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = cache.regex(for: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              group < match.numberOfRanges else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    static func allMatches(_ pattern: String, in text: String, group: Int = 1) -> [String] {
        guard let regex = cache.regex(for: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard group < match.numberOfRanges else { return nil }
            let range = match.range(at: group)
            guard range.location != NSNotFound else { return nil }
            return ns.substring(with: range)
        }
    }
}
