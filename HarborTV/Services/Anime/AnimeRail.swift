import Foundation

/// One rail of the Anime room: where it comes from and how it is drawn.
struct AnimeRail: Hashable, Identifiable {
    /// Rails of one pool never repeat a franchise among themselves.
    enum Pool: String, Hashable { case general, era, genre }

    enum Query: Hashable {
        case airingNow, topAiring, upcoming, topTV, topMovies, popular, topRated, hiddenGems
        case era(start: String, end: String)
        case genre(Int)
        case season(year: Int, season: String)
        case anilistTrending, anilistTop
        case awardWinners
        /// A MAL search with these parameters.
        case custom([String: String])
    }

    var id: String
    var title: String
    var query: Query
    /// Drawn as a numbered Top 10 when it has at least ten titles.
    var ranked = false
    var pool: Pool = .general

    /// The 20 MAL-backed rails, in the room's order.
    static let specs: [AnimeRail] = [
        AnimeRail(id: "airing", title: "Airing Now", query: .airingNow),
        AnimeRail(id: "top-airing", title: "Top Airing on MAL", query: .topAiring, ranked: true),
        AnimeRail(id: "upcoming", title: "Upcoming Season", query: .upcoming),
        AnimeRail(id: "top-tv", title: "Top Series on MAL", query: .topTV, ranked: true),
        AnimeRail(id: "top-movies", title: "Top Movies on MAL", query: .topMovies),
        AnimeRail(id: "popular", title: "Most Popular on MAL", query: .popular),
        AnimeRail(id: "all-time", title: "Top Rated on MAL", query: .topRated),
        AnimeRail(id: "gems", title: "Hidden Gems on MAL", query: .hiddenGems),
        AnimeRail(id: "era-2020s", title: "2020s Hits", query: .era(start: "2020-01-01", end: "2029-12-31"), pool: .era),
        AnimeRail(id: "era-2010s", title: "2010s Classics", query: .era(start: "2010-01-01", end: "2019-12-31"), pool: .era),
        AnimeRail(id: "era-2000s", title: "2000s Era", query: .era(start: "2000-01-01", end: "2009-12-31"), pool: .era),
        AnimeRail(id: "era-1990s", title: "Foundation Years (90s)", query: .era(start: "1990-01-01", end: "1999-12-31"), pool: .era),
        AnimeRail(id: "genre-action", title: "Action & Adventure", query: .genre(JikanClient.Genre.action.rawValue), pool: .genre),
        AnimeRail(id: "genre-romance", title: "Romance", query: .genre(JikanClient.Genre.romance.rawValue), pool: .genre),
        AnimeRail(id: "genre-slice", title: "Slice of Life", query: .genre(JikanClient.Genre.sliceOfLife.rawValue), pool: .genre),
        AnimeRail(id: "genre-mecha", title: "Mecha", query: .genre(JikanClient.Genre.mecha.rawValue), pool: .genre),
        AnimeRail(id: "genre-fantasy", title: "Fantasy", query: .genre(JikanClient.Genre.fantasy.rawValue), pool: .genre),
        AnimeRail(id: "genre-scifi", title: "Sci-Fi", query: .genre(JikanClient.Genre.sciFi.rawValue), pool: .genre),
        AnimeRail(id: "genre-psych", title: "Psychological", query: .genre(JikanClient.Genre.psychological.rawValue), pool: .genre),
        AnimeRail(id: "genre-horror", title: "Horror & Supernatural", query: .genre(JikanClient.Genre.horror.rawValue), pool: .genre),
    ]

