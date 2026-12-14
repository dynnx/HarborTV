import Foundation

/// A read-only view over loosely typed feed JSON. Missing keys and wrong types read as empty, never as a guess.
struct SportsJSON: @unchecked Sendable {
    let raw: Any?

    init(_ raw: Any?) { self.raw = raw is NSNull ? nil : raw }
    init(data: Data) throws { self.init(try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) }

    static let null = SportsJSON(nil)

    subscript(key: String) -> SportsJSON { SportsJSON((raw as? [String: Any])?[key]) }
    subscript(index: Int) -> SportsJSON {
        guard let list = raw as? [Any], list.indices.contains(index) else { return .null }
        return SportsJSON(list[index])
    }

    var exists: Bool { raw != nil }
    var isObject: Bool { raw is [String: Any] }
    var isArray: Bool { raw is [Any] }
    var array: [SportsJSON] { (raw as? [Any])?.map { SportsJSON($0) } ?? [] }
    var keys: [String] { (raw as? [String: Any]).map { Array($0.keys) } ?? [] }
    var values: [SportsJSON] { (raw as? [String: Any])?.values.map { SportsJSON($0) } ?? [] }

    private var nsNumber: NSNumber? {
        guard let n = raw as? NSNumber, !(raw is String) else { return nil }
        return n
    }
    private var isBoolean: Bool { nsNumber.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

    /// A JSON string, exactly.
    var string: String? { raw as? String }
    /// A JSON boolean, exactly.
    var bool: Bool? { isBoolean ? nsNumber?.boolValue : nil }
    var isTrue: Bool { bool == true }
    /// A finite JSON number, exactly.
    var number: Double? {
        guard !isBoolean, let n = nsNumber?.doubleValue, n.isFinite else { return nil }
        return n
    }
    /// A number, or a string that parses as one.
    var looseNumber: Double? {
        if let number { return number }
        guard let s = string?.trimmingCharacters(in: .whitespaces), !s.isEmpty, let n = Double(s), n.isFinite else { return nil }
        return n
    }
    var int: Int? { number.flatMap { $0 == $0.rounded() ? Int($0) : nil } }
    var looseInt: Int? { looseNumber.flatMap { $0 == $0.rounded() && abs($0) < 1e15 ? Int($0) : nil } }

    /// A trimmed string, or a number written the way the feed would print it; "" otherwise.
    var text: String {
        if let string { return string.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number { return SportsJSON.format(number) }
        return ""
    }
    var textOrNil: String? { let t = text; return t.isEmpty ? nil : t }

    static func format(_ n: Double) -> String {
        n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
    }

    /// First non-empty `text` among keys.
    func first(_ keys: String...) -> String {
        for key in keys {
            let value = self[key].text
            if !value.isEmpty { return value }
        }
        return ""
    }
}

enum SportsDates {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()
    private static let minutes: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return f
    }()
    private static let lock = NSLock()

    /// ESPN writes "2026-12-12T20:00Z" (no seconds); other feeds use full ISO 8601.
    static func parse(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        return plain.date(from: value) ?? fractional.date(from: value) ?? minutes.date(from: value)
    }

    /// A start time, and whether the feed has actually settled the hour. Unsettled games carry midnight (Eastern, or
    /// UTC) as a placeholder, which would show as a made-up late kick-off the evening before.
    static func start(_ value: String, timeValid: SportsJSON) -> (date: Date?, set: Bool) {
        guard let date = parse(value) else { return (nil, true) }
        guard timeValid.exists, !timeValid.isTrue else { return (date, true) }
        var feed = Calendar(identifier: .gregorian)
        feed.timeZone = TimeZone(identifier: "UTC")!
        if feed.component(.hour, from: date) != 0 { feed.timeZone = TimeZone(identifier: "America/New_York")! }
        var day = feed.dateComponents([.year, .month, .day], from: date)
        day.hour = 12
        return (Calendar.current.date(from: day) ?? date, false)
    }

    /// "20261212" in the viewer's calendar, the form ESPN's `dates` parameter takes.
    static func stamp(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func monthStamp(_ date: Date, calendar: Calendar = .current) -> String { String(stamp(date, calendar: calendar).prefix(6)) }
}
