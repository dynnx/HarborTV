import Foundation

/// An HTTP answer with its status and headers kept, for APIs whose status codes carry meaning
/// (Trakt's 401/409/429, Plex PIN polling). `HTTP` in Core throws on every non-2xx status and drops the headers.
struct IntegrationResponse {
    let status: Int
    /// Header names lowercased.
    let headers: [String: String]
    let data: Data

    var isOK: Bool { (200..<300).contains(status) }
    var json: JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null }
    var text: String { String(decoding: data, as: UTF8.self) }
}

enum IntegrationHTTP {
    /// Performs one request. Throws only for transport failures; HTTP error statuses are returned.
    static func request(_ urlString: String, method: String = "GET", headers: [String: String] = [:],
                        body: [String: Any]? = nil, rawBody: Data? = nil,
                        timeout: TimeInterval? = nil) async throws -> IntegrationResponse {
        guard let url = URL(string: urlString) else { throw HTTP.Failure.badURL(urlString) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let rawBody {
            request.httpBody = rawBody
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await HTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return IntegrationResponse(status: 200, headers: [:], data: data)
        }
        var fields: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { fields[name.lowercased()] = value }
        }
        return IntegrationResponse(status: http.statusCode, headers: fields, data: data)
    }

    /// Builds "a=b&c=d" with RFC 3986 escaping, keeping the given order.
    static func query(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return pairs.map { name, value in
            let n = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(n)=\(v)"
        }.joined(separator: "&")
    }

