import Foundation

/// A recently aired episode of a show the viewer is following.
struct HomeNewEpisode: Identifiable, Hashable {
    /// "tt…:season:episode"
    var key: String
    var show: MediaItem
    var episode: Episode
    var id: String { key }
}

/// Episodes that aired after the viewer last watched a show, ported from upstream's new-episodes.ts.
@MainActor
enum HomeNewEpisodes {
    static let maximumShows = 40
    static let maximumCards = 60
    /// Episodes older than this are no longer "new".
    static let recentWindow: TimeInterval = 45 * 24 * 60 * 60

    struct Result {
        var cards: [HomeNewEpisode] = []
        /// Every episode of each show that has a card, for next/previous in the player.
        var episodesByShow: [String: [Episode]] = [:]
    }

    static func load() async -> Result {
        let library = LibraryStore.shared
        let following = library.continueWatching
            .filter { $0.item.type == .series && $0.item.id.hasPrefix("tt") && $0.lastWatched != nil }
            .prefix(maximumShows)
        guard !following.isEmpty else { return Result() }

        let lists = await withTaskGroup(of: (String, [Episode]).self) { group -> [String: [Episode]] in
            for entry in following {
                let id = entry.item.id
                group.addTask { (id, (try? await CinemetaClient.episodes(imdbID: id)) ?? []) }
            }
            var out: [String: [Episode]] = [:]
            for await (id, episodes) in group { out[id] = episodes }
            return out
        }

        let now = Date()
        let dismissed = Set(AppSettings.shared[.homeDismissedEpisodes])
        var result = Result()
        var seen = Set<String>()
        for entry in following {
            guard let lastWatched = entry.lastWatched, let episodes = lists[entry.item.id] else { continue }
            for episode in episodes {
                guard let released = episode.released, released <= now, released > lastWatched,
                      now.timeIntervalSince(released) < recentWindow,
                      !(episode.season == 0 && episode.number == 0) else { continue }
                let key = "\(entry.item.id):\(episode.season):\(episode.number)"
                guard !dismissed.contains(key), seen.insert(key).inserted,
                      !library.isWatched(item: entry.item, episode: episode) else { continue }
                result.cards.append(HomeNewEpisode(key: key, show: entry.item, episode: episode))
                result.episodesByShow[entry.item.id] = episodes
            }
        }
        result.cards.sort { ($0.episode.released ?? .distantPast) > ($1.episode.released ?? .distantPast) }
        result.cards = Array(result.cards.prefix(maximumCards))
        return result
    }

    static func dismiss(_ keys: [String]) {
        var list = AppSettings.shared[.homeDismissedEpisodes]
        for key in keys where !list.contains(key) { list.append(key) }
        // A few hundred short keys; older dismissals fall outside the 45-day window anyway.
        AppSettings.shared[.homeDismissedEpisodes] = Array(list.suffix(300))
    }
}
