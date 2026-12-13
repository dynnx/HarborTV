import Foundation

/// One release on the calendar: a movie's release day or an episode's air day.
struct CalendarEntry: Hashable, Identifiable {
    var id: String
    /// Local calendar day, "yyyy-MM-dd".
    var day: String
    /// Local midnight of `day`.
    var date: Date
    /// The exact air time when the source knows it.
    var airsAt: Date?
    /// The movie or the show.
    var item: MediaItem
    /// "S02E05 · The Title", "Premiere", or nil for a movie.
    var episodeLabel: String?
    var season: Int?
    var episode: Int?
    var isAnime: Bool = false
    var source: CalendarSource
}

/// Where calendar entries come from (upstream `calendarSource`).
enum CalendarSource: String, Codable, CaseIterable, Hashable {
    /// TMDB: popular movies releasing and shows premiering in the month (needs a TMDB key).
    case releases
    /// The user's library: next episodes and movie releases of saved titles.
    case library
    /// The user's Trakt calendar (shows they watch, movies on their lists).
    case trakt
    /// Trakt's most anticipated premieres.
    case anticipated
    /// The user's Simkl plan-to-watch and watching lists.
    case simkl

    var title: String {
        switch self {
        case .releases: return "Releases"
        case .library: return "My Library"
        case .trakt: return "Trakt"
        case .anticipated: return "Anticipated"
        case .simkl: return "Simkl"
        }
    }
}

/// Release calendar data. Results are cached in memory for 30 minutes per source and month.
enum CalendarService {
    /// Trakt's calendar only reaches this many months ahead (upstream TRAKT_MAX_FORWARD_MONTHS).
    static let traktMaxForwardMonths = 6

    /// Entries of one month (`month` is 1…12), sorted by day. `library` is used by the `.library` source.
    static func entries(year: Int, month: Int, source: CalendarSource, library: [MediaItem] = []) async -> [CalendarEntry] {
        let libraryKey = source == .library ? ":\(library.count):\(library.first?.id ?? ""):\(library.last?.id ?? "")" : ""
        let key = "\(source.rawValue):\(year)-\(month):\(AppSettings.shared.activeProfileID)\(libraryKey)"
        if let hit = await CalendarCache.shared.get(key) { return hit }
        let window = CalendarWindow(year: year, month: month)
        let found: [CalendarEntry]
        switch source {
        case .releases: found = await releases(window)
        case .library: found = await saved(library, window, source: .library)
        case .trakt: found = await trakt(window)
        case .anticipated: found = await anticipated(window)
        case .simkl:
            async let planned = SimklService.shared.watchlistSkeletons()
            async let watching = SimklService.shared.watchingSkeletons()
            found = await saved(planned + watching, window, source: .simkl)
        }
        let sorted = found.sorted { $0.day != $1.day ? $0.day < $1.day : ($0.airsAt ?? $0.date) < ($1.airsAt ?? $1.date) }
        if !sorted.isEmpty { await CalendarCache.shared.set(key, sorted) }
        return sorted
    }

    /// Several sources merged; an entry reported by more than one source appears once.
    static func entries(year: Int, month: Int, sources: [CalendarSource], library: [MediaItem] = []) async -> [CalendarEntry] {
        var seen = Set<String>()
        var out: [CalendarEntry] = []
        for source in sources {
            for entry in await entries(year: year, month: month, source: source, library: library) where seen.insert(entry.id).inserted {
                out.append(entry)
            }
        }
        return out.sorted { $0.day != $1.day ? $0.day < $1.day : ($0.airsAt ?? $0.date) < ($1.airsAt ?? $1.date) }
    }

    static func byDay(_ entries: [CalendarEntry]) -> [String: [CalendarEntry]] { Dictionary(grouping: entries, by: { $0.day }) }

    static func clearCache() async { await CalendarCache.shared.clear() }

    fileprivate static func label(season: Int, episode: Int, title: String?) -> String {
        let code = String(format: "S%02dE%02d", season, episode)
        return title?.nilIfEmpty.map { "\(code) · \($0)" } ?? code
    }

    fileprivate static func isAnimation(_ genres: [String]) -> Bool {
        genres.contains { ["animation", "anime"].contains($0.lowercased()) }
    }

    // MARK: TMDB releases