    static func escapePath(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    /// Seconds to wait before retrying, read from a Retry-After header (seconds or an HTTP date), clamped to 1…30.
    static func retryDelay(_ header: String?) -> TimeInterval {
        guard let header, !header.isEmpty else { return 1 }
        if let seconds = Double(header) { return min(max(seconds, 1), 30) }
        if let date = IntegrationDates.httpDate(header) { return min(max(date.timeIntervalSinceNow, 1), 30) }
        return 1
    }

    static func retryAt(_ header: String?) -> Date? {
        guard let header, !header.isEmpty else { return nil }
        if let seconds = Double(header), seconds >= 0 { return Date().addingTimeInterval(seconds) }
        return IntegrationDates.httpDate(header)
    }

    /// Runs `work` over `items` in batches of `limit`, keeping order.
    static func mapLimit<T, R>(_ items: [T], limit: Int, _ work: @escaping (T) async -> R) async -> [R] {
        var out: [R] = []
        out.reserveCapacity(items.count)
        var index = 0
        while index < items.count {
            let batch = Array(items[index..<min(index + limit, items.count)])
            let results = await withTaskGroup(of: (Int, R).self) { group -> [R] in
                for (offset, item) in batch.enumerated() { group.addTask { (offset, await work(item)) } }
                var partial: [(Int, R)] = []
                for await pair in group { partial.append(pair) }
                return partial.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            out.append(contentsOf: results)
            index += limit
        }
        return out
    }

    /// The result of `work`, or `fallback` when it takes longer than `seconds`.
    static func withTimeout<R>(_ seconds: TimeInterval, fallback: R, _ work: @escaping () async -> R) async -> R {
        await withTaskGroup(of: R?.self) { group -> R in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallback
        }
    }
}

enum IntegrationDates {
    private static let lock = NSLock()
    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    private static let http: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    /// Parses an ISO 8601 timestamp, or a bare "yyyy-MM-dd" as local midnight (a release date has no time zone).
    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if string.contains("T") {
            return isoFraction.date(from: string) ?? isoPlain.date(from: string)
        }
        return day(String(string.prefix(10)))
    }

    static func httpDate(_ string: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        return http.date(from: string)
    }

    static func iso(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return isoFraction.string(from: date)
    }

    /// "yyyy-MM-dd" in the given time zone (local by default).
    static func dayString(_ date: Date, utc: Bool = false) -> String {
        var calendar = Calendar(identifier: .gregorian)
        if utc, let zone = TimeZone(identifier: "UTC") { calendar.timeZone = zone }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Local midnight of a "yyyy-MM-dd" string. Not locked: callers hold the lock or use only value types.
    private static func day(_ string: String) -> Date? {
        let parts = string.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The local calendar day an ISO value falls on, plus the instant when the value carries a time.
    static func localDay(_ iso: String?) -> (day: String, at: Date?)? {
        guard let iso, !iso.isEmpty else { return nil }
        if !iso.contains("T") { return (String(iso.prefix(10)), nil) }
        guard let date = parse(iso) else { return (String(iso.prefix(10)), nil) }
        return (dayString(date), date)
    }
}

/// The ids a tracker or metadata service needs, read out of a `MediaItem` and an optional `Episode`.
struct IntegrationIdentity: Hashable {
    var imdb: String?
    var tmdb: Int?
    var kitsu: Int?
    var mal: Int?
    var isMovie: Bool
    var season: Int?
    var number: Int?

    static func isIMDb(_ value: String?) -> Bool {
        guard let value, value.hasPrefix("tt"), value.count > 2 else { return false }
        return value.dropFirst(2).allSatisfy { $0.isNumber }
    }

    init(item: MediaItem, episode: Episode? = nil) {
        let parts = item.id.split(separator: ":").map(String.init)
        let head = parts.first ?? ""
        let fromID = IntegrationIdentity.isIMDb(head) ? head : nil
        let candidate = item.imdbID?.split(separator: ":").first.map(String.init)
        imdb = IntegrationIdentity.isIMDb(candidate) ? candidate : fromID
        // "tmdb:123" (Core) and upstream's "tmdb:movie:123" / "tmdb:tv:123" are both accepted.
        tmdb = item.tmdbID ?? (head == "tmdb" ? parts.dropFirst().compactMap { Int($0) }.first : nil)
        kitsu = item.kitsuID ?? (head == "kitsu" ? parts.dropFirst().first.flatMap { Int($0) } : nil)
        mal = item.malID ?? (head == "mal" ? parts.dropFirst().first.flatMap { Int($0) } : nil)
        isMovie = episode == nil && !item.type.isEpisodic
        season = episode?.season
        number = episode?.number
    }

    /// True when the title is only known by an anime id (no IMDb or TMDB id to hand to a general tracker).
    var isAnimeOnly: Bool { imdb == nil && tmdb == nil && (kitsu != nil || mal != nil) }
    /// "movie" or "series", the Stremio type of this title.
    var stremioType: String { isMovie ? "movie" : "series" }
}

/// Minimal Cinemeta reader used for posters and episode air dates.
enum IntegrationCinemeta {
    static let base = "https://v3-cinemeta.strem.io"

    static func meta(type: String, imdb: String) async -> JSONValue? {
        guard IntegrationIdentity.isIMDb(imdb) else { return nil }
        guard let data = try? await HTTP.data("\(base)/meta/\(type)/\(imdb).json", ttl: 6 * 3600),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let meta = json["meta"], meta["id"]?.string != nil else { return nil }
        return meta
    }

    /// Fills the artwork and text of `item` from a Cinemeta meta object.
    static func apply(_ meta: JSONValue, to item: inout MediaItem) {
        if let name = meta["name"]?.string?.nilIfEmpty { item.title = name }
        item.poster = meta["poster"]?.url ?? item.poster
        item.backdrop = meta["background"]?.url ?? item.backdrop
        item.logo = meta["logo"]?.url ?? item.logo
        item.overview = meta["description"]?.string?.nilIfEmpty ?? item.overview
        item.releaseInfo = meta["releaseInfo"]?.string?.nilIfEmpty ?? item.releaseInfo
        if item.year == nil, let info = item.releaseInfo { item.year = Int(info.prefix(4)) }
        if let rating = meta["imdbRating"]?.double, rating > 0 { item.rating = rating }
        if let genres = meta["genres"]?.array?.compactMap({ $0.string }), !genres.isEmpty { item.genres = genres }
        if let released = IntegrationDates.parse(meta["released"]?.string) { item.releaseDate = released }
    }
}

/// Minimal TMDB REST reader (v3 key as a query parameter, or a v4 read token as a bearer header).
enum IntegrationTMDB {
    static let base = "https://api.themoviedb.org/3"
    static let animationGenre = 16

    static var key: String { AppSettings.shared[.tmdbKey].trimmingCharacters(in: .whitespacesAndNewlines) }
    static var hasKey: Bool { !key.isEmpty }

    static func poster(_ path: String?) -> URL? { path?.nilIfEmpty.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") } }
    static func backdrop(_ path: String?) -> URL? { path?.nilIfEmpty.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") } }

    static func get(_ path: String, _ params: [(String, String)] = [], language: Bool = true, ttl: TimeInterval = 3600) async -> JSONValue? {
        let key = self.key
        guard !key.isEmpty else { return nil }
        var pairs = params
        var headers: [String: String] = [:]
        // A v4 read token is a JWT; a v3 key is 32 hex characters.
        if key.hasPrefix("eyJ") { headers["Authorization"] = "Bearer \(key)" } else { pairs.append(("api_key", key)) }
        let lang = AppSettings.shared[.metadataLanguage]
        if language, !lang.isEmpty, !pairs.contains(where: { $0.0 == "language" }) { pairs.append(("language", lang)) }
        pairs.sort { $0.0 < $1.0 }
        guard let data = try? await HTTP.data("\(base)/\(path)?\(IntegrationHTTP.query(pairs))", headers: headers, ttl: ttl) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// TMDB ids for an IMDb id.
    static func find(imdb: String) async -> (tv: Int?, movie: Int?) {
        let json = await get("find/\(imdb)", [("external_source", "imdb_id")], ttl: 24 * 3600)
        return (json?["tv_results"]?[0]?["id"]?.int, json?["movie_results"]?[0]?["id"]?.int)
    }

    /// Fills artwork and text from a TMDB movie or tv object (a detail or a list row).
    static func apply(_ row: JSONValue, to item: inout MediaItem) {
        if let title = (row["title"] ?? row["name"])?.string?.nilIfEmpty { item.title = title }
        item.poster = poster(row["poster_path"]?.string) ?? item.poster
        item.backdrop = backdrop(row["backdrop_path"]?.string) ?? item.backdrop
        item.overview = row["overview"]?.string?.nilIfEmpty ?? item.overview
        if let date = (row["release_date"] ?? row["first_air_date"])?.string?.nilIfEmpty {
            item.releaseDate = IntegrationDates.parse(date) ?? item.releaseDate
            item.year = Int(date.prefix(4)) ?? item.year
            item.releaseInfo = item.releaseInfo ?? String(date.prefix(4))
        }
        if let vote = row["vote_average"]?.double, vote > 0 { item.rating = (vote * 10).rounded() / 10 }
        if let imdb = row["imdb_id"]?.string, IntegrationIdentity.isIMDb(imdb) { item.imdbID = imdb }
    }
}

/// Turns id-only titles (from Trakt, Simkl or a calendar feed) into displayable `MediaItem`s.
enum IntegrationHydrator {
    /// TMDB first when a key and a TMDB id exist, then Cinemeta by IMDb id, as upstream's `hydrateTraktItems`.
    static func hydrate(_ item: MediaItem) async -> MediaItem {
        var out = item
        if IntegrationTMDB.hasKey, let tmdb = item.tmdbID {
            let path = item.type == .movie ? "movie/\(tmdb)" : "tv/\(tmdb)"
            if let detail = await IntegrationTMDB.get(path), detail["id"] != nil {
                IntegrationTMDB.apply(detail, to: &out)
                if out.poster != nil { return out }
            }
        }
        if let imdb = item.imdbID, let meta = await IntegrationCinemeta.meta(type: item.type == .movie ? "movie" : "series", imdb: imdb) {
            IntegrationCinemeta.apply(meta, to: &out)
        }
        return out
    }

    /// Hydrates up to 20 titles at a time. With `requirePoster`, titles that end up without artwork are dropped.
    static func hydrate(_ items: [MediaItem], requirePoster: Bool = true) async -> [MediaItem] {
        let done = await IntegrationHTTP.mapLimit(items, limit: 20) { item in
            item.poster != nil ? item : await hydrate(item)
        }
        return requirePoster ? done.filter { $0.poster != nil } : done
    }

    /// The addon-facing id for a title known by tracker ids: IMDb first, then "tmdb:<id>".
    static func skeleton(type: MediaType, title: String, year: Int?, imdb: String?, tmdb: Int?, mal: Int? = nil, kitsu: Int? = nil) -> MediaItem? {
        let cleanIMDb = imdb.flatMap { IntegrationIdentity.isIMDb($0.lowercased()) ? $0.lowercased() : nil }
        let id: String
        if let cleanIMDb { id = cleanIMDb }
        else if let tmdb { id = "tmdb:\(tmdb)" }
        else if let kitsu { id = "kitsu:\(kitsu)" }
        else if let mal { id = "mal:\(mal)" }
        else { return nil }
        return MediaItem(id: id, type: type, title: title.isEmpty ? "Untitled" : title, year: year,
                         releaseInfo: year.map(String.init), imdbID: cleanIMDb, tmdbID: tmdb, kitsuID: kitsu, malID: mal)
    }
}
