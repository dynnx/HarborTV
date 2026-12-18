import SwiftUI

/// One rail Home can show: where it comes from and how to load it. Built fresh whenever the sources change.
struct HomeRowSpec: Identifiable {
    enum Kind: String, Codable { case titles, ranked, service, trakt, addon }

    let id: String
    let title: String
    /// The addon a catalog row belongs to.
    var subtitle: String? = nil
    let kind: Kind
    var mediaType: MediaType = .movie
    /// Keep titles already shown higher up (the row is a specific list, not a popularity sample).
    var noDedup = false
    /// Rows with fewer titles are dropped.
    var minimumCount = 1
    /// Set on rows whose first title is a hero candidate; lower ranks are asked first.
    var heroRank: Int? = nil
    /// The rail's titles. Throws when the source cannot be reached; an empty answer drops the row.
    let load: @Sendable () async throws -> [MediaItem]
    /// Where the "See all" card goes.
    var seeAll: Route? = nil
}

/// The rows of Home, ported from upstream's home-rows.ts / trakt/home-rails.ts.
@MainActor
enum HomeRowCatalog {
    /// Titles shown in a rail before "See all".
    static let maximumPerRow = 30

    /// Every candidate row in default order for the current settings.
    static func specs(classic: Bool) -> [HomeRowSpec] {
        if classic { return addonSpecs(dedupAgainst: nil) }
        var built = MetadataService.hasTMDB ? tmdbSpecs() : cinemetaSpecs()
        // Upstream places the streaming band right after the first two catalog rows.
        let slot = min(built.first?.id == HomeRowID.top10Today ? 3 : 2, built.count)
        built.insert(contentsOf: serviceSpecs(), at: slot)
        if ParentalGate.allows(room: .anime) { built.append(contentsOf: animeSpecs()) }
        built.append(contentsOf: traktSpecs())
        let dedup = !AppSettings.shared[.homeShowAllAddonRows]
        built.append(contentsOf: addonSpecs(dedupAgainst: dedup ? built : nil))
        return built
    }

    // MARK: TMDB

    private static func tmdb(_ id: String, _ type: MediaType, _ title: String, noDedup: Bool = false, hero: Int? = nil,
                             _ page: @escaping @Sendable (Int) async throws -> TMDBPaged<MediaItem>) -> HomeRowSpec {
        HomeRowSpec(id: id, title: title, kind: .titles, mediaType: type, noDedup: noDedup, heroRank: hero,
                    load: { try await page(1).items },
                    seeAll: .grid(GridSpec(id: "home:\(id)", title: title) { try await page($0).items }))
    }

    static func tmdbSpecs() -> [HomeRowSpec] {
        let client = TMDBClient.shared
        return [
            HomeRowSpec(id: HomeRowID.top10Today, title: "Top 10 Today", kind: .ranked, noDedup: true, load: {
                Array(try await client.trending(.all, window: .day).items.filter { $0.poster != nil }.prefix(10))
            }),
            tmdb("tmdb-trending-movies", .movie, "Trending This Week", hero: 0) { try await client.trending(.movie, window: .week, page: $0) },
            tmdb("tmdb-now-playing", .movie, "In Theaters Now", noDedup: true, hero: 2) { try await client.movies(.nowPlaying, page: $0) },
            tmdb("tmdb-popular-movies", .movie, "Popular Movies") { try await client.movies(.popular, page: $0) },
            tmdb("tmdb-trending-tv", .series, "Trending Series", hero: 1) { try await client.trending(.tv, window: .week, page: $0) },
            tmdb("tmdb-on-the-air", .series, "On The Air", noDedup: true, hero: 3) { try await client.shows(.onTheAir, page: $0) },
            tmdb(HomeRowID.airingToday, .series, "Airing Today", noDedup: true) { try await client.shows(.airingToday, page: $0) },
            tmdb("tmdb-popular-tv", .series, "Popular Series") { try await client.shows(.popular, page: $0) },
            tmdb("tmdb-top-rated-tv", .series, "Top Rated Series") { try await client.shows(.topRated, page: $0) },
            tmdb("tmdb-top-rated-movies", .movie, "Top Rated Movies") { try await client.movies(.topRated, page: $0) },
        ]
    }

