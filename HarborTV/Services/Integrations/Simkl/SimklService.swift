import Foundation
import Observation

enum SimklSignInState: Equatable {
    case idle
    case waiting(SimklPin)
    case expired
    case failed(String)
}

struct SimklProfile: Codable, Hashable {
    var name: String
    var avatar: URL?
    /// "free", "vip", …
    var accountType: String?
}

/// A paused playback on Simkl (/sync/playback).
struct SimklPlaybackEntry: Hashable, Identifiable {
    var id: String
    var item: MediaItem
    var season: Int?
    var episode: Int?
    /// 0…100
    var progress: Double
    var pausedAt: Date?
}

/// The active profile's Simkl connection: PIN sign in, scrobbling, history and the plan-to-watch list.
@MainActor
@Observable
final class SimklService {
    static let shared = SimklService()

    private(set) var session: SimklSession?
    private(set) var profile: SimklProfile?
    private(set) var signInState: SimklSignInState = .idle

    var isConnected: Bool { session != nil }

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var tracker = IntegrationScrobbleTracker()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        session = SimklAPI.session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        })
        observers.append(center.addObserver(forName: .harborTrackersChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, SimklAPI.session != self.session else { return }
                self.session = SimklAPI.session
                if self.session == nil { self.profile = nil }
            }
        })
        Task { await self.refreshProfile() }
    }

    private func reload() {
        cancelSignIn()
        profile = nil
        tracker.reset(key: nil)
        session = SimklAPI.session
        Task { await self.refreshProfile() }
    }

    // MARK: Sign in

    /// Starts the PIN flow. Show `userCode` and `verificationURL`; the store polls until the PIN is entered or expires.
    @discardableResult
    func beginSignIn() async throws -> SimklPin {
        cancelSignIn()
        let pin: SimklPin
        do { pin = try await SimklAPI.requestPin() }
        catch {
            signInState = .failed(error.localizedDescription)
            throw error
        }
        signInState = .waiting(pin)
        let profileID = AppSettings.shared.activeProfileID
        pollTask = Task { [weak self] in
            let started = Date()
            while !Task.isCancelled {
                if Date().timeIntervalSince(started) >= pin.expiresIn {
                    self?.signInState = .expired
                    self?.pollTask = nil
                    return
                }
                if let token = await SimklAPI.pollPin(pin.userCode) {
                    let settings = try? await SimklAPI.shared.request("/users/settings", method: "POST", token: token)
                    guard !Task.isCancelled, AppSettings.shared.activeProfileID == profileID else { return }
                    let granted = SimklSession(accessToken: token, username: settings?["user"]?["name"]?.string)
                    SimklAPI.store(granted)
                    self?.session = granted
                    self?.signInState = .idle
                    self?.pollTask = nil
                    if let settings { self?.profile = SimklService.profile(from: settings) }
                    return
                }
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: UInt64(pin.pollInterval * 1_000_000_000))
            }
        }
        return pin
    }

    func cancelSignIn() {
        pollTask?.cancel()
        pollTask = nil
        signInState = .idle
    }

    func signOut() {
        cancelSignIn()
        SimklAPI.store(nil)
        session = nil
        profile = nil
        tracker.reset(key: nil)
    }

    func refreshProfile() async {
        guard isConnected else { profile = nil; return }
        guard let settings = try? await SimklAPI.shared.request("/users/settings", method: "POST") else { return }
        profile = SimklService.profile(from: settings)
    }

    nonisolated private static func profile(from settings: JSONValue) -> SimklProfile? {
        guard let name = settings["user"]?["name"]?.string else { return nil }
        return SimklProfile(name: name, avatar: settings["user"]?["avatar"]?.url, accountType: settings["account"]?["type"]?.string)
    }

    // MARK: Scrobbling

    /// Upstream `buildBody`: the row's own id decides the envelope (show/movie by IMDb or TMDB id, anime by its native id).
    nonisolated static func scrobbleBody(item: MediaItem, episode: Episode?, progress: Double) -> [String: Any]? {
        let identity = IntegrationIdentity(item: item, episode: episode)
        let percent = min(100, max(0, progress))
        func node(_ ids: [String: Any], anime: Bool) -> [String: Any] {
            var merged = ids
            // An anime entry is named by its own ids only; the row's IMDb id can point at another cour.
            if !anime {
                if merged["imdb"] == nil, let imdb = identity.imdb { merged["imdb"] = imdb }
                if merged["tmdb"] == nil, let tmdb = identity.tmdb { merged["tmdb"] = tmdb }
            }
            var out: [String: Any] = ["ids": merged, "title": item.title]
            if let year = item.year { out["year"] = year }
            return out
        }
        if item.isAnimeID {
            let ids: [String: Any]
            if let kitsu = identity.kitsu, item.id.hasPrefix("kitsu:") { ids = ["kitsu": kitsu] }
            else if let mal = identity.mal { ids = ["mal": mal] }
            else if let kitsu = identity.kitsu { ids = ["kitsu": kitsu] }
            else { return nil }
            // A Simkl anime entry is single-season, numbered from 1 within the entry.
            if let episode {
                return ["progress": percent, "anime": node(ids, anime: true),
                        "episode": ["season": max(1, episode.season), "number": episode.number]]
            }
            return ["progress": percent, "movie": node(ids, anime: true)]
        }
        let ids: [String: Any]
        if let imdb = identity.imdb { ids = ["imdb": imdb] }
        else if let tmdb = identity.tmdb { ids = ["tmdb": tmdb] }
        else { return nil }
        if let episode {
            return ["progress": percent, "show": node(ids, anime: false), "episode": ["season": episode.season, "number": episode.number]]
        }
        guard !item.type.isEpisodic else { return nil }
        return ["progress": percent, "movie": node(ids, anime: false)]
    }

    /// Sends one scrobble. A stop that Simkl already finalised (409) counts as recorded.
    @discardableResult
    nonisolated func scrobble(_ action: IntegrationScrobbleTracker.Action, item: MediaItem, episode: Episode? = nil) async -> Bool {
        guard SimklAPI.session != nil, let body = SimklService.scrobbleBody(item: item, episode: episode, progress: action.progress) else { return false }
        do {
            _ = try await SimklAPI.shared.request("/scrobble/\(action.name)", method: "POST", body: body)
            return true
        } catch {
            return action.name == "stop" && (error as? SimklAPI.Failure)?.status == 409
        }
    }

    private func canScrobble(_ request: PlaybackRequest) -> (key: String, item: MediaItem)? {
        guard isConnected, AppSettings.shared[.simklScrobbleEnabled], request.kind == .video, let item = request.item,
              let key = IntegrationScrobbleTracker.key(for: request),
              SimklService.scrobbleBody(item: item, episode: request.episode, progress: 0) != nil else { return nil }
        return (key, item)
    }

    private func dispatch(_ action: IntegrationScrobbleTracker.Action?, item: MediaItem, episode: Episode?) {
        guard let action else { return }
        Task.detached { [weak self] in _ = await self?.scrobble(action, item: item, episode: episode) }
    }

    func playbackProgress(_ request: PlaybackRequest, position: Double, duration: Double, finished: Bool) {
        guard let (key, item) = canScrobble(request) else { return }
        dispatch(tracker.progress(key: key, position: position, duration: duration, finished: finished,
                                  threshold: Double(AppSettings.shared[.trackerWatchedPercent])), item: item, episode: request.episode)
    }

    func playbackPaused(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, item) = canScrobble(request) else { return }
        dispatch(tracker.paused(key: key, position: position, duration: duration), item: item, episode: request.episode)
    }

    func playbackStopped(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, item) = canScrobble(request) else { return }
        dispatch(tracker.stopped(key: key, position: position, duration: duration,
                                 threshold: Double(AppSettings.shared[.trackerWatchedPercent])), item: item, episode: request.episode)
    }

    // MARK: History

    nonisolated private static func ids(_ item: MediaItem) -> (ids: [String: Any], anime: Bool)? {
        let identity = IntegrationIdentity(item: item)
        if item.isAnimeID {
            if let kitsu = identity.kitsu, item.id.hasPrefix("kitsu:") { return (["kitsu": kitsu], true) }
            if let mal = identity.mal { return (["mal": mal], true) }
            if let kitsu = identity.kitsu { return (["kitsu": kitsu], true) }
            return nil
        }
        var ids: [String: Any] = [:]
        if let imdb = identity.imdb { ids["imdb"] = imdb }
        if let tmdb = identity.tmdb { ids["tmdb"] = tmdb }
        return ids.isEmpty ? nil : (ids, false)
    }

    /// Marks a movie, an episode or (no episode, episodic item) a whole show watched.
    @discardableResult
    nonisolated func addToHistory(_ item: MediaItem, episode: Episode? = nil) async -> Bool {
        guard let (ids, anime) = SimklService.ids(item) else { return false }
        let watchedAt = IntegrationDates.iso(Date())
        let body: [String: Any]
        let bucket: String
        if let episode, anime {
            bucket = "anime"
            body = ["anime": [["ids": ids, "episodes": [["number": episode.number, "watched_at": watchedAt]]]]]
        } else if let episode {
            bucket = "shows"
            body = ["shows": [["ids": ids, "use_tvdb_anime_seasons": true,
                               "seasons": [["number": episode.season, "episodes": [["number": episode.number, "watched_at": watchedAt]]]]]]]
        } else if item.type.isEpisodic {
            bucket = "shows"
            body = ["shows": [["ids": ids, "watched_at": watchedAt]]]
        } else {
            bucket = "movies"
            body = ["movies": [["ids": ids, "watched_at": watchedAt]]]
        }
        guard let answer = try? await SimklAPI.shared.request("/sync/history", method: "POST", body: body) else { return false }
        // Simkl deduplicates silently; only items it could not match are echoed in not_found.
        if let missed = answer["not_found"]?[bucket]?.array, !missed.isEmpty { return false }
        if bucket != "movies", let missed = answer["not_found"]?["episodes"]?.array, !missed.isEmpty { return false }
        return true
    }

    /// Removes a movie or the given episodes from the history.
    @discardableResult
    nonisolated func removeFromHistory(_ item: MediaItem, episodes: [Episode] = []) async -> Bool {
        guard let (ids, anime) = SimklService.ids(item) else { return false }
        let body: [String: Any]
        if episodes.isEmpty {
            guard !item.type.isEpisodic else { return false }
            body = ["movies": [["ids": ids]]]
        } else if anime {
            body = ["anime": [["ids": ids, "episodes": episodes.map { ["number": $0.number] }]]]
        } else {
            let seasons = Dictionary(grouping: episodes, by: { $0.season }).sorted { $0.key < $1.key }.map { season, list in
                ["number": season, "episodes": list.map { ["number": $0.number] }] as [String: Any]
            }
            body = ["shows": [["ids": ids, "use_tvdb_anime_seasons": true, "seasons": seasons]]]
        }
        return (try? await SimklAPI.shared.request("/sync/history/remove", method: "POST", body: body)) != nil
    }

    // MARK: Lists

    private struct ListedTitle {
        var item: MediaItem
        var watchedEpisodes: Int
    }

    nonisolated private func titles(status: String) async -> [ListedTitle] {
        guard SimklAPI.session != nil,
              let data = try? await SimklAPI.shared.request("/sync/all-items/all/\(status)?extended=full") else { return [] }
        var out: [ListedTitle] = []
        func add(_ entries: [JSONValue]?, key: String, type: MediaType) {
            for entry in entries ?? [] {
                guard let node = entry[key] else { continue }
                let ids = node["ids"]
                guard let item = IntegrationHydrator.skeleton(type: type, title: node["title"]?.string ?? "", year: node["year"]?.int,
                                                              imdb: ids?["imdb"]?.string, tmdb: ids?["tmdb"]?.int, mal: ids?["mal"]?.int) else { continue }
                out.append(ListedTitle(item: item, watchedEpisodes: entry["watched_episodes_count"]?.int ?? 0))
            }
        }
        add(data["movies"]?.array, key: "movie", type: .movie)
        add(data["shows"]?.array, key: "show", type: .series)
        add(data["anime"]?.array, key: "show", type: .series)
        return out
    }

    /// The plan-to-watch list without artwork (ids, title and year only), for the calendar.
    nonisolated func watchlistSkeletons() async -> [MediaItem] { await titles(status: "plantowatch").map { $0.item } }
    nonisolated func watchingSkeletons() async -> [MediaItem] { await titles(status: "watching").map { $0.item } }

    /// The plan-to-watch list, hydrated with artwork.
    nonisolated func watchlist(limit: Int? = nil) async -> [MediaItem] {
        let items = await titles(status: "plantowatch").map { $0.item }
        return await IntegrationHydrator.hydrate(limit.map { Array(items.prefix($0)) } ?? items)
    }

    /// Titles the user is currently watching.
    nonisolated func watching(limit: Int? = nil) async -> [MediaItem] {
        let items = await titles(status: "watching").map { $0.item }
        return await IntegrationHydrator.hydrate(limit.map { Array(items.prefix($0)) } ?? items)
    }

    @discardableResult
    nonisolated func addToWatchlist(_ item: MediaItem) async -> Bool {
        guard let (ids, _) = SimklService.ids(item) else { return false }
        let entry: [String: Any] = ["to": "plantowatch", "ids": ids]
        let body: [String: Any] = item.type.isEpisodic ? ["shows": [entry]] : ["movies": [entry]]
        return (try? await SimklAPI.shared.request("/sync/add-to-list", method: "POST", body: body)) != nil
    }

    /// Simkl has no membership-only removal: /sync/history/remove also deletes watch history and ratings.
    /// So only a plan-to-watch entry with nothing watched is removed; anything else returns false.
    @discardableResult
    nonisolated func removeFromWatchlist(_ item: MediaItem) async -> Bool {
        guard let (ids, _) = SimklService.ids(item) else { return false }
        let identity = IntegrationIdentity(item: item)
        let listed = await titles(status: "plantowatch").first { candidate in
            let other = IntegrationIdentity(item: candidate.item)
            return (identity.imdb != nil && identity.imdb == other.imdb) || (identity.tmdb != nil && identity.tmdb == other.tmdb)
                || (identity.mal != nil && identity.mal == other.mal)
        }
        guard let listed, listed.watchedEpisodes == 0 else { return false }
        let body: [String: Any] = item.type.isEpisodic ? ["shows": [["ids": ids]]] : ["movies": [["ids": ids]]]
        return (try? await SimklAPI.shared.request("/sync/history/remove", method: "POST", body: body)) != nil
    }

    // MARK: Playback progress

    nonisolated func playbackProgress() async -> [SimklPlaybackEntry] {
        guard SimklAPI.session != nil,
              let rows = try? await SimklAPI.shared.request("/sync/playback?hide_watched=true&limit=40").array else { return [] }
        return rows.compactMap { row in
            let progress = min(100, max(0, row["progress"]?.double ?? 0))
            guard progress > 0, let id = row["id"]?.string else { return nil }
            let isMovie = row["movie"]?.object != nil && row["episode"]?.object == nil
            guard let node = isMovie ? row["movie"] : (row["show"] ?? row["anime"]), node.object != nil else { return nil }
            let ids = node["ids"]
            guard let item = IntegrationHydrator.skeleton(type: isMovie ? .movie : .series, title: node["title"]?.string ?? "",
                                                          year: node["year"]?.int, imdb: ids?["imdb"]?.string, tmdb: ids?["tmdb"]?.int,
                                                          mal: ids?["mal"]?.int, kitsu: ids?["kitsu"]?.int) else { return nil }
            let episode = row["episode"]
            return SimklPlaybackEntry(id: id, item: item, season: isMovie ? nil : (episode?["season"]?.int ?? 1),
                                      episode: isMovie ? nil : (episode?["number"] ?? episode?["episode"])?.int,
                                      progress: progress, pausedAt: IntegrationDates.parse((row["paused_at"] ?? row["watched_at"])?.string))
        }
    }

    /// Where Simkl says this title or episode was paused, as a 0…1 fraction, or nil.
    nonisolated func resumeFraction(item: MediaItem, episode: Episode? = nil) async -> Double? {
        let identity = IntegrationIdentity(item: item)
        let threshold = Double(AppSettings.shared[.trackerWatchedPercent])
        for entry in await playbackProgress() {
            let other = IntegrationIdentity(item: entry.item)
            let same = (identity.imdb != nil && identity.imdb == other.imdb) || (identity.tmdb != nil && identity.tmdb == other.tmdb)
                || (identity.mal != nil && identity.mal == other.mal) || (identity.kitsu != nil && identity.kitsu == other.kitsu)
            guard same, entry.season == episode?.season, entry.episode == episode?.number else { continue }
            return entry.progress >= threshold ? nil : entry.progress / 100
        }
        return nil
    }

    @discardableResult
    nonisolated func removePlayback(id: String) async -> Bool {
        (try? await SimklAPI.shared.request("/sync/playback/\(IntegrationHTTP.escapePath(id))", method: "DELETE")) != nil
    }
}
