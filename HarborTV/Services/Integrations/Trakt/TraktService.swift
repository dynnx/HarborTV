import Foundation
import Observation

/// The active profile's Trakt connection: device-code sign in, profile, scrobbling.
/// List reads and writes live in `TraktService+Library.swift`.
@MainActor
@Observable
final class TraktService {
    static let shared = TraktService()

    private(set) var session: TraktSession?
    private(set) var profile: TraktProfile?
    private(set) var signInState: TraktSignInState = .idle
    /// Ids ("tt…" and "tmdb:<id>") of the titles on the watchlist, for bookmark badges. Filled by `watchlist()`.
    internal(set) var watchlistKeys: Set<String> = []

    var isConnected: Bool { session != nil }
    var username: String? { session?.username ?? profile?.username }

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var tracker = IntegrationScrobbleTracker()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        session = TraktAPI.session
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reloadForProfile() }
        })
        observers.append(center.addObserver(forName: .harborTrackersChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sessionDidChange() }
        })
        Task { await self.start() }
    }

    private func start() async {
        guard let session else { return }
        if session.shouldRefresh { _ = await TraktRefresher.shared.refresh() }
        await refreshProfile()
    }

    private func reloadForProfile() {
        cancelSignIn()
        profile = nil
        watchlistKeys = []
        tracker.reset(key: nil)
        session = TraktAPI.session
        Task { await self.start() }
    }

    private func sessionDidChange() {
        let stored = TraktAPI.session
        guard stored != session else { return }
        let accountChanged = stored?.username != session?.username
        session = stored
        if stored == nil || accountChanged {
            profile = nil
            watchlistKeys = []
            TraktLibraryCache.shared.clear()
        }
    }

    // MARK: Sign in

    /// Starts the device-code flow. Show `userCode` and `verificationURL` on screen; the store polls until the
    /// user authorises (then `isConnected` turns true and `signInState` returns to `.idle`), the code expires or is denied.
    @discardableResult
    func beginSignIn() async throws -> TraktDeviceCode {
        cancelSignIn()
        let code: TraktDeviceCode
        do { code = try await TraktAPI.requestDeviceCode() }
        catch {
            signInState = .failed(error.localizedDescription)
            throw error
        }
        signInState = .waiting(code)
        let profileID = AppSettings.shared.activeProfileID
        pollTask = Task { [weak self] in
            var interval = code.pollInterval
            let started = Date()
            while !Task.isCancelled {
                if Date().timeIntervalSince(started) >= code.expiresIn {
                    self?.finishSignIn(.expired)
                    return
                }
                let result = await TraktAPI.pollDeviceToken(code.deviceCode)
                if Task.isCancelled { return }
                switch result {
                case .authorized(var granted):
                    granted.username = await TraktAPI.fetchUsername(granted)
                    guard !Task.isCancelled, AppSettings.shared.activeProfileID == profileID else { return }
                    TraktAPI.store(granted)
                    self?.session = granted
                    self?.finishSignIn(.idle)
                    await self?.refreshProfile()
                    return
                case .pending: break
                case .slowDown: interval += 5
                case .expired: self?.finishSignIn(.expired); return
                case .denied: self?.finishSignIn(.denied); return
                case .failed(let message): self?.finishSignIn(.failed(message)); return
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
        return code
    }

    private func finishSignIn(_ state: TraktSignInState) {
        signInState = state
        pollTask = nil
    }

    func cancelSignIn() {
        pollTask?.cancel()
        pollTask = nil
        signInState = .idle
    }

    func signOut() {
        cancelSignIn()
        TraktAPI.store(nil)
        session = nil
        profile = nil
        watchlistKeys = []
        tracker.reset(key: nil)
        TraktLibraryCache.shared.clear()
    }

    /// Reloads the user's profile (name, avatar, VIP flag).
    func refreshProfile() async {
        guard isConnected else { profile = nil; return }
        guard let json = try? await TraktAPI.json("/users/me?extended=full"), let username = json["username"]?.string else { return }
        profile = TraktProfile(username: username, name: json["name"]?.string?.nilIfEmpty,
                               avatar: TraktService.avatarURL(json["images"]?["avatar"]?["full"]?.string),
                               isVIP: json["vip"]?.bool ?? false, isPrivate: json["private"]?.bool ?? false)
        if var current = session, current.username != username {
            current.username = username
            session = current
            TraktAPI.store(current)
        }
    }

    nonisolated static func avatarURL(_ raw: String?) -> URL? {
        guard let url = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return nil }
        if url.hasPrefix("//") { return URL(string: "https:\(url)") }
        if url.hasPrefix("http://") { return URL(string: "https://\(url.dropFirst(7))") }
        if url.hasPrefix("https://") { return URL(string: url) }
        if url.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}/"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return URL(string: "https://\(url)")
        }
        return nil
    }

    // MARK: Scrobbling

    /// Sends one scrobble. A "stop" is retried once and treats 409 (already scrobbled) as success.
    @discardableResult
    nonisolated func scrobble(_ action: IntegrationScrobbleTracker.Action, target: TraktTarget) async -> TraktScrobbleOutcome {
        guard var body = target.scrobbleBody, let owner = TraktAPI.session else { return .failed }
        let profile = AppSettings.shared.activeProfileID
        func owned() -> Bool {
            guard AppSettings.shared.activeProfileID == profile, let current = TraktAPI.session else { return false }
            return owner.username != nil ? current.username == owner.username : true
        }
        body["progress"] = (min(100, max(0, action.progress)) * 100).rounded() / 100
        let isStop = action.name == "stop"
        for attempt in 0..<2 {
            guard owned() else { return .failed }
            do {
                let answer = try await TraktAPI.json("/scrobble/\(action.name)", method: "POST", body: body)
                guard owned() else { return .failed }
                // The stop endpoint may acknowledge a pause instead of writing history.
                if isStop, answer["action"]?.string != "scrobble" { return .failed }
                if isStop { TraktLibraryCache.shared.clear() }
                return .recorded
            } catch {
                if isStop, (error as? TraktAPI.Failure)?.status == 409 { return .alreadyRecorded }
                if attempt == 0, isStop {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    continue
                }
                return .failed
            }
        }
        return .failed
    }

    @discardableResult
    nonisolated func scrobble(_ action: IntegrationScrobbleTracker.Action, item: MediaItem, episode: Episode? = nil) async -> TraktScrobbleOutcome {
        guard let target = TraktTarget(item: item, episode: episode) else { return .failed }
        return await scrobble(action, target: target)
    }

    private func scrobblingTarget(_ request: PlaybackRequest) -> (key: String, target: TraktTarget)? {
        guard isConnected, AppSettings.shared[.traktScrobbleEnabled], request.kind == .video,
              let item = request.item, let key = IntegrationScrobbleTracker.key(for: request),
              let target = TraktTarget(item: item, episode: request.episode), target.scrobbleBody != nil else { return nil }
        return (key, target)
    }

    private func dispatch(_ action: IntegrationScrobbleTracker.Action?, _ target: TraktTarget) {
        guard let action else { return }
        Task.detached { [weak self] in _ = await self?.scrobble(action, target: target) }
    }

    /// Player hook: call on every progress report (see `IntegrationPlayback`).
    func playbackProgress(_ request: PlaybackRequest, position: Double, duration: Double, finished: Bool) {
        guard let (key, target) = scrobblingTarget(request) else { return }
        dispatch(tracker.progress(key: key, position: position, duration: duration, finished: finished,
                                  threshold: Double(AppSettings.shared[.trackerWatchedPercent])), target)
    }

    func playbackPaused(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, target) = scrobblingTarget(request) else { return }
        dispatch(tracker.paused(key: key, position: position, duration: duration), target)
    }

    func playbackStopped(_ request: PlaybackRequest, position: Double, duration: Double) {
        guard let (key, target) = scrobblingTarget(request) else { return }
        dispatch(tracker.stopped(key: key, position: position, duration: duration,
                                 threshold: Double(AppSettings.shared[.trackerWatchedPercent])), target)
    }
}
