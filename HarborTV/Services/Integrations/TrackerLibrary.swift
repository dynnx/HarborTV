import Foundation
import Observation
import UIKit

extension SettingKey where Value == Bool {
    /// Bring the watchlist, history and places of Trakt / Simkl into the library.
    static let traktImportEnabled = SettingKey("trakt.importLibrary", default: true)
    static let simklImportEnabled = SettingKey("simkl.importLibrary", default: true)
}

/// Reads what Trakt and Simkl know about the active profile and lets `LibraryStore` show it with the library.
/// It is only shown: nothing read here is written to Stremio, to the other tracker, to AniList or MyAnimeList, or to a linked phone.
@MainActor
@Observable
final class TrackerLibrary {
    static let shared = TrackerLibrary()

    private struct Kept: Codable {
        var trakt: [TrackedTitle] = []
        var traktStamp: String?
        /// The person's own Trakt lists and the ones they like.
        var lists: [TraktList]?
        var simkl: [TrackedTitle] = []
        var simklStamp: String?
        /// Catalog id → the anime entries of the library that are the same show.
        var aliases: [String: [String]] = [:]
        /// Anime entries whose catalog ids were looked up.
        var looked: Set<String> = []
        var account = ""
    }

    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var traktProblem: String?
    private(set) var simklProblem: String?
    /// Nil until Trakt was asked.
    private(set) var traktLists: [TraktList]?