    private static func yearsAgo(_ years: Int) -> String {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date()) - years
        return "\(year)-01-01"
    }
    private static func best(_ id: String, _ title: String, _ params: [String: String], pool: Pool = .general) -> AnimeRail {
        AnimeRail(id: id, title: title, query: .custom(params.merging(["order_by": "score", "sort": "desc"]) { a, _ in a }), pool: pool)
    }
    private static func genre(_ id: String, _ title: String, _ genre: JikanClient.Genre) -> AnimeRail {
        AnimeRail(id: id, title: title, query: .genre(genre.rawValue), pool: .genre)
    }

    /// More rows after the core ones: recent favourites, films, studios, more genres and audiences.
    static let extras: [AnimeRail] = [
        best("recent-best", "Best of the Last Few Years", ["type": "tv", "start_date": yearsAgo(3), "min_score": "8"]),
        AnimeRail(id: "new-movies", title: "New Anime Movies",
                  query: .custom(["type": "movie", "start_date": yearsAgo(3), "status": "complete", "order_by": "members", "sort": "desc"])),
        best("ghibli", "Studio Ghibli", ["producers": "21"]),
        genre("genre-comedy", "Comedy", .comedy),
        genre("genre-drama", "Drama", .drama),
        genre("genre-mystery", "Mystery", .mystery),
        genre("genre-thriller", "Thriller", .thriller),
        genre("genre-adventure", "Adventure", .adventure),
        genre("genre-sports", "Sports", .sports),
        genre("genre-music", "Music", .music),
        best("movies-fantasy", "Fantasy Movies", ["type": "movie", "genres": "10", "min_score": "7"]),
        best("movies-scifi", "Sci-Fi Movies", ["type": "movie", "genres": "24", "min_score": "7"]),
        best("movies-romance", "Romance Movies", ["type": "movie", "genres": "22", "min_score": "7"]),
        best("shounen", "Shounen Hits", ["genres": "27", "type": "tv", "min_score": "7.5"], pool: .genre),
        best("seinen", "Seinen", ["genres": "42", "type": "tv", "min_score": "7.5"], pool: .genre),
        best("shoujo", "Shoujo", ["genres": "25", "type": "tv", "min_score": "7.3"], pool: .genre),
        AnimeRail(id: "kids", title: "Family & Kids", query: .custom(["genres": "15", "order_by": "members", "sort": "desc"])),
        best("era-classics", "Classics (80s and Earlier)", ["start_date": "1960-01-01", "end_date": "1989-12-31", "min_score": "7.5"], pool: .era),
    ]

    static let anilistTrending = AnimeRail(id: "anilistTrending", title: "Trending on AniList", query: .anilistTrending)
    static let anilistTop = AnimeRail(id: "anilistTop100", title: "Top 100 on AniList", query: .anilistTop)
    static let awards = AnimeRail(id: "awards", title: "Award Winning Anime", query: .awardWinners)

    /// Every rail the room draws, top to bottom: AniList trending and Top 100, award winners, then the MAL rails.
    /// "Top Airing" is listed too but the room does not draw it as a rail: it seeds the hero and Top Picks.
    static let all: [AnimeRail] = [anilistTrending, anilistTop, awards] + specs + extras

    /// Rails whose titles feed the hero.
    static let heroRailIDs: Set<String> = ["airing", "top-airing", "upcoming", "popular"]
    static let topPicksRailID = "top-airing"
    /// A page that returns fewer titles than this is taken as the rail's last.
    static let minVisible = 12
    static let maxPages = 5
    static let maxItems = 80
    static let rankCap = 10

    static func rail(_ id: String) -> AnimeRail? { all.first { $0.id == id } }

    /// "Top 10 Series on MAL" for a ranked rail with enough titles, else the plain title.
    func displayTitle(count: Int) -> String {
        guard ranked, count >= Self.rankCap else { return title }
        return "Top 10 " + title.replacingOccurrences(of: "^Top\\s*", with: "", options: [.regularExpression, .caseInsensitive])
    }

    var isPaged: Bool {
        switch query {
        case .anilistTrending, .anilistTop, .awardWinners: return false
        default: return true
        }
    }
}

/// The genres offered by the room's "tune picks" filter, stored in `SettingKey.animeFavoriteGenres` as MAL genre ids.
struct AnimeGenre: Hashable, Identifiable {
    var id: Int
    var label: String

    static let options: [AnimeGenre] = [
        (JikanClient.Genre.action, "Action"), (.adventure, "Adventure"), (.comedy, "Comedy"), (.drama, "Drama"),
        (.fantasy, "Fantasy"), (.sciFi, "Sci-Fi"), (.romance, "Romance"), (.sliceOfLife, "Slice of Life"),
        (.supernatural, "Supernatural"), (.mystery, "Mystery"), (.psychological, "Psychological"), (.horror, "Horror"),
        (.thriller, "Thriller"), (.mecha, "Mecha"), (.sports, "Sports"), (.music, "Music"),
    ].map { AnimeGenre(id: $0.0.rawValue, label: $0.1) }

    static func id(named name: String) -> Int? { options.first { $0.label == name }?.id }

    /// Origins the filter can hide.
    static let originOptions: [(code: String, label: String)] = [("CN", "Chinese (Donghua)"), ("KR", "Korean (Aeni)"), ("TW", "Taiwanese")]
}

