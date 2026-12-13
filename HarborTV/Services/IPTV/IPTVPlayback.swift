import Foundation

/// Turns channels, catch-up programmes and playlist VOD into `PlaybackRequest`s for the player.
@MainActor
enum IPTVPlayback {
    /// Playlists are full of addresses with spaces and raw non-ASCII; encode what `URL` refuses.
    static func url(_ address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "#%[]")
        return trimmed.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: $0) }
    }

    /// The channel's own headers (#EXTVLCOPT, pipe suffix), with the playlist's User-Agent as the default.
    static func headers(for channel: IPTVChannel) -> [String: String] {
        var headers = channel.headers
        if headers["User-Agent"] == nil, let agent = IPTVStore.shared.playlist(for: channel)?.userAgent?.nilIfEmpty {
            headers["User-Agent"] = agent
        }
        return headers
    }

    /// A live request for a channel. Counts the play (recents, most-watched) unless `record` is false.
    static func request(for channel: IPTVChannel, record: Bool = true) -> PlaybackRequest? {
        guard let url = url(channel.url) else { return nil }
        let current = IPTVEPGStore.shared.now(for: channel)
        if record { IPTVStore.shared.recordPlay(channel) }
        var request = PlaybackRequest(kind: .live, url: url, title: channel.name)
        request.headers = headers(for: channel)
        request.subtitle = current?.title ?? channel.group ?? "Live"
        request.sourceLabel = IPTVStore.shared.playlist(for: channel)?.name
        return request
    }

    /// The replay address for a programme on a channel with catch-up, by the channel's method
    /// (default / append / shift templates, Flussonic archive paths, Xtream timeshift).
    static func catchupURL(channel: IPTVChannel, programme: IPTVProgramme) -> URL? {
        IPTVCatchup.url(for: channel, programme: programme).flatMap(url)
    }

    /// True when `programme` has aired (or started) and the channel's archive still covers it.
    static func canCatchUp(channel: IPTVChannel, programme: IPTVProgramme, now: Date = Date()) -> Bool {
        IPTVCatchup.covers(channel, start: programme.start, now: now)
    }

    /// A request that replays `programme` from the channel's archive.
    static func catchupRequest(channel: IPTVChannel, programme: IPTVProgramme) -> PlaybackRequest? {
        guard let url = catchupURL(channel: channel, programme: programme) else { return nil }
        var request = PlaybackRequest(kind: .live, url: url, title: programme.title)
        request.headers = headers(for: channel)
        request.subtitle = "\(channel.name) · \(programme.start.formatted(date: .abbreviated, time: .shortened))"
        request.sourceLabel = IPTVStore.shared.playlist(for: channel)?.name
        request.startAt = 0
        return request
    }

    private static func vodHeaders(playlistID: String) -> [String: String] {
        IPTVStore.shared.playlist(id: playlistID)?.userAgent?.nilIfEmpty.map { ["User-Agent": $0] } ?? [:]
    }

    /// A movie from a playlist's VOD library.
    static func request(for movie: IPTVVodMovie, detail: IPTVVodMovieDetail? = nil) -> PlaybackRequest? {
        guard let url = url(movie.url) else { return nil }
        var item = movie.mediaItem
        item.overview = detail?.plot
        item.backdrop = detail?.backdrop.flatMap { URL(string: $0) }
        item.runtimeMinutes = detail?.durationSeconds.map { max(1, $0 / 60) }
        var request = PlaybackRequest(kind: .video, url: url, title: movie.title)
        request.headers = vodHeaders(playlistID: movie.playlistID)
        request.subtitle = movie.year.map(String.init)
        request.item = item
        request.sourceLabel = IPTVStore.shared.playlist(id: movie.playlistID)?.name
        return request
    }

    /// An episode of a playlist series; `episodes` (the whole show in order) enables next / previous episode.
    static func request(for episode: IPTVVodEpisode, in series: IPTVVodSeries, episodes: [IPTVVodEpisode]) -> PlaybackRequest? {
        guard let url = url(episode.url) else { return nil }
        var request = PlaybackRequest(kind: .video, url: url, title: series.title)
        request.headers = vodHeaders(playlistID: series.playlistID)
        request.subtitle = "S\(episode.season) · E\(episode.episode) · \(episode.title)"
        request.item = series.mediaItem
        request.episode = episode.asEpisode
        request.episodes = episodes.map(\.asEpisode)
        request.sourceLabel = IPTVStore.shared.playlist(id: series.playlistID)?.name
        return request
    }

    /// The request for another episode of the same show, given its `Episode` (as the player reports it).
    static func request(forEpisodeID id: String, in series: IPTVVodSeries, episodes: [IPTVVodEpisode]) -> PlaybackRequest? {
        episodes.first { $0.id == id }.flatMap { request(for: $0, in: series, episodes: episodes) }
    }

    // MARK: Channel up / down

    /// The channels before and after `channel` in `list` (default: the guide order), wrapping at both ends.
    static func neighbours(of channel: IPTVChannel, in list: [IPTVChannel]? = nil) -> (previous: IPTVChannel?, next: IPTVChannel?) {
        (neighbour(of: channel, offset: -1, in: list), neighbour(of: channel, offset: 1, in: list))
    }

    /// The channel `offset` steps away (negative is up), wrapping. Nil when the list has no other channel.
    static func neighbour(of channel: IPTVChannel, offset: Int, in list: [IPTVChannel]? = nil) -> IPTVChannel? {
        let store = IPTVStore.shared
        let channels = list ?? (store.guideOrder.isEmpty ? store.channels : store.guideOrder)
        guard channels.count > 1 else { return nil }
        guard let index = channels.firstIndex(where: { $0.id == channel.id }) else { return offset >= 0 ? channels.first : channels.last }
        let target = ((index + offset) % channels.count + channels.count) % channels.count
        return target == index ? nil : channels[target]
    }

    /// Open the player on a channel.
    static func play(_ channel: IPTVChannel) {
        if let request = request(for: channel) { PlayerPresenter.shared.play(request) }
    }

    /// Switch the open player to the next (`offset` 1) or previous (-1) channel; returns the channel tuned to.
    @discardableResult
    static func zap(from channel: IPTVChannel, offset: Int, in list: [IPTVChannel]? = nil) -> IPTVChannel? {
        guard let target = neighbour(of: channel, offset: offset, in: list), let request = request(for: target) else { return nil }
        PlayerPresenter.shared.replace(with: request)
        return target
    }
}
