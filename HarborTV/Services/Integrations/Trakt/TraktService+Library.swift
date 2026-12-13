import Foundation

/// Short-lived memory cache for Trakt reads that several screens ask for at once.
final class TraktLibraryCache: @unchecked Sendable {
    static let shared = TraktLibraryCache()
    private let lock = NSLock()
    private var values: [String: (at: Date, value: Any)] = [:]

    func get<T>(_ key: String, maxAge: TimeInterval) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let hit = values[key], Date().timeIntervalSince(hit.at) < maxAge else { return nil }
        return hit.value as? T
    }
    func set(_ key: String, _ value: Any) {
        lock.lock(); values[key] = (Date(), value); lock.unlock()
    }
    func clear() {
        lock.lock(); values.removeAll(); lock.unlock()
    }
}

// Reads and writes of the user's Trakt data. These run off the main actor; only `watchlistKeys` is published state.
extension TraktService {
    /// Rows hold 24 titles upstream (PER_RAIL).
    nonisolated static let railSize = 24

    // MARK: Watchlist

    /// The raw watchlist, newest first.
    nonisolated func watchlistTitles() async -> [TraktTitle] {
        if let hit: [TraktTitle] = TraktLibraryCache.shared.get("watchlist", maxAge: 60) { return hit }
        guard TraktAPI.session != nil else { return [] }
        let rows = await TraktAPI.list("/sync/watchlist?sort_by=added&sort_how=desc")
        let titles: [TraktTitle] = rows.compactMap { row in
            let listed = IntegrationDates.parse(row["listed_at"]?.string)
            switch row["type"]?.string {
            case "movie": return TraktTitle(kind: .movie, node: row["movie"], contextDate: listed)
            case "show": return TraktTitle(kind: .show, node: row["show"], contextDate: listed)
            default: return nil
            }
        }
        TraktLibraryCache.shared.set("watchlist", titles)
        let keys = Set(titles.flatMap { Self.keys(for: $0.ids) })
        await MainActor.run { self.watchlistKeys = keys }
        return titles
    }

    /// The watchlist as displayable items. `limit` caps how many are hydrated with artwork.
    nonisolated func watchlist(limit: Int? = nil) async -> [MediaItem] {
        await Self.hydrate(watchlistTitles(), limit: limit)
    }

    func isInWatchlist(_ item: MediaItem) -> Bool {
        let identity = IntegrationIdentity(item: item)
        if let imdb = identity.imdb, watchlistKeys.contains(imdb) { return true }
        if let tmdb = identity.tmdb, watchlistKeys.contains("tmdb:\(tmdb)") { return true }
        return false
    }

    @discardableResult
    nonisolated func addToWatchlist(_ item: MediaItem) async -> Bool {
        await changeWatchlist(item, path: "/sync/watchlist", adding: true)
    }

    @discardableResult
    nonisolated func removeFromWatchlist(_ item: MediaItem) async -> Bool {
        await changeWatchlist(item, path: "/sync/watchlist/remove", adding: false)
    }

    private nonisolated func changeWatchlist(_ item: MediaItem, path: String, adding: Bool) async -> Bool {
        guard let target = TraktTarget(item: item) else { return false }
        guard (try? await TraktAPI.json(path, method: "POST", body: target.watchlistBody)) != nil else { return false }
        TraktLibraryCache.shared.clear()
        let identity = IntegrationIdentity(item: item)
        let keys = [identity.imdb, identity.tmdb.map { "tmdb:\($0)" }].compactMap { $0 }
        await MainActor.run {
            if adding { self.watchlistKeys.formUnion(keys) } else { self.watchlistKeys.subtract(keys) }
        }
        return true
    }

    // MARK: History

    nonisolated func history(limit: Int = 200) async throws -> [TraktHistoryEntry] {
        let rows = try await TraktAPI.json("/sync/history?limit=\(limit)").array ?? []
        return rows.compactMap { row in
            guard let id = row["id"]?.int else { return nil }
            let watched = IntegrationDates.parse(row["watched_at"]?.string)
            if row["type"]?.string == "movie", let title = TraktTitle(kind: .movie, node: row["movie"]) {
                return TraktHistoryEntry(id: id, watchedAt: watched, title: title)
            }
            guard let show = TraktTitle(kind: .show, node: row["show"]) else { return nil }
            return TraktHistoryEntry(id: id, watchedAt: watched, title: show,
                                     season: row["episode"]?["season"]?.int, episode: row["episode"]?["number"]?.int)
        }
    }

