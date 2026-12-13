import Foundation
import Observation

/// The active profile's AniList connection: sign in with the token AniList shows after authorizing, then keep
/// episode progress up to date for anime played from an anime catalog (Kitsu, MAL or AniList ids).
@MainActor
@Observable
final class AniListService {
    static let shared = AniListService()

    private(set) var session: AniListSession?
    /// True while a typed token is being checked.
    private(set) var isWorking = false
    private(set) var failure: String?
    /// "Frieren: episode 5", the last write, for the settings row.
    private(set) var lastUpdate: String?
    private(set) var isSyncing = false
    /// The result of the last "Sync now".
    private(set) var syncSummary: String?

    var isConnected: Bool { session != nil }
    var username: String? { session?.username.nilIfEmpty }

    @ObservationIgnored private var tracker = IntegrationScrobbleTracker()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        session = AniListAPI.session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        })
        observers.append(center.addObserver(forName: .harborTrackersChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, AniListAPI.session != self.session else { return }
                self.session = AniListAPI.session
            }
        })
    }

    private func reload() {
        failure = nil
        lastUpdate = nil
        syncSummary = nil
        tracker.reset(key: nil)
        session = AniListAPI.session
    }

    // MARK: Sign in

    /// Signs in with what the viewer entered: the token from AniList's PIN page, the address carrying it,
    /// or (with Harbor's client) an authorization code.
    func connect(pasted: String) async {
        guard !AnimeListText.cleaned(pasted).isEmpty, !isWorking else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        let profileID = AppSettings.shared.activeProfileID
        do {
            let token = try await AniListAPI.token(fromPasted: pasted)
            let viewer = try await AniListAPI.viewer(token: token)
            guard AppSettings.shared.activeProfileID == profileID else { return }
            let granted = AniListSession(accessToken: token, userID: viewer.id, username: viewer.name,
                                         expiresAt: Date().addingTimeInterval(365 * 24 * 3600))
            AniListAPI.store(granted)
            session = granted
        } catch is CancellationError {
        } catch let error as AnimeListFailure {
            failure = error.status == 401 || error.status == 400 ? "AniList didn't accept that token. Authorize again and enter the whole text." : error.message
        } catch {
            failure = error.localizedDescription
        }
    }

    func clearFailure() { failure = nil }

    func signOut() {
        AniListAPI.store(nil)
        session = nil
        failure = nil
        lastUpdate = nil
        syncSummary = nil
        tracker.reset(key: nil)
        if MALAPI.session == nil { MangaTracking.shared.forgetPending() }
    }

    // MARK: Progress

    /// Records that the target's episode was watched. Never lowers existing progress, and leaves completed or
    /// rewatching entries alone. `known` is the entry from a list snapshot, when the caller already has one.
    @discardableResult
    func markWatched(_ target: AnimeListTarget, mediaID resolved: Int? = nil, known: AniListProgress? = nil) async -> AnimeListOutcome {
        guard AniListAPI.session != nil, target.episode > 0 else { return .skipped }
        let profileID = AppSettings.shared.activeProfileID
        let found: Int?
        if let resolved { found = resolved } else { found = await target.anilistID() }
        guard let mediaID = found else { return .skipped }
        do {
            let fetched: AniListProgress?
            if let known { fetched = known } else { fetched = try await AniListAPI.entry(mediaID: mediaID) }
            guard let entry = fetched else { return .skipped }
            // Finished or rewatching entries are left alone: a replay must not rewrite a completed list entry.
            if entry.status == "COMPLETED" || entry.status == "REPEATING" { return .unchanged }
            if let total = entry.total, total > 0, target.episode > total { return .skipped }   // belongs to a split sequel entry
            if entry.progress >= target.episode, entry.status == "CURRENT" { return .unchanged }
            let progress = max(entry.progress, target.episode)
            let completed = (entry.total ?? 0) > 0 && progress >= (entry.total ?? 0)
            guard AppSettings.shared.activeProfileID == profileID else { return .skipped }
            try await AniListAPI.save(mediaID: mediaID, progress: progress, status: completed ? "COMPLETED" : "CURRENT")
            if AppSettings.shared.activeProfileID == profileID {
                lastUpdate = AnimeListText.note(target, progress: progress, completed: completed)
                AniListLibrary.shared.mirror(mediaID, .anime, progress: progress, status: completed ? .completed : .current)
            }
            return .updated(progress: progress, completed: completed)
        } catch {
            return .failed
        }
    }

    /// Records that `chapter` was read. Never lowers existing progress, and leaves finished or rereading entries alone.
    /// False means try again later.
    func markRead(mediaID: Int, chapter: Int, title: String) async -> Bool {
        guard AniListAPI.session != nil, chapter > 0 else { return false }
        let profileID = AppSettings.shared.activeProfileID
        do {
            let media = try await AniListAPI.graphql("""
                query ($id: Int) { Media(id: $id, type: MANGA) { id chapters mediaListEntry { id progress status } } }
                """, ["id": mediaID])["Media"]
            guard let media, media["id"]?.int != nil else { return false }
            let current = media["mediaListEntry"]?["progress"]?.int ?? 0
            let status = media["mediaListEntry"]?["status"]?.string.flatMap(AniListStatus.init)
            if status == .completed || status == .repeating || (status == .current && current >= chapter) { return true }
            // Sources sometimes count extras AniList doesn't, so the total is a ceiling.
            let total = media["chapters"]?.int ?? 0
            let progress = max(current, total > 0 ? min(chapter, total) : chapter)
            let completed = total > 0 && progress >= total
            guard AppSettings.shared.activeProfileID == profileID else { return false }
            _ = try await AniListAPI.saveEntry(mediaID: mediaID, status: completed ? .completed : .current, progress: progress, score: nil)
            if AppSettings.shared.activeProfileID == profileID {
                lastUpdate = "\(title): chapter \(progress)" + (completed ? " (completed)" : "")
                AniListLibrary.shared.mirror(mediaID, .manga, progress: progress, status: completed ? .completed : .current)
            }
            return true
        } catch let error as AnimeListFailure where error.status == 404 {
            return true     // the title is gone from AniList; retrying can't help
        } catch {
            return false
        }
    }

    /// Sends the furthest watched episode of every anime title in this profile's library to AniList.
    func syncNow() async {
        guard let current = session, !isSyncing else { return }
        isSyncing = true
        syncSummary = nil
        defer { isSyncing = false }
        let profileID = AppSettings.shared.activeProfileID
        func stillMine() -> Bool { AppSettings.shared.activeProfileID == profileID && AniListAPI.session != nil }

        // Refresh the account name, and learn early whether the token still works.
        do {
            let viewer = try await AniListAPI.viewer()
            if stillMine(), var renamed = AniListAPI.session, renamed.username != viewer.name {
                renamed.username = viewer.name
                AniListAPI.store(renamed)
                session = renamed
            }
        } catch {
            guard AppSettings.shared.activeProfileID == profileID else { return }
            syncSummary = AniListAPI.session == nil ? "AniList signed this Apple TV out. Connect again." : "Could not reach AniList. Try again later."
            return
        }
        guard stillMine() else { return }
        let targets = AnimeListTarget.libraryTargets(limit: 60)
        guard !targets.isEmpty else {
            syncSummary = "Up to date. No watched anime on this Apple TV yet."
            return
        }
        let snapshot = try? await AniListAPI.list(userID: current.userID)
        var updated = 0, failed = 0, unmatched = 0
        for target in targets {
            guard stillMine() else { return }
            guard let mediaID = await target.anilistID() else { unmatched += 1; continue }
            // With a snapshot, a title missing from it is simply not on the list yet.
            let known = snapshot.map { $0[mediaID] } ?? nil
            if let known, known.status == "COMPLETED" || known.status == "REPEATING" || (known.progress >= target.episode && known.status == "CURRENT") {
                continue
            }
            switch await markWatched(target, mediaID: mediaID, known: known) {
            case .updated: updated += 1
            case .failed: failed += 1
            case .skipped, .unchanged: break
            }
            // AniList allows about 30 requests a minute.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        guard stillMine() else { return }
        var parts = [updated == 0 ? "Up to date" : "Updated \(updated) title\(updated == 1 ? "" : "s")"]
        if failed > 0 { parts.append("\(failed) failed") }
        if unmatched > 0 { parts.append("\(unmatched) not found on AniList") }
        syncSummary = parts.joined(separator: " · ")
    }

    // MARK: Playback

    private func trackable(_ request: PlaybackRequest) -> (key: String, target: AnimeListTarget)? {
        guard isConnected, AppSettings.shared[.aniListSyncEnabled], request.kind == .video, let item = request.item,
              let key = IntegrationScrobbleTracker.key(for: request),
              let target = AnimeListTarget(item: item, episode: request.episode) else { return nil }
        return (key, target)
    }

    /// AniList keeps a progress counter, not a live scrobble: only the "stop" of a watched episode writes.
    private func dispatch(_ action: IntegrationScrobbleTracker.Action?, target: AnimeListTarget) {
        guard let action, case .stop = action else { return }
        Task { await self.markWatched(target) }
    }

    func playbackProgress(_ request: PlaybackRequest, position: Double, duration: Double, finished: Bool) {
        guard let (key, target) = trackable(request) else { return }
        dispatch(tracker.progress(key: key, position: position, duration: duration, finished: finished,
                                  threshold: Double(AppSettings.shared[.trackerWatchedPercent])), target: target)
    }

    func playbackPaused(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, target) = trackable(request) else { return }
        dispatch(tracker.paused(key: key, position: position, duration: duration), target: target)
    }

    func playbackStopped(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, target) = trackable(request) else { return }
        dispatch(tracker.stopped(key: key, position: position, duration: duration,
                                 threshold: Double(AppSettings.shared[.trackerWatchedPercent])), target: target)
    }
}
