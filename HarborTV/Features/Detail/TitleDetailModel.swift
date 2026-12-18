import SwiftUI
import Observation

/// What the primary button of a title page plays.
enum DetailPlayTarget: Equatable {
    enum EpisodeKind { case first, resume, next }
    case movie
    case episode(Episode, EpisodeKind)
    /// An episodic title whose episode list is not known (yet).
    case pending

    var episode: Episode? { if case .episode(let episode, _) = self { return episode } else { return nil } }
}

/// A hint shown under the hero when the page could not be filled completely.
enum DetailNote: Equatable {
    case needsTMDBKey
    case failed(String)
}

/// State of one title page: the card's data at first, then the hydrated detail, seasons loaded on demand,
/// the episode the Play button aims at and the copies on the viewer's own servers.
@MainActor
@Observable
final class TitleDetailModel {
    let seed: MediaItem
    private(set) var item: MediaItem
    private(set) var detail: TitleDetail?
    private(set) var isLoading = true
    /// True once the episode list is as complete as it will get (always true for a movie after loading).
    private(set) var episodesSettled = false
    private(set) var note: DetailNote?

    private(set) var seasons: [TitleDetail.Season] = []
    private(set) var selectedSeason: Int?
    private(set) var episodesBySeason: [Int: [Episode]] = [:]
    private(set) var loadingSeasons: Set<Int> = []
    /// Every known episode in play order (seasons ascending, specials last).
    private(set) var allEpisodes: [Episode] = []
    /// IMDb score per episode, keyed "season:episode".
    private(set) var episodeRatings: [String: Double] = [:]

    private(set) var playTarget: DetailPlayTarget
    private(set) var allWatched = false
    private(set) var serverCopies: [MediaServerCopy] = []
    private(set) var serverCopiesEpisode: Episode?

    private(set) var recommendations: [MediaItem] = []
    private(set) var similar: [MediaItem] = []
    private(set) var collectionParts: [MediaItem] = []

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var enrichedSeasons: Set<Int> = []
    @ObservationIgnored private var episodesComplete = false
    @ObservationIgnored private var registeredIDs: [String] = []
    @ObservationIgnored private var copiesKey: String?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(item: MediaItem) {
        seed = item
        self.item = item
        playTarget = item.type.isEpisodic ? .pending : .movie
    }

    var isEpisodic: Bool { item.type.isEpisodic || !allEpisodes.isEmpty }
    var episodes: [Episode] { selectedSeason.flatMap { episodesBySeason[$0] } ?? [] }
    var isLoadingEpisodes: Bool { isLoading || selectedSeason.map { loadingSeasons.contains($0) } ?? false }

    func rating(for episode: Episode) -> Double? {
        episodeRatings["\(episode.season):\(episode.number)"] ?? episode.rating
    }

    var ratedEpisodeCount: Int { episodeRatings.count }

    // MARK: Loading

    /// Call from the page's `.task`. Loading runs in a task the model owns, so pushing the stream picker
    /// (which cancels the view's task) never leaves the page half hydrated.
    func appear() {
        if loadTask == nil {
            loadTask = Task { await load() }
        } else if !isLoading, note == .needsTMDBKey, MetadataService.hasTMDB {
            // Back from Settings with a key: hydrate again, keeping what is on screen meanwhile.
            note = nil
            enrichedSeasons = []
            loadTask = Task { await load() }
        } else if !isLoading {
            // Coming back from the player or the stream picker: progress and ticks may have moved.
            refreshPlayTarget()
            Task { await loadServerCopies() }
        }
    }

    private func load() async {
        var loaded: TitleDetail
        do {
            loaded = try await MetadataService.detail(for: seed)
            if loaded.source == .item { await mergeAddonMeta(into: &loaded) }
        } catch {
            // TMDB-only ids without a key, outages: an installed meta addon may still describe the title.
            loaded = TitleDetail(item: seed, source: .item)
            let described = await mergeAddonMeta(into: &loaded)
            if case MetadataError.missingTMDBKey = error {
                note = .needsTMDBKey
            } else if !described {
                note = .failed(error.localizedDescription)
            }
        }
        if note == nil, !MetadataService.hasTMDB, loaded.source == .cinemeta { note = .needsTMDBKey }
        await apply(loaded)
    }

