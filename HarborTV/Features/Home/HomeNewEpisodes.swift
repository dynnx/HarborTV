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
    /// Studio's two rows, the same on every Harbor: two weeks either way, one card a show, twenty cards.
    static let studioWindow: TimeInterval = 14 * 24 * 60 * 60
    static let studioCards = 20

    struct Result {
        var cards: [HomeNewEpisode] = []
        /// Every episode of each show that has a card, for next/previous in the player.
        var episodesByShow: [String: [Episode]] = [:]
        /// All of the unseen episodes, for "Dismiss all".
        var keys: [String] = []
    }

    /// The library changes all the time during playback; the same shows are looked up again only after half an hour.
    private static var lastComing: (key: String, at: Date, entries: [CalendarEntry])?

    /// What followed shows have next, from the same lookups as the Calendar.
    static func coming() async -> [CalendarEntry] {
        let shows = LibraryStore.shared.items
            .filter { !$0.removed && $0.type != "other" && !$0.id.hasPrefix("iptv:") }
            .map(\.mediaItem).filter { $0.type.isEpisodic }
            .prefix(maximumShows).sorted { $0.id < $1.id }
        guard !shows.isEmpty else { return [] }
        let noAnime = ParentalGate.hidesAnime
        let key = "\(AppSettings.shared.activeProfileID)|\(noAnime)|" + shows.map(\.id).joined(separator: ",")
        if let last = lastComing, last.key == key, Date().timeIntervalSince(last.at) < 30 * 60 { return last.entries }
        let now = Date(), limit = now.addingTimeInterval(studioWindow), calendar = Calendar(identifier: .gregorian)
        let months = Set([now, limit].map { calendar.dateComponents([.year, .month], from: $0) })
        var found: [CalendarEntry] = []
        for month in months { found += await CalendarService.entries(year: month.year ?? 0, month: month.month ?? 1, source: .library, library: shows) }
        var seen = Set<String>()
        let next = found.filter { entry in
            let at = entry.airsAt ?? entry.date
            return (entry.season ?? 0) > 0 && at > now && at < limit && !(noAnime && entry.isAnime)
        }
        let out = Array(next.sorted { ($0.airsAt ?? $0.date) < ($1.airsAt ?? $1.date) }.filter { seen.insert($0.item.id).inserted }.prefix(studioCards))
        if !Task.isCancelled { lastComing = (key, Date(), out) }
        return out
    }

    /// Whether an episode lies before the place somebody is at in a show. Nil when the place is not known.
    private static func isBehind(_ episode: Episode, _ entry: ContinueWatchingEntry) -> Bool? {
        guard let number = entry.episode, number > 0 else { return nil }
        let season = entry.season ?? 1
        let order = episode.season == season ? episode.number - number : episode.season - season
        return entry.isUpNext ? order < 0 : order <= 0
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
        let studio = Studio.on
        let dismissed = Set(AppSettings.shared[.homeDismissedEpisodes])
        var result = Result()
        var seen = Set<String>()
        for entry in following {
            guard let lastWatched = entry.lastWatched, let episodes = lists[entry.item.id] else { continue }
            for episode in episodes {
                guard let released = episode.released, released <= now,
                      studio ? isBehind(episode, entry) == false || (isBehind(episode, entry) == nil && released > lastWatched) : released > lastWatched,
                      now.timeIntervalSince(released) < (studio ? studioWindow : recentWindow),
                      studio ? episode.season > 0 : !(episode.season == 0 && episode.number == 0) else { continue }
                let key = "\(entry.item.id):\(episode.season):\(episode.number)"
                guard !dismissed.contains(key), seen.insert(key).inserted,
                      !library.isWatched(item: entry.item, episode: episode) else { continue }
                result.cards.append(HomeNewEpisode(key: key, show: entry.item, episode: episode))
                result.episodesByShow[entry.item.id] = episodes
            }
        }
        result.keys = result.cards.map(\.key)
        if studio {
            // One card a show: the oldest one not seen yet.
            var shows = Set<String>()
            result.cards.sort { ($0.episode.released ?? .distantPast) < ($1.episode.released ?? .distantPast) }
            result.cards = result.cards.filter { shows.insert($0.show.id).inserted }
        }
        result.cards.sort { ($0.episode.released ?? .distantPast) > ($1.episode.released ?? .distantPast) }
        result.cards = Array(result.cards.prefix(studio ? studioCards : maximumCards))
        return result
    }

    static func dismiss(_ keys: [String]) {
        var list = AppSettings.shared[.homeDismissedEpisodes]
        for key in keys where !list.contains(key) { list.append(key) }
        // A few hundred short keys; older dismissals fall outside the 45-day window anyway.
        AppSettings.shared[.homeDismissedEpisodes] = Array(list.suffix(300))
    }
}