    @ObservationIgnored private var kept = Kept()
    @ObservationIgnored private var file = ""
    @ObservationIgnored private var lastEpisodeFetch: [String: Date] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Called once at launch.
    func install() {
        load()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in self.load(); await self.syncIfStale(0) }
        })
        observers.append(center.addObserver(forName: .harborTrackersChanged, object: nil, queue: .main) { _ in
            // Also when somebody else signed in, or nobody is any more.
            Task { @MainActor in if self.account != self.kept.account { await self.syncIfStale(0) } }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await self.syncIfStale() }
        })
        LibraryStore.shared.mergeTrackers = { [weak self] library, id in self?.apply(to: &library, only: id) }
        Task { await syncIfStale(0) }
    }

    /// Syncs unless that happened in the last `interval` seconds. Cheap when nothing changed: the trackers are asked for a date first.
    func syncIfStale(_ interval: TimeInterval = 600) async {
        if let lastSync, Date().timeIntervalSince(lastSync) < interval { return }
        await sync()
    }

    private var usesTrakt: Bool { TraktAPI.session != nil && AppSettings.shared[.traktImportEnabled] }
    private var usesSimkl: Bool { SimklAPI.session != nil && AppSettings.shared[.simklImportEnabled] }
    private var account: String { [TraktAPI.session?.username ?? (TraktAPI.session == nil ? "" : "?"), SimklAPI.session?.username ?? (SimklAPI.session == nil ? "" : "?")].joined(separator: "|") }

    private func load() {
        file = AppSettings.shared.profileFile("tracker-library.json")
        kept = DiskCache.data.load(Kept.self, file) ?? Kept()
        traktLists = kept.lists
        lastSync = nil
        (traktProblem, simklProblem) = (nil, nil)
    }

    /// `everything`: reads it all again, even when the trackers say that nothing changed.
    func sync(everything: Bool = false) async {
        guard !isSyncing else { return }
        if account != kept.account {
            let (old, new) = (kept.account.components(separatedBy: "|"), account.components(separatedBy: "|"))
            if old.first != new.first { kept.trakt = []; kept.traktStamp = nil; kept.lists = nil }
            if old.last != new.last { kept.simkl = []; kept.simklStamp = nil }
            kept.account = account
        }
        guard TraktAPI.session != nil || usesSimkl else {
            DiskCache.data.save(file, kept)
            traktLists = kept.lists
            LibraryStore.shared.applyTrackers()
            return
        }
        isSyncing = true
        let profile = file
        defer { isSyncing = false }
        var now = kept
        if everything { now.traktStamp = nil; now.simklStamp = nil }
        (traktProblem, simklProblem) = (nil, nil)
        if TraktAPI.session != nil {
            do { try await Self.trakt(&now) } catch { traktProblem = TraktAPI.session == nil ? "Trakt signed this Apple TV out. Connect again." : error.localizedDescription }
        }
        if usesSimkl {
            do { try await Self.simkl(&now) } catch { simklProblem = SimklAPI.session == nil ? "Simkl signed this Apple TV out. Connect again." : error.localizedDescription }
        }
        if usesTrakt { await Self.findAliases(&now, in: LibraryStore.shared.items) }
        // Someone else may be watching now.
        guard profile == file, now.account == account else { return }
        let listsChanged = now.lists != traktLists
        kept = now
        traktLists = now.lists
        if listsChanged { NotificationCenter.default.post(name: .harborSourcesChanged, object: nil) }
        DiskCache.data.save(file, kept)
        LibraryStore.shared.applyTrackers()
        if traktProblem == nil, simklProblem == nil { lastSync = Date() }
        await findNextEpisodes()
    }

    /// `only`: the record to look at; nil for all of them.
    private func apply(to library: inout StremioLibraryMirror, only id: String?) {
        // While profiles change, the library or this may still be the old one's.
        let settings = AppSettings.shared
        guard file == settings.profileFile("tracker-library.json"), LibraryStore.shared.file == settings.profileFile("stremio-library.json") else { return }
        func wanted(_ titles: [TrackedTitle]) -> [TrackedTitle] {
            guard let id else { return titles }
            return titles.filter { $0.ids.contains(id) || $0.ids.contains { kept.aliases[$0]?.contains(id) == true } }
        }
        var aliases = kept.aliases
        for title in kept.simkl where !title.animeIDs.isEmpty && !title.isMovie {
            for other in title.ids where !title.animeIDs.contains(other) { aliases[other, default: []] += title.animeIDs }
        }
        if usesTrakt { _ = TrackerMerge.apply(wanted(kept.trakt), aliases: aliases, to: &library) }
        if usesSimkl { _ = TrackerMerge.apply(wanted(kept.simkl), aliases: aliases, to: &library) }
    }

    // MARK: Trakt

    /// Every page of a list. Trakt answers the whole list at once where it doesn't page.
    nonisolated static func pages(_ path: String, limit: Int = 250) async throws -> [JSONValue] {
        var out: [JSONValue] = []
        for page in 1...40 {
            let answer = try await TraktAPI.response("\(path)\(path.contains("?") ? "&" : "?")page=\(page)&limit=\(limit)")
            let rows = answer.json.array ?? []
            out += rows
            if rows.isEmpty || page >= Int(answer.headers["x-pagination-page-count"] ?? "") ?? 1 { break }
        }
        return out
    }

    private nonisolated static func trakt(_ kept: inout Kept) async throws {
        let stamp = try await TraktAPI.json("/sync/last_activities")["all"]?.string
        if let stamp, stamp == kept.traktStamp { return }
        async let watchlist = pages("/sync/watchlist/movies,shows?sort_by=added&sort_how=desc")
        async let movies = pages("/sync/watched/movies")
        async let shows = pages("/sync/watched/shows")
        async let playback = pages("/sync/playback")
        kept.trakt = TrackedTitle.trakt(watchlist: try await watchlist, movies: try await movies, shows: try await shows, playback: try await playback)
        // Lists that can't be read don't hold up the rest.
        if let lists = try? await TraktService.shared.lists() { kept.lists = lists }
        kept.traktStamp = stamp
    }

    // MARK: Simkl

    private nonisolated static func simkl(_ kept: inout Kept) async throws {
        let api = SimklAPI.shared
        let stamp = try await api.request("/sync/activities")["all"]?.string
        if let stamp, stamp == kept.simklStamp { return }
        var path = "/sync/all-items/?extended=full&episode_watched_at=yes"
        if let since = kept.simklStamp { path += "&date_from=" + (since.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? since) }
        let data = try await api.request(path)
        let playback = (try? await api.request("/sync/playback?hide_watched=true&limit=40"))?.array ?? []
        var all = TrackedTitle.Gathering(kept.simkl.map { var title = $0; title.pause = nil; return title })
        for title in TrackedTitle.simkl(data) { all.replace(title) }
        for title in TrackedTitle.simkl(.null, playback: playback) { all.add(title) }
        // A pause that is gone leaves a title that says nothing.
        kept.simkl = all.titles.filter { $0.listedAt != nil || $0.isSeen || !$0.episodes.isEmpty || $0.pause != nil }
        kept.simklStamp = stamp
    }

    // MARK: The same show twice

    /// Trakt knows an anime as one show; here it may be kept by season, under ids Trakt doesn't have. Finds out which shows those are.
    private nonisolated static func findAliases(_ kept: inout Kept, in items: [StremioLibraryItem]) async {
        let unknown = items.filter { $0.isAnimeID && !kept.looked.contains($0.id) }.prefix(60).map(\.id)
        guard !unknown.isEmpty else { return }
        let found = await IntegrationHTTP.mapLimit(Array(unknown), limit: 4) { id -> (String, AniZipIDs?, Bool) in
            let parts = id.split(separator: ":")
            guard parts.count == 2, let number = Int(parts[1]) else { return (id, nil, true) }
            let client = AniZipClient.shared
            let answer: AniZipMapping?
            switch parts[0] {
            case "kitsu": answer = await client.byKitsu(number)
            case "mal": answer = await client.byMAL(number)
            case "anilist": answer = await client.byAniList(number)
            default: answer = await client.byAniDB(number)
            }
            return (id, answer?.mappings, answer != nil)
        }
        for (id, ids, settled) in found {
            if settled { kept.looked.insert(id) }
            for catalog in [ids?.imdb, ids?.tmdb.map { "tmdb:\($0)" }].compactMap({ $0 }) where kept.aliases[catalog]?.contains(id) != true { kept.aliases[catalog, default: []].append(id) }
        }
    }

    // MARK: Up next

    /// Fetches the episode lists of shows watched elsewhere, so Continue Watching can offer the next one.
    private func findNextEpisodes() async {
        let store = LibraryStore.shared, profile = file
        let shows = TrackerMerge.needsEpisodes(store.shown, within: LibraryStore.upNextWindow)
            .filter { Date().timeIntervalSince(lastEpisodeFetch[$0.id] ?? .distantPast) > 6 * 3600 }.prefix(30)
        guard !shows.isEmpty else { return }
        for show in shows { lastEpisodeFetch[show.id] = Date() }
        let found = await IntegrationHTTP.mapLimit(shows.map(\.mediaItem), limit: 4) { item -> (MediaItem, [Episode]) in (item, await HomeResume.episodes(of: item)) }
        guard profile == file else { return }
        for (item, episodes) in found where !episodes.isEmpty { store.registerEpisodes(for: item, episodes: episodes) }
    }
}