    /// Anime shelves MyAnimeList has no filter for. On Home they wait until switched on; the Anime room shows them last.
    static func animeSpecs() -> [HomeRowSpec] {
        guard MetadataService.hasTMDB else { return [] }
        func shelf(_ id: String, _ title: String, _ shape: (inout TMDBDiscoverQuery) -> Void) -> HomeRowSpec {
            var query = TMDBDiscoverQuery()
            query.genres = [16]
            query.originCountry = "JP"
            shape(&query)
            let base = query
            return tmdb(id, .series, title, noDedup: true) { page in
                var query = base
                query.page = page
                return try await TMDBClient.shared.discover(.tv, query)
            }
        }
        let tenYearsAgo = Calendar(identifier: .gregorian).date(byAdding: .year, value: -10, to: Date())
        return [
            shelf(HomeRowID.animeRows[0], "On Crunchyroll") { $0.networks = [1112] },
            shelf(HomeRowID.animeRows[1], "Netflix Anime") { $0.networks = [213] },
            shelf(HomeRowID.animeRows[2], "Based on Manga") { $0.keywords = [13141] },
            shelf(HomeRowID.animeRows[3], "Long-Running Series") {
                $0.sort = .voteCount
                $0.maximumRuntime = 30
                $0.releasedBefore = tenYearsAgo
                $0.extra = ["with_status": "0"]
            },
        ]
    }

    // MARK: Cinemeta (no TMDB key)

    private static func cinemeta(_ id: String, _ type: MediaType, _ title: String, genre: String? = nil,
                                 _ range: Range<Int>, ranked: Bool = false, hero: Int? = nil) -> HomeRowSpec {
        HomeRowSpec(id: id, title: title, kind: ranked ? .ranked : .titles, mediaType: type, heroRank: hero,
                    load: {
                        let all = try await CinemetaClient.top(type, genre: genre)
                        return Array(all.dropFirst(range.lowerBound).prefix(range.count))
                    },
                    seeAll: .grid(GridSpec(id: "home:\(id)", title: title) { page in
                        try await CinemetaClient.top(type, genre: genre, skip: (page - 1) * CinemetaClient.pageSize)
                    }))
    }

    static func cinemetaSpecs() -> [HomeRowSpec] {
        [
            // Twenty rather than upstream's ten, so the ranked row still has ten titles once the hero's pick is taken out.
            cinemeta("cm-top-movies", .movie, "Top 10 on Stremio", 0..<20, hero: 0),
            cinemeta("cm-popular", .movie, "Popular Movies", 10..<40),
            cinemeta("cm-drama", .movie, "Top 10 Drama", genre: "Drama", 0..<10, ranked: true, hero: 2),
            cinemeta("cm-trending-tv", .series, "Trending Series", 0..<30, hero: 1),
            cinemeta("cm-comedy", .movie, "Top 10 Comedy", genre: "Comedy", 0..<10, ranked: true, hero: 3),
            cinemeta("cm-action", .movie, "Action Hits", genre: "Action", 0..<30, hero: 4),
            cinemeta("cm-scifi", .movie, "Sci-Fi & Fantasy", genre: "Sci-Fi", 0..<30, hero: 5),
            cinemeta("cm-thriller", .movie, "Thrillers", genre: "Thriller", 0..<30),
            cinemeta("cm-animation", .movie, "Animated Movies", genre: "Animation", 0..<30),
            cinemeta("cm-horror", .movie, "Horror", genre: "Horror", 0..<30),
            cinemeta("cm-romance", .movie, "Romance", genre: "Romance", 0..<30),
            cinemeta("cm-adventure", .movie, "Adventure", genre: "Adventure", 0..<30),
            cinemeta("cm-documentary", .movie, "Documentaries", genre: "Documentary", 0..<30),
            cinemeta("cm-mystery", .movie, "Mystery", genre: "Mystery", 0..<30),
            cinemeta("cm-fantasy", .movie, "Fantasy", genre: "Fantasy", 0..<30),
            cinemeta("cm-drama-tv", .series, "Drama Series", genre: "Drama", 0..<30),
            cinemeta("cm-comedy-tv", .series, "Comedy Series", genre: "Comedy", 0..<30),
            cinemeta("cm-crime-tv", .series, "Crime Series", genre: "Crime", 0..<30),
        ]
    }

    // MARK: Streaming services

    static func serviceSpecs() -> [HomeRowSpec] {
        guard MetadataService.hasTMDB else { return [] }
        let everything = StreamingServiceCatalog.categories.first
        return StreamingServiceCatalog.enabledServices.map { service in
            var spec = HomeRowSpec(id: "svc-\(service.id)", title: service.name, kind: .service, noDedup: true, minimumCount: 4,
                                   load: { await StreamingServiceCatalog.homeRow(for: service) })
            if let everything {
                spec.seeAll = .grid(GridSpec(id: "home:svc-\(service.id)", title: service.name) { page in
                    await StreamingServiceCatalog.page(service, category: everything, page: page)
                })
            }
            return spec
        }
    }

    // MARK: Trakt