/// Loads the Anime room's rails.
enum AnimeCatalog {
    /// One page of a rail (pages start at 1). Titles are `type: .anime` with id "kitsu:<id>" when the entry is mapped
    /// to Kitsu and "mal:<id>" otherwise; `kitsuID` and `malID` are set when known.
    static func load(rail: AnimeRail, page: Int = 1) async throws -> [MediaItem] {
        let page = max(page, 1)
        switch rail.query {
        case .airingNow: return try await JikanClient.airingNow(page: page)
        case .topAiring: return try await JikanClient.topAiring(page: page)
        case .upcoming: return try await JikanClient.upcoming(page: page)
        case .topTV: return try await JikanClient.topTV(page: page)
        case .topMovies: return try await JikanClient.topMovies(page: page)
        case .popular: return try await JikanClient.topPopular(page: page)
        case .topRated: return try await JikanClient.topAnime(page: page)
        case .hiddenGems: return try await JikanClient.hiddenGems(page: page)
        case .era(let start, let end): return try await JikanClient.byEra(start: start, end: end, page: page)
        case .genre(let id): return try await JikanClient.byGenre(id, page: page)
        case .season(let year, let season): return try await JikanClient.season(year: year, season: season, page: page)
        case .anilistTrending: return page == 1 ? try await AnimeAniList.trending(count: 40) : []
        case .anilistTop: return page == 1 ? try await AnimeAniList.top(count: 100) : []
        case .awardWinners: return page == 1 ? await AnimeAwards.winners().map(\.item) : []
        case .custom(let params): return try await JikanClient.list(params, page: page)
        }
    }

    /// Whether a rail has another page after one that returned `pageCount` titles.
    static func hasMore(rail: AnimeRail, page: Int, pageCount: Int, total: Int) -> Bool {
        rail.isPaged && pageCount >= AnimeRail.minVisible && page < AnimeRail.maxPages && total < AnimeRail.maxItems
    }

    static func search(_ text: String, limit: Int = 20) async -> [MediaItem] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        if let items = try? await JikanClient.search(q, limit: limit), !items.isEmpty { return items }
        return await KitsuClient.search(q, limit: limit).map(\.mediaItem)
    }

    /// A season rail ("Fall 2024") outside the fixed list.
    static func seasonRail(year: Int, season: String) -> AnimeRail {
        AnimeRail(id: "season-\(year)-\(season.lowercased())", title: "\(season.capitalized) \(year)", query: .season(year: year, season: season))
    }

    /// A genre rail for any of `AnimeGenre.options`.
    static func genreRail(_ genre: AnimeGenre) -> AnimeRail {
        AnimeRail(id: "genre-\(genre.id)", title: genre.label, query: .genre(genre.id), pool: .genre)
    }

    /// Removes repeats the way the room does before drawing: a franchise shown in Top Picks or in an earlier rail of
    /// the same pool is dropped from later ones, and sequel suffixes are stripped from titles ("Upcoming" is left as is).
    static func deduplicated(_ rails: [(rail: AnimeRail, items: [MediaItem])], topPicks: [MediaItem] = []) -> [(rail: AnimeRail, items: [MediaItem])] {
        let seeded = Set(topPicks.map { AnimeText.franchiseKey($0.title) })
        var pools: [AnimeRail.Pool: Set<String>] = [.general: seeded, .era: seeded, .genre: seeded]
        return rails.map { rail, items in
            guard rail.id != "upcoming", AnimeRail.specs.contains(where: { $0.id == rail.id }) || rail.isPaged else { return (rail, items) }
            var seen = pools[rail.pool] ?? seeded
            var kept: [MediaItem] = []
            for var item in items {
                guard seen.insert(AnimeText.franchiseKey(item.title)).inserted else { continue }
                item.title = AnimeText.stripFranchiseSuffix(item.title)
                kept.append(item)
            }
            pools[rail.pool] = seen
            return (rail, kept)
        }
    }

    /// A ranked rail's cards with `rank` 1…10 set; other rails are returned unchanged.
    static func ranked(_ items: [MediaItem], rail: AnimeRail) -> [MediaItem] {
        guard rail.ranked, items.count >= AnimeRail.rankCap else { return items }
        return items.prefix(AnimeRail.rankCap).enumerated().map { index, item in
            var item = item
            item.rank = index + 1
            return item
        }
    }

    /// Continue Watching is scoped to anime ids in the room: Kitsu and MAL entries only.
    static func continueWatching(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            guard item.id.hasPrefix("kitsu:") || item.id.hasPrefix("mal:") else { return false }
            return seen.insert(AnimeText.franchiseDedupKey(item.title)).inserted
        }
    }

    /// True when a title is hidden by the room's filter (excluded origin, or already watched when that is switched on).
    static func isFiltered(_ item: MediaItem, watchedIDs: Set<String> = []) -> Bool {
        let excluded = AppSettings.shared[.animeExcludeOrigins]
        if !excluded.isEmpty, let country = AnimeOrigins.country(item.id), excluded.contains(country) { return true }
        return AppSettings.shared[.animeHideWatchedPicks] && watchedIDs.contains(item.id)
    }
}
