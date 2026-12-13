import Foundation
import Observation

/// The active profile's MyAnimeList connection: PKCE authorization (the code is typed or pasted back on the TV),
/// token refresh and episode progress for anime-catalog titles.
@MainActor
@Observable
final class MALService {
    static let shared = MALService()

    /// How long an authorize link stays usable.
    static let attemptLifetime: TimeInterval = 15 * 60

    private struct Pending {
        var verifier: String
        var state: String
        var clientID: String
        var own: Bool
        var at: Date
        var profileID: String
    }

    private(set) var session: MALSession?
    /// True while a typed code is being exchanged.
    private(set) var isWorking = false
    private(set) var failure: String?
    private(set) var lastUpdate: String?
    private(set) var isSyncing = false
    private(set) var syncSummary: String?

    var isConnected: Bool { session != nil }
    var username: String? { session?.username.nilIfEmpty }

    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var tracker = IntegrationScrobbleTracker()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        session = MALAPI.session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        })
        observers.append(center.addObserver(forName: .harborTrackersChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, MALAPI.session != self.session else { return }
                self.session = MALAPI.session
            }
        })
    }

    private func reload() {
        pending = nil
        failure = nil
        lastUpdate = nil
        syncSummary = nil
        tracker.reset(key: nil)
        session = MALAPI.session
    }

    // MARK: Sign in

    private static func randomToken(_ length: Int = 64) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count, using: &rng)] })
    }

    /// Starts a fresh attempt and returns its authorize link (shown as a QR code). The code that MyAnimeList hands
    /// back only works with this attempt, so a new link invalidates the one before.
    func beginAuthorization() -> String {
        let own = MALAPI.ownClientID
        let attempt = Pending(verifier: Self.randomToken(), state: Self.randomToken(32),
                              clientID: own.isEmpty ? MALAPI.harborClientID : own, own: !own.isEmpty,
                              at: Date(), profileID: AppSettings.shared.activeProfileID)
        pending = attempt
        failure = nil
        return MALAPI.authorizeURL(clientID: attempt.clientID, verifier: attempt.verifier, state: attempt.state)
    }

    func cancelAuthorization() {
        pending = nil
        failure = nil
    }

    /// Finishes the attempt with what the viewer entered: the code, or the whole address of the page they landed on.
    func connect(pasted: String) async {
        let text = AnimeListText.cleaned(pasted)
        guard !text.isEmpty, !isWorking else { return }
        guard let attempt = pending, Date().timeIntervalSince(attempt.at) < Self.attemptLifetime,
              attempt.profileID == AppSettings.shared.activeProfileID else {
            failure = "That attempt expired. Get a new QR code and authorize once more."
            pending = nil
            return
        }
        if let state = AnimeListText.parameter("state", in: text), state != attempt.state {
            failure = "This authorization belongs to another attempt. Scan the QR code on this screen and authorize again."
            return
        }
        let code = AnimeListText.parameter("code", in: text) ?? text
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            let tokens = try await MALAPI.exchange(code: code, verifier: attempt.verifier, clientID: attempt.clientID, own: attempt.own)
            let name = await MALAPI.username(token: tokens.access) ?? "MyAnimeList"
            guard AppSettings.shared.activeProfileID == attempt.profileID else { return }
            let granted = MALSession(accessToken: tokens.access, refreshToken: tokens.refresh,
                                     expiresAt: Date().addingTimeInterval(tokens.expiresIn),
                                     username: name, clientID: attempt.clientID, ownApp: attempt.own)
            MALAPI.store(granted)
            session = granted
            pending = nil
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    func clearFailure() { failure = nil }

    func signOut() {
        pending = nil
        MALAPI.store(nil)
        session = nil
        failure = nil
        lastUpdate = nil
        syncSummary = nil
        tracker.reset(key: nil)
    }

    // MARK: Progress

    /// Records that `chapter` of a manga was read. Never lowers existing progress, and leaves a completed entry alone.
    /// False means try again later.
    func markRead(malID: Int, chapter: Int, title: String) async -> Bool {
        guard MALAPI.session != nil, chapter > 0 else { return false }
        let profileID = AppSettings.shared.activeProfileID
        do {
            let info = try await MALAPI.shared.request("/manga/\(malID)?fields=num_chapters,my_list_status")
            let total = info["num_chapters"]?.int ?? 0
            let current = info["my_list_status"]?["num_chapters_read"]?.int ?? 0
            let status = info["my_list_status"]?["status"]?.string
            if status == "completed" || (current >= chapter && status == "reading") { return true }
            let progress = max(current, total > 0 ? min(chapter, total) : chapter)
            let completed = total > 0 && progress >= total
            guard AppSettings.shared.activeProfileID == profileID else { return false }
            _ = try await MALAPI.shared.request("/manga/\(malID)/my_list_status", method: "PATCH",
                                                form: [("status", completed ? "completed" : "reading"), ("num_chapters_read", String(progress))])
            if AppSettings.shared.activeProfileID == profileID {
                lastUpdate = "\(title): chapter \(progress)" + (completed ? " (completed)" : "")
            }
            return true
        } catch let error as AnimeListFailure where error.status == 404 {
            return true
        } catch {
            return false
        }
    }

    /// Records that the target's episode was watched. Never lowers existing progress, and leaves completed or
    /// rewatching entries alone. `known` is the entry from a list snapshot, when the caller already has one.
    @discardableResult
    func markWatched(_ target: AnimeListTarget, malID resolved: Int? = nil, known: MALEntry? = nil) async -> AnimeListOutcome {
        guard MALAPI.session != nil, target.episode > 0 else { return .skipped }
        let profileID = AppSettings.shared.activeProfileID
        let found: Int?
        if let resolved { found = resolved } else { found = await target.malID() }
        guard let id = found else { return .skipped }
        do {
            let entry: MALEntry
            if let known { entry = known } else { entry = try await MALAPI.shared.entry(id: id) }
            if entry.status == "completed" || entry.isRewatching { return .unchanged }
            if entry.total > 0, target.episode > entry.total { return .skipped }   // belongs to a split sequel entry
            if entry.watched >= target.episode, entry.status == "watching" { return .unchanged }
            let progress = max(entry.watched, target.episode)
            let completed = entry.total > 0 && progress >= entry.total
            guard AppSettings.shared.activeProfileID == profileID else { return .skipped }
            try await MALAPI.shared.save(id: id, progress: progress, status: completed ? "completed" : "watching")
            if AppSettings.shared.activeProfileID == profileID {
                lastUpdate = AnimeListText.note(target, progress: progress, completed: completed)
            }
            return .updated(progress: progress, completed: completed)
        } catch {
            return .failed
        }
    }

    /// Sends the furthest watched episode of every anime title in this profile's library to MyAnimeList.
    func syncNow() async {
        guard session != nil, !isSyncing else { return }
        isSyncing = true
        syncSummary = nil
        defer { isSyncing = false }
        let profileID = AppSettings.shared.activeProfileID
        func stillMine() -> Bool { AppSettings.shared.activeProfileID == profileID && MALAPI.session != nil }

        // One list read: it refreshes the token when needed and tells early whether the account still answers.
        let snapshot: [Int: MALEntry]
        do {
            snapshot = try await MALAPI.shared.list()
        } catch {
            guard AppSettings.shared.activeProfileID == profileID else { return }
            syncSummary = MALAPI.session == nil ? "MyAnimeList signed this Apple TV out. Connect again." : "Could not reach MyAnimeList. Try again later."
            return
        }
        guard stillMine() else { return }
        if let me = try? await MALAPI.shared.request("/users/@me"), let name = me["name"]?.string?.nilIfEmpty,
           stillMine(), var renamed = MALAPI.session, renamed.username != name {
            renamed.username = name
            MALAPI.store(renamed)
            session = renamed
        }
        let targets = AnimeListTarget.libraryTargets(limit: 60)
        guard !targets.isEmpty else {
            syncSummary = "Up to date. No watched anime on this Apple TV yet."
            return
        }
        var updated = 0, failed = 0, unmatched = 0
        for target in targets {
            guard stillMine() else { return }
            guard let id = await target.malID() else { unmatched += 1; continue }
            let known = snapshot[id]
            if let known, known.status == "completed" || known.isRewatching || (known.watched >= target.episode && known.status == "watching") {
                continue
            }
            // A listed title with a known length needs no second read; anything else is looked up.
            switch await markWatched(target, malID: id, known: (known?.total ?? 0) > 0 ? known : nil) {
            case .updated: updated += 1
            case .failed: failed += 1
            case .skipped, .unchanged: break
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        guard stillMine() else { return }
        var parts = [updated == 0 ? "Up to date" : "Updated \(updated) title\(updated == 1 ? "" : "s")"]
        if failed > 0 { parts.append("\(failed) failed") }
        if unmatched > 0 { parts.append("\(unmatched) not found on MyAnimeList") }
        syncSummary = parts.joined(separator: " · ")
    }

    // MARK: Playback

    private func trackable(_ request: PlaybackRequest) -> (key: String, target: AnimeListTarget)? {
        guard isConnected, AppSettings.shared[.malSyncEnabled], request.kind == .video, let item = request.item,
              let key = IntegrationScrobbleTracker.key(for: request),
              let target = AnimeListTarget(item: item, episode: request.episode) else { return nil }
        return (key, target)
    }

    /// MyAnimeList keeps a progress counter, not a live scrobble: only the "stop" of a watched episode writes.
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
