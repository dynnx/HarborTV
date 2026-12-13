import Foundation

/// A streaming service Harbor features on Home and in "Watch on".
struct StreamingService: Codable, Hashable, Identifiable, Sendable {
    /// Upstream's key ("netflix", "disney", …); also the settings key and the logo asset stem.
    var id: String
    /// The primary TMDB watch-provider id.
    var providerID: Int
    /// Every TMDB provider id that counts as this service (regional and ad-tier variants).
    var providerIDs: [Int]
    var name: String
    /// Brand colour as "#RRGGBB".
    var tint: String
    /// Whether the brand mark should be drawn in white over the tint (upstream forces this for Disney+).
    var whiteLogo: Bool = false

    /// The asset name the UI should look up for the brand logo ("services/netflix"). When the asset is absent, use
    /// `StreamingServiceCatalog.providerLogo(for:)`.
    var logoAssetName: String { "services/\(id)" }
    func matches(providerID: Int) -> Bool { providerIDs.contains(providerID) }
}

/// A browsing category inside a service's page.
struct StreamingServiceCategory: Hashable, Identifiable, Sendable {
    var id: String
    var label: String
    var includesMovies: Bool
    var includesShows: Bool
    var movieGenres: [Int]
    var showGenres: [Int]
}

/// One rail on a service's page.
struct StreamingServiceRow: Identifiable, Sendable {
    var service: StreamingService
    var category: StreamingServiceCategory
    var items: [MediaItem]
    var id: String { "svc:\(service.id):\(category.id)" }
}

/// The featured streaming services and their catalogs (TMDB discover by watch provider, so a TMDB key is required).
enum StreamingServiceCatalog {
    private static func service(_ id: String, _ providerID: Int, _ name: String, _ tint: String, ids: [Int]? = nil, white: Bool = false) -> StreamingService {
        StreamingService(id: id, providerID: providerID, providerIDs: ids ?? [providerID], name: name, tint: tint, whiteLogo: white)
    }

    static let services: [StreamingService] = [
        service("netflix", 8, "Netflix", "#E50914"),
        service("disney", 337, "Disney+", "#0E47A1", white: true),
        service("hulu", 15, "Hulu", "#1CE783"),
        service("prime", 9, "Prime Video", "#00A8E1", ids: [9, 119]),
        service("apple", 350, "Apple TV+", "#FFFFFF"),
        service("max", 1899, "Max", "#9B6CFF", ids: [1899, 384]),
        service("paramount", 531, "Paramount+", "#0064FF", ids: [531, 582, 1715, 1854]),
        service("peacock", 386, "Peacock", "#FF7112", ids: [386, 387]),
        service("crunchyroll", 283, "Crunchyroll", "#F47521"),
        service("amcplus", 526, "AMC+", "#0A9BD8"),
        service("starz", 43, "STARZ", "#FFFFFF"),
        service("shudder", 99, "Shudder", "#E4181C"),
        service("tubi", 73, "Tubi", "#7C3AED"),
        service("plutotv", 300, "Pluto TV", "#2B2D7C"),
        service("roku", 207, "The Roku Channel", "#662D91"),
        service("fubo", 257, "Fubo", "#FA4616"),
        service("mgmplus", 34, "MGM+", "#C6A15B", ids: [34, 583, 636]),
        service("philo", 2383, "Philo", "#E5177E"),
        service("britbox", 151, "BritBox", "#163BD6"),
        service("acorntv", 87, "Acorn TV", "#6E9F4B"),
        service("mubi", 11, "MUBI", "#2563C9"),
        service("curiositystream", 190, "CuriosityStream", "#0089CF"),
        service("kanopy", 191, "Kanopy", "#E4552A"),
        service("hoopla", 212, "Hoopla", "#0077C8"),
        service("pbs", 209, "PBS", "#2638C4"),
        service("cw", 83, "The CW", "#2BA84A"),
        service("hidive", 430, "HIDIVE", "#00AEEF"),
    ]

    static func service(id: String) -> StreamingService? { services.first { $0.id == id } }

