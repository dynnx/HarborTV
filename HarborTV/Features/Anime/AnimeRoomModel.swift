import SwiftUI
import Observation

/// State of the Anime room: hero, Top Picks and the rails, each loaded when it scrolls into view.
@MainActor
@Observable
final class AnimeRoomModel {
    static let shared = AnimeRoomModel()

    struct RailState {
        var items: [MediaItem] = []
        var page = 0
        var hasMore = true
        var isLoading = false
        var failed = false
    }

    /// The numbered rail shown right under Continue Watching.
    static let rankedRail = AnimeRail.rail("top-tv") ?? AnimeRail.specs[3]
    /// Every other rail in room order. "Top Airing" is not drawn: it seeds the hero and Top Picks.
    static let order: [AnimeRail] = AnimeRail.all.filter { $0.id != AnimeRail.topPicksRailID && $0.id != rankedRail.id }
    private static let staleAfter: TimeInterval = 3 * 3600

    private(set) var hero = AnimeHeroSelection.empty
    private(set) var slides: [MediaItem] = []
    private(set) var heroLoaded = false
    private(set) var topPicks: [MediaItem] = []
    private(set) var topPicksLoading = false
    private(set) var rails: [String: RailState] = [:]
    /// What each rail draws: filtered, franchise-deduplicated and ranked.
    private(set) var display: [String: [MediaItem]] = [:]

    @ObservationIgnored private var badges: [String: String?] = [:]
    @ObservationIgnored private var seed = Int.random(in: 0..<0x7fff_ffff)
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var topPicksTask: Task<Void, Never>?
    @ObservationIgnored private var genreTask: Task<Void, Never>?
    @ObservationIgnored private var winnersResolved = false

