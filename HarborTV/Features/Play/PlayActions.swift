import Foundation

/// A Play press handed to the picker that is about to be pushed (upstream `bp-play-request.ts`): the press and
/// the picker are different views, so the intent travels here and expires quickly.
@MainActor
enum PlayIntent {
    private static let lifetime: TimeInterval = 15
    private static var pending: (key: String, at: Date)?

    static func requestAutoPlay(_ item: MediaItem, _ episode: Episode?) {
        pending = (PlayStreamCache.key(item, episode), Date())
    }

    /// True once for the picker the press was meant for.
    static func takeAutoPlay(_ item: MediaItem, _ episode: Episode?) -> Bool {
        guard let intent = pending, intent.key == PlayStreamCache.key(item, episode) else { return false }
        pending = nil
        return Date().timeIntervalSince(intent.at) <= lifetime
    }
}

/// What other features call to start playback.
@MainActor
enum PlayActions {
    /// Play a movie or an episode the way the user set it up: push the picker, or push it in auto-play state.
    /// For a show without an `episode` it continues where the viewer left off, else starts the first episode;
    /// `episodes` are fetched when the caller has none.
    static func play(item: MediaItem, episode: Episode? = nil, episodes: [Episode] = [], navigate: NavigateAction) {
        guard item.type.isEpisodic, episode == nil else {
            open(item: item, episode: episode, episodes: episodes, navigate: navigate)
            return
        }
        if !episodes.isEmpty {
            open(item: item, episode: PlayEngine.startEpisode(for: item, in: episodes), episodes: episodes, navigate: navigate)
            return
        }
        Task {
            let list = await PlayEngine.episodes(for: item)
            open(item: item, episode: PlayEngine.startEpisode(for: item, in: list), episodes: list, navigate: navigate)
        }
    }

    /// Always shows the list, whatever the play mode ("Sources" buttons).
    static func chooseStream(item: MediaItem, episode: Episode? = nil, episodes: [Episode] = [], navigate: NavigateAction) {
        navigate(.streams(item, episode: episode, episodes: episodes))
    }

    private static func open(item: MediaItem, episode: Episode?, episodes: [Episode], navigate: NavigateAction) {
        // Live-like titles are never started unasked, as upstream.
        let liveLike = item.type == .channel || item.type == .tv
        if AppSettings.shared[.playMode] == .autoBest, !liveLike { PlayIntent.requestAutoPlay(item, episode) }
        navigate(.streams(item, episode: episode, episodes: episodes))
    }

    /// Continue a Continue Watching entry at its exact episode (the entry names it, so no guess can overwrite the
    /// resume point). With `navigate` it goes through the picker like `play`; without, it starts the best stream
    /// headlessly. Returns false when nothing could be started, so the caller can open the detail page instead.
    @discardableResult
    static func resume(_ entry: ContinueWatchingEntry, navigate: NavigateAction? = nil) async -> Bool {
        let item = entry.item
        var episodes: [Episode] = []
        var episode: Episode?
        if item.type.isEpisodic || entry.episodeID != nil {
            episodes = await PlayEngine.episodes(for: item)
            episode = PlayEngine.episode(for: entry, in: episodes)
            if episode == nil, let id = entry.episodeID {
                let number = entry.episode ?? 1
                episode = Episode(id: id, title: "Episode \(number)", season: entry.season ?? 1, number: number)
            }
            guard episode != nil else { return false }
        }
        if let navigate {
            open(item: item, episode: episode, episodes: episodes, navigate: navigate)
            return true
        }
        guard let request = await PlayEngine.autoRequest(item: item, episode: episode, episodes: episodes, preferServer: true) else {
            return false
        }
        PlayerPresenter.shared.play(request)
        return true
    }

    /// Plays a YouTube video (a trailer or extra) in Harbor's player. Throws when YouTube gives no playable link,
    /// so callers can fall back to the phone hand-off.
    static func playYouTube(_ id: String, title: String, subtitle: String = "Trailer", item: MediaItem? = nil) async throws {
        let resolved = try await YouTubeStreams.resolve(id)
        var request = PlaybackRequest(kind: .trailer, url: resolved.video, title: title)
        request.audioURL = resolved.audio
        request.headers = resolved.headers
        request.subtitle = subtitle
        request.item = item
        request.youtubeID = id
        PlayerPresenter.shared.play(request)
    }

    /// Plays a trailer from a direct video URL. YouTube pages and ids are resolved with `playYouTube`; returns false for those.
    @discardableResult
    static func playTrailer(url: URL?, title: String, item: MediaItem? = nil, headers: [String: String] = [:]) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        let host = url.host?.lowercased() ?? ""
        guard !host.hasSuffix("youtube.com"), !host.hasSuffix("youtu.be"), !host.hasSuffix("youtube-nocookie.com") else { return false }
        var request = PlaybackRequest(kind: .trailer, url: url, title: title)
        request.headers = headers
        request.subtitle = "Trailer"
        request.item = item
        PlayerPresenter.shared.play(request)
        return true
    }
}