    /// The featured service a TMDB watch provider belongs to, for tinting "Watch on" chips.
    static func service(forProviderID providerID: Int) -> StreamingService? { services.first { $0.matches(providerID: providerID) } }

    private static func category(_ id: String, _ label: String, movies: Bool = true, shows: Bool = true,
                                 movieGenres: [Int] = [], showGenres: [Int] = []) -> StreamingServiceCategory {
        StreamingServiceCategory(id: id, label: label, includesMovies: movies, includesShows: shows, movieGenres: movieGenres, showGenres: showGenres)
    }

    static let categories: [StreamingServiceCategory] = [
        category("all", "All"),
        category("movies", "Movies", shows: false),
        category("tv", "TV Shows", movies: false),
        category("docs", "Documentaries", movieGenres: [99], showGenres: [99]),
        category("anim", "Animation", movieGenres: [16], showGenres: [16]),
        category("kids", "Kids & Family", movieGenres: [10751], showGenres: [10751]),
        category("reality", "Reality", movies: false, showGenres: [10764]),
        category("action", "Action", movieGenres: [28], showGenres: [10759]),
        category("comedy", "Comedy", movieGenres: [35], showGenres: [35]),
        category("drama", "Drama", movieGenres: [18], showGenres: [18]),
        category("horror", "Horror", movieGenres: [27], showGenres: [9648]),
        category("scifi", "Sci-Fi & Fantasy", movieGenres: [878], showGenres: [10765]),
        category("thriller", "Thriller", shows: false, movieGenres: [53]),
        category("romance", "Romance", shows: false, movieGenres: [10749]),
    ]

    /// A service's grid stops growing at this many movies and this many shows.
    static let maximumPerBucket = 200
    private static let rowConcurrency = 4

    // MARK: Settings

    /// The services shown as rails on Home, by id. Defaults to upstream's twelve (Netflix … Shudder).
    static var enabledServiceIDs: [String] {
        get { AppSettings.shared[.streamingServicesEnabled] }
        set { AppSettings.shared[.streamingServicesEnabled] = newValue }
    }

    static var enabledServices: [StreamingService] {
        let enabled = Set(enabledServiceIDs)
        return services.filter { enabled.contains($0.id) }
    }

    // MARK: Loading

    private static func discover(_ kind: TMDBKind, service: StreamingService, genres: [Int], page: Int,
                                 monetization: [TMDBDiscoverQuery.Monetization], minimumVotes: Int? = nil) async -> [MediaItem] {
        var query = TMDBDiscoverQuery()
        query.providers = service.providerIDs
        query.monetization = monetization
        query.genres = genres
        query.minimumVotes = minimumVotes
        query.page = page
        query.includeAdult = false
        return ((try? await TMDBClient.shared.discover(kind, query))?.items ?? []).filter { $0.poster != nil }
    }

    private static func interleave(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        var out: [MediaItem] = []
        for i in 0..<max(a.count, b.count) {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
        }
        return out.metadataUniqued { "\($0.type.rawValue):\($0.id)" }
    }

    /// One batch of a category: `pagesPerBatch` TMDB pages of movies and of shows (batch 0 = pages 1…n).
    static func batch(_ service: StreamingService, category: StreamingServiceCategory, batch: Int = 0,
                      pagesPerBatch: Int = 5) async -> (movies: [MediaItem], shows: [MediaItem]) {
        guard TMDBClient.shared.hasKey else { return ([], []) }
        let pages = (0..<max(1, pagesPerBatch)).map { batch * pagesPerBatch + 1 + $0 }
        let monetization: [TMDBDiscoverQuery.Monetization] = [.flatrate, .free, .ads]
        @Sendable func load(_ kind: TMDBKind, genres: [Int]) async -> [MediaItem] {
            await withTaskGroup(of: (Int, [MediaItem]).self) { group in
                for page in pages {
                    group.addTask { (page, await discover(kind, service: service, genres: genres, page: page, monetization: monetization)) }
                }
                var byPage: [Int: [MediaItem]] = [:]
                for await (page, items) in group { byPage[page] = items }
                return pages.flatMap { byPage[$0] ?? [] }.metadataUniqued { $0.id }
            }
        }
        async let movies: [MediaItem] = category.includesMovies ? load(.movie, genres: category.movieGenres) : []
        async let shows: [MediaItem] = category.includesShows ? load(.tv, genres: category.showGenres) : []
        return await (movies, shows)
    }

