import Foundation

/// Plays audiobooks and podcasts in Harbor's player and keeps the server told where the listener is.
@MainActor
enum AudiobookPlayer {
    private struct Open {
        let play: AudioPlayback
        let client: AudiobookshelfClient
        var position: Double
        var at: Date
        /// Time heard that the server hasn't been told of.
        var unsent = 0.0
        var sent = Date()
    }
    private static var open: [UUID: Open] = [:]

    /// Opens the item in the player, from where it was left or from `position`.
    static func start(_ item: AudioItem, episode: AudioEpisode?, at position: Double? = nil) async throws {
        guard let client = OwnServers.audio(item.serverId) else { throw OwnServerError.plain("The server this came from is no longer added.") }
        let play = try await client.play(item, episode: episode)
        try Task.checkCancellation()
        let start = position ?? play.startAt
        var request = PlaybackRequest(url: play.parts[0].url, title: episode?.title ?? item.title)
        request.subtitle = episode == nil ? item.author : item.title
        request.headers = play.headers
        request.parts = play.parts.map { PlaybackPart(url: $0.url, duration: $0.duration, title: $0.title) }
        request.artwork = URL(string: item.cover)
        let named = play.chapters.isEmpty && play.parts.count > 1
            ? play.parts.enumerated().map { AudioChapter(id: $0.offset, title: "Part \($0.offset + 1)", start: $0.element.start, end: $0.element.start + $0.element.duration) }
            : play.chapters
        request.chapters = named.map { PlaybackChapter(id: $0.id, title: $0.title, start: $0.start) }
        // Never nil: the player would look for a saved position of its own.
        request.startAt = start
        request.sourceLabel = OwnServers.server(item.serverId)?.name
        open[request.id] = Open(play: play, client: client, position: start, at: Date())
        PlayerPresenter.shared.play(request)
    }

    /// Adds itself to the player's hooks. Called once at launch, after the others.
    static func install() {
        let report = PlayerHooks.reportProgress
        PlayerHooks.reportProgress = { request, position, duration, finished in
            guard !request.parts.isEmpty else { return report(request, position, duration, finished) }
            Task { @MainActor in heard(request.id, position) }
        }
        let stopped = PlayerHooks.playbackStopped
        PlayerHooks.playbackStopped = { request, position, duration in
            guard !request.parts.isEmpty else { return stopped(request, position, duration) }
            Task { @MainActor in
                heard(request.id, position, closing: true)
                NotificationCenter.default.post(name: .harborAudioProgress, object: nil)
            }
        }
    }

    private static func heard(_ id: UUID, _ position: Double, closing: Bool = false) {
        guard var now = open[id] else { return }
        // Only what really played counts as listened to: not the pauses, and not the parts that were skipped.
        let passed = Date().timeIntervalSince(now.at), moved = position - now.position
        if moved > 0, moved <= passed * 4 + 2 { now.unsent += min(moved, passed) }
        now.position = position
        now.at = Date()
        let due = closing || Date().timeIntervalSince(now.sent) >= 12
        let listened = now.unsent
        if due { now.unsent = 0; now.sent = Date() }
        open[id] = closing ? nil : now
        guard due else { return }
        let play = now.play, client = now.client
        Task { await client.report(play, position: position, listened: listened, closing: closing) }
    }
}

extension Notification.Name {
    /// An audiobook or podcast was closed, so its place has changed.
    static let harborAudioProgress = Notification.Name("harbor.audioProgress")
}
