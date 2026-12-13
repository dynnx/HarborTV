import Foundation

/// The Shows room: rails, featured pool and the keyless fallback, as upstream's show-specs and hero-curation.
enum BrowseShowSpecs {
    static let heroPoolTarget = 6
    static let heroCandidateTarget = 240
    static let chips: [(id: Int, name: String)] = BrowseGenres.tvChips.map { ($0.id, $0.name) }

    private static func network(_ id: String, _ title: String, _ network: Int, votes: String) -> BrowseRailSpec {
        .discover(id, title, kind: .tv, ["with_networks": String(network), "vote_count.gte": votes, "sort_by": "popularity.desc"])
    }

    private static func genre(_ id: String, _ title: String, _ genre: Int, rating: String, votes: String, sort: String) -> BrowseRailSpec {
        .discover(id, title, kind: .tv, ["with_genres": String(genre), "vote_average.gte": rating, "vote_count.gte": votes, "sort_by": sort])
    }

    static func rails() -> [BrowseRailSpec] {
        guard BrowseTMDB.hasKey else { return keylessRails() }
        let tmdb = TMDBClient.shared
        return [
            BrowseRailSpec(id: "trending", title: "Trending This Week") { try await tmdb.trending(.tv, window: .week, page: $0).items },
            BrowseRailSpec(id: "on-the-air", title: "On Tonight") { try await tmdb.shows(.onTheAir, page: $0).items },
            .discover("fresh", "Premiered This Month", kind: .tv, [
                "first_air_date.gte": BrowseDates.iso(daysAgo: 45), "first_air_date.lte": BrowseDates.iso(daysAgo: 0),
                "vote_count.gte": "20", "sort_by": "popularity.desc",
            ]),
            network("net-hbo", "From HBO", 49, votes: "200"),
            network("net-netflix", "Netflix Originals", 213, votes: "300"),
            network("net-apple", "Apple TV+", 2552, votes: "100"),
            network("net-amc", "AMC", 174, votes: "200"),
            network("net-fx", "FX", 88, votes: "200"),
            network("net-disney", "Disney+ Originals", 2739, votes: "100"),
            network("net-amazon", "Prime Video", 1024, votes: "200"),
            .discover("limited", "Limited Series & Miniseries", kind: .tv, [
                "with_type": "2", "vote_average.gte": "7.5", "vote_count.gte": "300", "sort_by": "vote_count.desc",
            ]),
            genre("prestige-drama", "Prestige Drama", 18, rating: "8.0", votes: "1000", sort: "vote_average.desc"),
            genre("comedy", "Comedy Series", 35, rating: "7.6", votes: "500", sort: "popularity.desc"),
            genre("crime", "Crime & Mystery", 80, rating: "7.5", votes: "500", sort: "vote_average.desc"),
            genre("scifi", "Sci-Fi & Fantasy", 10765, rating: "7.5", votes: "500", sort: "popularity.desc"),
            genre("doc-series", "Documentary Series", 99, rating: "7.5", votes: "100", sort: "vote_average.desc"),
            BrowseRailSpec(id: "all-time", title: "All-Time Great Series") { try await tmdb.shows(.topRated, page: $0).items },
            .discover("long-runners", "Iconic Long-Runners", kind: .tv, [
                "vote_average.gte": "7.8", "vote_count.gte": "500", "first_air_date.lte": "2010-12-31", "sort_by": "vote_count.desc",
            ]),
            .discover("kdrama", "K-Drama", kind: .tv, [
                "with_origin_country": "KR", "vote_average.gte": "7.5", "vote_count.gte": "100", "sort_by": "popularity.desc",
            ]),
            .discover("british", "British Television", kind: .tv, [
                "with_origin_country": "GB", "vote_average.gte": "7.5", "vote_count.gte": "300", "sort_by": "vote_average.desc",
            ]),
        ]
    }

    static let keylessGenres = ["Drama", "Comedy", "Crime", "Sci-Fi", "Thriller", "Mystery", "Action", "Animation", "Adventure",
                                "Fantasy", "Documentary", "Romance", "Horror"]

    static func keylessRails() -> [BrowseRailSpec] {
        let year = BrowseDates.currentYear
        var specs: [BrowseRailSpec] = [
            .cinemeta("cinemeta-top", "Top Series", type: .series),
            .cinemeta("cinemeta-rated", "Highest Rated", subtitle: "By IMDb rating", type: .series, kind: .imdbRating),
        ]
        specs += (0..<3).map { offset in
            BrowseRailSpec(id: "cinemeta-year-\(year - offset)", title: offset == 0 ? "New in \(year)" : "Best of \(year - offset)") { page in
                try await CinemetaClient.year(.series, year - offset, skip: (page - 1) * CinemetaClient.pageSize).filter { $0.poster != nil }
            }
        }
        specs += keylessGenres.map { genre in
            .cinemeta("cinemeta-genre-\(genre.lowercased().filter(\.isLetter))", "Top \(genre)", type: .series, genre: genre)
        }
        return specs
    }