    /// One page of a category rail, movies and shows interleaved. `page` is 1-based.
    static func page(_ service: StreamingService, category: StreamingServiceCategory, page: Int = 1) async -> [MediaItem] {
        let result = await batch(service, category: category, batch: max(0, page - 1), pagesPerBatch: 1)
        return interleave(result.movies, result.shows)
    }

    /// The rails of a service's page: one per category that has titles, in catalog order.
    static func rows(for service: StreamingService) async -> [StreamingServiceRow] {
        guard TMDBClient.shared.hasKey else { return [] }
        return await withTaskGroup(of: StreamingServiceRow?.self) { group in
            var pending = categories.makeIterator()
            var running = 0
            var rows: [StreamingServiceRow] = []
            func start(_ category: StreamingServiceCategory) {
                group.addTask {
                    let items = await page(service, category: category)
                    return items.isEmpty ? nil : StreamingServiceRow(service: service, category: category, items: items)
                }
            }
            while running < rowConcurrency, let category = pending.next() { start(category); running += 1 }
            while let finished = await group.next() {
                if let finished { rows.append(finished) }
                if let category = pending.next() { start(category) }
            }
            let order = Dictionary(uniqueKeysWithValues: categories.enumerated().map { ($1.id, $0) })
            return rows.sorted { (order[$0.category.id] ?? 0) < (order[$1.category.id] ?? 0) }
        }
    }

    /// The Home rail for a service: its most popular well-known titles, twelve movies and twelve shows interleaved.
    static func homeRow(for service: StreamingService) async -> [MediaItem] {
        guard TMDBClient.shared.hasKey else { return [] }
        async let movies = discover(.movie, service: service, genres: [], page: 1, monetization: [.flatrate], minimumVotes: 300)
        async let shows = discover(.tv, service: service, genres: [], page: 1, monetization: [.flatrate], minimumVotes: 300)
        let (m, s) = await (movies, shows)
        return interleave(Array(m.prefix(12)), Array(s.prefix(12)))
    }

    /// Home rails for every enabled service, skipping empty ones.
    static func homeRows() async -> [(service: StreamingService, items: [MediaItem])] {
        let enabled = enabledServices
        guard TMDBClient.shared.hasKey, !enabled.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (index, service) in enabled.enumerated() { group.addTask { (index, await homeRow(for: service)) } }
            var byIndex: [Int: [MediaItem]] = [:]
            for await (index, items) in group { byIndex[index] = items }
            return enabled.enumerated().compactMap { index, service in
                guard let items = byIndex[index], !items.isEmpty else { return nil }
                return (service, items)
            }
        }
    }

    /// Up to forty posters from a service, for its tile's collage.
    static func posters(for service: StreamingService) async -> [URL] {
        Array((await homeRow(for: service)).compactMap(\.poster).prefix(40))
    }

    /// TMDB's logo for a service in the user's region, for when the brand asset is not bundled.
    static func providerLogo(for service: StreamingService) async -> URL? {
        let providers = ((try? await TMDBClient.shared.watchProviders(kind: .movie)) ?? []) + ((try? await TMDBClient.shared.watchProviders(kind: .tv)) ?? [])
        return providers.first { $0.id == service.providerID }?.logo ?? providers.first { service.matches(providerID: $0.id) }?.logo
    }
}

extension SettingKey where Value == [String] {
    /// Ids of the streaming services that get a Home rail.
    static let streamingServicesEnabled = SettingKey("metadata.streamingServices", default: [
        "netflix", "disney", "hulu", "prime", "apple", "max", "paramount", "peacock", "crunchyroll", "amcplus", "starz", "shudder",
    ])
}
