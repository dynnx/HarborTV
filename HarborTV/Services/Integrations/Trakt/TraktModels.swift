import Foundation

/// A Trakt OAuth session. `accessToken` empty means "not connected".
struct TraktSession: Codable, Hashable {
    var accessToken: String
    var refreshToken: String
    /// Unix seconds.
    var createdAt: Double
    var expiresIn: Double
    var username: String?

    static let none = TraktSession(accessToken: "", refreshToken: "", createdAt: 0, expiresIn: 0, username: nil)
    /// Refresh this long before the access token expires (upstream REFRESH_THRESHOLD_SEC, 14 days).
    static let refreshThreshold: Double = 14 * 24 * 60 * 60

    var isConnected: Bool { !accessToken.isEmpty }
    var expiresAt: Double { createdAt + expiresIn }
    var shouldRefresh: Bool { isConnected && Date().timeIntervalSince1970 > expiresAt - Self.refreshThreshold }
}

/// What the TV shows while the user authorises on another device.
struct TraktDeviceCode: Hashable {
    var deviceCode: String
    var userCode: String
    /// "https://trakt.tv/activate"
    var verificationURL: String
    var expiresIn: Double
    var pollInterval: Double
}

enum TraktSignInState: Equatable {
    case idle
    case waiting(TraktDeviceCode)
    case expired
    case denied
    case failed(String)
}

struct TraktProfile: Codable, Hashable {
    var username: String
    var name: String?
    var avatar: URL?
    var isVIP: Bool = false
    var isPrivate: Bool = false
}

struct TraktIDs: Hashable {
    var trakt: Int?
    var slug: String?
    var imdb: String?
    var tmdb: Int?
    var tvdb: Int?

    init(trakt: Int? = nil, slug: String? = nil, imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
        self.trakt = trakt; self.slug = slug; self.imdb = imdb; self.tmdb = tmdb; self.tvdb = tvdb
    }
    init(_ json: JSONValue?) {
        trakt = json?["trakt"]?.int
        slug = json?["slug"]?.string
        imdb = json?["imdb"]?.string
        tmdb = json?["tmdb"]?.int
        tvdb = json?["tvdb"]?.int
    }

    var isEmpty: Bool { trakt == nil && slug == nil && imdb == nil && tmdb == nil && tvdb == nil }
    var body: [String: Any] {
        var out: [String: Any] = [:]
        if let trakt { out["trakt"] = trakt }
        if let slug { out["slug"] = slug }
        if let imdb { out["imdb"] = imdb }
        if let tmdb { out["tmdb"] = tmdb }
        if let tvdb { out["tvdb"] = tvdb }
        return out
    }
}

/// What a Trakt write is aimed at.
enum TraktTarget: Hashable {
    case movie(TraktIDs)
    case show(TraktIDs)
    case episode(show: TraktIDs, season: Int, number: Int)

    /// Resolves a title (and episode) to a Trakt target the way upstream's `stremioIdToTraktTarget` does.
    /// Anime known only by a Kitsu or MAL id has no Trakt identity and returns nil.
    init?(item: MediaItem, episode: Episode? = nil) {
        let identity = IntegrationIdentity(item: item, episode: episode)
        let ids: TraktIDs
        if let imdb = identity.imdb { ids = TraktIDs(imdb: imdb) }
        else if let tmdb = identity.tmdb { ids = TraktIDs(tmdb: tmdb) }
        else { return nil }
        if let episode {
            self = .episode(show: ids, season: episode.season, number: episode.number)
        } else if item.type.isEpisodic {
            self = .show(ids)
        } else {
            self = .movie(ids)
        }
    }

    var scrobbleBody: [String: Any]? {
        switch self {
        case .movie(let ids): return ["movie": ["ids": ids.body]]
        case .episode(let show, let season, let number):
            return ["show": ["ids": show.body], "episode": ["season": season, "number": number]]
        case .show: return nil
        }
    }

