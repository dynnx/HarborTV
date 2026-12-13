import Foundation

// MARK: - Settings

extension SettingKey where Value == [Int] {
    /// MAL genre ids picked in the Anime room's "tune picks" filter (see `AnimeGenre`).
    static let animeFavoriteGenres = SettingKey("anime.favoriteGenres", default: [Int]())
}

extension SettingKey where Value == [String] {
    /// Countries of origin hidden from the Anime room ("CN", "KR", "TW").
    static let animeExcludeOrigins = SettingKey("anime.excludeOrigins", default: [String]())
}

extension SettingKey where Value == Bool {
    /// Hide titles already watched from the hero and Top Picks.
    static let animeHideWatchedPicks = SettingKey("anime.hideWatchedPicks", default: false)
}

enum AnimePolicy {
    static var hideAdult: Bool { !AppSettings.shared[.showAdult] }
    static var tmdbKey: String { AppSettings.shared[.tmdbKey].trimmingCharacters(in: .whitespaces) }
}

// MARK: - Titles

/// Title normalisation shared by the catalog, the awards index and Top Picks.
enum AnimeText {
    private static let franchisePatterns: [NSRegularExpression] = [
        #"\s*[-:(]?\s*(?:1st|2nd|3rd|4th|5th|6th|7th|8th|9th|10th|11th|12th|First|Second|Third|Fourth|Fifth|Sixth|Seventh|Eighth|Ninth|Tenth|Final|Last)\s+(?:Season|Cour|Part|Chapter)\b.*$"#,
        #"\s*[-:(]?\s*Season\s+\d+\b.*$"#,
        #"\s*[-:(]?\s*S\d+(?:\s|\)|:|$).*"#,
        #"\s*[-:(]?\s*(?:Part|Cour|Chapter)\s+\d+\b.*$"#,
        #"\s*[-:(]?\s*(?:II|III|IV|V|VI|VII|VIII|IX|X)\b[)\s:-]*$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        + [try! NSRegularExpression(pattern: #"\s+[-:(]*\s*(?:19|20)\d{2}[)\s:]*$"#)]
    private static let trailingJunk = try! NSRegularExpression(pattern: #"[\s°'."’˚_:-]+$"#)
    private static let sequelNumber = try! NSRegularExpression(pattern: #"(?<!\S)(\d{1,2})$"#)
    private static let sequelGuard = try! NSRegularExpression(pattern: #"\b(?:No|Vol|Ver|Chapter|Part|Cour|Ep|Episode)\.?$"#, options: [.caseInsensitive])
    private static let sequelTitle = try! NSRegularExpression(
        pattern: #"\b(?:1st|2nd|3rd|4th|5th|6th|7th|8th|9th|10th|11th|12th|Final|Last|Second|Third|Fourth|Fifth|Sixth|Seventh|Eighth|Ninth|Tenth)\s+(?:Season|Cour|Part)\b|\bSeason\s+\d+\b|\bS\d+\b|\b(?:Part|Cour)\s+\d+\b|\s(?:II|III|IV|V|VI|VII|VIII|IX|X)$"#,
        options: [.caseInsensitive])

    /// "Attack on Titan Season 2" -> "Attack on Titan".
    static func stripFranchiseSuffix(_ name: String) -> String {
        var title = name
        for rx in franchisePatterns { title = rx.replacing(in: title, with: "") }
        return trailingJunk.replacing(in: title, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func franchiseKey(_ name: String) -> String { stripFranchiseSuffix(name).lowercased() }

    /// Collapses rows that differ only by franchise suffix or punctuation.
    static func franchiseDedupKey(_ name: String) -> String {
        stripFranchiseSuffix(name).lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isSequelTitle(_ titles: [String?]) -> Bool {
        titles.compactMap { $0 }.contains { sequelTitle.matches($0) }
    }

    /// "Chihayafuru 3" -> "Chihayafuru" (award lists name sequels by number).
    static func stripAwardSequelNumber(_ base: String) -> String {
        let ns = base as NSString
        guard let match = sequelNumber.firstMatch(in: base, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: match.range(at: 1))), (2...20).contains(n) else { return base }
        var head = ns.substring(to: match.range.location)
        while let last = head.last, last.isWhitespace || ":.-".contains(last) { head.removeLast() }
        guard head.contains(where: { $0.isASCII && $0.isLetter }), !sequelGuard.matches(head) else { return base }
        return head
    }

    static func awardFranchiseKey(_ title: String) -> String {
        franchiseKey(stripAwardSequelNumber(stripFranchiseSuffix(title)))
    }

    /// Lowercase ASCII letters and digits separated by single spaces, diacritics folded.
    static func normalized(_ value: String) -> String {
        let folded = value.decomposedStringWithCompatibilityMapping.unicodeScalars
            .filter { !$0.properties.isDiacritic && $0.properties.generalCategory != .nonspacingMark }
        var out = ""
        var pendingSpace = false
        for scalar in String(String.UnicodeScalarView(folded)).lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: #"<br\s*/?>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func year(_ value: String?) -> Int? {
        guard let value, value.count >= 4, let year = Int(value.prefix(4)), year > 1900 else { return nil }
        return year
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    private static let dateLock = NSLock()

    /// Parses "2024-04-06", "2024-04-06T15:00:00Z" and "2024-04-06T15:00:00.000Z".
    static func date(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        dateLock.lock(); defer { dateLock.unlock() }
        if value.count == 10 { return dayFormatter.date(from: value) }
        return isoFractional.date(from: value) ?? isoPlain.date(from: value) ?? dayFormatter.date(from: String(value.prefix(10)))
    }
}

extension NSRegularExpression {
    func replacing(in string: String, with template: String) -> String {
        stringByReplacingMatches(in: string, range: NSRange(location: 0, length: (string as NSString).length), withTemplate: template)
    }
    func matches(_ string: String) -> Bool {
        firstMatch(in: string, range: NSRange(location: 0, length: (string as NSString).length)) != nil
    }
}

// MARK: - Deterministic randomness (same generators as upstream, so seeds rotate the same way)

struct AnimeRNG {
    private var state: UInt32
    init(seed: UInt32) { state = seed }
    init(seed: Int) { state = UInt32(truncatingIfNeeded: seed) }

    /// mulberry32, 0..<1
    mutating func next() -> Double {
        state = state &+ 0x6d2b79f5
        var t = (state ^ (state >> 15)) &* (state | 1)
        t = (t &+ ((t ^ (t >> 7)) &* (t | 61))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }

    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var a = items
        guard a.count > 1 else { return a }
        for i in stride(from: a.count - 1, to: 0, by: -1) {
            let j = Int((next() * Double(i + 1)).rounded(.down))
            a.swapAt(i, j)
        }
        return a
    }

    /// FNV-1a over UTF-16 code units.
    static func hash(_ string: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for unit in string.utf16 { h = (h ^ UInt32(unit)) &* 16_777_619 }
        return h
    }
    static func mix(_ base: Int, _ salt: UInt32) -> UInt32 { UInt32(truncatingIfNeeded: base) &* 2_654_435_761 &+ salt }
    static var dayIndex: Int { Int(Date().timeIntervalSince1970 / 86_400) }
}

// MARK: - Request pacing

/// Runs at most `concurrency` operations at once and can be paused after a 429.
actor AnimeRequestGate {
    private let concurrency: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pausedUntil = Date.distantPast

    init(concurrency: Int) { self.concurrency = concurrency }

    func pause(for seconds: TimeInterval) { pausedUntil = max(pausedUntil, Date().addingTimeInterval(seconds)) }

    func enter() async {
        if running >= concurrency {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            running += 1
        }
        let wait = pausedUntil.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    func leave() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }

    nonisolated func run<T>(_ operation: () async throws -> T) async rethrows -> T {
        await enter()
        do {
            let value = try await operation()
            await leave()
            return value
        } catch {
            await leave()
            throw error
        }
    }
}

/// One in-flight load per key, so concurrent callers share a request.
actor AnimeInflight<Value> {
    private var tasks: [String: Task<Value, Error>] = [:]

    func value(_ key: String, _ load: @escaping () async throws -> Value) async throws -> Value {
        if let existing = tasks[key] { return try await existing.value }
        let task = Task { try await load() }
        tasks[key] = task
        defer { tasks[key] = nil }
        return try await task.value
    }
}

/// A small in-memory cache with a per-entry lifetime.
final class AnimeMemoryCache<Value>: @unchecked Sendable {
    private var entries: [String: (value: Value, expires: Date)] = [:]
    private let lock = NSLock()
    private let limit: Int

    init(limit: Int = 300) { self.limit = limit }

    func get(_ key: String) -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let hit = entries[key], hit.expires > Date() else { return nil }
        return hit.value
    }

    func set(_ key: String, _ value: Value, ttl: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        if entries.count >= limit, entries[key] == nil {
            let now = Date()
            entries = entries.filter { $0.value.expires > now }
            if entries.count >= limit, let oldest = entries.min(by: { $0.value.expires < $1.value.expires })?.key {
                entries[oldest] = nil
            }
        }
        entries[key] = (value, Date().addingTimeInterval(ttl))
    }
}

/// Which catalog ids are films: `MediaItem` has one `.anime` type, but stream addons are asked with "movie" for these.
enum AnimeFormatRegistry {
    private static var movies = Set<String>()
    private static let lock = NSLock()

    static func mark(_ id: String, isMovie: Bool) {
        lock.lock(); defer { lock.unlock() }
        if isMovie { movies.insert(id) } else { movies.remove(id) }
    }
    static func isMovie(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return movies.contains(id)
    }
}

extension MediaItem {
    /// True when this anime entry is a film (known once it came through the anime catalog or detail).
    var isAnimeMovie: Bool { type == .movie || AnimeFormatRegistry.isMovie(id) }
    /// The Stremio type to request streams with.
    var animeStreamType: String { isAnimeMovie ? "movie" : "series" }
}
