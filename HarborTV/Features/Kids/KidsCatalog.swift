import Foundation

/// One rail of the Kids room: a TMDB discover query that always runs under `ParentalGate.applyKidCaps`.
struct KidsRailSpec: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: TMDBKind
    var genres: [Int] = []
    /// Excluded on top of Horror and Thriller.
    var alsoExcluded: [Int] = []
    var minimumVotes: Int?
}

/// A franchise tile of the "Pick a world" rail.
struct KidsFranchise: Identifiable, Hashable, Sendable {
    enum Source: Hashable, Sendable {
        /// TMDB collections found by name.
        case collections([String])
        /// A TMDB keyword, across movies and shows.
        case keyword(String)
        /// Titles looked up one by one.
        case titles([Lookup])
    }
    struct Lookup: Hashable, Sendable {
        let type: MediaType
        let query: String
        let year: Int
    }

    let id: String
    let name: String
    /// Gradient stops, "#rrggbb".
    let colors: [String]
    let symbol: String
    let source: Source
}

/// The Kids room's data: upstream's rails, hero pool and franchises, filtered for children.
enum KidsCatalog {
    static let maxPerRail = 120
    /// A first page shorter than this is taken to be the whole rail.
    static let fullPage = 14
    static let minimumRailItems = 4
    static let heroCount = 5

    // MARK: Rails

    static let rails: [KidsRailSpec] = [
        KidsRailSpec(id: "trending-kids", title: "Trending for kids", kind: .movie, genres: [10751, 16], minimumVotes: 200),
        KidsRailSpec(id: "animated-movies", title: "Animated movies", kind: .movie, genres: [16], minimumVotes: 150),
        KidsRailSpec(id: "g-pg-picks", title: "G and PG picks", kind: .movie, genres: [10751], alsoExcluded: [16], minimumVotes: 100),
        KidsRailSpec(id: "kids-tv", title: "Kids TV", kind: .tv, genres: [10762]),
        KidsRailSpec(id: "family-tv", title: "Family TV nights", kind: .tv, genres: [10751]),
        KidsRailSpec(id: "adventures-kids", title: "Adventures", kind: .movie, genres: [12, 10751], minimumVotes: 120),
        KidsRailSpec(id: "sing-along-kids", title: "Sing-along and musicals", kind: .movie, genres: [10402, 10751], minimumVotes: 50),
    ]

    static func safe(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { ParentalGate.isKidSafe($0) && ParentalGate.isReleased($0) }
    }

    private static func query(genres: [Int], alsoExcluded: [Int] = [], minimumVotes: Int?, minimumRating: Double? = nil,
                              sort: TMDBDiscoverQuery.Sort = .popularity, page: Int, kind: TMDBKind) -> TMDBDiscoverQuery {
        var query = TMDBDiscoverQuery()
        query.genres = genres
        query.excludedGenres = alsoExcluded
        query.minimumVotes = minimumVotes
        query.minimumRating = minimumRating
        query.sort = sort
        query.page = page
        ParentalGate.applyKidCaps(to: &query, kind: kind)
        return query
    }

    static func page(_ spec: KidsRailSpec, page: Int) async throws -> [MediaItem] {
        let query = query(genres: spec.genres, alsoExcluded: spec.alsoExcluded, minimumVotes: spec.minimumVotes, page: page, kind: spec.kind)
        return safe(try await TMDBClient.shared.discover(spec.kind, query).items)
    }

    // MARK: Hero

    /// Well-rated family films, popular animation and popular family films with a backdrop, rotated daily
    /// and skipping what was watched while enough unseen titles remain.
    static func hero(watchedIDs: Set<String>) async -> [MediaItem] {
        let client = TMDBClient.shared
        async let familyTop = try? client.discover(.movie, query(genres: [10751], minimumVotes: 800, minimumRating: 7.0, sort: .rating, page: 1, kind: .movie)).items
        async let animationPopular = try? client.discover(.movie, query(genres: [16], minimumVotes: 500, page: 1, kind: .movie)).items
        async let familyPopular = try? client.discover(.movie, query(genres: [10751], minimumVotes: 400, page: 1, kind: .movie)).items
        var seen = Set<String>()
        var pool: [MediaItem] = []
        for list in await [familyTop ?? [], animationPopular ?? [], familyPopular ?? []] {
            for item in safe(list) where item.backdrop != nil && seen.insert(item.id).inserted { pool.append(item) }
        }
        return rotateDaily(pool, count: 10, watchedIDs: watchedIDs)
    }