    /// Body for /sync/history and /sync/history/remove.
    var historyBody: [String: Any] {
        switch self {
        case .movie(let ids): return ["movies": [["ids": ids.body]]]
        case .show(let ids): return ["shows": [["ids": ids.body]]]
        case .episode(let show, let season, let number):
            return ["shows": [["ids": show.body, "seasons": [["number": season, "episodes": [["number": number]]]]]]]
        }
    }

    /// Body for /sync/watchlist: episodes are listed by their show.
    var watchlistBody: [String: Any] {
        switch self {
        case .movie(let ids): return ["movies": [["ids": ids.body]]]
        case .show(let ids), .episode(let ids, _, _): return ["shows": [["ids": ids.body]]]
        }
    }
}

enum TraktScrobbleOutcome { case recorded, alreadyRecorded, failed }

/// A title as Trakt lists it, before artwork is looked up.
struct TraktTitle: Hashable {
    enum Kind: String { case movie, show }
    var kind: Kind
    var title: String
    var year: Int?
    var ids: TraktIDs
    /// When it was listed, released or first aired, depending on the endpoint.
    var contextDate: Date?
    var overview: String?
    var poster: URL?
    var backdrop: URL?
    var rating: Double?
    var genres: [String] = []
    var runtimeMinutes: Int?

    init?(kind: Kind, node: JSONValue?, contextDate: Date? = nil) {
        guard let node, node.object != nil else { return nil }
        self.kind = kind
        title = node["title"]?.string ?? ""
        year = node["year"]?.int
        ids = TraktIDs(node["ids"])
        self.contextDate = contextDate
        overview = node["overview"]?.string?.nilIfEmpty
        if let rating = node["rating"]?.double, rating > 0 { self.rating = (rating * 10).rounded() / 10 }
        genres = node["genres"]?.array?.compactMap { $0.string } ?? []
        runtimeMinutes = node["runtime"]?.int
        poster = TraktTitle.image(node["images"]?["poster"]?[0]?.string)
        backdrop = TraktTitle.image(node["images"]?["fanart"]?[0]?.string)
    }

    private static func image(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw.hasPrefix("http") ? raw : "https://\(raw)")
    }

    /// IMDb id first, otherwise "tmdb:<id>"; nil when Trakt gave neither.
    var mediaItem: MediaItem? {
        guard var item = IntegrationHydrator.skeleton(type: kind == .movie ? .movie : .series, title: title, year: year,
                                                      imdb: ids.imdb, tmdb: ids.tmdb) else { return nil }
        item.overview = overview; item.poster = poster; item.backdrop = backdrop; item.rating = rating
        item.genres = genres; item.runtimeMinutes = runtimeMinutes
        return item
    }

    var dedupeKey: String? { ids.imdb ?? ids.tmdb.map { "tmdb:\($0)" } }
}

/// An episode airing on the user's Trakt calendar.
struct TraktCalendarEpisode: Hashable {
    var show: TraktTitle
    var season: Int
    var number: Int
    var episodeTitle: String?
    var airDate: Date?
    /// The raw `first_aired` value (ISO 8601, UTC).
    var airDateISO: String
}

/// A paused playback on Trakt (/sync/playback).
struct TraktPlaybackEntry: Hashable, Identifiable {
    /// Trakt playback id, for `removePlayback`.
    var id: String
    var title: TraktTitle
    var season: Int?
    var episode: Int?
    /// 0…100
    var progress: Double
    var pausedAt: Date?

    /// Upstream's stand-in runtimes for a resume point that only carries a percentage.
    static let assumedMovieSeconds: Double = 6_300
    static let assumedEpisodeSeconds: Double = 2_640
}

struct TraktHistoryEntry: Hashable, Identifiable {
    var id: Int
    var watchedAt: Date?
    var title: TraktTitle
    var season: Int?
    var episode: Int?
}
