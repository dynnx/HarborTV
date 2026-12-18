import Foundation

/// One manga title as shown on a card or a title page.
///
/// `id` is routed: `"<serverID>::<sourceID>~<mangaID>"` for a title in a source (MangaDex, an extension or a Suwayomi server), or
/// `"mangaupdates:<seriesID>"` for a catalogue-only ("portable") title that still has to be matched to a source.
struct MangaSummary: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var altTitle: String?
    var cover: URL?
    var year: Int?
    /// Lowercased source status: "ongoing", "completed", "hiatus", "licensed" …
    var status: String?
    var overview: String?
    var author: String?
    var lastChapter: String?
    var genres: [String] = []
    /// 0…10 (MangaUpdates bayesian rating), when known.
    var rating: Double?
    /// Name of the extension or catalogue the title came from.
    var sourceName: String?
    /// Every other name the source knows, for matching the same series elsewhere.
    var altTitles: [String]?
    /// Languages the source has chapters in (MangaDex codes), when it says.
    var languages: [String]?
    var anilistID: Int?
    var malID: Int?
    /// Only in the list of followed titles.
    var followedAt: Date?

    /// Every name the source gives it.
    var names: [String] { [title] + (altTitles ?? altTitle.map { [$0] } ?? []) }
    /// Id of the source the title belongs to ("" for a catalogue-only title).
    var sourceID: String { MangaID.route(id)?.server ?? "" }

    var statusText: String? {
        guard let status, !status.isEmpty else { return nil }
        return status.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// The title as a kit `MediaItem`, so the shared cards and hero can draw it. Never pass it to `Route.detail`.
    var mediaItem: MediaItem {
        MediaItem(id: "manga:\(id)", type: .other, title: title, poster: cover, backdrop: cover, overview: overview,
                  year: year, rating: rating, genres: genres)
    }
}

/// One chapter. `id` is `"<serverID>::<sourceID>~<mangaID>~<index>"`.
struct MangaChapter: Codable, Hashable, Identifiable {
    var id: String
    /// Chapter number as text ("12", "12.5"); nil for oneshots and extras.
    var number: String?
    var title: String?
    var pages: Int
    var language: String
    var group: String?
    var published: Date?
    /// Read state kept by the Suwayomi server.
    var serverRead: Bool = false
    var serverPage: Int?
    /// Set when the publisher hosts the chapter itself; it can't be opened in the reader.
    var externalURL: String?

    /// The whole chapter number trackers count in: 12 for "12.5", nil for unnumbered extras.
    var trackedNumber: Int? { sortNumber.map { Int($0) }.flatMap { $0 > 0 ? $0 : nil } }
    var externalSite: String? {
        externalURL.flatMap { URL(string: $0)?.host }?.replacingOccurrences(of: "www.", with: "")
    }

    /// What the source lacks between the last chapter read and this one: "Chapters 1001–1147 aren't on this source."
    func gap(after last: Double?) -> String? {
        guard let last, let n = sortNumber else { return nil }
        let from = Int(last) + 1, to = Int(n.rounded(.up)) - 1
        guard from <= to else { return nil }
        return from == to ? "Chapter \(from) isn't on this source." : "Chapters \(from)–\(to) aren't on this source."
    }

    /// "Chapter 12" / "Chapter 12 · The Duel" / the bare title for unnumbered chapters.
    var label: String {
        let name = title?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let number else { return name.isEmpty ? "Oneshot" : name }
        let base = "Chapter \(number)"
        if name.isEmpty || name.range(of: #"^(ch(apter|ap)?\.?\s*)?[\d.]+$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return base
        }
        return name.lowercased().contains("chapter \(number)") || name.lowercased().hasPrefix("ch.") ? name : "\(base) · \(name)"
    }

    var shortLabel: String { number.map { "Ch. \($0)" } ?? (title ?? "Oneshot") }
    var sortNumber: Double? { number.flatMap(Double.init) }
}

/// A browse filter: an extension ("source") or a server category.
struct MangaTag: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// "Sources" or "Categories".
    var group: String
    var supportsLatest: Bool = false
}

/// One page image and the headers its host needs.
struct MangaPageRef: Hashable {
    let url: URL
    var headers: [String: String] = [:]
    /// Set when the picture arrives in pieces.
    var paint: MangaPagePaint?
}

/// The extension that can put a page back together, and what it wants to know for that.
struct MangaPagePaint: Hashable {
    var addon: String
    var page: ForeignPage
}

/// A Suwayomi server the viewer added.
struct MangaServerConfig: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// Normalised base without credentials or a trailing slash.
    var baseURL: String
    var username: String = ""
    var password: String = ""

    var authHeader: String? {
        guard !username.isEmpty else { return nil }
        return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }
    var host: String { URL(string: baseURL)?.host ?? baseURL }
}

/// An extension installed on a Suwayomi server.
struct MangaSuwayomiSource: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var lang: String
    var iconURL: URL?
    var supportsLatest: Bool
    var isNsfw: Bool
    var isLocal: Bool

    var displayName: String {
        if lang.lowercased() == "localsourcelang" { return "Local Source" }
        return !lang.isEmpty && lang != "en" ? "\(name) (\(lang.uppercased()))" : name
    }
}

