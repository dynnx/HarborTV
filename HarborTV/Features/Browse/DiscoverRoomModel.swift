import SwiftUI
import Observation

/// Builds Discover's featured pool and daily Critics Pick, as upstream's feed/sections.
enum BrowseDiscoverFeed {
    /// Ten featured films: seeded by the viewer's top genres, filled from trending, top rated and acclaimed,
    /// never something already watched, ranked by taste.
    static func featured(affinity: BrowseAffinity, seen: BrowseSeenSet) async -> [MediaItem] {
        guard BrowseTMDB.hasKey else {
            let top = (try? await CinemetaClient.top(.movie)) ?? []
            return Array(affinity.ranked(Array(top.filter { $0.backdrop != nil && !seen.contains($0) }.prefix(40))).prefix(10))
        }
        let tmdb = TMDBClient.shared
        var loaders: [() async -> [MediaItem]] = [
            { (try? await tmdb.movies(.topRated, page: 1).items) ?? [] },
            { (try? await tmdb.trending(.movie, window: .week, page: 1).items) ?? [] },
            { await BrowseTMDB.discoverOrEmpty(.movie, ["vote_average.gte": "8.0", "vote_count.gte": "3000", "sort_by": "vote_count.desc"]) },
        ]
        for genre in affinity.topGenreIDs(3) {
            for page in 1...2 {
                loaders.append {
                    await BrowseTMDB.discoverOrEmpty(.movie, ["with_genres": String(genre), "vote_average.gte": "6.8",
                                                              "vote_count.gte": "600", "sort_by": "popularity.desc"], page: page)
                }
            }
        }
        let lists = await BrowseTMDB.gather(loaders, width: 6)
        let (topRated, trending, acclaimed) = (lists[0], lists[1], lists[2])
        let keep: (MediaItem) -> Bool = { $0.backdrop != nil && !seen.contains($0) }
        var pool = BrowseTMDB.interleave(lists.dropFirst(3).map { Array($0.prefix(20)) }, limit: 60, where: keep)
        var known = Set(pool.map(\.id))
        for item in BrowseTMDB.interleave([trending, topRated, acclaimed].map { Array($0.prefix(16)) }, where: keep) where pool.count < 60 {
            if known.insert(item.id).inserted { pool.append(item) }
        }
        return Array(affinity.ranked(pool).prefix(10))
    }

    /// Today's critics list: four acclaimed queries whose pages rotate with the day of the year, interleaved.
    static func criticsPicks(seen: BrowseSeenSet, now: Date = Date()) async -> [MediaItem] {
        let day = BrowseSeed.dayOfYear(now)
        guard BrowseTMDB.hasKey else {
            let rated = ((try? await CinemetaClient.topRated(.movie)) ?? []).filter { $0.backdrop != nil && !seen.contains($0) }
            return rated.isEmpty ? [] : BrowseSeed.rotated(rated, by: day)
        }
        func page(_ offset: Int) -> Int { (day + offset) % 5 + 1 }
        let lists = await BrowseTMDB.gather([
            { await BrowseTMDB.discoverOrEmpty(.movie, ["vote_average.gte": "8.0", "vote_count.gte": "5000", "sort_by": "vote_average.desc"], page: page(0)) },
            { await BrowseTMDB.discoverOrEmpty(.movie, ["vote_average.gte": "7.6", "vote_count.gte": "1500", "primary_release_date.gte": "2018-01-01",
                                                        "sort_by": "vote_average.desc"], page: page(1)) },
            { await BrowseTMDB.discoverOrEmpty(.movie, ["vote_average.gte": "7.5", "vote_count.gte": "1200", "sort_by": "vote_count.desc"], page: page(2)) },
            { await BrowseTMDB.discoverOrEmpty(.movie, ["vote_average.gte": "7.5", "vote_count.gte": "800", "primary_release_date.lte": "1999-12-31",
                                                        "sort_by": "vote_average.desc"], page: page(3)) },
        ])
        return BrowseTMDB.interleave(lists) { !seen.contains($0) }
    }

    /// A few well-liked films of a genre, for tile artwork.
    static func genreSample(_ genre: String) async -> [MediaItem] {
        if BrowseTMDB.hasKey, let id = BrowseGenres.movieID(genre) {
            return await BrowseTMDB.discoverOrEmpty(.movie, ["with_genres": String(id), "vote_average.gte": "7.0", "vote_count.gte": "500", "sort_by": "popularity.desc"])
        }
        return Array(((try? await CinemetaClient.top(.movie, genre: genre)) ?? []).prefix(24))
    }
}

@MainActor
@Observable
final class DiscoverRoomModel {
    static let shared = DiscoverRoomModel()

    /// The shelves of the genre tile grid, in upstream's order.
    static let genres = ["Action", "Adventure", "Thriller", "Crime", "Drama", "Romance", "Mystery", "Sci-Fi", "Fantasy", "Horror",
                         "Comedy", "Family", "Animation", "Western", "War", "History", "Documentary", "Music"]

    let rails = BrowseRailsModel(gridPrefix: "discover")
    private(set) var featured: [MediaItem] = []
    private(set) var criticsPick: MediaItem?
    private(set) var genreArt: [String: URL] = [:]
    private(set) var awards: [AwardInfo] = []
    @ObservationIgnored private var loadedWithKey: Bool?
    @ObservationIgnored private var loadedDay = 0

    private init() {
        for name in [Notification.Name.harborSourcesChanged, .harborProfileChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.loadedWithKey = nil }
            }
        }
    }

    var hasKey: Bool { BrowseTMDB.hasKey }
    var services: [StreamingService] { hasKey ? StreamingServiceCatalog.enabledServices : [] }

    func startIfNeeded() {
        let day = BrowseSeed.daily()
        guard loadedWithKey != hasKey || loadedDay != day else { return }
        loadedWithKey = hasKey
        loadedDay = day
        Task { await load() }
    }

    func reload() {
        loadedWithKey = nil
        startIfNeeded()
    }

    private func load() async {
        let affinity = await BrowseTasteStore.shared.current()
        let seen = BrowseSeenSet.watched()
        async let slides = BrowseDiscoverFeed.featured(affinity: affinity, seen: seen)
        async let critics = BrowseDiscoverFeed.criticsPicks(seen: seen)
        async let started: Void = rails.start(BrowseDailyRails.rails(affinity: affinity))
        featured = await slides
        let taken = Set(featured.map(\.id))
        criticsPick = await critics.first { !taken.contains($0.id) }
        await started
        await loadGenreArt()
        if awards.isEmpty { awards = await BrowseAwards.availableBodies() }
    }

    /// One backdrop per genre tile, never the same film twice.
    private func loadGenreArt() async {
        guard genreArt.isEmpty else { return }
        let samples = await BrowseTMDB.gather(Self.genres.map { genre in { await BrowseDiscoverFeed.genreSample(genre) } }, width: 4)
        var used = Set<String>()
        var art: [String: URL] = [:]
        for (genre, sample) in zip(Self.genres, samples) {
            guard let pick = sample.first(where: { $0.backdrop != nil && !used.contains($0.id) }) else { continue }
            used.insert(pick.id)
            art[genre] = pick.backdrop
        }
        genreArt = art
    }
}
