import Foundation

// MARK: - Media

/// The kinds of title Harbor browses. Raw values match the Stremio addon protocol.
enum MediaType: String, Codable, Hashable, CaseIterable {
    case movie
    case series
    case anime
    case channel
    case tv
    case other

    init(stremio raw: String?) {
        switch (raw ?? "").lowercased() {
        case "movie": self = .movie
        case "series", "show": self = .series
        case "anime": self = .anime
        case "channel": self = .channel
        case "tv": self = .tv
        default: self = .other
        }
    }

    /// "movie" or "tv", the two TMDB media types.
    var tmdbKind: String { self == .movie ? "movie" : "tv" }
    /// The type string sent to Stremio addons ("anime" titles are requested as series unless the id says otherwise).
    var stremioType: String {
        switch self {
        case .anime: return "series"
        case .other: return "movie"
        default: return rawValue
        }
    }
    var isEpisodic: Bool { self == .series || self == .anime }
}

/// One title as shown on a card, a hero or a detail page.
/// `id` is the best addon-facing id: an IMDb id ("tt…") when known, otherwise "tmdb:123", "kitsu:123", "mal:123" or an addon's own id.
struct MediaItem: Codable, Hashable, Identifiable {
    var id: String
    var type: MediaType
    var title: String
    var poster: URL?
    var backdrop: URL?
    var logo: URL?
    var overview: String?
    var year: Int?
    /// e.g. "2019–2022" or "2024"
    var releaseInfo: String?
    var releaseDate: Date?
    /// 0…10
    var rating: Double?
    var genres: [String] = []
    var runtimeMinutes: Int?
    var certification: String?
    var imdbID: String?
    var tmdbID: Int?
    var kitsuID: Int?
    var malID: Int?
    /// Base URL (transport URL without "/manifest.json") of the addon that supplied this item, when it came from an addon catalog.
    var sourceAddon: String?
    /// Position in a ranked row (Top 10), 1-based.
    var rank: Int?

    init(id: String, type: MediaType, title: String, poster: URL? = nil, backdrop: URL? = nil, logo: URL? = nil,
         overview: String? = nil, year: Int? = nil, releaseInfo: String? = nil, releaseDate: Date? = nil,
         rating: Double? = nil, genres: [String] = [], runtimeMinutes: Int? = nil, certification: String? = nil,
         imdbID: String? = nil, tmdbID: Int? = nil, kitsuID: Int? = nil, malID: Int? = nil,
         sourceAddon: String? = nil, rank: Int? = nil) {
        self.id = id; self.type = type; self.title = title; self.poster = poster; self.backdrop = backdrop
        self.logo = logo; self.overview = overview; self.year = year; self.releaseInfo = releaseInfo
        self.releaseDate = releaseDate; self.rating = rating; self.genres = genres
        self.runtimeMinutes = runtimeMinutes; self.certification = certification
        self.imdbID = imdbID ?? (id.hasPrefix("tt") ? id : nil)
        self.tmdbID = tmdbID ?? (id.hasPrefix("tmdb:") ? Int(id.dropFirst(5)) : nil)
        self.kitsuID = kitsuID ?? (id.hasPrefix("kitsu:") ? Int(id.dropFirst(6)) : nil)
        self.malID = malID ?? (id.hasPrefix("mal:") ? Int(id.dropFirst(4)) : nil)
        self.sourceAddon = sourceAddon; self.rank = rank
    }

    var yearText: String? { releaseInfo ?? year.map(String.init) }
    var isAnimeID: Bool { id.hasPrefix("kitsu:") || id.hasPrefix("mal:") || id.hasPrefix("anilist:") || id.hasPrefix("anidb:") }
}

/// One episode (a Stremio "video").
struct Episode: Codable, Hashable, Identifiable {
    /// The id sent to stream addons, e.g. "tt0944947:1:2" or "kitsu:123:5".
    var id: String
    var title: String
    var season: Int
    var number: Int
    var overview: String?
    var thumbnail: URL?
    var released: Date?
    var runtimeMinutes: Int?
    var rating: Double?