    /// Upstream's daily rotation: a different, stable selection each day.
    static func rotateDaily(_ pool: [MediaItem], count: Int, watchedIDs: Set<String>, now: Date = Date()) -> [MediaItem] {
        let unseen = pool.filter { !watchedIDs.contains($0.id) && !($0.imdbID.map(watchedIDs.contains) ?? false) }
        let base = unseen.count >= count ? unseen : pool
        guard !base.isEmpty else { return [] }
        let day = Int(now.timeIntervalSince1970 / 86_400)
        var used = Set<Int>()
        var out: [MediaItem] = []
        while out.count < count, used.count < base.count {
            var index = (day * 13 + out.count * 17) % base.count
            while used.contains(index) { index = (index + 1) % base.count }
            used.insert(index)
            out.append(base[index])
        }
        return out
    }

    // MARK: Cinemeta fallback (no TMDB key)

    /// A Cinemeta genre list held to upstream's stricter genre rule, since Cinemeta cannot cap by certificate.
    static func cinemetaRail(genre: String) async -> [MediaItem] {
        let items = (try? await CinemetaClient.top(.movie, genre: genre)) ?? []
        return items.filter { ParentalGate.isReleased($0) && ParentalGate.isKidSafe($0) && ParentalGate.hasKidGenres($0) }
    }

    // MARK: Franchises

    static let franchises: [KidsFranchise] = [
        KidsFranchise(id: "toy-story", name: "Toy Story", colors: ["#38bdf8", "#7dd3fc", "#fcd34d"], symbol: "star.fill",
                      source: .collections(["Toy Story Collection"])),
        KidsFranchise(id: "frozen", name: "Frozen", colors: ["#67e8f9", "#7dd3fc", "#818cf8"], symbol: "snowflake",
                      source: .collections(["Frozen Collection"])),
        KidsFranchise(id: "minions", name: "Minions", colors: ["#fde047", "#fcd34d", "#3b82f6"], symbol: "eyeglasses",
                      source: .collections(["Despicable Me Collection", "Minions Collection"])),
        KidsFranchise(id: "shrek", name: "Shrek", colors: ["#84cc16", "#16a34a", "#047857"], symbol: "leaf.fill",
                      source: .collections(["Shrek Collection", "Puss in Boots Collection"])),
        KidsFranchise(id: "cars", name: "Cars", colors: ["#ef4444", "#f97316", "#fbbf24"], symbol: "car.fill",
                      source: .collections(["Cars Collection"])),
        KidsFranchise(id: "httyd", name: "How to Train Your Dragon", colors: ["#14b8a6", "#0891b2", "#7c3aed"], symbol: "flame.fill",
                      source: .collections(["How to Train Your Dragon Collection"])),
        KidsFranchise(id: "kung-fu-panda", name: "Kung Fu Panda", colors: ["#10b981", "#16a34a", "#fbbf24"], symbol: "figure.martial.arts",
                      source: .collections(["Kung Fu Panda Collection"])),
        KidsFranchise(id: "incredibles", name: "The Incredibles", colors: ["#dc2626", "#f43f5e", "#f97316"], symbol: "bolt.fill",
                      source: .collections(["The Incredibles Collection"])),
        KidsFranchise(id: "madagascar", name: "Madagascar", colors: ["#22c55e", "#84cc16", "#fcd34d"], symbol: "pawprint.fill",
                      source: .collections(["Madagascar Collection", "Penguins of Madagascar Collection"])),
        KidsFranchise(id: "ice-age", name: "Ice Age", colors: ["#7dd3fc", "#67e8f9", "#60a5fa"], symbol: "mountain.2.fill",
                      source: .collections(["Ice Age Collection"])),
        KidsFranchise(id: "sonic", name: "Sonic", colors: ["#2563eb", "#3b82f6", "#38bdf8"], symbol: "hare.fill",
                      source: .collections(["Sonic the Hedgehog Collection"])),
        KidsFranchise(id: "hotel-t", name: "Hotel Transylvania", colors: ["#7e22ce", "#7c3aed", "#d946ef"], symbol: "building.2.fill",
                      source: .collections(["Hotel Transylvania Collection"])),
        KidsFranchise(id: "pokemon", name: "Pokemon", colors: ["#ef4444", "#f43f5e", "#facc15"], symbol: "circle.circle.fill",
                      source: .titles(pokemonTitles)),
        KidsFranchise(id: "lego", name: "LEGO", colors: ["#ef4444", "#fbbf24", "#facc15"], symbol: "square.grid.2x2.fill",
                      source: .keyword("lego")),
    ]