    private func apply(_ loaded: TitleDetail) async {
        var hydrated = loaded.item
        if hydrated.sourceAddon == nil { hydrated.sourceAddon = seed.sourceAddon }
        detail = loaded
        item = hydrated
        recommendations = Self.withRatedArt(loaded.recommendations)
        similar = Self.withRatedArt(loaded.similar)
        collectionParts = Self.withRatedArt(loaded.collection?.parts ?? [])
        seasons = Self.mergedSeasons(loaded.seasons, episodes: loaded.episodes)
        allEpisodes = loaded.episodes
        episodesComplete = !loaded.episodes.isEmpty
        isLoading = false

        guard isEpisodic else {
            playTarget = .movie
            episodesSettled = true
            await loadServerCopies()
            return
        }
        registerEpisodes()
        refreshPlayTarget()
        let needsEverySeason = loaded.episodes.isEmpty && !seasons.isEmpty && loaded.source != .item
        if !needsEverySeason { episodesSettled = true }
        let opening = playTarget.episode?.season ?? seasons.first { !$0.isSpecials }?.number ?? seasons.first?.number
        if let opening { await selectSeason(opening) }

        // A show TMDB knows and Cinemeta does not: its episode ids only exist season by season.
        if needsEverySeason {
            let everything = await MetadataService.allEpisodes(for: loaded)
            episodesSettled = true
            if !everything.isEmpty {
                for season in seasons where episodesBySeason[season.number] == nil {
                    episodesBySeason[season.number] = everything.filter { $0.season == season.number }
                }
                episodesComplete = true
                rebuildAllEpisodes()
            }
        }
        async let ratings = MetadataService.episodeRatings(for: loaded)
        await loadServerCopies()
        episodeRatings = await ratings
    }

    /// Shows a season, fetching its enriched episode list the first time.
    func selectSeason(_ number: Int) async {
        selectedSeason = number
        guard let detail, !enrichedSeasons.contains(number) else { return }
        if episodesBySeason[number] == nil {
            let known = detail.episodes(inSeason: number)
            if !known.isEmpty { episodesBySeason[number] = known }
        }
        // Addon metas and keyless Cinemeta lists are already as complete as they get.
        if detail.source == .item || (!MetadataService.hasTMDB && episodesBySeason[number] != nil) {
            enrichedSeasons.insert(number)
            return
        }
        loadingSeasons.insert(number)
        let enriched = await MetadataService.episodes(for: detail, season: number)
        loadingSeasons.remove(number)
        enrichedSeasons.insert(number)
        if !enriched.isEmpty {
            episodesBySeason[number] = enriched
            rebuildAllEpisodes()
        } else if episodesBySeason[number] == nil {
            episodesBySeason[number] = []
        }
    }

    private func rebuildAllEpisodes() {
        guard let detail else { return }
        allEpisodes = seasons.flatMap { season in episodesBySeason[season.number] ?? detail.episodes(inSeason: season.number) }
        registerEpisodes()
        refreshPlayTarget()
    }

    private func registerEpisodes() {
        guard episodesComplete, !allEpisodes.isEmpty else { return }
        let ids = allEpisodes.map(\.id)
        guard ids != registeredIDs else { return }
        registeredIDs = ids
        LibraryStore.shared.registerEpisodes(for: item, episodes: allEpisodes)
    }

    /// Seasons as the detail lists them, plus any season that only the episode list knows (specials last).
    private static func mergedSeasons(_ listed: [TitleDetail.Season], episodes: [Episode]) -> [TitleDetail.Season] {
        var counts: [Int: Int] = [:]
        var firstAired: [Int: Date] = [:]
        for episode in episodes {
            counts[episode.season, default: 0] += 1
            if let released = episode.released, firstAired[episode.season].map({ released < $0 }) ?? true { firstAired[episode.season] = released }
        }
        let known = Set(listed.map(\.number))
        let extra = counts.keys.filter { !known.contains($0) }.map { number in
            TitleDetail.Season(number: number, name: number == 0 ? "Specials" : "Season \(number)", overview: nil, poster: nil,
                               episodeCount: counts[number] ?? 0, airDate: firstAired[number])
        }
        return (listed + extra).sorted { a, b in
            if a.isSpecials != b.isSpecials { return b.isSpecials }
            return a.number < b.number
        }
    }