    private static func releases(_ window: CalendarWindow) async -> [CalendarEntry] {
        guard IntegrationTMDB.hasKey else { return [] }
        let region = AppSettings.shared[.region]
        @Sendable func movies(_ page: Int) async -> [JSONValue] {
            var pairs = [("primary_release_date.gte", window.start), ("primary_release_date.lte", window.end), ("sort_by", "popularity.desc"),
                         ("include_adult", "false"), ("with_runtime.gte", "30"), ("page", String(page))]
            if !region.isEmpty { pairs.append(("region", region)) }
            return await IntegrationTMDB.get("discover/movie", pairs)?["results"]?.array ?? []
        }
        @Sendable func shows(_ page: Int) async -> [JSONValue] {
            await IntegrationTMDB.get("discover/tv", [("first_air_date.gte", window.start), ("first_air_date.lte", window.end),
                                                      ("sort_by", "popularity.desc"), ("include_adult", "false"), ("page", String(page))])?["results"]?.array ?? []
        }
        async let m1 = movies(1), m2 = movies(2), t1 = shows(1), t2 = shows(2)
        async let upcoming = IntegrationTMDB.get("movie/upcoming", region.isEmpty ? [("page", "1")] : [("page", "1"), ("region", region)])?["results"]?.array ?? []
        func isAnime(_ row: JSONValue) -> Bool {
            let animation = row["genre_ids"]?.array?.contains { $0.int == IntegrationTMDB.animationGenre } ?? false
            let japanese = row["original_language"]?.string == "ja" || (row["origin_country"]?.array?.contains { $0.string == "JP" } ?? false)
            return animation && japanese
        }
        var out: [CalendarEntry] = []
        var seen = Set<String>()
        func add(_ rows: [JSONValue], type: MediaType, dateKey: String, premiere: Bool) {
            for row in rows {
                guard let id = row["id"]?.int, let day = row[dateKey]?.string.map({ String($0.prefix(10)) }), window.contains(day),
                      let date = IntegrationDates.parse(day), seen.insert("\(type.rawValue):\(id)").inserted else { continue }
                var item = MediaItem(id: "tmdb:\(id)", type: type, title: "Untitled", tmdbID: id)
                IntegrationTMDB.apply(row, to: &item)
                guard item.title != "Untitled" else { continue }
                out.append(CalendarEntry(id: "tmdb:\(type.tmdbKind):\(id)", day: day, date: date, item: item,
                                         episodeLabel: premiere ? "Premiere" : nil, isAnime: isAnime(row), source: .releases))
            }
        }
        await add(m1 + m2 + upcoming, type: .movie, dateKey: "release_date", premiere: false)
        await add(t1 + t2, type: .series, dateKey: "first_air_date", premiere: true)
        return out
    }

    // MARK: Saved titles (library, Simkl lists)

    private static func saved(_ items: [MediaItem], _ window: CalendarWindow, source: CalendarSource) async -> [CalendarEntry] {
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        let lists = await IntegrationHTTP.mapLimit(unique, limit: 6) { item in
            item.type.isEpisodic ? await seriesEntries(item, window, source: source) : await movieEntry(item, window, source: source).map { [$0] } ?? []
        }
        return lists.flatMap { $0 }
    }