/// A server listed in Harbor's community catalogue.
struct MangaCommunitySource: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var kind: String
    var baseUrl: String?
    var iconUrl: String?
    var note: String?
    var lang: String?
    var order: Int?
}

enum MangaError: LocalizedError {
    case noSource
    case sourceGone
    case unreachable(String)
    case server(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .noSource: return "No manga source is set up yet."
        case .sourceGone: return "The source this title came from is no longer added."
        case .unreachable(let host): return "\(host) did not respond."
        case .server(let message): return message
        case .notFound: return "This title is no longer available from its source."
        }
    }
}

// MARK: - Ids

enum MangaID {
    static let serverSeparator = "::"
    static let delimiter: Character = "~"

    static func isPortable(_ id: String) -> Bool {
        id.range(of: #"^mangaupdates:\d+$"#, options: .regularExpression) != nil
    }
    static func portable(_ seriesID: Int) -> String { "mangaupdates:\(seriesID)" }
    static func seriesID(_ id: String) -> Int? { isPortable(id) ? Int(id.dropFirst("mangaupdates:".count)) : nil }

    /// Splits `"<server>::<rest>"`.
    static func route(_ id: String) -> (server: String, local: String)? {
        guard let range = id.range(of: serverSeparator) else { return nil }
        return (String(id[..<range.lowerBound]), String(id[range.upperBound...]))
    }
    static func qualify(_ server: String, _ local: String) -> String { server + serverSeparator + local }

    static func manga(source: String, manga: String) -> String { "\(source)\(delimiter)\(manga)" }
    static func chapter(source: String, manga: String, key: String) -> String { "\(source)\(delimiter)\(manga)\(delimiter)\(key)" }

    /// Ids on the viewer's own servers (Komga, Kavita, OPDS), which have no sources inside them.
    static func own(_ server: String, _ manga: String) -> String { qualify(server, Self.manga(source: "own", manga: manga)) }
    static func own(_ server: String, _ manga: String, _ key: String) -> String { qualify(server, chapter(source: "own", manga: manga, key: key)) }

    static func decodeManga(_ local: String) -> (source: String, manga: String)? {
        guard let at = local.firstIndex(of: delimiter) else { return nil }
        let manga = String(local[local.index(after: at)...])
        return manga.isEmpty ? nil : (String(local[..<at]), manga)
    }
    static func decodeChapter(_ local: String) -> (source: String, manga: String, key: String)? {
        let parts = local.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return nil }
        let key = parts[2...].joined(separator: String(delimiter))
        return parts[1].isEmpty || key.isEmpty ? nil : (parts[0], parts[1], key)
    }
    /// The manga id a chapter id belongs to.
    static func mangaID(ofChapter id: String) -> String? {
        guard let routed = route(id), let parts = decodeChapter(routed.local) else { return nil }
        return qualify(routed.server, manga(source: parts.source, manga: parts.manga))
    }
}

// MARK: - Languages

enum MangaLanguage {
    /// Sentinel meaning "no language restriction".
    static let all = "*"

    private static let names: [String: String] = [
        "en": "English", "ja": "Japanese", "es-la": "Spanish (LATAM)", "es": "Spanish", "pt-br": "Portuguese (BR)",
        "pt": "Portuguese", "fr": "French", "de": "German", "ru": "Russian", "id": "Indonesian", "it": "Italian",
        "pl": "Polish", "vi": "Vietnamese", "tr": "Turkish", "ar": "Arabic", "zh": "Chinese (Simp)",
        "zh-hk": "Chinese (Trad)", "ko": "Korean", "th": "Thai", "uk": "Ukrainian", "hu": "Hungarian", "nl": "Dutch",
        "fil": "Filipino",
    ]
    private static let agnostic: Set<String> = ["multi", "all"]

    /// Languages offered for chapters.
    static let chapterLanguages = ["en", "es", "es-la", "fr", "pt-br", "pt", "de", "it", "id", "vi", "tr", "pl", "ru", "uk", "ar", "th", "ja", "ko", "zh", "zh-hk"]

    static func name(_ code: String) -> String {
        let key = code.lowercased()
        if key == all { return "All languages" }
        if let known = names[key] { return known }
        if let icu = Locale(identifier: "en").localizedString(forLanguageCode: key), icu.lowercased() != key { return icu }
        return code.uppercased()
    }

    static func matches(_ filter: [String], _ lang: String?) -> Bool {
        if filter.isEmpty || filter.contains(all) { return true }
        guard let lang, !lang.isEmpty else { return false }
        let normalized = lang.lowercased()
        if agnostic.contains(normalized) { return true }
        return filter.contains { $0.lowercased() == normalized }
    }
}

// MARK: - Title matching

enum MangaText {
    /// Case-folded letters and digits separated by single spaces (any alphabet).
    static func name(_ value: String) -> String {
        let folded = value.precomposedStringWithCompatibilityMapping.lowercased()
        let parts = folded.unicodeScalars.split { !(CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)) }
        return parts.map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
    }
    /// The same key without spaces, for "is this the same title" checks.
    static func key(_ value: String) -> String { name(value).replacingOccurrences(of: " ", with: "") }

    static func stripHTML(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let out = text
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#039;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? nil : out
    }
}