    private static let pokemonTitles: [KidsFranchise.Lookup] = [
        .init(type: .series, query: "Pokémon", year: 1997),
        .init(type: .series, query: "Pokémon Horizons: The Series", year: 2023),
        .init(type: .series, query: "Pokémon Concierge", year: 2023),
        .init(type: .movie, query: "Pokémon Detective Pikachu", year: 2019),
        .init(type: .movie, query: "Pokémon: The First Movie", year: 1998),
        .init(type: .movie, query: "Pokémon: The Movie 2000", year: 1999),
        .init(type: .movie, query: "Pokémon 3: The Movie", year: 2000),
        .init(type: .movie, query: "Pokémon 4Ever", year: 2001),
        .init(type: .movie, query: "Pokémon Heroes", year: 2002),
        .init(type: .movie, query: "Pokémon: Jirachi Wish Maker", year: 2003),
        .init(type: .movie, query: "Pokémon: Destiny Deoxys", year: 2004),
        .init(type: .movie, query: "Pokémon: Lucario and the Mystery of Mew", year: 2005),
        .init(type: .movie, query: "Pokémon: The Rise of Darkrai", year: 2007),
        .init(type: .movie, query: "Pokémon: Giratina and the Sky Warrior", year: 2008),
        .init(type: .movie, query: "Pokémon: Arceus and the Jewel of Life", year: 2009),
        .init(type: .movie, query: "Pokémon the Movie: White - Victini and Zekrom", year: 2011),
        .init(type: .movie, query: "Pokémon the Movie: Kyurem vs. the Sword of Justice", year: 2012),
        .init(type: .movie, query: "Pokémon the Movie: Genesect and the Legend Awakened", year: 2013),
        .init(type: .movie, query: "Pokémon the Movie: Diancie and the Cocoon of Destruction", year: 2014),
        .init(type: .movie, query: "Pokémon the Movie: Hoopa and the Clash of Ages", year: 2015),
        .init(type: .movie, query: "Pokémon the Movie: I Choose You!", year: 2017),
        .init(type: .movie, query: "Pokémon the Movie: The Power of Us", year: 2018),
        .init(type: .movie, query: "Pokémon: Mewtwo Strikes Back - Evolution", year: 2019),
        .init(type: .movie, query: "Pokémon: Secrets of the Jungle", year: 2020),
    ]

    /// One page of a franchise, oldest first. Collections and title lists are a single page.
    static func items(of franchise: KidsFranchise, page: Int) async throws -> [MediaItem] {
        let client = TMDBClient.shared
        switch franchise.source {
        case .collections(let names):
            guard page <= 1 else { return [] }
            let parts = await withTaskGroup(of: (Int, [MediaItem]).self) { group -> [MediaItem] in
                for (index, name) in names.enumerated() {
                    group.addTask {
                        guard let id = try? await client.searchCollections(name).items.first?.id,
                              let collection = try? await client.collection(id: id) else { return (index, []) }
                        return (index, collection.parts)
                    }
                }
                var byIndex: [Int: [MediaItem]] = [:]
                for await (index, items) in group { byIndex[index] = items }
                return names.indices.flatMap { byIndex[$0] ?? [] }
            }
            return chronological(parts)
        case .titles(let lookups):
            guard page <= 1 else { return [] }
            let found = await withTaskGroup(of: (Int, MediaItem?).self) { group -> [MediaItem] in
                for (index, lookup) in lookups.enumerated() {
                    group.addTask { (index, try? await client.bestMatch(title: lookup.query, type: lookup.type, year: lookup.year)) }
                }
                var byIndex: [Int: MediaItem] = [:]
                for await (index, item) in group { if let item { byIndex[index] = item } }
                return lookups.indices.compactMap { byIndex[$0] }
            }
            return chronological(found)
        case .keyword(let keyword):
            let matches = try await client.searchKeywords(keyword)
            guard let id = (matches.first { $0.name.lowercased() == keyword.lowercased() } ?? matches.first)?.id else { return [] }
            // Stricter than upstream, whose keyword query has no certificate ceiling.
            let movieQuery: TMDBDiscoverQuery = {
                var q = query(genres: [], minimumVotes: 1, page: max(1, page), kind: .movie)
                q.keywords = [id]
                return q
            }()
            let showQuery: TMDBDiscoverQuery = {
                var q = query(genres: [], minimumVotes: 1, page: max(1, page), kind: .tv)
                q.keywords = [id]
                return q
            }()
            async let movies = try? client.discover(.movie, movieQuery).items
            async let shows = try? client.discover(.tv, showQuery).items
            var seen = Set<String>()
            return safe(await (movies ?? []) + (shows ?? [])).filter { seen.insert($0.id).inserted }
        }
    }

    private static func chronological(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return safe(items.filter { seen.insert($0.id).inserted })
            .sorted { ($0.releaseDate ?? .distantFuture) < ($1.releaseDate ?? .distantFuture) }
    }
}
