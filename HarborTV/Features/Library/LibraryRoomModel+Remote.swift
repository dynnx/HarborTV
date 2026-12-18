import SwiftUI

/// Tracker and media-server lists of the My Library room, and the long-press actions.
extension LibraryRoomModel {
    private static func isIdle<T>(_ state: Loadable<T>) -> Bool { if case .idle = state { return true } else { return false } }

    /// Loads what the open section needs. Lists already loaded are kept unless `force` is set.
    func load(_ section: LibraryRoomSection, force: Bool = false) async {
        switch section {
        case .continueWatching:
            let servers = MediaServerStore.shared
            guard servers.hasServers else { serverResume = []; return }
            serverResume = await servers.continueWatching(limit: 20)
        case .saved, .lists, .aniList, .myAnimeList, .letterboxd, .traktLists, .history, .watched:
            break
        case .traktWatchlist:
            guard force || Self.isIdle(traktWatchlist) else { return }
            if traktWatchlist.value == nil { traktWatchlist = .loading }
            traktWatchlist = .loaded(await TraktService.shared.watchlist(limit: 200))
        case .traktRecommended:
            guard force || Self.isIdle(traktRecommended) else { return }
            if traktRecommended.value == nil { traktRecommended = .loading }
            let trakt = TraktService.shared
            async let movies = trakt.recommendedMovies()
            async let shows = trakt.recommendedShows()
            traktRecommended = .loaded(Self.interleave(await movies, await shows))
        case .traktHistory:
            guard force || Self.isIdle(traktHistory) else { return }
            if traktHistory.value == nil { traktHistory = .loading }
            do {
                traktHistory = .loaded(try await Self.traktHistoryEntries())
            } catch {
                traktHistory = .failed(error.localizedDescription)
            }
        case .simklWatchlist:
            guard force || Self.isIdle(simklWatchlist) else { return }
            if simklWatchlist.value == nil { simklWatchlist = .loading }
            simklWatchlist = .loaded(await SimklService.shared.watchlist(limit: 200))
        case .simklWatching:
            guard force || Self.isIdle(simklWatching) else { return }
            if simklWatching.value == nil { simklWatching = .loading }
            simklWatching = .loaded(await SimklService.shared.watching(limit: 200))
        case .server(let id):
            guard let connection = MediaServerStore.shared.connection(id: id) else { return }
            if !force, let state = shelves[id], !Self.isIdle(state) { return }
            await loadShelf(connection)
        }
    }

    private static func interleave(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        var out: [MediaItem] = []
        for index in 0..<max(a.count, b.count) {
            if index < a.count { out.append(a[index]) }
            if index < b.count { out.append(b[index]) }
        }
        return out
    }

    /// The last 200 plays on Trakt (upstream's history page size), one card per play, with artwork looked up once per title.
    private nonisolated static func traktHistoryEntries() async throws -> [LibraryRoomEntry] {
        let rows = try await TraktService.shared.history(limit: 200)
        var seen = Set<String>()
        var skeletons: [MediaItem] = []
        for row in rows {
            if let item = row.title.mediaItem, seen.insert(item.id).inserted { skeletons.append(item) }
        }
        let hydrated = await IntegrationHydrator.hydrate(skeletons, requirePoster: false)
        var byID: [String: MediaItem] = [:]
        for (skeleton, item) in zip(skeletons, hydrated) { byID[skeleton.id] = item }
        return rows.compactMap { row in
            guard let skeleton = row.title.mediaItem, let item = byID[skeleton.id] else { return nil }
            return LibraryRoomEntry(id: "trakt-history:\(row.id)", item: item, origin: .traktHistory,
                                    subtitle: LibraryRoomEntry.episodeCode(season: row.season, episode: row.episode),
                                    isWatched: true, watchedAt: row.watchedAt, season: row.season, episode: row.episode)
        }
    }

    private func loadShelf(_ connection: MediaServerConnection) async {
        if shelves[connection.id]?.value == nil { shelves[connection.id] = .loading }
        let servers = MediaServerStore.shared
        do {
            async let recentRows = try? servers.recentlyAdded(on: connection, limit: 30)
            async let resumeRows = connection.includeContinueWatching
                ? (try? MediaServerStore.client(for: connection).continueWatching(limit: 30)) : nil
            let libraries = try await servers.libraries(of: connection)
            shelves[connection.id] = .loaded(LibraryServerShelf(libraries: libraries, recent: await recentRows ?? [], resume: await resumeRows ?? []))
        } catch {
            shelves[connection.id] = .failed(error.localizedDescription)
        }
    }

    /// Searches one server for the text in the room's search field.
    func searchServer(_ connectionID: String) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let connection = MediaServerStore.shared.connection(id: connectionID) else { serverSearch = .idle; return }
        serverSearch = .loading
        do {
            let found = try await MediaServerStore.client(for: connection).search(text, limit: 60)
            if !Task.isCancelled { serverSearch = .loaded(found) }
        } catch {
            if !Task.isCancelled { serverSearch = .failed(error.localizedDescription) }
        }
    }

    // MARK: Long-press actions

    func setWatched(_ entry: LibraryRoomEntry, _ watched: Bool) {
        LibraryStore.shared.markWatched(item: entry.item, episode: nil, watched: watched)
    }

    func removeFromLibrary(_ entry: LibraryRoomEntry) { LibraryStore.shared.remove(entry.item) }
    func addToLibrary(_ entry: LibraryRoomEntry) { LibraryStore.shared.add(entry.item) }
    func dismissFromContinueWatching(_ entry: LibraryRoomEntry) { LibraryStore.shared.dismissFromContinueWatching(item: entry.item) }
    func clearHistory(_ entry: LibraryRoomEntry) { LibraryStore.shared.clearHistory(for: entry.item) }

    func removeFromTraktWatchlist(_ entry: LibraryRoomEntry) {
        if let items = traktWatchlist.value { traktWatchlist = .loaded(items.filter { $0.id != entry.item.id }) }
        let item = entry.item
        Task { [weak self] in
            if await TraktService.shared.removeFromWatchlist(item) == false { await self?.load(.traktWatchlist, force: true) }
        }
    }

    /// Trakt removes plays per title or per episode, so every card of the same episode goes with it.
    func removeFromTraktHistory(_ entry: LibraryRoomEntry) {
        if let entries = traktHistory.value {
            traktHistory = .loaded(entries.filter { !($0.item.id == entry.item.id && $0.season == entry.season && $0.episode == entry.episode) })
        }
        let item = entry.item
        var episodes: [Episode] = []
        if let season = entry.season, let number = entry.episode {
            episodes = [Episode(id: "\(item.id):\(season):\(number)", title: "", season: season, number: number)]
        }
        Task { [weak self, episodes] in
            if await TraktService.shared.removeFromHistory(item, episodes: episodes) == false { await self?.load(.traktHistory, force: true) }
        }
    }

    func removeFromSimklWatchlist(_ entry: LibraryRoomEntry) {
        if let items = simklWatchlist.value { simklWatchlist = .loaded(items.filter { $0.id != entry.item.id }) }
        let item = entry.item
        Task { [weak self] in
            if await SimklService.shared.removeFromWatchlist(item) == false { await self?.load(.simklWatchlist, force: true) }
        }
    }
}
