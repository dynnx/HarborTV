import Foundation

/// A season as some metadata addons describe it beside `videos`.
struct CinemetaSeason: Codable, Hashable, Sendable {
    var number: Int
    var name: String?
    var overview: String?
    var poster: URL?
    var backdrop: URL?
    var airDate: Date?
    var episodeCount: Int?
}

/// A full Cinemeta (or Cinemeta-shaped addon) meta.
struct CinemetaMeta: Codable, Hashable, Sendable {
    var item: MediaItem
    var cast: [String] = []
    var directors: [String] = []
    var writers: [String] = []
    var countries: [String] = []
    /// YouTube ids.
    var trailers: [CinemetaTrailer] = []
    var episodes: [Episode] = []
    var seasons: [CinemetaSeason] = []
    var tvdbID: Int?
    var imdbRating: Double?
}

struct CinemetaTrailer: Codable, Hashable, Sendable {
    var youtubeID: String
    var title: String
}

/// Stremio's Cinemeta addon: the keyless metadata source. It supplies catalogs and details when there is no TMDB key
/// and is always the canonical episode list for IMDb ids, because its video ids ("tt0944947:1:2") are what stream addons expect.
enum CinemetaClient {
    static let base = "https://v3-cinemeta.strem.io"
    static let pageSize = 50

    private static let catalogTTL: TimeInterval = 60 * 60
    private static let metaTTL: TimeInterval = 30 * 60

    enum CatalogKind: String, Sendable {
        /// Popularity order; supports genre, skip and search.
        case top
        /// Best rated; supports genre and skip.
        case imdbRating
        /// New releases of one year; the year travels in the genre slot.
        case year
    }

    static func typePath(_ type: MediaType) -> String { type == .movie ? "movie" : "series" }

    // MARK: Catalogs

