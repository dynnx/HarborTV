import Foundation

/// Upstream's index of well-known black-and-white films (Wikidata, by sitelink count).
enum BrowseBlackAndWhite {
    private struct Index: Decodable {
        struct Film: Decodable {
            var imdb: String
            var title: String
            var year: Int?
            var tmdb: Int?
        }
        var films: [Film]
    }

    static let pageSize = 40

    static func page(_ page: Int) async throws -> [MediaItem] {
        let index: Index = try await BrowseRemoteData.fetch("data/black-and-white.json")
        let start = (page - 1) * pageSize
        guard start >= 0, start < index.films.count else { return [] }
        return index.films[start..<min(index.films.count, start + pageSize)].map { film in
            MediaItem(id: film.imdb, type: .movie, title: film.title, poster: MetadataSupport.metahubPoster(film.imdb),
                      backdrop: MetadataSupport.metahubBackground(film.imdb), year: film.year,
                      releaseInfo: film.year.map(String.init), imdbID: film.imdb, tmdbID: film.tmdb)
        }
    }

    static var rail: BrowseRailSpec {
        BrowseRailSpec(id: "black-and-white", title: "In Black and White") { try await page($0) }
    }
}

/// The Movies room: rails, featured pool and the keyless fallback, as upstream's movie-specs.
enum BrowseMovieSpecs {
    static let heroPoolTarget = 5
    static let chips: [(id: Int, name: String)] = BrowseGenres.movie.map { ($0.id, $0.name) }

    static func rails() -> [BrowseRailSpec] {
        guard BrowseTMDB.hasKey else { return keylessRails() }
        let tmdb = TMDBClient.shared
        var specs: [BrowseRailSpec] = [
            BrowseRailSpec(id: "trending", title: "Trending This Week") { try await tmdb.trending(.movie, window: .week, page: $0).items },
            BrowseRailSpec(id: "in-theaters", title: "In Theaters Now") { try await tmdb.movies(.nowPlaying, page: $0).items },
        ]
        specs += BrowseMoods.pick().map { .discover($0.id, $0.title, kind: .movie, $0.parameters) }
        specs += [
            .discover("critics-acclaim", "Critics' Picks", kind: .movie, [
                "primary_release_date.gte": "2015-01-01", "vote_average.gte": "7.6", "vote_count.gte": "2500", "sort_by": "vote_average.desc",
            ]),
            BrowseRailSpec(id: "all-time-greats", title: "All-Time Greats") { try await tmdb.movies(.topRated, page: $0).items },
            .discover("hidden-gems", "Hidden Gems", kind: .movie, [
                "vote_average.gte": "7.6", "vote_count.gte": "200", "vote_count.lte": "1500", "sort_by": "vote_average.desc",
            ]),
            .discover("under-90", "Quick Watches Under 90", kind: .movie, [
                "with_runtime.lte": "90", "with_runtime.gte": "70", "vote_average.gte": "7.0", "vote_count.gte": "300", "sort_by": "vote_average.desc",
            ]),
            BrowseRailSpec(id: "coming-soon", title: "Coming to Theaters") { try await tmdb.movies(.upcoming, page: $0).items },
            decade("decade-2010", "Defining the 2010s", 2010, rating: "7.6", votes: "2000", sort: "vote_count.desc"),
            decade("decade-90", "Essential 90s", 1990, rating: "7.6", votes: "1000", sort: "popularity.desc"),
            decade("decade-80", "80s Classics", 1980, rating: "7.4", votes: "500", sort: "popularity.desc"),
            decade("decade-70", "70s Auteurs", 1970, rating: "7.4", votes: "300", sort: "vote_average.desc"),
            BrowseBlackAndWhite.rail,
            language("lang-jp", "Japanese Cinema", "ja", rating: "7.5"),
            language("lang-kr", "Korean Cinema", "ko", rating: "7.5"),
            language("lang-fr", "French Cinema", "fr", rating: "7.3"),
            .discover("doc", "Documentary Spotlight", kind: .movie, [
                "with_genres": "99", "vote_average.gte": "7.5", "vote_count.gte": "200", "sort_by": "vote_average.desc",
            ]),
        ]
        return specs
    }

