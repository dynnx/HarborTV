import Foundation

// MARK: - Settings owned by the metadata layer

extension SettingKey where Value == Bool {
    /// Show titles in the metadata language (falling back to English when TMDB has no translation). Off = original titles.
    static let metadataTranslateTitles = SettingKey("metadata.translateTitles", default: true)
    /// Show overviews and taglines in the metadata language. Off = English text.
    static let metadataTranslateDescriptions = SettingKey("metadata.translateDescriptions", default: true)
    /// Rewrite posters through RPDB (or the custom poster service) when a key or base URL is set.
    static let metadataRatedPosters = SettingKey("metadata.ratedPosters", default: true)
}

extension SettingKey where Value == [String] {
    /// Artwork language priority: ISO 639-1 codes, plus "original" for the title's own language.
    static let metadataImageLanguages = SettingKey("metadata.imageLanguages", default: ["en", "original"])
}

extension SettingKey where Value == String {
    /// Custom RPDB-compatible poster host or URL template ("{imdb_id}", "{tmdb_id}", "{type}", "{id}", "{lang}", "{shape}").
    static let metadataPosterBaseURL = SettingKey("metadata.posterBaseURL", default: "")
}

// MARK: - Errors

enum MetadataError: LocalizedError {
    case missingTMDBKey
    case invalidTMDBKey
    case notFound
    case unresolvableID(String)

    var errorDescription: String? {
        switch self {
        case .missingTMDBKey: return "Add a TMDB key in Settings to use this."
        case .invalidTMDBKey: return "TMDB rejected the key. Check it in Settings."
        case .notFound: return "Nothing was found for this title."
        case .unresolvableID(let id): return "No metadata source knows the id \(id)."
        }
    }
}

// MARK: - Dates

enum MetadataDates {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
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
    private static let iso = ISO8601DateFormatter()

    /// "2024-05-17" (anything after the first ten characters is ignored).
    static func day(_ string: String?) -> Date? {
        guard let string, string.count >= 10 else { return nil }
        return dayFormatter.date(from: String(string.prefix(10)))
    }

    /// A full ISO-8601 timestamp, or a bare day.
    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        if string.count > 10 {
            if let d = isoFractional.date(from: string) ?? iso.date(from: string) { return d }
        }
        return day(string)
    }

    static func dayString(_ date: Date) -> String { dayFormatter.string(from: date) }

    static func year(_ string: String?) -> Int? {
        guard let string, string.count >= 4, let y = Int(string.prefix(4)), y > 0 else { return nil }
        return y
    }
}

// MARK: - Small helpers

enum MetadataSupport {
    /// Runs `operation`, giving up (nil) after `seconds`. Used for the optional extras of a detail page so one slow
    /// third-party host cannot hold the page back; whatever arrives late is cached for the next visit.
    static func withDeadline<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Lowercased, diacritics removed, punctuation collapsed to single spaces. Upstream's title key for award matching.
    static func normalizedKey(_ string: String) -> String {
        let folded = string.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        var out = ""
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            let isWord = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isWord {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    static func percentEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    /// A rating is only shown when it is a real 0–10 score.
    static func validRating(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value <= 10 else { return nil }
        return (value * 10).rounded() / 10
    }

    /// Metahub is the image host Cinemeta itself points at; these URLs need only an IMDb id.
    static func metahubPoster(_ imdbID: String) -> URL? { URL(string: "https://images.metahub.space/poster/medium/\(imdbID)/img") }
    static func metahubBackground(_ imdbID: String) -> URL? { URL(string: "https://images.metahub.space/background/medium/\(imdbID)/img") }
    static func metahubLogo(_ imdbID: String) -> URL? { URL(string: "https://images.metahub.space/logo/medium/\(imdbID)/img") }
}

extension Array {
    /// Keeps the first element for each key, preserving order.
    func metadataUniqued<Key: Hashable>(by key: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        return filter { seen.insert(key($0)).inserted }
    }
}
