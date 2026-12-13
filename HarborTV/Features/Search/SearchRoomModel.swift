import Foundation
import Observation

extension SettingKey where Value == [String] {
    /// Recent searches of this profile, newest first (upstream keeps 8).
    static let searchRecent = SettingKey("search.recent", default: [])
}

/// A genre shortcut on the idle search screen.
struct SearchGenreShortcut: Identifiable, Hashable {
    /// TMDB movie genre id.
    let id: Int
    let name: String
    let symbol: String

    static let all: [SearchGenreShortcut] = [
        .init(id: 28, name: "Action", symbol: "bolt.fill"),
        .init(id: 12, name: "Adventure", symbol: "map.fill"),
        .init(id: 16, name: "Animation", symbol: "paintpalette.fill"),
        .init(id: 35, name: "Comedy", symbol: "face.smiling.fill"),
        .init(id: 80, name: "Crime", symbol: "magnifyingglass"),
        .init(id: 99, name: "Documentary", symbol: "globe.europe.africa.fill"),
        .init(id: 18, name: "Drama", symbol: "theatermasks.fill"),
        .init(id: 10751, name: "Family", symbol: "figure.2.and.child.holdinghands"),
        .init(id: 14, name: "Fantasy", symbol: "wand.and.stars"),
        .init(id: 36, name: "History", symbol: "building.columns.fill"),
        .init(id: 27, name: "Horror", symbol: "moon.fill"),
        .init(id: 10402, name: "Music", symbol: "music.note"),
        .init(id: 9648, name: "Mystery", symbol: "questionmark.circle.fill"),
        .init(id: 10749, name: "Romance", symbol: "heart.fill"),
        .init(id: 878, name: "Sci-Fi", symbol: "sparkles"),
        .init(id: 53, name: "Thriller", symbol: "eye.fill"),
        .init(id: 10752, name: "War", symbol: "shield.fill"),
        .init(id: 37, name: "Western", symbol: "sun.dust.fill"),
    ]
}

/// Search across every source Harbor has. One query runs at a time: typing debounces, a new query cancels the
/// previous one, and each source publishes its row as soon as it answers.
@MainActor
@Observable
final class SearchRoomModel {
    enum Phase: Equatable { case idle, searching, settled }
    enum Source: Hashable { case titles, anime, addons, channels }

    struct AddonRail: Identifiable {
        let id: String
        let title: String
        let items: [MediaItem]
    }