    private static func decade(_ id: String, _ title: String, _ start: Int, rating: String, votes: String, sort: String) -> BrowseRailSpec {
        .discover(id, title, kind: .movie, [
            "primary_release_date.gte": "\(start)-01-01", "primary_release_date.lte": "\(start + 9)-12-31",
            "vote_average.gte": rating, "vote_count.gte": votes, "sort_by": sort,
        ])
    }

    private static func language(_ id: String, _ title: String, _ code: String, rating: String) -> BrowseRailSpec {
        .discover(id, title, kind: .movie, [
            "with_original_language": code, "vote_average.gte": rating, "vote_count.gte": "200", "sort_by": "vote_average.desc",
        ])
    }

    static let keylessGenres = ["Action", "Drama", "Comedy", "Sci-Fi", "Thriller", "Horror", "Romance", "Animation", "Adventure",
                                "Crime", "Mystery", "Fantasy", "Documentary"]

    /// Cinemeta's catalogs: popular, IMDb-rated, the last few years and every genre upstream lists for its fallback.
    static func keylessRails() -> [BrowseRailSpec] {
        let year = BrowseDates.currentYear
        var specs: [BrowseRailSpec] = [
            .cinemeta("cinemeta-top", "Top Movies", type: .movie),
            .cinemeta("cinemeta-rated", "Highest Rated", subtitle: "By IMDb rating", type: .movie, kind: .imdbRating),
        ]
        specs += (0..<3).map { offset in
            BrowseRailSpec(id: "cinemeta-year-\(year - offset)", title: offset == 0 ? "New in \(year)" : "Best of \(year - offset)") { page in
                try await CinemetaClient.year(.movie, year - offset, skip: (page - 1) * CinemetaClient.pageSize).filter { $0.poster != nil }
            }
        }
        specs += keylessGenres.map { genre in
            .cinemeta("cinemeta-genre-\(genre.lowercased().filter(\.isLetter))", "Top \(genre)", type: .movie, genre: genre)
        }
        specs.append(BrowseBlackAndWhite.rail)
        return specs
    }

    /// Five featured films for today, drawn from the most acclaimed and skipping what was already watched.
    static func hero(seen: BrowseSeenSet) async -> [MediaItem] {
        guard BrowseTMDB.hasKey else {
            let top = ((try? await CinemetaClient.top(.movie)) ?? []).filter { $0.backdrop != nil }
            return rotateDaily(top, heroPoolTarget, seen: seen)
        }
        let tmdb = TMDBClient.shared
        let prestige = ["vote_average.gte": "8.0", "vote_count.gte": "4000", "sort_by": "vote_average.desc"]
        let lists = await BrowseTMDB.gather([
            { await BrowseTMDB.discoverOrEmpty(.movie, prestige, page: 1) },
            { (try? await tmdb.movies(.topRated, page: 1).items) ?? [] },
            { await BrowseTMDB.discoverOrEmpty(.movie, ["primary_release_date.gte": "2016-01-01", "vote_average.gte": "7.8",
                                                        "vote_count.gte": "2500", "sort_by": "vote_average.desc"]) },
            { await BrowseTMDB.discoverOrEmpty(.movie, prestige, page: 2) },
            { (try? await tmdb.movies(.topRated, page: 2).items) ?? [] },
        ])
        let pool = BrowseTMDB.unique(lists.flatMap { $0 }.filter { $0.backdrop != nil })
        return rotateDaily(pool, heroPoolTarget, seen: seen)
    }

    /// Upstream's daily rotation: a fixed stride through the unseen part of the pool, seeded by the day.
    static func rotateDaily(_ pool: [MediaItem], _ count: Int, seen: BrowseSeenSet) -> [MediaItem] {
        let unseen = pool.filter { !seen.contains($0) }
        let base = unseen.count >= count ? unseen : pool
        guard !base.isEmpty else { return [] }
        let day = BrowseSeed.dayIndex()
        var out: [MediaItem] = []
        var used = Set<Int>()
        while out.count < count, used.count < base.count {
            var j = (day * 13 + out.count * 17) % base.count
            while used.contains(j) { j = (j + 1) % base.count }
            used.insert(j)
            out.append(base[j])
        }
        return out
    }
}