    private static func withRatedArt(_ items: [MediaItem]) -> [MediaItem] {
        items.map { item in
            var copy = item
            copy.poster = ArtworkService.poster(for: item)
            return copy
        }
    }

    // MARK: Addon-native titles

    /// Fills a detail from the Stremio meta of the addon that owns the id. Returns false when no addon answered.
    @discardableResult
    private func mergeAddonMeta(into detail: inout TitleDetail) async -> Bool {
        let type = seed.type.stremioType
        var meta: AddonMeta?
        if let source = seed.sourceAddon, let addon = AddonStore.shared.enabledAddons.first(where: { $0.baseURL == source }) {
            meta = try? await AddonClient.meta(addon: addon, type: type, id: seed.id)
        }
        if meta == nil { meta = await AddonClient.meta(type: type, id: seed.id, requireEpisodes: seed.type.isEpisodic) }
        guard let meta else { return false }

        var merged = detail.item
        let described = meta.item
        merged.poster = merged.poster ?? described.poster
        merged.backdrop = merged.backdrop ?? described.backdrop
        merged.logo = merged.logo ?? described.logo
        merged.overview = merged.overview?.nilIfEmpty ?? described.overview
        merged.year = merged.year ?? described.year
        merged.releaseInfo = merged.releaseInfo ?? described.releaseInfo
        merged.releaseDate = merged.releaseDate ?? described.releaseDate
        merged.rating = merged.rating ?? described.rating
        merged.runtimeMinutes = merged.runtimeMinutes ?? described.runtimeMinutes
        merged.certification = merged.certification ?? described.certification
        merged.imdbID = merged.imdbID ?? described.imdbID
        if merged.genres.isEmpty { merged.genres = described.genres }
        detail.item = merged

        func credits(_ names: [String], role: String?) -> [Credit] {
            names.map { Credit(id: MetadataService.syntheticPersonID($0), name: $0, role: role, photo: nil) }
        }
        if detail.episodes.isEmpty { detail.episodes = meta.episodes }
        if detail.cast.isEmpty { detail.cast = credits(meta.cast, role: nil) }
        if detail.directors.isEmpty { detail.directors = credits(meta.directors, role: "Director") }
        if detail.writers.isEmpty { detail.writers = credits(meta.writers, role: "Writer") }
        if detail.trailers.isEmpty {
            detail.trailers = meta.trailers.map { TitleDetail.Trailer(key: $0.youtubeID, name: $0.title?.nilIfEmpty ?? "Trailer", type: "Trailer") }
        }
        if detail.countries.isEmpty, let country = meta.country?.nilIfEmpty { detail.countries = [country] }
        if detail.originalLanguage == nil { detail.originalLanguage = meta.originalLanguage }
        if detail.ratings.imdb == nil, merged.imdbID != nil { detail.ratings.imdb = merged.rating }
        return true
    }

    // MARK: Play target

    /// Works out what Play aims at: the episode in progress, else the next released one after the last watched, else the premiere.
    func refreshPlayTarget() {
        guard isEpisodic else {
            playTarget = .movie
            return
        }
        let store = LibraryStore.shared
        let regular = allEpisodes.filter { $0.season > 0 }
        let pool = regular.isEmpty ? allEpisodes : regular
        guard let premiere = pool.first else {
            playTarget = .pending
            allWatched = false
            return
        }
        var lastWatched = -1, inProgress = -1, released = 0, watchedReleased = 0
        var watchedFlags = [Bool](repeating: false, count: pool.count)
        for (index, episode) in pool.enumerated() {
            let isReleased = episode.isReleased
            if isReleased { released += 1 }
            if store.isWatched(item: item, episode: episode) {
                watchedFlags[index] = true
                lastWatched = index
                if isReleased { watchedReleased += 1 }
            } else if store.resumePosition(for: item, episodeID: episode.id) != nil {
                inProgress = index
            }
        }
        allWatched = released > 0 && watchedReleased >= released
        let target: DetailPlayTarget
        if inProgress > lastWatched {
            target = .episode(pool[inProgress], .resume)
        } else if lastWatched >= 0,
                  let next = pool.indices.first(where: { $0 > lastWatched && pool[$0].isReleased && !watchedFlags[$0] }) {
            target = .episode(pool[next], .next)
        } else {
            target = .episode(premiere, .first)
        }
        if target != playTarget { playTarget = target }
    }