    /// Upcoming episodes of a saved show: Cinemeta's episode list for an IMDb id, otherwise TMDB seasons.
    private static func seriesEntries(_ item: MediaItem, _ window: CalendarWindow, source: CalendarSource) async -> [CalendarEntry] {
        let identity = IntegrationIdentity(item: item)
        if let imdb = identity.imdb, let meta = await IntegrationCinemeta.meta(type: "series", imdb: imdb) {
            var show = item
            if show.poster == nil { IntegrationCinemeta.apply(meta, to: &show) }
            let anime = isAnimation(meta["genres"]?.array?.compactMap { $0.string } ?? [])
            let entries: [CalendarEntry] = (meta["videos"]?.array ?? []).compactMap { video in
                guard let local = IntegrationDates.localDay((video["released"] ?? video["firstAired"])?.string), window.contains(local.day),
                      let date = IntegrationDates.parse(local.day), let number = (video["episode"] ?? video["number"])?.int else { return nil }
                let season = video["season"]?.int ?? 0
                return CalendarEntry(id: "\(show.id):\(season):\(number)", day: local.day, date: date, airsAt: local.at, item: show,
                                     episodeLabel: label(season: season, episode: number, title: (video["name"] ?? video["title"])?.string),
                                     season: season, episode: number, isAnime: anime, source: source)
            }
            if !entries.isEmpty { return entries }
        }
        guard IntegrationTMDB.hasKey else { return [] }
        var tvID = identity.tmdb
        if tvID == nil, let imdb = identity.imdb { tvID = await IntegrationTMDB.find(imdb: imdb).tv }
        guard let tvID, let show = await IntegrationTMDB.get("tv/\(tvID)") else { return [] }
        // Only the seasons that can hold an episode in the window: the running one, the next one, and any starting in it.
        var seasons = Set<Int>()
        if let next = show["next_episode_to_air"]?["season_number"]?.int { seasons.insert(next) }
        if let last = show["last_episode_to_air"]?["season_number"]?.int { seasons.insert(last) }
        for season in show["seasons"]?.array ?? [] {
            if let number = season["season_number"]?.int, let aired = season["air_date"]?.string, window.contains(String(aired.prefix(10))) { seasons.insert(number) }
        }
        var titled = item
        if titled.poster == nil { IntegrationTMDB.apply(show, to: &titled) }
        let anime = show["genres"]?.array?.contains { $0["id"]?.int == IntegrationTMDB.animationGenre } ?? false
        var out: [CalendarEntry] = []
        for season in seasons.sorted() {
            guard let detail = await IntegrationTMDB.get("tv/\(tvID)/season/\(season)") else { continue }
            for episode in detail["episodes"]?.array ?? [] {
                guard let day = episode["air_date"]?.string.map({ String($0.prefix(10)) }), window.contains(day),
                      let date = IntegrationDates.parse(day), let number = episode["episode_number"]?.int else { continue }
                let seasonNumber = episode["season_number"]?.int ?? season
                out.append(CalendarEntry(id: "\(titled.id):\(seasonNumber):\(number)", day: day, date: date, item: titled,
                                         episodeLabel: label(season: seasonNumber, episode: number, title: episode["name"]?.string),
                                         season: seasonNumber, episode: number, isAnime: anime, source: source))
            }
        }
        return out
    }

    /// The release day of a saved movie: TMDB when a key is set, otherwise Cinemeta.
    private static func movieEntry(_ item: MediaItem, _ window: CalendarWindow, source: CalendarSource) async -> CalendarEntry? {
        let identity = IntegrationIdentity(item: item)
        if IntegrationTMDB.hasKey {
            var movieID = identity.tmdb
            if movieID == nil, let imdb = identity.imdb { movieID = await IntegrationTMDB.find(imdb: imdb).movie }
            if let movieID, let movie = await IntegrationTMDB.get("movie/\(movieID)") {
                guard let day = movie["release_date"]?.string.map({ String($0.prefix(10)) }), window.contains(day),
                      let date = IntegrationDates.parse(day) else { return nil }
                var titled = item
                if titled.poster == nil { IntegrationTMDB.apply(movie, to: &titled) }
                let anime = movie["genres"]?.array?.contains { $0["id"]?.int == IntegrationTMDB.animationGenre } ?? false
                return CalendarEntry(id: item.id, day: day, date: date, item: titled, isAnime: anime, source: source)
            }
        }
        guard let imdb = identity.imdb, let meta = await IntegrationCinemeta.meta(type: "movie", imdb: imdb),
              let day = (meta["released"] ?? meta["releaseDate"])?.string.map({ String($0.prefix(10)) }), window.contains(day),
              let date = IntegrationDates.parse(day) else { return nil }
        var titled = item
        if titled.poster == nil { IntegrationCinemeta.apply(meta, to: &titled) }
        return CalendarEntry(id: item.id, day: day, date: date, item: titled,
                             isAnime: isAnimation(meta["genres"]?.array?.compactMap { $0.string } ?? []), source: source)
    }

    // MARK: Trakt

