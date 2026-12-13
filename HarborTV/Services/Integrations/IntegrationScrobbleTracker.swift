import Foundation

/// Turns the player's progress reports into tracker scrobble actions, following upstream's scrobble hooks:
/// nothing for stubs under 150 s, "start" when playback moves, "pause" when it stands still, a resync "start"
/// after a seek (at most every 30 s), and one "stop" once the watched threshold is passed.
struct IntegrationScrobbleTracker {
    enum Action: Equatable {
        case start(Double), pause(Double), stop(Double)

        var name: String {
            switch self {
            case .start: return "start"
            case .pause: return "pause"
            case .stop: return "stop"
            }
        }
        var progress: Double {
            switch self {
            case .start(let p), .pause(let p), .stop(let p): return p
            }
        }
    }

    private enum Last { case start, pause, stop }

    /// Clips shorter than this never scrobble (trailers, samples).
    static let stubSeconds: Double = 150

    private var key: String?
    private var last: Last?
    private var maxProgress: Double = 0
    private var lastPosition: Double?
    private var lastAt = Date.distantPast
    private var lastResync = Date.distantPast

    static func key(for request: PlaybackRequest) -> String? {
        guard let item = request.item else { return nil }
        return "\(item.id)|\(request.episode?.season ?? -1)|\(request.episode?.number ?? -1)"
    }

    mutating func reset(key newKey: String?) {
        key = newKey; last = nil; maxProgress = 0; lastPosition = nil
        lastAt = .distantPast; lastResync = .distantPast
    }

    /// Feed one progress report. `threshold` is the watched percentage (0…100).
    mutating func progress(key newKey: String, position: Double, duration: Double, finished: Bool,
                           threshold: Double, now: Date = Date()) -> Action? {
        if key != newKey { reset(key: newKey) }
        guard duration >= Self.stubSeconds else { return nil }
        let percent = min(100, max(0, position / duration * 100))
        maxProgress = max(maxProgress, percent)
        defer { lastPosition = position; lastAt = now }
        if last == .stop { return nil }
        if finished || percent >= 99.5 {
            last = .stop
            return .stop(100)
        }
        guard let previous = lastPosition else {
            last = .start
            return .start(percent)
        }
        let moved = position - previous
        let elapsed = now.timeIntervalSince(lastAt)
        if last == .start {
            if elapsed >= 1.5, abs(moved) < 0.25 {
                last = .pause
                return .pause(percent)
            }
            let isSeek = abs(moved) > 8 && (elapsed < 1.5 || abs(moved / max(0.001, elapsed)) > 4)
            if isSeek, now.timeIntervalSince(lastResync) >= 30 {
                lastResync = now
                return .start(percent)
            }
            return nil
        }
        if abs(moved) >= 0.25 {
            last = .start
            return .start(percent)
        }
        return nil
    }

    /// An explicit pause from the player.
    mutating func paused(key newKey: String, position: Double, duration: Double) -> Action? {
        guard key == newKey, last == .start, duration >= Self.stubSeconds else { return nil }
        let percent = min(100, max(0, position / duration * 100))
        maxProgress = max(maxProgress, percent)
        last = .pause
        return .pause(percent)
    }

    /// The player closed or moved on: stop when the threshold was reached, otherwise pause to keep the resume point.
    mutating func stopped(key newKey: String, position: Double, duration: Double, threshold: Double) -> Action? {
        guard key == newKey, last == .start || last == .pause else { return nil }
        defer { reset(key: nil) }
        guard duration >= Self.stubSeconds else { return nil }
        let percent = min(100, max(maxProgress, position / duration * 100))
        return percent >= threshold ? .stop(100) : .pause(percent)
    }
}

/// One entry point for the player hooks: fans playback events out to Trakt, Simkl, AniList, MyAnimeList and the media server
/// the stream came from. Install with
///
///     PlayerHooks.reportProgress = IntegrationPlayback.progress
///     PlayerHooks.playbackStopped = IntegrationPlayback.stopped
enum IntegrationPlayback {
    static func progress(_ request: PlaybackRequest, position: Double, duration: Double, finished: Bool) {
        Task { @MainActor in
            TraktService.shared.playbackProgress(request, position: position, duration: duration, finished: finished)
            SimklService.shared.playbackProgress(request, position: position, duration: duration, finished: finished)
            AniListService.shared.playbackProgress(request, position: position, duration: duration, finished: finished)
            MALService.shared.playbackProgress(request, position: position, duration: duration, finished: finished)
            MediaServerStore.shared.playbackProgress(request, position: position, duration: duration, finished: finished)
        }
    }

    static func paused(_ request: PlaybackRequest, position: Double, duration: Double) {
        Task { @MainActor in
            TraktService.shared.playbackPaused(request, position: position, duration: duration)
            SimklService.shared.playbackPaused(request, position: position, duration: duration)
            AniListService.shared.playbackPaused(request, position: position, duration: duration)
            MALService.shared.playbackPaused(request, position: position, duration: duration)
        }
    }

    static func stopped(_ request: PlaybackRequest, position: Double, duration: Double) {
        Task { @MainActor in
            TraktService.shared.playbackStopped(request, position: position, duration: duration)
            SimklService.shared.playbackStopped(request, position: position, duration: duration)
            AniListService.shared.playbackStopped(request, position: position, duration: duration)
            MALService.shared.playbackStopped(request, position: position, duration: duration)
            MediaServerStore.shared.playbackStopped(request, position: position, duration: duration)
        }
    }
}