    /// Keys of everything in the last 1000 history entries: "imdb:tt1", "tmdb:2" for movies and
    /// "imdb:tt1:1:2", "tmdb:2:1:2" for episodes (upstream `fetchWatchedKeySet`).
    nonisolated func watchedKeys() async throws -> Set<String> {
        if let hit: Set<String> = TraktLibraryCache.shared.get("watched", maxAge: 120) { return hit }
        var keys = Set<String>()
        for entry in try await history(limit: 1000) {
            let suffix = entry.season.flatMap { season in entry.episode.map { ":\(season):\($0)" } }
            if entry.title.kind == .show, suffix == nil { continue }
            if let imdb = entry.title.ids.imdb { keys.insert("imdb:\(imdb)\(suffix ?? "")") }
            if let tmdb = entry.title.ids.tmdb { keys.insert("tmdb:\(tmdb)\(suffix ?? "")") }
        }
        TraktLibraryCache.shared.set("watched", keys)
        return keys
    }

    nonisolated func isWatched(_ item: MediaItem, episode: Episode? = nil) async -> Bool {
        guard let keys = try? await watchedKeys() else { return false }
        let identity = IntegrationIdentity(item: item, episode: episode)
        let suffix = episode.map { ":\($0.season):\($0.number)" } ?? ""
        if let imdb = identity.imdb, keys.contains("imdb:\(imdb)\(suffix)") { return true }
        if let tmdb = identity.tmdb, keys.contains("tmdb:\(tmdb)\(suffix)") { return true }
        return false
    }

    /// Marks a movie or an episode watched. Trakt answers 200 even for a miss, so the write counts are checked.
    @discardableResult
    nonisolated func addToHistory(_ item: MediaItem, episode: Episode? = nil) async -> Bool {
        guard let target = TraktTarget(item: item, episode: episode) else { return false }
        if case .show = target { return false }
        guard let answer = try? await TraktAPI.json("/sync/history", method: "POST", body: target.historyBody) else { return false }
        TraktLibraryCache.shared.clear()
        let written = ["added", "existing"].reduce(0) { sum, bucket in
            sum + (answer[bucket]?["movies"]?.int ?? 0) + (answer[bucket]?["episodes"]?.int ?? 0)
        }
        return written > 0
    }

    /// Removes a movie, some episodes of a show, or (with no episodes) a whole show from the history.
    @discardableResult
    nonisolated func removeFromHistory(_ item: MediaItem, episodes: [Episode] = []) async -> Bool {
        guard let base = TraktTarget(item: item) else { return false }
        var body = base.historyBody
        if !episodes.isEmpty, case .show(let ids) = base {
            let seasons = Dictionary(grouping: episodes, by: { $0.season }).sorted { $0.key < $1.key }.map { season, list in
                ["number": season, "episodes": list.map { ["number": $0.number] }] as [String: Any]
            }
            body = ["shows": [["ids": ids.body, "seasons": seasons]]]
        }
        guard (try? await TraktAPI.json("/sync/history/remove", method: "POST", body: body)) != nil else { return false }
        TraktLibraryCache.shared.clear()
        return true
    }

    // MARK: Playback progress

    /// Paused playbacks (resume points), newest first, one per movie or episode.
    nonisolated func playbackProgress() async -> [TraktPlaybackEntry] {
        if let hit: [TraktPlaybackEntry] = TraktLibraryCache.shared.get("playback", maxAge: 60) { return hit }
        guard TraktAPI.session != nil, let rows = try? await TraktAPI.json("/sync/playback?limit=40").array else { return [] }
        var seen = Set<String>()
        var out: [TraktPlaybackEntry] = []
        for row in rows {
            let progress = min(100, max(0, row["progress"]?.double ?? 0))
            // A zero-progress hint is no checkpoint.
            guard progress > 0, let id = row["id"]?.string else { continue }
            let paused = IntegrationDates.parse(row["paused_at"]?.string)
            let entry: TraktPlaybackEntry
            if row["episode"] == nil || row["episode"] == .null, let movie = TraktTitle(kind: .movie, node: row["movie"]) {
                entry = TraktPlaybackEntry(id: id, title: movie, progress: progress, pausedAt: paused)
            } else if let show = TraktTitle(kind: .show, node: row["show"]) {
                entry = TraktPlaybackEntry(id: id, title: show, season: row["episode"]?["season"]?.int,
                                           episode: row["episode"]?["number"]?.int, progress: progress, pausedAt: paused)
            } else { continue }
            guard let key = entry.title.dedupeKey, seen.insert("\(key)|\(entry.season ?? -1)|\(entry.episode ?? -1)").inserted else { continue }
            out.append(entry)
        }
        TraktLibraryCache.shared.set("playback", out)
        return out
    }

