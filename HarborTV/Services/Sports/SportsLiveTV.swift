import Foundation

/// Live TV as the Sports room sees it: the viewer's IPTV channels, their guide, and playback through the Live TV layer.
@MainActor
enum SportsLiveTV {
    /// Channels from the viewer's playlists. Starts the Live TV store if nothing else has, and gives cached
    /// playlists a moment to restore so the first lookup after launch is not empty.
    static func channels() async -> [SportsChannelCandidate] {
        let store = IPTVStore.shared
        guard store.hasPlaylists else { return [] }
        store.start()
        var waited = 0
        while store.channels.isEmpty, store.isLoading, waited < 32, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 1
        }
        return store.channels.map { channel in
            let country = IPTVCountry.detect(channel)
            return SportsChannelCandidate(
                id: channel.id, name: channel.name, group: channel.group ?? "", logo: channel.logoURL,
                regionCode: country?.code, regionName: country?.short ?? "",
                streamURL: IPTVPlayback.url(channel.url), headers: channel.headers)
        }
    }

    static func programmes(channelIDs: [String], from: Date, to: Date) -> [String: [SportsChannelCandidate.Programme]] {
        let store = IPTVStore.shared, guide = IPTVEPGStore.shared
        var out: [String: [SportsChannelCandidate.Programme]] = [:]
        for id in channelIDs {
            guard let channel = store.channel(id: id), guide.hasGuide(for: channel) else { continue }
            let rows = guide.programmes(for: channel, from: from, to: to)
            if !rows.isEmpty { out[id] = rows.map { .init(title: $0.title, start: $0.start, end: $0.end) } }
        }
        return out
    }

    /// Plays through Live TV (so the channel counts as watched and zapping works); a channel the store no longer
    /// lists is opened straight from its address.
    static func play(_ candidate: SportsChannelCandidate, game: SportsGame) {
        if let channel = IPTVStore.shared.channel(id: candidate.id), var request = IPTVPlayback.request(for: channel) {
            if request.subtitle?.isEmpty ?? true { request.subtitle = game.title }
            PlayerPresenter.shared.play(request)
            return
        }
        guard let url = candidate.streamURL else { return }
        var request = PlaybackRequest(url: url, title: candidate.name)
        request.kind = .live
        request.headers = candidate.headers
        request.subtitle = game.title
        PlayerPresenter.shared.play(request)
    }
}
