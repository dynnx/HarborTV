import Foundation

/// One anime in the Jikan v4 schema (public MyAnimeList metadata).
struct JikanAnime: Codable, Hashable {
    struct Images: Codable, Hashable {
        struct Renditions: Codable, Hashable {
            var image_url: String?
            var large_image_url: String?
        }
        var jpg: Renditions?
        var webp: Renditions?
    }
    struct Named: Codable, Hashable { var name: String }
    struct Aired: Codable, Hashable {
        var from: String?
        var to: String?
    }
    struct Trailer: Codable, Hashable { var youtube_id: String? }

    var mal_id: Int
    var title: String?
    var title_english: String?
    var title_japanese: String?
    var type: String?
    var status: String?
    var episodes: Int?
    var duration: String?
    var rating: String?
    var score: Double?
    var scored_by: Int?
    var rank: Int?
    var popularity: Int?
    var members: Int?
    var year: Int?
    var season: String?
    var synopsis: String?
    var aired: Aired?
    var images: Images?
    var genres: [Named]?
    var studios: [Named]?
    var trailer: Trailer?

    var bestTitle: String { title_english?.nilIfEmpty ?? title?.nilIfEmpty ?? title_japanese?.nilIfEmpty ?? "Unknown" }
    var isSeries: Bool { type.map { ["TV", "OVA", "ONA", "Special"].contains($0) } ?? true }
    var isAdult: Bool {
        rating?.hasPrefix("Rx") == true || genres?.contains { $0.name == "Hentai" || $0.name == "Erotica" } == true
    }

    /// MAL's small rendition is 225 px wide; anything drawn wider than 300 px takes the large one.
    func poster(width: Int) -> URL? {
        let small = images?.webp?.image_url ?? images?.jpg?.image_url
        let large = images?.webp?.large_image_url ?? images?.jpg?.large_image_url
        return (width > 300 ? (large ?? small) : (small ?? large)).flatMap { URL(string: $0) }
    }
}

/// MAL's public numbers for one title.
struct JikanScore: Codable, Hashable {
    var malID: Int
    /// 0…10, nil when MAL has no score yet.
    var score: Double?
    var rank: Int?
    var popularity: Int?
    var members: Int?
    var scoredBy: Int?
}

struct JikanEpisodeTitle: Codable, Hashable {
    var number: Int
    var title: String?
    var romaji: String?
    var japanese: String?
}