    /// A Cinemeta catalog page. `genre` is an English genre name ("Action"), or a year for `.year`.
    static func catalog(_ type: MediaType, _ kind: CatalogKind = .top, genre: String? = nil, skip: Int = 0,
                        search: String? = nil) async throws -> [MediaItem] {
        var extras: [String] = []
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            extras.append("search=\(MetadataSupport.percentEncode(search))")
        }
        if let genre, !genre.isEmpty { extras.append("genre=\(MetadataSupport.percentEncode(genre))") }
        if skip > 0 { extras.append("skip=\(skip)") }
        var path = "\(typePath(type))/\(kind.rawValue)"
        // Stremio's protocol joins extra arguments with "&" inside one path segment.
        if !extras.isEmpty { path += "/" + extras.joined(separator: "&") }
        let json = try await HTTP.json(JSONValue.self, "\(base)/catalog/\(path).json", ttl: search == nil ? catalogTTL : 10 * 60)
        return (json["metas"]?.array ?? []).compactMap { mediaItem($0, fallbackType: type) }
    }

    /// Most popular titles, optionally of one genre.
    static func top(_ type: MediaType, genre: String? = nil, skip: Int = 0) async throws -> [MediaItem] {
        try await catalog(type, .top, genre: genre, skip: skip)
    }

    /// Alias of `top`: Cinemeta's "top" catalog is its popularity ranking.
    static func popular(_ type: MediaType, genre: String? = nil, skip: Int = 0) async throws -> [MediaItem] {
        try await catalog(type, .top, genre: genre, skip: skip)
    }

    static func topRated(_ type: MediaType, genre: String? = nil, skip: Int = 0) async throws -> [MediaItem] {
        try await catalog(type, .imdbRating, genre: genre, skip: skip)
    }

    static func year(_ type: MediaType, _ year: Int, skip: Int = 0) async throws -> [MediaItem] {
        try await catalog(type, .year, genre: String(year), skip: skip)
    }

    static func search(_ type: MediaType, _ query: String) async throws -> [MediaItem] {
        try await catalog(type, .top, search: query)
    }

    /// Movies and shows for one query, interleaved.
    static func search(_ query: String) async -> [MediaItem] {
        async let movies = (try? search(.movie, query)) ?? []
        async let shows = (try? search(.series, query)) ?? []
        let (m, s) = await (movies, shows)
        var out: [MediaItem] = []
        for i in 0..<max(m.count, s.count) {
            if i < m.count { out.append(m[i]) }
            if i < s.count { out.append(s[i]) }
        }
        return out
    }

    /// The genre names Cinemeta's catalogs accept.
    static let genres = ["Action", "Adventure", "Animation", "Biography", "Comedy", "Crime", "Documentary", "Drama", "Family",
                         "Fantasy", "History", "Horror", "Mystery", "Romance", "Sci-Fi", "Sport", "Thriller", "War", "Western"]

    // MARK: Meta

    /// The full meta for an IMDb id, or nil when Cinemeta does not have it. Any TMDB id it reveals is remembered.
    static func meta(_ type: MediaType, imdbID rawID: String) async throws -> CinemetaMeta? {
        var id = rawID
        for prefix in ["series:", "movie:"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
        guard id.hasPrefix("tt") else { return nil }
        let json: JSONValue
        do {
            json = try await HTTP.json(JSONValue.self, "\(base)/meta/\(typePath(type))/\(id).json", ttl: metaTTL)
        } catch let failure as HTTP.Failure {
            if let status = failure.statusCode, (400..<500).contains(status), status != 429 { return nil }
            throw failure
        }
        guard let raw = json["meta"], raw.object != nil, let meta = parse(raw, fallbackType: type) else { return nil }
        if meta.item.id == id, let tmdb = meta.item.tmdbID, tmdb > 0 {
            TMDBIDResolver.shared.remember(kind: TMDBKind(type), tmdbID: tmdb, imdbID: id)
        }
        return meta
    }

    /// Every episode of a show in play order (specials last), with the ids stream addons expect.
    static func episodes(imdbID: String) async throws -> [Episode] {
        try await meta(.series, imdbID: imdbID)?.episodes ?? []
    }

    /// Cinemeta's IMDb rating for a title: the keyless fallback when there is no OMDb key.
    static func imdbRating(_ type: MediaType, imdbID: String) async -> Double? {
        (try? await meta(type, imdbID: imdbID))?.imdbRating
    }

    // MARK: Parsing

    static func mediaItem(_ raw: JSONValue, fallbackType: MediaType) -> MediaItem? {
        guard let id = raw["id"]?.string ?? raw["imdb_id"]?.string, let name = raw["name"]?.string, !name.isEmpty else { return nil }
        let type = raw["type"]?.string.map { MediaType(stremio: $0) } ?? fallbackType
        let imdb = raw["imdb_id"]?.string ?? raw["_imdbId"]?.string.flatMap { $0.hasPrefix("tt") ? $0 : nil } ?? (id.hasPrefix("tt") ? id : nil)
        let tmdb = raw["moviedb_id"]?.int ?? raw["_tmdbId"]?.int
        let releaseInfo = raw["releaseInfo"]?.string?.nilIfEmpty
        let released = MetadataDates.parse(raw["released"]?.string)
        let year = raw["year"]?.int ?? MetadataDates.year(releaseInfo) ?? MetadataDates.year(raw["released"]?.string)
        let genres = (raw["genre"]?.array ?? raw["genres"]?.array ?? []).compactMap(\.string)
        return MediaItem(
            id: id, type: type == .other ? fallbackType : type, title: name,
            poster: raw["poster"]?.url, backdrop: raw["background"]?.url, logo: raw["logo"]?.url,
            overview: raw["description"]?.string?.nilIfEmpty, year: year,
            releaseInfo: releaseInfo ?? year.map(String.init), releaseDate: released,
            rating: MetadataSupport.validRating(raw["imdbRating"]?.double), genres: genres,
            runtimeMinutes: runtimeMinutes(raw["runtime"]?.string),
            imdbID: imdb, tmdbID: tmdb.flatMap { $0 > 0 ? $0 : nil })
    }

    /// "148 min", "2h 28min" or "1h".
    static func runtimeMinutes(_ text: String?) -> Int? {
        guard let text = text?.lowercased(), !text.isEmpty else { return nil }
        var hours = 0, minutes = 0, digits = ""
        var sawUnit = false
        for ch in text {
            if ch.isNumber { digits.append(ch); continue }
            if ch == "h", let n = Int(digits) { hours = n; digits = ""; sawUnit = true }
            else if ch == "m", let n = Int(digits) { minutes = n; digits = ""; sawUnit = true }
        }
        if !sawUnit, let n = Int(digits) { minutes = n }
        let total = hours * 60 + minutes
        return total > 0 ? total : nil
    }

    static func parse(_ raw: JSONValue, fallbackType: MediaType) -> CinemetaMeta? {
        guard let item = mediaItem(raw, fallbackType: fallbackType) else { return nil }
        var meta = CinemetaMeta(item: item)
        meta.cast = strings(raw["cast"])
        meta.directors = strings(raw["director"])
        meta.writers = strings(raw["writer"])
        meta.countries = (raw["country"]?.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        meta.imdbRating = MetadataSupport.validRating(raw["imdbRating"]?.double)
        meta.tvdbID = raw["_tvdbId"]?.int ?? raw["tvdb_id"]?.int
        meta.trailers = (raw["trailerStreams"]?.array ?? []).compactMap { entry in
            guard let yt = entry["ytId"]?.string, !yt.isEmpty else { return nil }
            return CinemetaTrailer(youtubeID: yt, title: entry["title"]?.string?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? "Trailer")
        }
        if meta.trailers.isEmpty {
            meta.trailers = (raw["trailers"]?.array ?? []).compactMap { entry in
                guard let yt = entry["source"]?.string, !yt.isEmpty else { return nil }
                return CinemetaTrailer(youtubeID: yt, title: entry["type"]?.string ?? "Trailer")
            }
        }
        meta.episodes = episodes(raw["videos"], showID: item.id)
        meta.seasons = seasons(raw, episodes: meta.episodes)
        return meta
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        (value?.array ?? []).compactMap { $0.string?.nilIfEmpty }.metadataUniqued { $0 }
    }

    private static func episodes(_ videos: JSONValue?, showID: String) -> [Episode] {
        let parsed: [Episode] = (videos?.array ?? []).compactMap { v in
            guard let season = v["season"]?.int, season >= 0, let number = v["episode"]?.int ?? v["number"]?.int else { return nil }
            let id = v["id"]?.string?.nilIfEmpty ?? "\(showID):\(season):\(number)"
            let title = (v["name"]?.string ?? v["title"]?.string)?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? "Episode \(number)"
            return Episode(id: id, title: title, season: season, number: number,
                           overview: (v["overview"]?.string ?? v["description"]?.string)?.nilIfEmpty,
                           thumbnail: v["thumbnail"]?.url,
                           released: MetadataDates.parse(v["released"]?.string ?? v["firstAired"]?.string),
                           runtimeMinutes: v["runtime"]?.int.flatMap { $0 > 0 ? $0 : nil },
                           rating: MetadataSupport.validRating(v["rating"]?.double))
        }
        // Specials (season 0) go after the regular seasons.
        return parsed.sorted { a, b in
            let sa = a.season == 0 ? Int.max : a.season, sb = b.season == 0 ? Int.max : b.season
            return sa == sb ? a.number < b.number : sa < sb
        }
    }

    /// Seasons from the non-standard `seasons` / `app_extras` blocks merged with what `videos` implies.
    private static func seasons(_ raw: JSONValue, episodes: [Episode]) -> [CinemetaSeason] {
        var byNumber: [Int: CinemetaSeason] = [:]
        for episode in episodes {
            var season = byNumber[episode.season] ?? CinemetaSeason(number: episode.season, episodeCount: 0)
            season.episodeCount = (season.episodeCount ?? 0) + 1
            if season.airDate == nil { season.airDate = episode.released }
            byNumber[episode.season] = season
        }
        let records = (raw["seasons"]?.array ?? []) + (raw["app_extras"]?["seasons"]?.array ?? [])
        for record in records {
            guard let number = record["season"]?.int ?? record["number"]?.int ?? record["seasonNumber"]?.int, number >= 0 else { continue }
            var season = byNumber[number] ?? CinemetaSeason(number: number)
            season.name = season.name ?? record["name"]?.string?.trimmingCharacters(in: .whitespaces).nilIfEmpty
            season.overview = season.overview ?? (record["overview"]?.string ?? record["description"]?.string)?.nilIfEmpty
            season.poster = season.poster ?? record["poster"]?.url ?? record["image"]?.url
            season.backdrop = season.backdrop ?? record["background"]?.url ?? record["backdrop"]?.url
            if let date = MetadataDates.parse(record["airDate"]?.string ?? record["released"]?.string) { season.airDate = date }
            if let count = record["episodeCount"]?.int { season.episodeCount = count }
            byNumber[number] = season
        }
        func merge(_ map: JSONValue?, _ apply: (inout CinemetaSeason, String) -> Void) {
            for (key, value) in map?.object ?? [:] {
                guard let number = Int(key), number >= 0, let text = value.string?.nilIfEmpty else { continue }
                var season = byNumber[number] ?? CinemetaSeason(number: number)
                apply(&season, text)
                byNumber[number] = season
            }
        }
        for source in [raw, raw["app_extras"] ?? .null] {
            merge(source["seasonPosters"]) { if $0.poster == nil { $0.poster = URL(string: $1) } }
            merge(source["seasonBackdrops"]) { if $0.backdrop == nil { $0.backdrop = URL(string: $1) } }
            merge(source["seasonOverviews"]) { if $0.overview == nil { $0.overview = $1 } }
        }
        return byNumber.values.sorted { $0.number < $1.number }
    }
}
