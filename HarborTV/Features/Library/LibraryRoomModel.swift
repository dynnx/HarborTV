import SwiftUI
import Observation

/// State of the My Library room: which section is open, the filters, and the lists that come from trackers and servers.
/// The Stremio lists are read straight from `LibraryStore` (so the room re-renders when the library changes).
@MainActor
@Observable
final class LibraryRoomModel {
    var section: LibraryRoomSection = .continueWatching
    var filter: LibraryRoomFilter { didSet { AppSettings.shared[.libraryRoomFilter] = filter.rawValue } }
    var sort: LibraryRoomSort { didSet { AppSettings.shared[.libraryRoomSort] = sort.rawValue } }
    var query = ""

    /// Library records only carry a name and a poster; this holds the hydrated titles (year, backdrop, synopsis) by id.
    private(set) var details: [String: MediaItem] = [:]

    var traktWatchlist: Loadable<[MediaItem]> = .idle
    var traktHistory: Loadable<[LibraryRoomEntry]> = .idle
    var traktRecommended: Loadable<[MediaItem]> = .idle
    var simklWatchlist: Loadable<[MediaItem]> = .idle
    var simklWatching: Loadable<[MediaItem]> = .idle
    /// Keyed by connection id.
    var shelves: [String: Loadable<LibraryServerShelf>] = [:]
    /// Resume lists of every server, for the Continue Watching section.
    var serverResume: [MediaServerEntry] = []
    var serverSearch: Loadable<[MediaServerEntry]> = .idle

    @ObservationIgnored private var hydrateTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var detailsProfile = ""
    /// Hydrating is one Cinemeta/TMDB lookup per title; each pass takes at most this many, the rest follow on later library changes.
    static let hydrateLimit = 300

    init() {
        filter = LibraryRoomFilter(rawValue: AppSettings.shared[.libraryRoomFilter]) ?? .all
        sort = LibraryRoomSort(rawValue: AppSettings.shared[.libraryRoomSort]) ?? .added
    }

    // MARK: Sections

    var sections: [LibraryRoomSection] {
        var out: [LibraryRoomSection] = [.continueWatching, .saved, .lists, .history, .watched]
        if AniListLibrary.shared.isActive, ParentalGate.allows(room: .anime), !ParentalGate.isActive { out.append(.aniList) }
        if MALService.shared.isConnected, ParentalGate.allows(room: .anime), !ParentalGate.isActive { out.append(.myAnimeList) }
        if !AppSettings.shared[.letterboxdName].isEmpty, !ParentalGate.isActive { out.append(.letterboxd) }
        if TraktService.shared.isConnected { out += [.traktWatchlist, .traktHistory, .traktRecommended]
            if TrackerLibrary.shared.traktLists?.isEmpty == false { out.append(.traktLists) }
        }
        if SimklService.shared.isConnected { out += [.simklWatchlist, .simklWatching] }
        out += MediaServerStore.shared.enabledConnections.map { .server($0.id) }
        return out
    }

    /// The open section, falling back when its service was disconnected meanwhile.
    var activeSection: LibraryRoomSection { sections.contains(section) ? section : .continueWatching }

