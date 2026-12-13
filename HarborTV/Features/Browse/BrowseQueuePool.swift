import Foundation

/// The Discovery Queue's deck: a daily pool mixed from many sources, minus everything the viewer has saved,
/// watched or recently skipped. Ported from upstream's feed/pool and feed/skipped.
enum BrowseQueuePool {
    struct Entry: Identifiable, Hashable {
        var item: MediaItem
        /// "Trending", "Hidden Gem", "From the 90s" …
        var tag: String
        var category: String
        var id: String { item.id }
    }

    static let snoozeDuration: TimeInterval = 14 * 24 * 60 * 60

    private static func label(_ items: [MediaItem], _ tag: String, _ category: String) -> [Entry] {
        items.map { Entry(item: $0, tag: tag, category: category) }
    }

    private static func genreParameters(_ genre: String) -> [String: String] {
        ["with_genres": String(BrowseGenres.movieID(genre) ?? 18), "vote_average.gte": "6.8", "vote_count.gte": "200", "with_runtime.gte": "70", "sort_by": "vote_average.desc"]
    }

    private static func decadeParameters(_ from: String, _ to: String) -> [String: String] {
        ["primary_release_date.gte": from, "primary_release_date.lte": to, "vote_average.gte": "7.0", "vote_count.gte": "200", "with_runtime.gte": "70", "sort_by": "vote_average.desc"]
    }

    private static let hiddenGems = ["vote_average.gte": "7.2", "vote_count.gte": "300", "vote_count.lte": "3500", "with_runtime.gte": "70", "sort_by": "vote_average.desc"]

    private typealias Source = () async -> [Entry]

    private static func discover(_ parameters: [String: String], page: Int = 1, _ tag: String, _ category: String) -> Source {
        { label(await BrowseTMDB.discoverOrEmpty(.movie, parameters, page: page), tag, category) }
    }

    private static func run(_ sources: [Source]) async -> [Entry] {
        await withTaskGroup(of: (Int, [Entry]).self) { group in
            for (index, source) in sources.enumerated() { group.addTask { (index, await source()) } }
            var byIndex: [Int: [Entry]] = [:]
            for await (index, entries) in group { byIndex[index] = entries }
            return sources.indices.flatMap { byIndex[$0] ?? [] }
        }
    }

    /// Today's deck.
    static func build() async -> [Entry] {
        let seed = BrowseSeed.daily()
        guard BrowseTMDB.hasKey else {
            var sources: [Source] = [
                { label((try? await CinemetaClient.top(.movie)) ?? [], "Trending", "cinemeta_top_movies") },
                { label((try? await CinemetaClient.top(.series)) ?? [], "Series", "cinemeta_top_series") },
            ]
            for genre in ["Drama", "Comedy", "Action", "Crime", "Sci-Fi", "Thriller"] {
                sources.append { label((try? await CinemetaClient.top(.movie, genre: genre)) ?? [], genre, "cinemeta_genre_\(genre)") }
            }
            return finalize(await run(sources), seed: seed)
        }
        let tmdb = TMDBClient.shared
        var sources: [Source] = [
            { label((try? await tmdb.trending(.movie, window: .week, page: 1).items) ?? [], "Trending", "trending_movies") },
            { label((try? await tmdb.trending(.movie, window: .week, page: 2).items) ?? [], "Trending", "trending_movies") },
            { label((try? await tmdb.trending(.tv, window: .week, page: 1).items) ?? [], "Trending", "trending_series") },
            { label((try? await tmdb.movies(.topRated, page: 1).items) ?? [], "Top Rated", "top_rated_movies") },
            { label((try? await tmdb.movies(.topRated, page: 2).items) ?? [], "Top Rated", "top_rated_movies") },
            { label((try? await tmdb.movies(.topRated, page: 3).items) ?? [], "Top Rated", "top_rated_movies") },
            { label((try? await tmdb.movies(.popular, page: 1).items) ?? [], "Trending", "popular_movies") },
            { label((try? await tmdb.shows(.topRated, page: 1).items) ?? [], "Series", "top_rated_series") },
            { label((try? await tmdb.shows(.topRated, page: 2).items) ?? [], "Series", "top_rated_series") },
            discover(hiddenGems, page: 1, "Hidden Gem", "hidden_gems"),
            discover(hiddenGems, page: 2, "Hidden Gem", "hidden_gems"),
            discover(["vote_average.gte": "8.0", "vote_count.gte": "1000", "with_runtime.gte": "70", "sort_by": "vote_average.desc"], "Acclaimed", "acclaimed"),
            discover(["primary_release_date.lte": "1999-12-31", "vote_average.gte": "7.4", "vote_count.gte": "300", "vote_count.lte": "5000",
                      "with_runtime.gte": "70", "sort_by": "vote_average.desc"], "Cult Classic", "cult_classics"),
        ]
        for genre in BrowseSeed.pick(BrowseGenres.movie.map(\.name), 4, seed: seed) {
            sources.append(discover(genreParameters(genre), genre, "genre_\(genre)"))
        }
        for decade in BrowseSeed.pick(BrowseGenres.decades, 3, seed: seed + 1) {
            sources.append(discover(decadeParameters(decade.from, decade.to), "From the \(decade.label)", "decade_\(decade.label)"))
        }
        for language in BrowseSeed.pick(BrowseGenres.languages, 2, seed: seed + 2) {
            sources.append(discover(["with_original_language": language.code, "vote_average.gte": "6.8", "vote_count.gte": "100",
                                     "with_runtime.gte": "70", "sort_by": "vote_average.desc"], language.label, "lang_\(language.code)"))
        }
        return finalize(await run(sources), seed: seed)
    }