    private static func trakt(_ window: CalendarWindow) async -> [CalendarEntry] {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.dateComponents([.year, .month], from: Date())
        let forward = (window.year - (today.year ?? window.year)) * 12 + (window.month - (today.month ?? window.month))
        guard forward >= 0, forward <= traktMaxForwardMonths else { return [] }
        let days = max(31, (forward + 1) * 31)
        async let episodeRows = TraktService.shared.upcomingEpisodes(days: days)
        async let movieRows = TraktService.shared.upcomingMovies(days: days)
        let episodes: [(TraktCalendarEpisode, day: String, at: Date?)] = await episodeRows.compactMap { episode in
            guard let local = IntegrationDates.localDay(episode.airDateISO), window.contains(local.day) else { return nil }
            return (episode, local.day, local.at)
        }
        let movies = await movieRows.filter { $0.contextDate.map { window.contains(IntegrationDates.dayString($0)) } ?? false }

        var shows: [String: MediaItem] = [:]
        var showOrder: [MediaItem] = []
        for (episode, _, _) in episodes {
            guard let key = episode.show.dedupeKey, shows[key] == nil, let item = episode.show.mediaItem else { continue }
            shows[key] = item
            showOrder.append(item)
        }
        for item in await IntegrationHydrator.hydrate(showOrder, requirePoster: false) {
            for key in [item.imdbID, item.tmdbID.map { "tmdb:\($0)" }].compactMap({ $0 }) where shows[key] != nil { shows[key] = item }
        }
        var out: [CalendarEntry] = []
        for (episode, day, at) in episodes {
            guard let key = episode.show.dedupeKey, let show = shows[key], let date = IntegrationDates.parse(day) else { continue }
            out.append(CalendarEntry(id: "\(show.id):\(episode.season):\(episode.number)", day: day, date: date, airsAt: at, item: show,
                                     episodeLabel: label(season: episode.season, episode: episode.number, title: episode.episodeTitle),
                                     season: episode.season, episode: episode.number, isAnime: isAnimation(show.genres), source: .trakt))
        }
        let hydrated = await IntegrationHydrator.hydrate(movies.compactMap { $0.mediaItem }, requirePoster: false)
        for (title, item) in zip(movies.filter { $0.mediaItem != nil }, hydrated) {
            guard let released = title.contextDate else { continue }
            let day = IntegrationDates.dayString(released)
            out.append(CalendarEntry(id: item.id, day: day, date: IntegrationDates.parse(day) ?? released, item: item,
                                     isAnime: isAnimation(item.genres), source: .trakt))
        }
        return out
    }

    private static func anticipated(_ window: CalendarWindow) async -> [CalendarEntry] {
        async let showRows = TraktService.shared.anticipatedShows()
        async let movieRows = TraktService.shared.anticipatedMovies()
        let titles = await (showRows + movieRows).filter { title in
            title.mediaItem != nil && (title.contextDate.map { window.contains(IntegrationDates.dayString($0)) } ?? false)
        }
        let hydrated = await IntegrationHydrator.hydrate(titles.compactMap { $0.mediaItem }, requirePoster: false)
        return zip(titles, hydrated).compactMap { title, item in
            guard let released = title.contextDate else { return nil }
            let day = IntegrationDates.dayString(released)
            let isShow = title.kind == .show
            return CalendarEntry(id: isShow ? "\(item.id):premiere" : item.id, day: day, date: IntegrationDates.parse(day) ?? released, item: item,
                                 episodeLabel: isShow ? "Premiere" : nil, isAnime: false, source: .anticipated)
        }
    }
}

/// The first and last day of a month as "yyyy-MM-dd" strings, which compare correctly as text.
struct CalendarWindow: Hashable {
    var year: Int
    /// 1…12
    var month: Int
    var start: String
    var end: String

    init(year: Int, month: Int) {
        self.year = year; self.month = month
        let calendar = Calendar(identifier: .gregorian)
        let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        start = String(format: "%04d-%02d-01", year, month)
        end = String(format: "%04d-%02d-%02d", year, month, days)
    }

    func contains(_ day: String) -> Bool { !day.isEmpty && day >= start && day <= end }
}

actor CalendarCache {
    static let shared = CalendarCache()
    private var values: [String: (at: Date, entries: [CalendarEntry])] = [:]
    /// Upstream CACHE_STALE_MS.
    private let maxAge: TimeInterval = 30 * 60

    func get(_ key: String) -> [CalendarEntry]? {
        guard let hit = values[key], Date().timeIntervalSince(hit.at) < maxAge else { return nil }
        return hit.entries
    }
    func set(_ key: String, _ entries: [CalendarEntry]) { values[key] = (Date(), entries) }
    func clear() { values.removeAll() }
}