    // MARK: Featured

    /// The copy above the featured show changes with the time of day.
    static func eyebrow(now: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return "Morning lineup"
        case 12..<17: return "Afternoon picks"
        case 17..<22: return "Tonight"
        default: return "Late night"
        }
    }

    private static func bucketIndex(now: Date) -> Int {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return 0
        case 12..<17: return 1
        case 17..<22: return 2
        default: return 3
        }
    }

    private static let poolCache = "browse-shows-hero-pool-v2.json"

    /// Six featured series, reshuffled four times a day from a 240-title pool that is rebuilt daily.
    static func hero(now: Date = Date()) async -> [MediaItem] {
        guard BrowseTMDB.hasKey else {
            let top = ((try? await CinemetaClient.top(.series)) ?? []).filter { $0.backdrop != nil }
            return Array(top.prefix(heroPoolTarget))
        }
        var pool: [MediaItem] = []
        if let cached = DiskCache.data.load([MediaItem].self, poolCache, maxAge: 24 * 60 * 60), cached.count >= heroPoolTarget {
            pool = cached
        } else {
            pool = await fetchPool()
            guard !pool.isEmpty else { return [] }
            DiskCache.data.save(poolCache, pool)
        }
        let seed = UInt32(truncatingIfNeeded: BrowseSeed.dayOfYear(now) * 4 + bucketIndex(now: now))
        return Array(BrowseSeed.shuffled(pool, using: BrowseSeed.mulberry32(seed)).prefix(heroPoolTarget))
    }

    private static func fetchPool() async -> [MediaItem] {
        let tmdb = TMDBClient.shared
        func discover(_ parameters: [String: String]) -> () async -> [MediaItem] {
            { await BrowseTMDB.discoverOrEmpty(.tv, parameters) }
        }
        let sources = await BrowseTMDB.gather([
            { (try? await tmdb.trending(.tv, window: .week).items) ?? [] },
            { (try? await tmdb.shows(.popular).items) ?? [] },
            { (try? await tmdb.shows(.onTheAir).items) ?? [] },
            { (try? await tmdb.shows(.topRated).items) ?? [] },
            discover(["vote_average.gte": "8.6", "vote_count.gte": "2000", "sort_by": "vote_average.desc"]),
            discover(["with_genres": "18", "vote_average.gte": "8.2", "vote_count.gte": "1000", "first_air_date.gte": "2018-01-01", "sort_by": "popularity.desc"]),
            discover(["with_genres": "35", "vote_average.gte": "8.0", "vote_count.gte": "700", "sort_by": "vote_average.desc"]),
            discover(["with_genres": "80", "vote_average.gte": "8.0", "vote_count.gte": "600", "sort_by": "vote_count.desc"]),
            discover(["with_genres": "10765", "vote_average.gte": "8.0", "vote_count.gte": "600", "sort_by": "vote_count.desc"]),
            discover(["with_genres": "99", "vote_average.gte": "8.0", "vote_count.gte": "150", "sort_by": "vote_average.desc"]),
            discover(["with_type": "2", "vote_average.gte": "7.8", "vote_count.gte": "300", "sort_by": "vote_count.desc"]),
            discover(["first_air_date.gte": BrowseDates.iso(daysAgo: 90), "vote_count.gte": "60", "vote_average.gte": "7.4", "sort_by": "popularity.desc"]),
            discover(["with_origin_country": "GB", "vote_average.gte": "8.0", "vote_count.gte": "300", "sort_by": "vote_average.desc"]),
            discover(["with_origin_country": "KR", "vote_average.gte": "7.8", "vote_count.gte": "120", "sort_by": "popularity.desc"]),
            discover(["with_networks": "49", "vote_count.gte": "250", "sort_by": "vote_average.desc"]),
            discover(["with_networks": "213", "vote_average.gte": "7.8", "vote_count.gte": "400", "sort_by": "vote_average.desc"]),
            discover(["vote_average.gte": "7.8", "vote_count.gte": "500", "first_air_date.lte": "2010-12-31", "sort_by": "vote_count.desc"]),
        ], width: 4)
        return BrowseTMDB.interleave(sources.map { Array($0.prefix(24)) }, limit: heroCandidateTarget) { $0.backdrop != nil }
    }
}