    /// Where Trakt says this title or episode was paused, as a 0…1 fraction, or nil.
    nonisolated func resumeFraction(item: MediaItem, episode: Episode? = nil) async -> Double? {
        let identity = IntegrationIdentity(item: item, episode: episode)
        let threshold = Double(AppSettings.shared[.trackerWatchedPercent])
        for entry in await playbackProgress() {
            let sameTitle = (identity.imdb != nil && entry.title.ids.imdb == identity.imdb)
                || (identity.tmdb != nil && entry.title.ids.tmdb == identity.tmdb)
            guard sameTitle, entry.season == episode?.season, entry.episode == episode?.number else { continue }
            return entry.progress >= threshold ? nil : entry.progress / 100
        }
        return nil
    }

    /// Resume position in seconds for a player request. Trakt only stores a percentage, so the runtime comes from
    /// `duration`, the item's known runtime, or upstream's stand-in (105 min movie, 44 min episode).
    nonisolated func resumePosition(for request: PlaybackRequest, duration: Double? = nil) async -> Double? {
        guard let item = request.item, let fraction = await resumeFraction(item: item, episode: request.episode) else { return nil }
        let runtime = duration
            ?? (request.episode?.runtimeMinutes ?? item.runtimeMinutes).map { Double($0) * 60 }
            ?? (request.episode == nil ? TraktPlaybackEntry.assumedMovieSeconds : TraktPlaybackEntry.assumedEpisodeSeconds)
        return fraction * runtime
    }

    /// Deletes a resume point. A 404 means it is already gone.
    @discardableResult
    nonisolated func removePlayback(id: String) async -> Bool {
        guard !id.isEmpty else { return true }
        do {
            _ = try await TraktAPI.response("/sync/playback/\(IntegrationHTTP.escapePath(id))", method: "DELETE")
        } catch {
            guard (error as? TraktAPI.Failure)?.status == 404 else { return false }
        }
        TraktLibraryCache.shared.clear()
        return true
    }

    // MARK: Recommendations and related

    nonisolated func recommendedMovies(limit: Int = TraktService.railSize) async -> [MediaItem] {
        let rows = await TraktAPI.list("/recommendations/movies?limit=40&ignore_collected=true")
        return await Self.hydrate(rows.compactMap { TraktTitle(kind: .movie, node: $0) }, limit: limit)
    }

    nonisolated func recommendedShows(limit: Int = TraktService.railSize) async -> [MediaItem] {
        let rows = await TraktAPI.list("/recommendations/shows?limit=40&ignore_collected=true")
        return await Self.hydrate(rows.compactMap { TraktTitle(kind: .show, node: $0) }, limit: limit)
    }

    /// Titles Trakt relates to this one. Public data: works without a connection, needs an IMDb id.
    nonisolated func related(to item: MediaItem) async -> [MediaItem] {
        guard let imdb = IntegrationIdentity(item: item).imdb else { return [] }
        let kind: TraktTitle.Kind = item.type.isEpisodic ? .show : .movie
        let cacheKey = "related:\(kind.rawValue):\(imdb)"
        if let hit: [MediaItem] = TraktLibraryCache.shared.get(cacheKey, maxAge: 6 * 3600) { return hit }
        let rows = await TraktAPI.list("/\(kind == .show ? "shows" : "movies")/\(imdb)/related?extended=full&limit=20", authed: false)
        var seen: Set<String> = [imdb]
        let titles = rows.compactMap { TraktTitle(kind: kind, node: $0) }.filter { title in
            guard let id = title.ids.imdb, id.hasPrefix("tt"), !title.title.isEmpty else { return false }
            return seen.insert(id).inserted
        }
        let items = await IntegrationHydrator.hydrate(titles.compactMap { $0.mediaItem }, requirePoster: true)
        if !items.isEmpty { TraktLibraryCache.shared.set(cacheKey, items) }
        return items
    }

