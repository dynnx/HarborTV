import Foundation

/// Loose JSON reading for servers whose answers differ between versions.
typealias JSONObject = [String: Any]

enum J {
    static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }
    static func double(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
    static func text(_ v: Any?) -> String? {
        if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        return (v as? NSNumber)?.stringValue
    }
    static func bool(_ v: Any?) -> Bool { (v as? Bool) ?? false }
    static func list(_ v: Any?) -> [JSONObject] { v as? [JSONObject] ?? [] }
    static func object(_ v: Any?) -> JSONObject { v as? JSONObject ?? [:] }

    static func date(_ v: Any?) -> Date? {
        guard let s = text(v), !s.hasPrefix("0001") else { return nil }
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: s) { return d }
        plain.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = plain.date(from: s) { return d }
        // "2024-05-01T10:00:00.1234567" without a zone, or a day alone.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let d = f.date(from: String(s.prefix(19))) { return d }
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }

    /// "1.0" → "1", "12.5" stays.
    static func number(_ v: Any?) -> String? {
        guard let d = double(v) else { return text(v) }
        return d == d.rounded() ? String(Int(d)) : String(d)
    }

    /// Server text with tags in it, as plain words.
    static func plain(_ html: String?) -> String? {
        guard let html else { return nil }
        guard html.contains("<") || html.contains("&") else { return html.nilIfEmpty }
        return BookHTML.plainText(html).nilIfEmpty
    }
}
