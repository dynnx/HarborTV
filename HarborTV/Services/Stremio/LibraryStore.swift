import Foundation
import Observation
import UIKit

/// One card of the Continue Watching row.
struct ContinueWatchingEntry: Identifiable, Hashable {
    var item: MediaItem
    /// The video to play: nil for a movie, the episode's `video_id` for a series.
    var episodeID: String?
    var season: Int?
    var episode: Int?
    /// 0…1 of the video watched; 0 for an "up next" card.
    var progress: Double
    /// Seconds.
    var position: Double
    var duration: Double
    var lastWatched: Date?
    /// The previous episode was finished and this is the next released one.
    var isUpNext: Bool = false

    var id: String { item.id }
    var remaining: Double { max(0, duration - position) }
}

/// One title of the watch history, most recent first.
struct LibraryHistoryEntry: Identifiable, Hashable {
    var item: MediaItem
    var episodeID: String?
    var season: Int?
    var episode: Int?
    var lastWatched: Date
    var timesWatched: Int
    var isWatched: Bool
    var id: String { item.id }
}

/// A saved position for one video, kept on the device so every episode has its own progress
/// (a libraryItem only remembers the last video played).
struct StremioResumePoint: Codable, Hashable {
    var position: Double
    var duration: Double
    /// Seconds since 1970 of the playback that wrote it.
    var at: Double
}

/// What about a record still has to reach the account.
struct StremioDirtyFlags: OptionSet, Codable, Hashable {
    let rawValue: Int
    static let state = StremioDirtyFlags(rawValue: 1)
    /// Bookmark membership (`removed` / `temp`) was changed here, so the account's value must not win.
    static let membership = StremioDirtyFlags(rawValue: 2)
    /// The watched bitfield was changed here.
    static let watched = StremioDirtyFlags(rawValue: 4)
    static let all: StremioDirtyFlags = [.state, .membership, .watched]
}

/// Everything `LibraryStore` keeps for one profile, saved in the disk cache.
struct StremioLibraryMirror: Codable {
    var items: [String: StremioLibraryItem] = [:]
    var dirty: [String: StremioDirtyFlags] = [:]
    /// Keyed by video id (the record id for a movie).
    var resume: [String: StremioResumePoint] = [:]
    /// Record id → its videos in bitfield order, known once a detail page loaded them.
    var videos: [String: [StremioVideoRef]] = [:]
    /// Record id → watched video ids.
    var watched: [String: Set<String>] = [:]
    /// Episode ticks made before the record's video list was known; folded into the bitfield when it is.
    var pendingWatched: [String: Set<String>] = [:]
    var pendingUnwatched: [String: Set<String>] = [:]
    /// Record id → milliseconds since 1970 of its dismissal from Continue Watching.
    var dismissed: [String: Double] = [:]
    /// The Stremio user the records belong to; empty for a signed-out library.
    var account = ""
    /// A signed-out library was carried into an account: push what the account lacks after the first pull.
    var adoptLocal = false
}

extension SettingKey where Value == Int {
    /// Percent of a video that marks it watched (50…100). 0 keeps upstream's default of 90.
    static let watchedThresholdPercent = SettingKey("library.watchedThreshold", default: 0)
    /// The same for anime.
    static let animeWatchedThresholdPercent = SettingKey("library.animeWatchedThreshold", default: 0)
}