    var code: String { "S\(season) · E\(number)" }
    var isReleased: Bool { released.map { $0 <= Date() } ?? true }
}

/// A cast or crew credit.
struct Credit: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var role: String?
    var photo: URL?
}

// MARK: - Stremio addon protocol

struct AddonManifest: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var version: String?
    var description: String?
    var logo: String?
    var background: String?
    var types: [String]?
    var idPrefixes: [String]?
    var resources: [AddonResource]?
    var catalogs: [AddonCatalog]?
    var behaviorHints: BehaviorHints?

    struct BehaviorHints: Codable, Hashable {
        var adult: Bool?
        var p2p: Bool?
        var configurable: Bool?
        var configurationRequired: Bool?
    }
}

/// A manifest resource is either a bare name ("stream") or an object with its own types and idPrefixes.
struct AddonResource: Codable, Hashable {
    var name: String
    var types: [String]?
    var idPrefixes: [String]?

    init(name: String, types: [String]? = nil, idPrefixes: [String]? = nil) {
        self.name = name; self.types = types; self.idPrefixes = idPrefixes
    }
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let name = try? single.decode(String.self) {
            self.name = name; self.types = nil; self.idPrefixes = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        types = try c.decodeIfPresent([String].self, forKey: .types)
        idPrefixes = try c.decodeIfPresent([String].self, forKey: .idPrefixes)
    }
    enum CodingKeys: String, CodingKey { case name, types, idPrefixes }
}

struct AddonCatalog: Codable, Hashable, Identifiable {
    var type: String
    var id: String
    var name: String?
    var extra: [Extra]?
    var extraSupported: [String]?
    var extraRequired: [String]?

    struct Extra: Codable, Hashable {
        var name: String
        var isRequired: Bool?
        var options: [String]?
        var optionsLimit: Int?
    }

    var supportsSearch: Bool { extra?.contains { $0.name == "search" } == true || extraSupported?.contains("search") == true }
    var requiresExtra: Bool {
        if let extraRequired, !extraRequired.isEmpty { return true }
        return extra?.contains { $0.isRequired == true } == true
    }
    var onlySearch: Bool {
        if let extraRequired, extraRequired.contains("search") { return true }
        return extra?.contains { $0.name == "search" && $0.isRequired == true } == true
    }
    var genres: [String] { extra?.first { $0.name == "genre" }?.options ?? [] }
    var supportsSkip: Bool { extra?.contains { $0.name == "skip" } == true || extraSupported?.contains("skip") == true }
}

/// An installed addon: its manifest plus the URL it is fetched from.
struct InstalledAddon: Codable, Hashable, Identifiable {
    /// Full manifest URL, ending in "/manifest.json".
    var transportUrl: String
    var manifest: AddonManifest
    var flags: Flags?

    struct Flags: Codable, Hashable {
        var official: Bool?
        var protected: Bool?
    }

    var id: String { transportUrl }
    /// transportUrl without the trailing "/manifest.json".
    var baseURL: String {
        transportUrl.hasSuffix("/manifest.json") ? String(transportUrl.dropLast("/manifest.json".count)) : transportUrl
    }

    func provides(_ resource: String, type: String, id: String? = nil) -> Bool {
        guard let entry = manifest.resources?.first(where: { $0.name == resource }) else { return false }
        let types = entry.types ?? manifest.types ?? []
        guard types.isEmpty || types.contains(type) else { return false }
        guard let id else { return true }
        let prefixes = entry.idPrefixes ?? manifest.idPrefixes
        guard let prefixes, !prefixes.isEmpty else { return true }
        return prefixes.contains { id.hasPrefix($0) }
    }
}

/// A raw stream offer as returned by an addon's /stream resource.
struct StreamOffer: Codable, Hashable {
    var url: String?
    var infoHash: String?
    var fileIdx: Int?
    var ytId: String?
    var externalUrl: String?
    var name: String?
    var title: String?
    var description: String?
    var sources: [String]?
    var behaviorHints: Hints?
    var subtitles: [SubtitleOffer]?