    func title(for section: LibraryRoomSection) -> String {
        switch section {
        case .continueWatching: return "Continue Watching"
        case .saved: return "Library"
        case .lists: return "Lists"
        case .aniList: return "AniList"
        case .myAnimeList: return "MyAnimeList"
        case .letterboxd: return "Letterboxd"
        case .history: return "History"
        case .watched: return "Watched"
        case .traktWatchlist: return "Trakt Watchlist"
        case .traktHistory: return "Trakt History"
        case .traktRecommended: return "Trakt Picks"
        case .traktLists: return "Trakt Lists"
        case .simklWatchlist: return "Simkl Plan to Watch"
        case .simklWatching: return "Simkl Watching"
        case .server(let id): return MediaServerStore.shared.connection(id: id)?.name ?? "Media Server"
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let store = LibraryStore.shared
        if store.continueWatching.isEmpty, !store.watchlist.isEmpty { section = .saved }
        loadDetails()
    }

    // MARK: Entries

    /// IPTV channels and loose files are stored as library records too; they are not titles.
    private func isTitle(_ record: StremioLibraryItem) -> Bool { record.type != "other" && !record.id.hasPrefix("iptv:") }

    /// The cards of a section after the type filter, the search text and the sort.
    func entries(for section: LibraryRoomSection) -> [LibraryRoomEntry] {
        let store = LibraryStore.shared
        var out: [LibraryRoomEntry]
        switch section {
        case .continueWatching:
            out = store.continueWatching.map { entry in
                var parts: [String] = []
                if let code = LibraryRoomEntry.episodeCode(season: entry.season, episode: entry.episode) { parts.append(code) }
                if entry.isUpNext { parts.append("Up next") }
                else if entry.remaining >= 60 { parts.append("\(Int(entry.remaining / 60)) min left") }
                return LibraryRoomEntry(id: "cw:\(entry.id)", item: entry.item, origin: .continueWatching,
                                        subtitle: parts.isEmpty ? nil : parts.joined(separator: " — "),
                                        progress: entry.progress > 0 ? entry.progress : nil, watchedAt: entry.lastWatched,
                                        season: entry.season, episode: entry.episode)
            }
        case .saved:
            out = store.items.filter { $0.isBookmarked && isTitle($0) }.map { recordEntry($0, origin: .saved) }
        case .watched:
            out = store.items.filter { $0.isWatchedTitle && isTitle($0) }.map { recordEntry($0, origin: .watched) }
                .sorted { ($0.watchedAt ?? .distantPast) > ($1.watchedAt ?? .distantPast) }
        case .history:
            out = store.history.map { entry in
                var parts: [String] = []
                if let code = LibraryRoomEntry.episodeCode(season: entry.season, episode: entry.episode) { parts.append(code) }
                if entry.timesWatched > 1 { parts.append("Watched \(entry.timesWatched) times") }
                return LibraryRoomEntry(id: "history:\(entry.id)", item: entry.item, origin: .history,
                                        subtitle: parts.isEmpty ? nil : parts.joined(separator: " — "),
                                        isWatched: entry.isWatched, watchedAt: entry.lastWatched, season: entry.season, episode: entry.episode)
            }
        case .traktWatchlist: out = listEntries(traktWatchlist.value, origin: .traktWatchlist)
        case .traktRecommended: out = listEntries(traktRecommended.value, origin: .traktRecommended)
        case .simklWatchlist: out = listEntries(simklWatchlist.value, origin: .simklWatchlist)
        case .simklWatching: out = listEntries(simklWatching.value, origin: .simklWatching)
        case .traktHistory: out = traktHistory.value ?? []
        case .lists, .aniList, .myAnimeList, .letterboxd, .traktLists, .server: out = []
        }
        return arrange(out, in: section)
    }

    /// The cards of one custom list, newest first. In the room (`filtered`) the type filter and the search text apply.
    func entries(in list: CustomList, filtered: Bool = true) -> [LibraryRoomEntry] {
        let store = LibraryStore.shared
        _ = store.revision
        let needle = filtered ? Self.fold(query) : ""
        return list.items.compactMap { item -> LibraryRoomEntry? in
            if filtered, filter != .all, !filter.accepts(item) { return nil }
            if !needle.isEmpty, !Self.fold(item.title).contains(needle) { return nil }
            let record = store.record(for: item)
            return LibraryRoomEntry(id: "list:\(list.id):\(item.id)", item: item, origin: .customList(list.id),
                                    isWatched: record?.isWatchedTitle ?? false, watchedAt: record?.state.lastWatchedDate)
        }
    }

    /// True while the search field or the type filter narrows what the room shows.
    var isNarrowed: Bool { !Self.fold(query).isEmpty || filter != .all }

    private func recordEntry(_ record: StremioLibraryItem, origin: LibraryRoomEntry.Origin) -> LibraryRoomEntry {
        var progress: Double?
        if !record.isSeries, let ratio = record.state.ratio, ratio > 0.01, ratio < LibraryStore.finishedRatio { progress = ratio }
        return LibraryRoomEntry(id: "\(origin):\(record.id)", item: record.mediaItem, origin: origin, progress: progress,
                                isWatched: record.isWatchedTitle, added: record.created ?? record.modified, watchedAt: record.state.lastWatchedDate)
    }

    private func listEntries(_ items: [MediaItem]?, origin: LibraryRoomEntry.Origin) -> [LibraryRoomEntry] {
        let store = LibraryStore.shared
        return (items ?? []).enumerated().map { index, item in
            let record = store.record(for: item)
            return LibraryRoomEntry(id: "\(origin):\(index):\(item.id)", item: item, origin: origin,
                                    isWatched: record?.isWatchedTitle ?? false, watchedAt: record?.state.lastWatchedDate)
        }
    }

    private func arrange(_ entries: [LibraryRoomEntry], in section: LibraryRoomSection) -> [LibraryRoomEntry] {
        var out = entries.map { entry -> LibraryRoomEntry in
            guard let rich = details[entry.item.id] else { return entry }
            var copy = entry
            var item = rich
            item.type = entry.item.type
            if item.poster == nil { item.poster = entry.item.poster }
            if item.backdrop == nil { item.backdrop = entry.item.backdrop }
            copy.item = item
            return copy
        }
        if section.supportsFilter, filter != .all { out = out.filter { filter.accepts($0.item) } }
        let needle = Self.fold(query)
        if !needle.isEmpty { out = out.filter { Self.fold($0.item.title).contains(needle) } }
        guard section.supportsSort else { return out }
        switch sort {
        case .added:
            // Lists that carry no dates (tracker lists) already arrive newest first.
            if out.contains(where: { $0.added != nil }) { out = Self.stable(out) { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) } }
        case .title:
            out = Self.stable(out) { $0.item.title.localizedStandardCompare($1.item.title) == .orderedAscending }
        case .year:
            out = Self.stable(out) { ($0.item.year ?? 0) > ($1.item.year ?? 0) }
        case .watched:
            out = Self.stable(out) { ($0.watchedAt ?? .distantPast) > ($1.watchedAt ?? .distantPast) }
        }
        return out
    }