/// Jikan-compatible mirrors of MAL: Tenrai first (120 requests a minute), Midnight as the fallback (60 a minute).
/// All requests share one queue, each provider has its own minimum spacing, a 429 waits out Retry-After and
/// a failing provider sits out for a minute so it does not add a timeout to every queued row.
actor JikanTransport {
    static let shared = JikanTransport()

    static let primary = "https://api.tenrai.org/v1"
    static let fallback = "https://jikanfortheweebs.midnightignite.me/v4"

    private struct Provider {
        var base: String
        var interval: TimeInterval
        var nextStart = Date.distantPast
        var unavailableUntil = Date.distantPast
    }

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "Anime catalogs temporarily unavailable" }
    }

    private var providers = [Provider(base: JikanTransport.primary, interval: 0.55), Provider(base: JikanTransport.fallback, interval: 1.1)]
    private var tail: Task<Void, Never>?
    private var inflight: [String: Task<Data, Error>] = [:]
    private var lastError: Error = Unavailable()
    private static let timeout: TimeInterval = 12
    private static let cooldown: TimeInterval = 60
    private static let allowed = try! NSRegularExpression(pattern: #"^/(?:anime|top/anime|seasons)(?:[/?]|$)"#)
    private static let detail = try! NSRegularExpression(pattern: #"^/anime/\d+(?:/full)?(?:\?|$)"#)

    /// The raw JSON body of `path` ("/top/anime?page=1"), validated to carry `data` of the right shape.
    func data(_ path: String) async throws -> Data {
        guard Self.allowed.matches(path), !path.contains("..") else { throw HTTP.Failure.badURL(path) }
        if let existing = inflight[path] { return try await existing.value }
        let previous = tail
        let task = Task<Data, Error> {
            await previous?.value
            return try await self.attempt(path)
        }
        tail = Task { _ = try? await task.value }
        inflight[path] = task
        defer { inflight[path] = nil }
        return try await task.value
    }

    private func attempt(_ path: String) async throws -> Data {
        for index in providers.indices {
            if providers[index].unavailableUntil > Date() { continue }
            let wait = providers[index].nextStart.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            try Task.checkCancellation()
            var retry = Self.cooldown
            do {
                defer { providers[index].nextStart = Date().addingTimeInterval(providers[index].interval) }
                guard let url = URL(string: providers[index].base + path) else { throw HTTP.Failure.badURL(path) }
                var request = URLRequest(url: url)
                request.timeoutInterval = Self.timeout
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await HTTP.session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    if http.statusCode == 429 { retry = Self.retryDelay(http.value(forHTTPHeaderField: "Retry-After")) }
                    // A missing title or an invalid query says nothing about the provider's health.
                    if [400, 404, 422].contains(http.statusCode) { retry = 0 }
                    throw HTTP.Failure.status(http.statusCode, url.host ?? "anime catalog")
                }
                guard let payload = try? JSONDecoder().decode(JSONValue.self, from: data), let body = payload["data"], body != .null else {
                    throw HTTP.Failure.decoding("anime catalog response")
                }
                let valid = Self.detail.matches(path) ? body["mal_id"] != nil : body.array != nil
                guard valid else { throw HTTP.Failure.decoding("anime catalog data") }
                providers[index].unavailableUntil = .distantPast
                return data
            } catch {
                try Task.checkCancellation()
                lastError = error
                providers[index].unavailableUntil = Date().addingTimeInterval(retry)
            }
        }
        throw lastError
    }

    /// Retry-After is either seconds or an HTTP date; never shorter than one request slot.
    static func retryDelay(_ value: String?) -> TimeInterval {
        guard let value else { return 2 }
        if let seconds = Double(value) { return max(0.55, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: value) { return max(0.55, date.timeIntervalSinceNow) }
        return 2
    }
}

/// MyAnimeList data through the Jikan schema: the catalog lists behind the Anime room's rails, scores,
/// recommendations and episode titles. Lists are cached six hours (an empty list is never cached).
enum JikanClient {
    static let cacheTTL: TimeInterval = 6 * 3600
    /// Card width the posters are picked for; a tvOS poster card is wider than MAL's 225 px rendition.
    static let posterWidth = 480

    enum Genre: Int, CaseIterable {
        case action = 1, adventure = 2, comedy = 4, drama = 8, fantasy = 10, horror = 14, mystery = 7, romance = 22
        case sciFi = 24, sliceOfLife = 36, sports = 30, supernatural = 37, thriller = 41, mecha = 18, music = 19, psychological = 40
    }

    private struct ListResponse: Decodable { var data: [JikanAnime] }
    private struct DetailResponse: Decodable { var data: JikanAnime }

    private static let lists = AnimeMemoryCache<[MediaItem]>(limit: 80)
    private static let inflight = AnimeInflight<[MediaItem]>()
    private static let episodeCache = AnimeMemoryCache<[JikanEpisodeTitle]?>(limit: 200)

    // MARK: Lists

    static func airingNow(page: Int = 1) async throws -> [MediaItem] { try await query("/seasons/now", ["page": "\(page)"]) }
    static func upcoming(page: Int = 1) async throws -> [MediaItem] { try await query("/seasons/upcoming", ["page": "\(page)"]) }
    static func topAnime(page: Int = 1) async throws -> [MediaItem] { try await query("/top/anime", ["page": "\(page)"]) }
    static func topAiring(page: Int = 1) async throws -> [MediaItem] { try await query("/top/anime", ["filter": "airing", "page": "\(page)"]) }
    static func topPopular(page: Int = 1) async throws -> [MediaItem] { try await query("/top/anime", ["filter": "bypopularity", "page": "\(page)"]) }
    static func topMovies(page: Int = 1) async throws -> [MediaItem] { try await query("/top/anime", ["type": "movie", "page": "\(page)"]) }
    static func topTV(page: Int = 1) async throws -> [MediaItem] { try await query("/top/anime", ["type": "tv", "page": "\(page)"]) }

    static func newReleases(page: Int = 1) async throws -> [MediaItem] {
        try await query("/anime", ["order_by": "start_date", "sort": "desc", "status": "airing", "min_score": "6", "page": "\(page)"])
    }

    static func byGenre(_ genreID: Int, page: Int = 1) async throws -> [MediaItem] {
        try await query("/anime", ["genres": "\(genreID)", "order_by": "score", "sort": "desc", "min_score": "7", "sfw": "true", "page": "\(page)"])
    }

    /// Any MAL search ("genres", "type", "producers", "start_date", "order_by"…), safe-for-work only.
    static func list(_ params: [String: String], page: Int = 1) async throws -> [MediaItem] {
        var all = params
        all["sfw"] = "true"
        all["page"] = "\(page)"
        return try await query("/anime", all)
    }

    /// Titles that started between two dates ("2010-01-01"), best scored first.
    static func byEra(start: String, end: String, page: Int = 1) async throws -> [MediaItem] {
        try await query("/anime", ["start_date": start, "end_date": end, "order_by": "score", "sort": "desc",
                                   "min_score": "7.5", "sfw": "true", "page": "\(page)"])
    }

    /// A season's line-up; `season` is "winter", "spring", "summer" or "fall".
    static func season(year: Int, season: String, page: Int = 1) async throws -> [MediaItem] {
        try await query("/seasons/\(year)/\(season.lowercased())", ["page": "\(page)"])
    }

    static func search(_ title: String, limit: Int = 1) async throws -> [MediaItem] {
        try await query("/anime", ["q": title, "limit": "\(limit)", "sfw": "true"])
    }

    /// Well scored TV series few people have seen: under 350k members, at least 4k scores, no sequels.
    static func hiddenGems(page: Int = 1) async throws -> [MediaItem] {
        let key = "/gems?page=\(page)"
        if let hit = cachedList(key) { return hit }
        return try await inflight.value(key) {
            @Sendable func raw(_ p: Int) async throws -> [JikanAnime] {
                let path = "/anime?" + queryString(["limit": "25", "order_by": "members", "sort": "asc", "min_score": "7.8",
                                                    "sfw": "true", "type": "tv", "page": "\(p)"])
                return try JSONDecoder().decode(ListResponse.self, from: try await JikanTransport.shared.data(path)).data
            }
            async let first = raw(page * 2 - 1)
            async let second = raw(page * 2)
            var seen = Set<Int>()
            var filtered: [JikanAnime] = []
            for anime in try await first + second {
                guard !seen.contains(anime.mal_id), (anime.members ?? 0) <= 350_000, (anime.scored_by ?? 0) >= 4_000,
                      !AnimeText.isSequelTitle([anime.title_english, anime.title, anime.title_japanese]) else { continue }
                seen.insert(anime.mal_id)
                filtered.append(anime)
            }
            filtered.sort { ($0.score ?? 0) > ($1.score ?? 0) }
            let items = await mediaItems(filtered)
            storeList(key, items)
            return items
        }
    }

    private static func queryString(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // "limit" leads so both mirrors return 25 rows (their defaults differ); the rest is sorted to keep cache keys stable.
        let keys = params.keys.sorted { a, b in a == "limit" ? true : b == "limit" ? false : a < b }
        return keys.map { "\($0)=\(params[$0]!.addingPercentEncoding(withAllowedCharacters: allowed) ?? params[$0]!)" }.joined(separator: "&")
    }

    private static func query(_ path: String, _ params: [String: String]) async throws -> [MediaItem] {
        var effective = params
        if AnimePolicy.hideAdult, effective["sfw"] == nil { effective["sfw"] = "true" }
        if effective["limit"] == nil { effective["limit"] = "25" }
        let key = "\(path)?\(queryString(effective))"
        if let hit = cachedList(key) { return hit }
        return try await inflight.value(key) {
            let data = try await JikanTransport.shared.data(key)
            let items = await mediaItems(try JSONDecoder().decode(ListResponse.self, from: data).data)
            storeList(key, items)
            return items
        }
    }

    private static func isSearch(_ key: String) -> Bool { key.contains("?q=") || key.contains("&q=") }
    private static func file(_ key: String) -> String { "anime-jikan-\(AnimeRNG.hash(key))-\(key.count)" }

    private static func cachedList(_ key: String) -> [MediaItem]? {
        if let hit = lists.get(key) { return hit }
        // Title searches stay in memory: persisting a crawl of them would crowd out the room's own rows.
        guard !isSearch(key), let stored = DiskCache.data.load([MediaItem].self, file(key), maxAge: cacheTTL), !stored.isEmpty else { return nil }
        lists.set(key, stored, ttl: cacheTTL)
        return stored
    }

    private static func storeList(_ key: String, _ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        lists.set(key, items, ttl: cacheTTL)
        if !isSearch(key) { DiskCache.data.save(file(key), items) }
    }

    // MARK: Items

    private static func franchiseAge(_ anime: JikanAnime) -> Int {
        anime.year ?? AnimeText.year(anime.aired?.from) ?? 9999
    }

    /// One card per franchise (its earliest entry), ids mapped to Kitsu where ARM knows the entry.
    static func mediaItems(_ source: [JikanAnime]) async -> [MediaItem] {
        let items = AnimePolicy.hideAdult ? source.filter { !$0.isAdult } : source
        guard !items.isEmpty else { return [] }
        func key(_ a: JikanAnime) -> String { AnimeText.franchiseKey(a.title_english?.nilIfEmpty ?? a.title?.nilIfEmpty ?? a.title_japanese ?? "") }
        var anchors: [String: JikanAnime] = [:]
        for anime in items {
            let k = key(anime)
            if let held = anchors[k] {
                let (a, b) = (franchiseAge(anime), franchiseAge(held))
                if a < b || (a == b && anime.mal_id < held.mal_id) { anchors[k] = anime }
            } else {
                anchors[k] = anime
            }
        }
        var seenKeys = Set<String>()
        var ordered: [JikanAnime] = []
        for anime in items {
            let k = key(anime)
            if seenKeys.insert(k).inserted, let anchor = anchors[k] { ordered.append(anchor) }
        }
        let kitsuByMAL = await AnimeIDMapper.shared.kitsuIDs(forMAL: ordered.map(\.mal_id))
        var seenIDs = Set<String>()
        var seenNames = Set<String>()
        var out: [MediaItem] = []
        for anime in ordered {
            let item = mediaItem(anime, kitsuID: kitsuByMAL[anime.mal_id])
            let name = item.title.trimmingCharacters(in: .whitespaces).lowercased()
            guard !seenIDs.contains(item.id), !seenNames.contains(name) else { continue }
            seenIDs.insert(item.id)
            seenNames.insert(name)
            out.append(item)
        }
        return out
    }

    /// The id is "kitsu:<id>" when the entry is mapped (stream addons index anime by Kitsu), else "mal:<id>".
    static func mediaItem(_ anime: JikanAnime, kitsuID: Int?) -> MediaItem {
        let id = kitsuID.map { "kitsu:\($0)" } ?? "mal:\(anime.mal_id)"
        AnimeFormatRegistry.mark(id, isMovie: !anime.isSeries)
        let minutes = anime.duration.flatMap { duration -> Int? in
            guard let match = duration.range(of: #"(\d+)\s*min"#, options: .regularExpression) else { return nil }
            let mins = Int(duration[match].prefix { $0.isNumber }) ?? 0
            let hours = duration.range(of: #"(\d+)\s*hr"#, options: .regularExpression).flatMap { Int(duration[$0].prefix { $0.isNumber }) } ?? 0
            return hours * 60 + mins
        }
        return MediaItem(id: id, type: .anime, title: anime.bestTitle, poster: anime.poster(width: posterWidth),
                         overview: anime.synopsis?.nilIfEmpty, year: anime.year ?? AnimeText.year(anime.aired?.from),
                         releaseDate: AnimeText.date(anime.aired?.from), rating: anime.score.flatMap { $0 > 0 ? $0 : nil },
                         genres: anime.genres?.map(\.name) ?? [], runtimeMinutes: minutes,
                         certification: anime.rating?.components(separatedBy: " - ").first?.nilIfEmpty,
                         kitsuID: kitsuID, malID: anime.mal_id)
    }

    // MARK: Single titles

    /// MAL's record of one title (score, rank, popularity, studios, season).
    static func anime(_ malID: Int) async throws -> JikanAnime {
        try JSONDecoder().decode(DetailResponse.self, from: try await JikanTransport.shared.data("/anime/\(malID)")).data
    }

    /// Score, rank and popularity, remembered for a week.
    static func score(_ malID: Int) async -> JikanScore? {
        let file = "anime-malscore-\(malID)"
        if let hit = DiskCache.data.load(JikanScore.self, file, maxAge: 7 * 24 * 3600) { return hit }
        guard let anime = try? await anime(malID) else { return DiskCache.data.load(JikanScore.self, file) }
        let score = JikanScore(malID: malID, score: anime.score.flatMap { $0 > 0 ? $0 : nil }, rank: anime.rank,
                               popularity: anime.popularity, members: anime.members, scoredBy: anime.scored_by)
        DiskCache.data.save(file, score)
        return score
    }

    /// The MAL id of the most popular title matching a name. Nil means MAL knows no such title; an outage throws.
    static func resolveMALID(title: String) async throws -> Int? {
        let path = "/anime?" + queryString(["q": title, "limit": "1", "sfw": "true", "order_by": "popularity", "sort": "asc"])
        return try JSONDecoder().decode(ListResponse.self, from: try await JikanTransport.shared.data(path)).data.first?.mal_id
    }

    /// What MAL users recommend alongside a title, most voted first (12 at most).
    static func recommendations(_ malID: Int) async throws -> [MediaItem] {
        struct Row: Decodable {
            var entry: JikanAnime?
            var votes: Int?
        }
        struct Response: Decodable { var data: [Row] }
        let key = "/anime/\(malID)/recommendations"
        if let hit = lists.get(key) { return hit }
        let rows = try JSONDecoder().decode(Response.self, from: try await JikanTransport.shared.data(key)).data
        let entries = rows.sorted { ($0.votes ?? 0) > ($1.votes ?? 0) }.compactMap(\.entry).prefix(12)
        let items = await mediaItems(Array(entries))
        if !items.isEmpty { lists.set(key, items, ttl: cacheTTL) }
        return items
    }

    /// MAL's episode names (English, romaji, Japanese), which exist before other providers name a new episode.
    /// Up to five pages of 100; cached six hours, a miss thirty minutes.
    static func episodeTitles(_ malID: Int) async -> [JikanEpisodeTitle]? {
        guard malID > 0 else { return nil }
        if let hit = episodeCache.get(String(malID)) { return hit }
        var out: [JikanEpisodeTitle] = []
        for page in 1...5 {
            guard let json = try? await HTTP.json(JSONValue.self, "\(JikanTransport.primary)/anime/\(malID)/episodes?page=\(page)") else { break }
            for row in json["data"]?.array ?? [] {
                guard let number = row["mal_id"]?.int else { continue }
                func text(_ key: String) -> String? { row[key]?.string?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
                out.append(JikanEpisodeTitle(number: number, title: text("title"), romaji: text("title_romanji"), japanese: text("title_japanese")))
            }
            if json["pagination"]?["has_next_page"]?.bool != true { break }
        }
        let value: [JikanEpisodeTitle]? = out.isEmpty ? nil : out
        episodeCache.set(String(malID), value, ttl: value == nil ? 30 * 60 : cacheTTL)
        return value
    }
}
