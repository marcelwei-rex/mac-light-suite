import Foundation
import ScannerKit

public struct ParsedQuery: Sendable, Equatable {
    public var tokens: [String] = []
    public var phrases: [String] = []
    public var excluded: [String] = []
    public var extensions: Set<String>? = nil
    public var sizeMin: Int64? = nil
    public var sizeMax: Int64? = nil
    public var modifiedAfter: Int64? = nil
    public var modifiedBefore: Int64? = nil
    public var pathScope: String? = nil
    public var excludedPaths: [String] = []
    public var dirsOnly: Bool = false

    public init() {}

    public var isEmpty: Bool {
        tokens.isEmpty && phrases.isEmpty && extensions == nil
            && sizeMin == nil && sizeMax == nil && modifiedAfter == nil
            && modifiedBefore == nil && pathScope == nil
    }
}

public enum QueryParser {
    public static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> ParsedQuery {
        var q = ParsedQuery()
        var tokens: [String] = []
        var phrases: [String] = []
        var excluded: [String] = []

        for piece in split(raw) {
            var text = piece
            var negate = false
            if text.hasPrefix("-"), text.count > 1 {
                negate = true
                text.removeFirst()
            }
            if text.isEmpty { continue }

            if let value = value(of: "ext:", in: text) {
                let list = value.split(separator: ",").map { $0.lowercased() }.filter { !$0.isEmpty }
                q.extensions = Set(list)
                continue
            }
            if let value = value(of: "size:", in: text) {
                parseSize(value, into: &q)
                continue
            }
            if let value = value(of: "dm:", in: text) {
                parseDate(value, into: &q, now: now, calendar: calendar)
                continue
            }
            if let value = value(of: "path:", in: text) {
                if negate {
                    q.excludedPaths.append(value)
                } else {
                    q.pathScope = value
                }
                continue
            }
            if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 {
                phrases.append(normalizeKey(String(text.dropFirst().dropLast())))
                continue
            }
            if text.hasSuffix("/"), text.count > 1 {
                q.dirsOnly = true
                text = String(text.dropLast())
            }
            if negate {
                excluded.append(normalizeKey(text))
            } else {
                tokens.append(normalizeKey(text))
            }
        }

        q.tokens = tokens
        q.phrases = phrases
        q.excluded = excluded
        return q
    }

    /// 按空格切分，保留引号内的空格。
    private static func split(_ raw: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == " ", !inQuotes {
                if !current.isEmpty { out.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static func value(of prefix: String, in text: String) -> String? {
        guard text.hasPrefix(prefix), text.count > prefix.count else { return nil }
        return String(text.dropFirst(prefix.count))
    }

    private static func parseSize(_ raw: String, into q: inout ParsedQuery) {
        if raw.contains("..") {
            let parts = raw.split(separator: "..", maxSplits: 1).map(String.init)
            q.sizeMin = parts.first.flatMap(bytes)
            q.sizeMax = parts.last.flatMap(bytes)
        } else if raw.hasPrefix(">") {
            q.sizeMin = bytes(String(raw.dropFirst()))
        } else if raw.hasPrefix("<") {
            q.sizeMax = bytes(String(raw.dropFirst()))
        } else if let exact = bytes(raw) {
            q.sizeMin = exact
            q.sizeMax = exact
        }
    }

    private static func bytes(_ raw: String) -> Int64? {
        let lower = raw.lowercased()
        let units: [(String, Int64)] = [("gb", 1 << 30), ("mb", 1 << 20), ("kb", 1 << 10), ("b", 1)]
        for (suffix, factor) in units where lower.hasSuffix(suffix) {
            let number = String(lower.dropLast(suffix.count))
            guard let value = Int64(number) else { return nil }
            return value * factor
        }
        guard let value = Int64(lower) else { return nil }
        return value
    }

    private static func parseDate(_ raw: String, into q: inout ParsedQuery, now: Date, calendar: Calendar) {
        if raw == "today" {
            let start = calendar.startOfDay(for: now)
            q.modifiedAfter = Int64(start.timeIntervalSince1970)
            return
        }
        if raw == "week" {
            q.modifiedAfter = Int64(now.addingTimeInterval(-7 * 86_400).timeIntervalSince1970)
            return
        }
        if raw == "month" {
            q.modifiedAfter = Int64(now.addingTimeInterval(-30 * 86_400).timeIntervalSince1970)
            return
        }
        let parts = raw.split(separator: "..", maxSplits: 1).map(String.init)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = calendar.timeZone
        if let first = parts.first, let date = formatter.date(from: first) {
            q.modifiedAfter = Int64(date.timeIntervalSince1970)
        }
        if parts.count > 1, let date = formatter.date(from: parts[1]) {
            q.modifiedBefore = Int64(date.timeIntervalSince1970) + 86_400
        }
    }
}