    /// Call when the library changes; bulk edits arrive as bursts, so the recomputation is coalesced.
    func libraryChanged() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.refreshPlayTarget()
            await self.loadServerCopies()
        }
    }

    // MARK: Home servers

    private func loadServerCopies() async {
        guard MediaServerStore.shared.hasServers else {
            if !serverCopies.isEmpty { serverCopies = [] }
            copiesKey = nil
            return
        }
        let episode = playTarget.episode
        if isEpisodic, episode == nil { return }
        let key = episode?.id ?? item.id
        guard key != copiesKey else { return }
        copiesKey = key
        let found = await MediaServerStore.shared.versions(for: item, episode: episode)
        guard copiesKey == key else { return }
        serverCopies = found
        serverCopiesEpisode = episode
    }

    func copies(for episode: Episode) async -> [MediaServerCopy] {
        guard MediaServerStore.shared.hasServers else { return [] }
        return await MediaServerStore.shared.versions(for: item, episode: episode)
    }

    /// Starts a server copy in the player.
    func play(_ copy: MediaServerCopy, episode: Episode?) async throws {
        let request = try await MediaServerStore.shared.playbackRequest(for: copy, item: item, episode: episode, episodes: allEpisodes)
        PlayerPresenter.shared.play(request)
    }

    // MARK: Watched state

    func isWatched(_ episode: Episode?) -> Bool { LibraryStore.shared.isWatched(item: item, episode: episode) }

    /// Marks the movie (`episode` nil) or one episode, and mirrors it to Trakt and the viewer's servers.
    func setWatched(_ watched: Bool, episode: Episode?) {
        LibraryStore.shared.markWatched(item: item, episode: episode, watched: watched)
        let item = item
        let trakt = TraktService.shared.isConnected
        let servers = MediaServerStore.shared.hasServers
        guard trakt || servers else { return }
        Task {
            if trakt {
                if watched {
                    await TraktService.shared.addToHistory(item, episode: episode)
                } else {
                    await TraktService.shared.removeFromHistory(item, episodes: episode.map { [$0] } ?? [])
                }
            }
            if servers { await MediaServerStore.shared.setWatched(item, episode: episode, watched: watched) }
        }
    }

    /// Ticks or clears every released episode in Harbor's library. Bulk edits stay local: rewriting a whole show's
    /// history on Trakt or a media server from one click is not something to do silently.
    func setAllWatched(_ watched: Bool) {
        let store = LibraryStore.shared
        for episode in allEpisodes where episode.isReleased && (watched ? !store.isOwnWatched(item: item, episode: episode) : store.isWatched(item: item, episode: episode)) {
            store.markWatched(item: item, episode: episode, watched: watched)
        }
    }

    /// Ticks every released episode that comes before `episode` in play order.
    func markPreviousWatched(before episode: Episode) {
        let store = LibraryStore.shared
        let pool = episode.season > 0 ? allEpisodes.filter { $0.season > 0 } : allEpisodes
        guard let index = pool.firstIndex(where: { $0.id == episode.id }) else { return }
        for earlier in pool[..<index] where earlier.isReleased && !store.isOwnWatched(item: item, episode: earlier) {
            store.markWatched(item: item, episode: earlier, watched: true)
        }
    }

    func hasEarlierUnwatched(than episode: Episode) -> Bool {
        let pool = episode.season > 0 ? allEpisodes.filter { $0.season > 0 } : allEpisodes
        guard let index = pool.firstIndex(where: { $0.id == episode.id }), index > 0 else { return false }
        return pool[..<index].contains { $0.isReleased && !LibraryStore.shared.isWatched(item: item, episode: $0) }
    }
}