    // MARK: Calendar

    /// Episodes of the user's shows airing in the next `days` days ("Up Next on Trakt").
    nonisolated func upcomingEpisodes(days: Int = 14) async -> [TraktCalendarEpisode] {
        guard TraktAPI.session != nil else { return [] }
        let today = IntegrationDates.dayString(Date(), utc: true)
        return await TraktAPI.list("/calendars/my/shows/\(today)/\(days)").compactMap { row in
            guard let show = TraktTitle(kind: .show, node: row["show"]), let aired = row["first_aired"]?.string,
                  let season = row["episode"]?["season"]?.int, let number = row["episode"]?["number"]?.int else { return nil }
            return TraktCalendarEpisode(show: show, season: season, number: number,
                                        episodeTitle: row["episode"]?["title"]?.string?.nilIfEmpty,
                                        airDate: IntegrationDates.parse(aired), airDateISO: aired)
        }
    }

    /// Movies from the user's lists releasing in the next `days` days.
    nonisolated func upcomingMovies(days: Int = 30) async -> [TraktTitle] {
        guard TraktAPI.session != nil else { return [] }
        let today = IntegrationDates.dayString(Date(), utc: true)
        return await TraktAPI.list("/calendars/my/movies/\(today)/\(days)").compactMap { row in
            var title = TraktTitle(kind: .movie, node: row["movie"])
            title?.contextDate = IntegrationDates.parse(row["released"]?.string)
            return title
        }
    }

    /// The shows behind `upcomingEpisodes`, one card per show, as the "Up Next on Trakt" row.
    nonisolated func upNext(days: Int = 14, limit: Int = TraktService.railSize) async -> [MediaItem] {
        var seen = Set<String>()
        let shows = await upcomingEpisodes(days: days).map { $0.show }.filter { show in
            guard let key = show.dedupeKey else { return false }
            return seen.insert(key).inserted
        }
        return await Self.hydrate(shows, limit: limit)
    }

    /// Most anticipated shows with a premiere date (public data).
    nonisolated func anticipatedShows() async -> [TraktTitle] {
        await TraktAPI.list("/shows/anticipated?extended=full&limit=100", authed: false).compactMap { row in
            guard let aired = row["show"]?["first_aired"]?.string?.nilIfEmpty else { return nil }
            var title = TraktTitle(kind: .show, node: row["show"])
            title?.contextDate = IntegrationDates.parse(String(aired.prefix(10)))
            return title
        }
    }

    /// Most anticipated movies with a release date (public data).
    nonisolated func anticipatedMovies() async -> [TraktTitle] {
        await TraktAPI.list("/movies/anticipated?extended=full&limit=100", authed: false).compactMap { row in
            guard let released = row["movie"]?["released"]?.string?.nilIfEmpty else { return nil }
            var title = TraktTitle(kind: .movie, node: row["movie"])
            title?.contextDate = IntegrationDates.parse(String(released.prefix(10)))
            return title
        }
    }

    /// A public or personal Trakt list by id or slug, one page at a time.
    nonisolated func list(_ listID: String, page: Int = 1, limit: Int = 20) async -> [MediaItem] {
        let rows = await TraktAPI.list("/lists/\(IntegrationHTTP.escapePath(listID))/items?page=\(page)&limit=\(limit)", authed: false)
        let titles: [TraktTitle] = rows.compactMap { row in
            switch row["type"]?.string {
            case "movie": return TraktTitle(kind: .movie, node: row["movie"])
            case "show": return TraktTitle(kind: .show, node: row["show"])
            default: return nil
            }
        }
        return await Self.hydrate(titles, limit: nil)
    }

    // MARK: Helpers

    nonisolated static func keys(for ids: TraktIDs) -> [String] {
        [ids.imdb, ids.tmdb.map { "tmdb:\($0)" }].compactMap { $0 }
    }

    nonisolated static func hydrate(_ titles: [TraktTitle], limit: Int?) async -> [MediaItem] {
        let skeletons = titles.compactMap { $0.mediaItem }
        return await IntegrationHydrator.hydrate(limit.map { Array(skeletons.prefix($0)) } ?? skeletons)
    }
}