    static let maxRecent = 8
    /// Upstream debounces 180 ms behind a hardware keyboard; remote and dictation input lands slower and in bursts.
    static let debounce: Duration = .milliseconds(350)

    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }

    private(set) var phase: Phase = .idle
    /// The query the rows on screen belong to.
    private(set) var shownQuery = ""
    private(set) var top: [MediaItem] = []
    private(set) var movies: [MediaItem] = []
    private(set) var shows: [MediaItem] = []
    private(set) var anime: [MediaItem] = []
    private(set) var people: [Credit] = []
    private(set) var addonRails: [AddonRail] = []
    private(set) var channels: [IPTVChannel] = []
    private(set) var peopleFirst = false
    /// TMDB has a key but did not answer; the title rows came from Cinemeta instead.
    private(set) var tmdbUnavailable = false
    private(set) var pending: Set<Source> = []

    private(set) var recent: [String] = AppSettings.shared[.searchRecent]
    private(set) var trending: [MediaItem] = []
    private(set) var trendingLoaded = false
    private(set) var kidMode = ParentalGate.isActive
    private(set) var hasTMDB = MetadataService.hasTMDB

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var shownGeneration = 0
    @ObservationIgnored private var titleAnswer = SearchTitleAnswer()
    @ObservationIgnored private var rawAnime: [MediaItem] = []
    @ObservationIgnored private var rawGroups: [AddonSearchGroup] = []
    @ObservationIgnored private var idleKey = ""

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isIdle: Bool { trimmedQuery.isEmpty }
    var isSearching: Bool { phase == .searching }
    /// True while the rows on screen still belong to an earlier query.
    var isStale: Bool { shownQuery != trimmedQuery }
    var hasResults: Bool {
        !(movies.isEmpty && shows.isEmpty && anime.isEmpty && people.isEmpty && addonRails.isEmpty && channels.isEmpty)
    }

    /// Distinct things found, not cards drawn: a film carried by five addons counts once.
    var resultCount: Int {
        var deduper = SearchDeduper()
        let titles = deduper.unique(movies + shows + anime + addonRails.flatMap(\.items)).count
        return titles + people.count + channels.count
    }

    var genreShortcuts: [SearchGenreShortcut] {
        if kidMode { return [] }
        if hasTMDB { return SearchGenreShortcut.all }
        let known = Set(CinemetaClient.genres)
        return SearchGenreShortcut.all.filter { known.contains($0.name) }
    }

    /// Completions under the keyboard: matching recent searches, then matching trending titles.
    var suggestions: [String] {
        let wanted = SearchText.key(trimmedQuery)
        var seen = Set<String>()
        let pool = recent + trending.map(\.title)
        return pool.filter { text in
            let key = SearchText.key(text)
            guard !key.isEmpty, key != wanted, wanted.isEmpty || key.contains(wanted) else { return false }
            return seen.insert(key).inserted
        }
        .prefix(8).map { $0 }
    }

    // MARK: Query lifecycle

    private func queryChanged() {
        task?.cancel()
        generation += 1
        let token = generation
        let text = trimmedQuery
        guard !text.isEmpty else {
            reset()
            phase = .idle
            return
        }
        guard text != shownQuery || phase != .settled else { return }
        phase = .searching
        task = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled, let self else { return }
            await self.run(text, token: token)
        }
    }

    /// Runs the current query again (addons or keys changed, or "Try again").
    func retry() {
        let text = trimmedQuery
        guard !text.isEmpty else { return }
        task?.cancel()
        generation += 1
        let token = generation
        phase = .searching
        task = Task { [weak self] in await self?.run(text, token: token) }
    }

    private func reset() {
        shownQuery = ""
        shownGeneration = generation
        titleAnswer = SearchTitleAnswer()
        rawAnime = []
        rawGroups = []
        channels = []
        tmdbUnavailable = false
        pending = []
        rebuild(query: "")
    }

    private func run(_ text: String, token: Int) async {
        kidMode = ParentalGate.isActive
        hasTMDB = MetadataService.hasTMDB
        let kid = kidMode
        let useTMDB = hasTMDB
        let hidden = Set(AppSettings.shared[.hiddenRooms])
        // A kid profile searches kid-safe titles only: no anime, addon catalogs, people or live channels.
        let wantsAnime = !kid && !hidden.contains(RoomID.anime.rawValue)
        let wantsAddons = !kid
        let wantsChannels = !kid && !hidden.contains(RoomID.live.rawValue) && IPTVStore.shared.hasPlaylists
            && text.count >= SearchSources.minimumLength
        if wantsChannels { IPTVStore.shared.start() }

        var sources: Set<Source> = [.titles]
        if wantsAnime { sources.insert(.anime) }
        if wantsAddons { sources.insert(.addons) }
        if wantsChannels { sources.insert(.channels) }
        pending = sources

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                var failed = false
                var answer = SearchTitleAnswer()
                if useTMDB {
                    let result = await SearchSources.withDeadline(fallback: SearchTitleAnswer?.none) {
                        try? await SearchSources.tmdb(text, kidSafe: kid)
                    }
                    if let result { answer = result } else { failed = true }
                }
                if !useTMDB || failed {
                    answer = await SearchSources.withDeadline(fallback: SearchTitleAnswer()) {
                        await SearchSources.cinemeta(text, kidSafe: kid)
                    }
                }
                let (titles, tmdbFailed) = (answer, failed)
                await self?.receive(token: token, query: text, source: .titles) { model in
                    model.titleAnswer = titles
                    model.tmdbUnavailable = tmdbFailed
                }
            }
            if wantsAnime {
                group.addTask { [weak self] in
                    let items = await SearchSources.withDeadline(fallback: [MediaItem]()) { await SearchSources.anime(text) }
                    await self?.receive(token: token, query: text, source: .anime) { $0.rawAnime = items }
                }
            }
            if wantsAddons {
                group.addTask { [weak self] in
                    let groups = await SearchSources.withDeadline(12, fallback: [AddonSearchGroup]()) {
                        await AddonClient.search(query: text)
                    }
                    await self?.receive(token: token, query: text, source: .addons) { $0.rawGroups = groups }
                }
            }
            if wantsChannels {
                group.addTask { [weak self] in
                    let found = await IPTVStore.shared.search(text, limit: SearchSources.channelLimit * 4)
                    var urls = Set<String>()
                    let unique = found.filter { urls.insert($0.url).inserted }.prefix(SearchSources.channelLimit)
                    await self?.receive(token: token, query: text, source: .channels) { $0.channels = Array(unique) }
                }
            }
        }
        guard token == generation, !Task.isCancelled else { return }
        if shownGeneration != token {
            // Nothing answered at all: show this query's (empty) state rather than the previous query's rows.
            receive(token: token, query: text, source: .titles) { _ in }
        }
        pending = []
        phase = .settled
    }

    /// Applies one source's answer, unless a newer query has started since. The first answer of a new query
    /// replaces everything the previous query left on screen.
    private func receive(token: Int, query: String, source: Source, _ apply: @MainActor @Sendable (SearchRoomModel) -> Void) {
        guard token == generation else { return }
        if shownGeneration != token {
            shownGeneration = token
            titleAnswer = SearchTitleAnswer()
            rawAnime = []
            rawGroups = []
            channels = []
            tmdbUnavailable = false
        }
        apply(self)
        pending.remove(source)
        shownQuery = query
        rebuild(query: query)
    }

    /// Derives the rows from the raw answers: dedupes across sources and ranks the top results.
    private func rebuild(query: String) {
        var deduper = SearchDeduper()
        movies = deduper.unique(ParentalGate.filter(titleAnswer.movies))
        shows = deduper.unique(ParentalGate.filter(titleAnswer.shows))
        // A show TMDB already lists stays in Shows; Anime keeps what only Kitsu knows plus its own entries by id.
        var animeSeen = SearchDeduper()
        anime = animeSeen.unique(rawAnime)
        anime.forEach { deduper.insert($0) }
        people = kidMode ? [] : titleAnswer.people

        let adultAllowed = ParentalGate.includeAdult
        addonRails = rawGroups.compactMap { group in
            guard adultAllowed || group.addon.manifest.behaviorHints?.adult != true else { return nil }
            // Each rail is checked against the fused rows above, not against other addons, so every addon
            // still shows what only it carries under its own name.
            var local = SearchDeduper()
            let items = ParentalGate.filter(group.items).filter { !deduper.contains($0) && local.insert($0) }
            return items.isEmpty ? nil : AddonRail(id: group.id, title: group.title, items: items)
        }

        let ranked = SearchSources.topResults(query: query, movies: movies, shows: shows, anime: anime,
                                              popularity: titleAnswer.popularity)
        // With only a few titles the rows below already are the top results.
        top = movies.count + shows.count + anime.count >= 4 ? ranked : []
        peopleFirst = SearchSources.queryNamesPerson(query, people: people, topTitle: ranked.first)
    }

    // MARK: Recent searches

    /// Remembers the current query. Called when a result is opened or the search is submitted.
    func commit() {
        let text = trimmedQuery
        guard !text.isEmpty else { return }
        recent = Array(([text] + recent.filter { $0.lowercased() != text.lowercased() }).prefix(Self.maxRecent))
        AppSettings.shared[.searchRecent] = recent
    }

    func removeRecent(_ text: String) {
        recent.removeAll { $0 == text }
        AppSettings.shared[.searchRecent] = recent
    }

    func clearRecent() {
        recent = []
        AppSettings.shared[.searchRecent] = []
    }

    // MARK: Idle content

    /// Loads "Trending now" for the idle screen; reloads when the profile or the TMDB key changed.
    func loadIdle() async {
        kidMode = ParentalGate.isActive
        hasTMDB = MetadataService.hasTMDB
        let key = "\(AppSettings.shared.activeProfileID)|\(hasTMDB)|\(kidMode)"
        guard key != idleKey || !trendingLoaded else { return }
        idleKey = key
        let kid = kidMode
        let useTMDB = hasTMDB
        var items: [MediaItem] = []
        if kid {
            if useTMDB, let spec = KidsCatalog.rails.first {
                items = (try? await KidsCatalog.page(spec, page: 1)) ?? []
            } else {
                items = await KidsCatalog.cinemetaRail(genre: "Animation")
            }
        } else {
            if useTMDB { items = (try? await TMDBClient.shared.trending(.all, window: .day).items) ?? [] }
            if items.isEmpty {
                async let movies = (try? CinemetaClient.top(.movie)) ?? []
                async let shows = (try? CinemetaClient.top(.series)) ?? []
                let (m, s) = await (movies, shows)
                for index in 0..<max(m.count, s.count) {
                    if index < m.count { items.append(m[index]) }
                    if index < s.count { items.append(s[index]) }
                }
            }
        }
        guard key == idleKey else { return }
        var deduper = SearchDeduper()
        trending = Array(deduper.unique(items.filter { $0.poster != nil }).prefix(24))
        trendingLoaded = true
    }

    /// The profile changed under the room: reload its recent searches and drop the old profile's results.
    func profileChanged() {
        recent = AppSettings.shared[.searchRecent]
        trendingLoaded = false
        query = ""
        reset()
        Task { await loadIdle() }
    }

    /// Addons, the session or an API key changed: refresh what is on screen.
    func sourcesChanged() {
        Task { await loadIdle() }
        retry()
    }
}