/// The active profile's library and watch state in Stremio's libraryItem format.
/// Signed in it mirrors the account's datastore; signed out the same records live only in the disk cache.
@MainActor
@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    /// Every record that is not deleted, most recently changed first.
    private(set) var items: [StremioLibraryItem] = []
    private(set) var continueWatching: [ContinueWatchingEntry] = []
    /// Bookmarked titles, most recently added first.
    private(set) var watchlist: [MediaItem] = []
    private(set) var history: [LibraryHistoryEntry] = []
    var isSyncing = false
    var lastSyncError: String?
    /// Bumped on every change, so views that call `progress` or `isWatched` re-render.
    private(set) var revision = 0

    @ObservationIgnored var mirror = StremioLibraryMirror()
    @ObservationIgnored var generation = 0
    @ObservationIgnored var file = ""
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var pushTask: Task<Void, Never>?
    @ObservationIgnored var pushDeadline = Date.distantFuture
    @ObservationIgnored var isPulling = false
    @ObservationIgnored var isPushing = false
    @ObservationIgnored var lastSignature: String?
    @ObservationIgnored var lastPull = Date.distantPast

    /// A series checkpoint at or past this ratio is finished: it advances to the next episode instead of resuming.
    static let finishedRatio = 0.9
    /// Below this the player restarts instead of resuming; at or above `restartRatio` too.
    static let minimumResumeSeconds = 6.0
    static let restartRatio = 0.85
    /// Videos shorter than this are stubs (trailers, error clips) and never recorded.
    static let stubDurationSeconds = 150.0
    /// How long a finished episode keeps offering its successor.
    static let upNextWindow: TimeInterval = 45 * 86400
    static let resumeLimit = 3000

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        center.addObserver(forName: .stremioSessionChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.flush() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        reload()
    }

    // MARK: Loading

    private func reload() {
        if !file.isEmpty { saveNow() }
        generation += 1
        saveTask?.cancel(); saveTask = nil
        pushTask?.cancel(); pushTask = nil
        pushDeadline = .distantFuture
        lastSignature = nil
        lastPull = .distantPast
        lastSyncError = nil

        file = AppSettings.shared.profileFile("stremio-library.json")
        var loaded = DiskCache.data.load(StremioLibraryMirror.self, file) ?? StremioLibraryMirror()
        let user = StremioAccount.shared.user
        let account = user.map { $0.id.isEmpty ? $0.email : $0.id } ?? ""
        if loaded.account != account {
            if loaded.account.isEmpty {
                loaded.account = account
                loaded.adoptLocal = !loaded.items.isEmpty
            } else {
                // Another account's records (or a signed-out profile that still holds an account's) never mix.
                loaded = StremioLibraryMirror()
                loaded.account = account
            }
        }
        mirror = loaded
        rebuild()
        revision &+= 1
        NotificationCenter.default.post(name: .harborLibraryChanged, object: nil)
        Task { await refresh(force: true) }
    }

    func saveNow() {
        saveTask?.cancel(); saveTask = nil
        guard !file.isEmpty else { return }
        DiskCache.data.save(file, mirror)
    }

    func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            let snapshot = self.mirror, file = self.file
            Task.detached(priority: .utility) { DiskCache.data.save(file, snapshot) }
        }
    }

    /// Call after any change to `mirror`.
    func changed() {
        rebuild()
        revision &+= 1
        scheduleSave()
        NotificationCenter.default.post(name: .harborLibraryChanged, object: nil)
    }

    // MARK: Lookup

    func record(for item: MediaItem) -> StremioLibraryItem? {
        let primary = StremioLibraryIDs.recordID(for: item)
        if let hit = mirror.items[primary] { return hit }
        if item.id != primary, let hit = mirror.items[item.id] { return hit }
        if let imdb = item.imdbID, imdb != primary, let hit = mirror.items[imdb] { return hit }
        return nil
    }

    /// The id a title's record has, or would be created with.
    func recordID(for item: MediaItem) -> String { record(for: item)?.id ?? StremioLibraryIDs.recordID(for: item) }

    /// Maps an episode id from any metadata source to the `video_id` of this record.
    func videoID(recordID: String, episodeID: String?) -> String {
        guard let episodeID, episodeID != recordID else { return recordID }
        if episodeID.split(separator: ":").first == recordID.split(separator: ":").first { return episodeID }
        let parts = episodeID.split(separator: ":")
        guard parts.count >= 3, let season = Int(parts[parts.count - 2]), let number = Int(parts[parts.count - 1]) else { return episodeID }
        return "\(recordID):\(season):\(number)"
    }

    func isInLibrary(_ item: MediaItem) -> Bool {
        _ = revision
        return record(for: item)?.isBookmarked == true
    }

    func isInLibrary(id: String) -> Bool {
        _ = revision
        return mirror.items[id]?.isBookmarked == true
    }

    /// Saved position and duration in seconds for a movie (`episodeID` nil) or one episode.
    func progress(for item: MediaItem, episodeID: String?) -> (position: Double, duration: Double)? {
        _ = revision
        let id = recordID(for: item)
        let video = videoID(recordID: id, episodeID: episodeID)
        if let point = mirror.resume[video], point.position > 0 { return (point.position, point.duration) }
        guard let state = mirror.items[id]?.state, state.timeOffset > 0, (state.videoID ?? id) == video else { return nil }
        return (Double(state.timeOffset) / 1000, Double(state.duration) / 1000)
    }

    /// Where playback should start, or nil to start from the beginning (nothing saved, barely started, or practically finished).
    func resumePosition(for item: MediaItem, episodeID: String?) -> Double? {
        guard let saved = progress(for: item, episodeID: episodeID), saved.position >= Self.minimumResumeSeconds else { return nil }
        if saved.duration > 0, saved.position / saved.duration >= Self.restartRatio { return nil }
        return saved.position
    }

    /// The fraction that counts as watched for this title: the user's setting, else 0.9.
    func watchedThreshold(isAnime: Bool) -> Double {
        let configured = AppSettings.shared[isAnime ? .animeWatchedThresholdPercent : .watchedThresholdPercent]
        return configured > 0 ? Double(min(100, max(50, configured))) / 100 : 0.9
    }

    func isWatched(item: MediaItem, episode: Episode?) -> Bool {
        _ = revision
        let id = recordID(for: item)
        guard let episode else { return mirror.items[id]?.isWatchedTitle == true }
        let video = StremioLibraryIDs.videoID(recordID: id, episode: episode)
        if mirror.watched[id]?.contains(video) == true { return true }
        if mirror.pendingUnwatched[id]?.contains(video) == true { return false }
        let threshold = watchedThreshold(isAnime: item.type == .anime || item.isAnimeID)
        if let state = mirror.items[id]?.state, state.videoID == video {
            if let ratio = state.ratio { if ratio >= threshold { return true } } else if state.flaggedWatched > 0 { return true }
        }
        if let point = mirror.resume[video], point.duration > 0, point.position / point.duration >= threshold { return true }
        return false
    }

    /// Watched video ids of a series, for ticking a whole episode list at once.
    func watchedVideoIDs(for item: MediaItem) -> Set<String> {
        _ = revision
        return mirror.watched[recordID(for: item)] ?? []
    }

    // MARK: Derived lists

    private func rebuild() {
        let all = Array(mirror.items.values)
        items = all.filter { !$0.isDeleted }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        watchlist = all.filter(\.isBookmarked)
            .sorted { ($0.created ?? $0.modified ?? .distantPast) > ($1.created ?? $1.modified ?? .distantPast) }
            .map(\.mediaItem)
        history = all.compactMap { record -> LibraryHistoryEntry? in
            let state = record.state
            guard !record.isDeleted, let last = state.lastWatchedDate,
                  state.timesWatched > 0 || state.flaggedWatched > 0 || state.timeWatched > 0 || state.timeOffset > 0 else { return nil }
            let coordinates = record.isSeries ? record.episodeCoordinates : nil
            return LibraryHistoryEntry(item: record.mediaItem, episodeID: record.isSeries && state.videoID != record.id ? state.videoID : nil,
                                       season: coordinates?.season, episode: coordinates?.episode, lastWatched: last,
                                       timesWatched: state.timesWatched, isWatched: record.isWatchedTitle)
        }.sorted { $0.lastWatched > $1.lastWatched }
        continueWatching = buildContinueWatching(all)
    }

    private func isFinishedSeriesCheckpoint(_ record: StremioLibraryItem) -> Bool {
        guard record.isSeries, let coordinates = record.episodeCoordinates, coordinates.season >= 1, coordinates.episode >= 1 else { return false }
        // Only a positive duration proves how much was watched; without one the watched flag decides.
        if let ratio = record.state.ratio { return ratio >= Self.finishedRatio }
        return record.state.flaggedWatched > 0
    }

    /// Upstream's membership rule for a library record (without the external-tracker branches).
    private func isContinueWatchingMember(_ record: StremioLibraryItem, resume: StremioResumePoint?) -> Bool {
        let state = record.state
        let local = resume?.position ?? 0
        if record.removed, state.timeOffset <= 0, local <= 0 { return false }
        let finishedByRatio = (state.ratio ?? 0) >= Self.finishedRatio
        if record.type == "movie", state.flaggedWatched > 0 || finishedByRatio { return false }
        if state.timeOffset > 0 { return true }
        if record.isSeries, let coordinates = record.episodeCoordinates, coordinates.season > 0, coordinates.episode > 0,
           state.flaggedWatched == 0 { return true }
        if state.flaggedWatched > 0 { return false }
        guard local > 0, let resume else { return false }
        if resume.duration > 0, resume.position / resume.duration >= Self.finishedRatio { return false }
        return true
    }

    private func nextVideo(after record: StremioLibraryItem) -> StremioVideoRef? {
        guard let videos = mirror.videos[record.id], let current = record.state.videoID,
              let index = videos.firstIndex(where: { $0.id == current }) else { return nil }
        let watched = mirror.watched[record.id] ?? []
        return videos[(index + 1)...].first { $0.season >= 1 && $0.isReleased && !watched.contains($0.id) }
    }

    private func buildContinueWatching(_ all: [StremioLibraryItem]) -> [ContinueWatchingEntry] {
        let now = Date()
        var entries: [(at: Date, entry: ContinueWatchingEntry)] = []
        for record in all where !record.isDeleted && record.type != "other" && !record.id.hasPrefix("iptv:") {
            let state = record.state
            let resume = mirror.resume[state.videoID ?? record.id]
            let resumeDate = resume.map { Date(timeIntervalSince1970: $0.at) }
            // Real playback time first; `_mtime` only when nothing else exists, since maintenance moves it too.
            let playedAt = [state.lastWatchedDate, resumeDate].compactMap { $0 }.max()
            let at = playedAt ?? record.modified ?? .distantPast
            if let dismissed = mirror.dismissed[record.id], dismissed >= (playedAt ?? .distantPast).timeIntervalSince1970 * 1000 { continue }

            if isFinishedSeriesCheckpoint(record) {
                guard now.timeIntervalSince(at) <= Self.upNextWindow, let next = nextVideo(after: record) else { continue }
                entries.append((at, ContinueWatchingEntry(item: record.mediaItem, episodeID: next.id, season: next.season, episode: next.number,
                                                           progress: 0, position: 0, duration: 0, lastWatched: playedAt, isUpNext: true)))
                continue
            }
            guard isContinueWatchingMember(record, resume: resume) else { continue }
            let position = state.timeOffset > 0 ? Double(state.timeOffset) / 1000 : (resume?.position ?? 0)
            let duration = state.timeOffset > 0 ? Double(state.duration) / 1000 : (resume?.duration ?? 0)
            let coordinates = record.isSeries ? record.episodeCoordinates : nil
            entries.append((at, ContinueWatchingEntry(
                item: record.mediaItem, episodeID: record.isSeries && state.videoID != record.id ? state.videoID : nil,
                season: coordinates?.season, episode: coordinates?.episode,
                progress: duration > 0 ? min(1, max(0, position / duration)) : 0,
                position: position, duration: duration, lastWatched: playedAt)))
        }
        return entries.sorted { $0.at > $1.at }.map(\.entry)
    }
}