    static func traktSpecs() -> [HomeRowSpec] {
        let trakt = TraktService.shared
        guard trakt.isConnected else { return [] }
        let size = TraktService.railSize
        func rail(_ id: String, _ type: MediaType, _ title: String, _ load: @escaping @Sendable () async -> [MediaItem]) -> HomeRowSpec {
            HomeRowSpec(id: id, title: title, kind: .trakt, mediaType: type, noDedup: true, minimumCount: 4, load: load)
        }
        return [
            rail("trakt-watchlist", .movie, "Your Trakt Watchlist") { await trakt.watchlist(limit: size) },
            rail("trakt-upcoming", .series, "Up Next on Trakt") { await trakt.upNext(days: 14, limit: size) },
            rail("trakt-recs-movies", .movie, "Trakt Recommends: Movies") { await trakt.recommendedMovies(limit: size) },
            rail("trakt-recs-shows", .series, "Trakt Recommends: Series") { await trakt.recommendedShows(limit: size) },
        ] + (TrackerLibrary.shared.traktLists ?? []).filter { $0.owner == nil }.prefix(8).map { list in
            HomeRowSpec(id: "trakt-list:\(list.id)", title: list.name, subtitle: "Your Trakt list", kind: .trakt, noDedup: true,
                        load: { try await trakt.items(of: list, limit: size) }, seeAll: TraktListRoute.page(list))
        }
    }

    // MARK: Addon catalogs

    static func addonRowID(_ addon: InstalledAddon, _ catalog: AddonCatalog) -> String {
        "addon:\(addon.baseURL)|\(catalog.type)|\(catalog.id)"
    }

    /// One row per installed catalog that needs no input. With `dedupAgainst`, catalogs named like one of those rows
    /// (or like an earlier catalog) and streaming-service catalogs are left out, as upstream does outside Classic mode.
    static func addonSpecs(dedupAgainst built: [HomeRowSpec]?) -> [HomeRowSpec] {
        let catalogs = AddonStore.shared.browsableCatalogs
        var typesByName: [String: Set<String>] = [:]
        for entry in catalogs {
            typesByName[(entry.catalog.name ?? "").trimmingCharacters(in: .whitespaces).lowercased(), default: []].insert(entry.catalog.type)
        }
        var seen = Set((built ?? []).map { normalizedName($0.title, type: $0.mediaType.stremioType) })
        var out: [HomeRowSpec] = []
        for (addon, catalog) in catalogs {
            let name = catalog.name ?? catalog.id
            if built != nil {
                if isStreamingServiceName(name) { continue }
                if !seen.insert(normalizedName(name, type: catalog.type)).inserted { continue }
            }
            let sameName = typesByName[name.trimmingCharacters(in: .whitespaces).lowercased()] ?? []
            let title = sameName.count > 1 ? "\(name): \(typeLabel(catalog.type))" : name
            out.append(HomeRowSpec(
                id: addonRowID(addon, catalog), title: title, subtitle: addon.manifest.name, kind: .addon,
                mediaType: MediaType(stremio: catalog.type), noDedup: true,
                load: { try await AddonClient.catalog(addon: addon, catalog: catalog) },
                seeAll: Route(id: "addon-catalog:\(addonRowID(addon, catalog))") { AddonCatalogView(addon: addon, catalog: catalog, title: title) }))
        }
        return out
    }

    static func typeLabel(_ type: String) -> String {
        switch type {
        case "movie": return "Movies"
        case "series": return "Series"
        default: return type
        }
    }

    private static let stripWords = ["movies", "movie", "series", "shows", "show", "tv shows", "tv"]

    /// Upstream's `normalizeName`: "Popular Movies" and an addon's "Popular" (movie) are the same row.
    static func normalizedName(_ name: String, type: String) -> String {
        var n = name.lowercased()
        for word in stripWords {
            n = n.replacingOccurrences(of: "\\b\(word)\\b", with: "", options: .regularExpression)
        }
        n = n.replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return "\(n)::\(type)"
    }

    private static let servicePatterns = [
        #"\bnetflix\b"#, #"\bdisney\s*\+?"#, #"\bdisney\s*plus\b"#, #"\bhulu\b"#, #"\bprime\s*video\b"#, #"\bamazon\s*prime\b"#,
        #"\bapple\s*tv\s*\+?"#, #"\bappletv\b"#, #"\bhbo\s*max\b"#, #"\bmax\b"#, #"\bparamount\s*\+?"#, #"\bpeacock\b"#,
        #"\bstarz\b"#, #"\bshowtime\b"#, #"\bcrunchyroll\b"#,
    ]

    /// Addon catalogs that mirror a streaming service duplicate Harbor's own service rails.
    static func isStreamingServiceName(_ name: String) -> Bool {
        let n = name.lowercased()
        return servicePatterns.contains { n.range(of: $0, options: .regularExpression) != nil }
    }
}