    private init() {
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    // MARK: Lifecycle

    /// Called whenever the room appears: loads once, retries rails that failed and starts over when the data is hours old.
    func start() {
        if let loadedAt, Date().timeIntervalSince(loadedAt) > Self.staleAfter { reset() }
        guard loadedAt == nil else {
            for (id, state) in rails where state.failed && state.page == 0 { rails[id] = nil }
            return
        }
        loadedAt = Date()
        topPicks = AnimeTopPicks.cached(watchedIDs: pickExclusions.ids, watchedTitles: pickExclusions.titles)
        let generation = generation
        Task {
            await loadHero(generation)
            request(Self.rankedRail)
            reloadTopPicks()
        }
    }

    func reload() {
        reset()
        start()
    }

    private func reset() {
        generation += 1
        topPicksTask?.cancel()
        genreTask?.cancel()
        loadedAt = nil
        hero = .empty
        slides = []
        heroLoaded = false
        topPicks = []
        topPicksLoading = false
        rails = [:]
        display = [:]
        badges = [:]
        seed = Int.random(in: 0..<0x7fff_ffff)
    }

    /// Nothing could be loaded at all (no connection, or MAL and AniList both down).
    var isUnreachable: Bool {
        heroLoaded && slides.isEmpty && topPicks.isEmpty && !topPicksLoading
            && !rails.isEmpty && rails.values.allSatisfy { $0.failed && $0.items.isEmpty }
    }

    /// Rails that are still worth a slot: not yet requested, loading, or with something to show.
    var visibleRails: [AnimeRail] {
        Self.order.filter { rail in
            guard let state = rails[rail.id] else { return true }
            if state.page == 0 { return state.isLoading }
            return !(display[rail.id] ?? []).isEmpty
        }
    }

    // MARK: Hero

    private func loadHero(_ generation: Int) async {
        let watched = AnimeLibraryBridge.watchedIDs
        var selection = await AnimeHero.load(watchedIDs: watched, seed: seed)
        if selection.slides.count < 3 {
            // Harbor's hosted list is unreachable: build the hero from the room's own rails.
            for id in AnimeRail.heroRailIDs.sorted() {
                if let rail = AnimeRail.rail(id) { await loadPage(rail) }
            }
            await loadPage(.anilistTrending)
            guard generation == self.generation else { return }
            var loaded: [String: [MediaItem]] = [:]
            for id in AnimeRail.heroRailIDs { loaded[id] = rails[id]?.items ?? [] }
            let built = await AnimeHero.load(rails: loaded, anilistTrending: rails[AnimeRail.anilistTrending.id]?.items ?? [],
                                             watchedIDs: watched, seed: seed)
            if built.slides.count > selection.slides.count { selection = built }
        }
        guard generation == self.generation else { return }
        hero = selection
        slides = selection.ordered
        heroLoaded = true
    }

    // MARK: Top Picks

    private var pickExclusions: (ids: Set<String>, titles: Set<String>) {
        let history = AnimeLibraryBridge.animeHistory
        let saved = LibraryStore.shared.watchlist.filter(\.isAnimeID)
        return (Set(history.map(\.item.id) + saved.map(\.id)), Set(history.map { AnimeTopPicks.titleKey($0.item.title) }))
    }

    func reloadTopPicks() {
        topPicksTask?.cancel()
        let generation = generation
        let history = AnimeLibraryBridge.animeHistory
        let exclusions = pickExclusions
        var input = AnimeTopPicksInput()
        input.finished = history.filter(\.isWatched).map(\.item)
        input.continueWatching = AnimeLibraryBridge.continueWatching.map(\.item)
        input.hero = slides
        input.watchedIDs = exclusions.ids
        input.watchedTitles = exclusions.titles
        let recent = history.prefix(4).map(\.item)
        topPicksLoading = true
        topPicksTask = Task {
            input.recommendations = recent.isEmpty ? [] : await AnimeTopPicks.recommendations(from: recent)
            let picks = await AnimeTopPicks.load(input)
            guard !Task.isCancelled, generation == self.generation else { return }
            topPicksLoading = false
            if !picks.isEmpty || topPicks.isEmpty { topPicks = picks }
            rebuild()
        }
    }

    var favoriteGenres: [Int] { AppSettings.shared[.animeFavoriteGenres] }

    /// The "tune picks" filter: toggles a favourite genre and rebuilds Top Picks once the viewer stops choosing.
    func toggleGenre(_ id: Int) {
        var genres = AppSettings.shared[.animeFavoriteGenres]
        if let index = genres.firstIndex(of: id) { genres.remove(at: index) } else { genres.append(id) }
        AppSettings.shared[.animeFavoriteGenres] = genres
        genreTask?.cancel()
        genreTask = Task {
            try? await Task.sleep(for: .milliseconds(1400))
            if !Task.isCancelled { reloadTopPicks() }
        }
    }

    // MARK: Rails

    /// Loads a rail's first page the first time its slot appears.
    func request(_ rail: AnimeRail) {
        guard rails[rail.id] == nil else { return }
        Task { await loadPage(rail) }
    }

    /// Appends the next page when the rail's last cards scroll into view.
    func loadMore(_ rail: AnimeRail) {
        guard let state = rails[rail.id], state.page > 0, state.hasMore, !state.isLoading else { return }
        Task { await loadPage(rail) }
    }

    private func loadPage(_ rail: AnimeRail) async {
        var state = rails[rail.id] ?? RailState()
        guard !state.isLoading, state.hasMore else { return }
        let generation = generation
        let page = state.page + 1
        state.isLoading = true
        state.failed = false
        rails[rail.id] = state
        do {
            let fetched = rail.id == AnimeRail.awards.id ? await awardItems() : try await AnimeCatalog.load(rail: rail, page: page)
            guard generation == self.generation else { return }
            var known = Set(state.items.map(\.id))
            state.items += fetched.filter { known.insert($0.id).inserted }
            state.page = page
            state.hasMore = AnimeCatalog.hasMore(rail: rail, page: page, pageCount: fetched.count, total: state.items.count)
        } catch {
            guard generation == self.generation else { return }
            state.failed = true
            if page > 1 { state.hasMore = false }
        }
        state.isLoading = false
        rails[rail.id] = state
        rebuild()
        if rail.id == AnimeRail.awards.id, state.page == 1 { hydrateAwardPosters(generation) }
    }

    private func rebuild() {
        let watched = AnimeLibraryBridge.watchedIDs
        let loaded = ([Self.rankedRail] + Self.order).compactMap { rail -> (rail: AnimeRail, items: [MediaItem])? in
            guard let state = rails[rail.id], state.page > 0 else { return nil }
            return (rail, state.items.filter { !AnimeCatalog.isFiltered($0, watchedIDs: watched) })
        }
        var out: [String: [MediaItem]] = [:]
        for (rail, items) in AnimeCatalog.deduplicated(loaded, topPicks: topPicks) {
            out[rail.id] = AnimeCatalog.ranked(items, rail: rail)
        }
        display = out
    }

    /// The paged grid behind a rail's "See all" card.
    func gridSpec(_ rail: AnimeRail) -> GridSpec {
        GridSpec(id: "anime-rail-\(rail.id)", title: rail.title) { page in
            if rail.id == AnimeRail.awards.id {
                return page == 1 ? AnimeRoomModel.shared.rails[rail.id]?.items ?? [] : []
            }
            guard page <= AnimeRail.maxPages, rail.isPaged || page == 1 else { return [] }
            let items = try await AnimeCatalog.load(rail: rail, page: page)
            return AnimeCatalog.deduplicated([(rail: rail, items: items)]).first?.items ?? items
        }
    }

    // MARK: Awards

    /// "CR 2024" for a winner's card.
    func badge(for item: MediaItem) -> String? {
        if let hit = badges[item.id] { return hit }
        let value = AnimeAwards.topAward(for: item).map { "\($0.source.shortName) \($0.year)" }
        badges[item.id] = .some(value)
        return value
    }

    private func awardItems() async -> [MediaItem] {
        let loaded = AnimeRail.specs.compactMap { rails[$0.id]?.items }
        let winners = await AnimeAwards.winners()
        return AnimeAwards.mergeWinners(rails: loaded, winners: winners)
    }

    /// Bundled winners arrive as id and title only: fetch their posters a few at a time, then look up the winners
    /// that have no bundled id once the room has been idle for a while.
    private func hydrateAwardPosters(_ generation: Int) {
        Task {
            let id = AnimeRail.awards.id
            let missing = (rails[id]?.items ?? []).filter { $0.poster == nil && $0.kitsuID != nil }.prefix(60)
            for chunk in stride(from: 0, to: missing.count, by: 6).map({ Array(missing.dropFirst($0).prefix(6)) }) {
                let hydrated = await withTaskGroup(of: (String, MediaItem?).self) { group -> [String: MediaItem] in
                    for item in chunk {
                        group.addTask { (item.id, await KitsuClient.anime(item.kitsuID ?? 0)?.mediaItem) }
                    }
                    var out: [String: MediaItem] = [:]
                    for await (key, value) in group { if let value { out[key] = value } }
                    return out
                }
                guard generation == self.generation, var state = rails[id] else { return }
                for index in state.items.indices {
                    guard let fresh = hydrated[state.items[index].id] else { continue }
                    state.items[index].poster = fresh.poster
                    state.items[index].year = state.items[index].year ?? fresh.year
                    state.items[index].rating = state.items[index].rating ?? fresh.rating
                }
                rails[id] = state
                rebuild()
            }
            guard !winnersResolved else { return }
            winnersResolved = true
            try? await Task.sleep(for: .seconds(20))
            guard generation == self.generation, await AnimeAwards.resolveMissingWinners() > 0, var state = rails[id] else { return }
            let merged = await awardItems()
            var known = Set(state.items.map(\.id))
            state.items += merged.filter { known.insert($0.id).inserted }
            rails[id] = state
            rebuild()
        }
    }
}