    /// More cards once the deck runs low (TMDB only; Cinemeta's deck is finite).
    static func extend(page: Int) async -> [Entry] {
        guard BrowseTMDB.hasKey else { return [] }
        let seed = BrowseSeed.daily() + page
        let tmdb = TMDBClient.shared
        var sources: [Source] = [
            { label((try? await tmdb.trending(.movie, window: .week, page: page).items) ?? [], "Trending", "trending_movies") },
            { label((try? await tmdb.trending(.tv, window: .week, page: page).items) ?? [], "Trending", "trending_series") },
            { label((try? await tmdb.movies(.popular, page: page).items) ?? [], "Trending", "popular_movies") },
            { label((try? await tmdb.movies(.topRated, page: page + 2).items) ?? [], "Top Rated", "top_rated_movies") },
            { label((try? await tmdb.shows(.topRated, page: page + 2).items) ?? [], "Series", "top_rated_series") },
        ]
        for genre in BrowseSeed.pick(BrowseGenres.movie.map(\.name), 3, seed: seed) {
            sources.append(discover(genreParameters(genre), page: page, genre, "genre_\(genre)"))
        }
        for decade in BrowseSeed.pick(BrowseGenres.decades, 2, seed: seed + 1) {
            sources.append(discover(decadeParameters(decade.from, decade.to), page: page, "From the \(decade.label)", "decade_\(decade.label)"))
        }
        return finalize(await run(sources), seed: seed)
    }

    /// Unique cards with a poster, shuffled for the day and dealt round-robin across sources so no source clusters.
    private static func finalize(_ entries: [Entry], seed: Int) -> [Entry] {
        var seen = Set<String>()
        let unique = entries.filter { $0.item.poster != nil && seen.insert($0.item.id).inserted }
        var order: [String] = []
        var buckets: [String: [Entry]] = [:]
        for entry in BrowseSeed.shuffled(unique, seed: seed) {
            if buckets[entry.category] == nil { order.append(entry.category) }
            buckets[entry.category, default: []].append(entry)
        }
        var out: [Entry] = []
        var index = 0
        while out.count < unique.count {
            for category in order {
                if let bucket = buckets[category], index < bucket.count { out.append(bucket[index]) }
            }
            index += 1
        }
        return out
    }

    // MARK: Skipped cards

    /// Ids skipped in the queue and the time each may come back.
    @MainActor static func snoozed(now: Date = Date()) -> Set<String> {
        Set(AppSettings.shared[.browseQueueSnoozed].filter { $0.value > now.timeIntervalSince1970 }.keys)
    }

    @MainActor static func snooze(_ item: MediaItem, now: Date = Date()) {
        var map = AppSettings.shared[.browseQueueSnoozed].filter { $0.value > now.timeIntervalSince1970 }
        map[item.id.lowercased()] = now.addingTimeInterval(snoozeDuration).timeIntervalSince1970
        // UserDefaults is small on tvOS: keep only the most recent skips.
        if map.count > 400 {
            map = Dictionary(uniqueKeysWithValues: map.sorted { $0.value > $1.value }.prefix(400).map { ($0.key, $0.value) })
        }
        AppSettings.shared[.browseQueueSnoozed] = map
    }

    /// Drops saved, watched and snoozed titles, then shuffles (each visit deals a different order).
    @MainActor static func playable(_ entries: [Entry]) -> [Entry] {
        let owned = BrowseSeenSet.libraryAndWatched()
        let skipped = snoozed()
        return entries.filter { !owned.contains($0.item) && !skipped.contains($0.item.id.lowercased()) }.shuffled()
    }
}

extension SettingKey where Value == [String: Double] {
    static let browseQueueSnoozed = SettingKey("browse.queueSnoozed", default: [:])
}