    struct Hints: Codable, Hashable {
        var notWebReady: Bool?
        var bingeGroup: String?
        var filename: String?
        var videoSize: Int64?
        var videoHash: String?
        var proxyHeaders: ProxyHeaders?
        var headers: [String: String]?

        struct ProxyHeaders: Codable, Hashable {
            var request: [String: String]?
            var response: [String: String]?
        }
    }

    /// Text an addon shows for this stream: Stremio addons use `title`, newer ones `description`.
    var label: String { [name, description ?? title].compactMap { $0 }.joined(separator: "\n") }
    var requestHeaders: [String: String] { behaviorHints?.proxyHeaders?.request ?? behaviorHints?.headers ?? [:] }
}

/// A subtitle as returned by an addon's /subtitles resource or attached to a stream.
struct SubtitleOffer: Codable, Hashable, Identifiable {
    var id: String?
    var url: String
    var lang: String?
    var label: String?

    enum CodingKeys: String, CodingKey { case id, url, lang, label }
    init(id: String? = nil, url: String, lang: String? = nil, label: String? = nil) {
        self.id = id; self.url = url; self.lang = lang; self.label = label
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decodeIfPresent(String.self, forKey: .id) { id = s }
        else if let n = try? c.decodeIfPresent(Int.self, forKey: .id) { id = String(n) }
        else { id = nil }
        url = try c.decode(String.self, forKey: .url)
        lang = try? c.decodeIfPresent(String.self, forKey: .lang)
        label = try? c.decodeIfPresent(String.self, forKey: .label)
    }
}

// MARK: - Playback

/// Everything the player needs to start one thing. Feature code builds one and hands it to `PlayerPresenter.play`.
struct PlaybackPart: Hashable { var url: URL; var duration: Double; var title = "" }
struct PlaybackChapter: Hashable, Identifiable {
    var id: Int
    var title: String
    var start: Double
}

struct PlaybackRequest: Hashable, Identifiable {
    enum Kind: String, Hashable { case video, live, trailer }

    var id = UUID()
    var kind: Kind = .video
    var url: URL
    /// A separate sound track played with `url` (YouTube serves HD video and its audio as two files).
    var audioURL: URL?
    /// The files of something that comes in pieces, like an audiobook, played as one. `url` is the first of them.
    var parts: [PlaybackPart] = []
    /// Named places to jump to, for what is listened to.
    var chapters: [PlaybackChapter] = []
    /// Shown while there is only sound, and on the lock screen of a nearby iPhone.
    var artwork: URL?
    var headers: [String: String] = [:]
    var title: String
    var subtitle: String?
    /// The YouTube video this plays (a trailer), so SponsorBlock can mark its sponsor spans.
    var youtubeID: String?
    /// The title being played; nil for live channels and loose URLs.
    var item: MediaItem?
    var episode: Episode?
    /// All episodes of the show in play order, for next/previous episode.
    var episodes: [Episode] = []
    /// Seconds to start from. Nil resumes from saved progress when there is any.
    var startAt: Double?
    var externalSubtitles: [SubtitleOffer] = []
    /// The label of the stream that was picked ("4K HDR · Torrentio · 12 GB"), shown in the player's info panel.
    var sourceLabel: String?
    /// Stremio bingeGroup of the picked stream, used to pick the matching stream for the next episode.
    var bingeGroup: String?
    /// The stream id sent to addons: the item id for a movie, the episode id for an episode.
    var streamID: String? { episode?.id ?? item?.id }
}

// MARK: - Helpers

/// Loosely typed JSON, for payloads whose shape varies between addons.
enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { self = .null }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] } else { return nil } }
    subscript(index: Int) -> JSONValue? { if case .array(let a) = self, a.indices.contains(index) { return a[index] } else { return nil } }
    var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        default: return nil
        }
    }
    var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }
    var int: Int? { double.map { Int($0) } }
    var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
    var array: [JSONValue]? { if case .array(let a) = self { return a } else { return nil } }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o } else { return nil } }
    var url: URL? { string.flatMap { URL(string: $0) } }
}

extension String {
    var nilIfEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