    private static func stable(_ entries: [LibraryRoomEntry], by precedes: (LibraryRoomEntry, LibraryRoomEntry) -> Bool) -> [LibraryRoomEntry] {
        entries.enumerated().sorted { a, b in
            if precedes(a.element, b.element) { return true }
            if precedes(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: Hydrating library records

    private var detailsFile: String { AppSettings.shared.profileFile("library-room-titles.json") }

    private func loadDetails() {
        let file = detailsFile
        detailsProfile = file
        Task { [weak self] in
            let saved = await Task.detached(priority: .utility) { DiskCache.data.load([String: MediaItem].self, file) ?? [:] }.value
            guard let self, self.detailsProfile == file else { return }
            self.details = saved.merging(self.details) { _, fresh in fresh }
            self.hydrateDetails()
        }
    }

    /// Looks up the titles the library holds that have not been hydrated yet, a few at a time and off the main actor.
    func hydrateDetails() {
        guard hydrateTask == nil, !detailsProfile.isEmpty else { return }
        let pending = LibraryStore.shared.items
            .filter { !$0.isDeleted && isTitle($0) && details[$0.id] == nil && ($0.id.hasPrefix("tt") || $0.id.hasPrefix("tmdb:")) }
            .prefix(Self.hydrateLimit).map(\.mediaItem)
        guard !pending.isEmpty else { return }
        let file = detailsProfile
        hydrateTask = Task { [weak self] in
            var index = 0
            while index < pending.count, !Task.isCancelled {
                let chunk = Array(pending[index..<min(index + 24, pending.count)])
                index += 24
                let done = await IntegrationHTTP.mapLimit(chunk, limit: 8) { await IntegrationHydrator.hydrate($0) }
                guard let self, !Task.isCancelled, self.detailsProfile == file else { return }
                var merged = self.details
                for item in done { merged[item.id] = item }
                self.details = merged
            }
            guard let self, self.detailsProfile == file else { return }
            let snapshot = self.details
            Task.detached(priority: .utility) { DiskCache.data.save(file, snapshot) }
            self.hydrateTask = nil
        }
    }

    /// Drops everything that belongs to the previous profile or session and starts over.
    func reset() {
        hydrateTask?.cancel(); hydrateTask = nil
        details = [:]
        traktWatchlist = .idle; traktHistory = .idle; traktRecommended = .idle
        simklWatchlist = .idle; simklWatching = .idle
        shelves = [:]; serverResume = []; serverSearch = .idle
        loadDetails()
    }
}
