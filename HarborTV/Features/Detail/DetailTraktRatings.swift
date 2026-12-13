import Foundation

/// The viewer's own 1–10 ratings on Trakt (`/sync/ratings`), for the rate dialog of a title or an episode.
/// Needs a connected Trakt account; every call answers nil/false otherwise.
enum DetailTraktRatings {
    private static let cache = DetailRatingsCache()

    private static func bucket(_ target: TraktTarget) -> String {
        switch target {
        case .movie: return "movies"
        case .show: return "shows"
        case .episode: return "episodes"
        }
    }

    private static func matches(_ ids: TraktIDs, _ node: JSONValue?) -> Bool {
        let other = TraktIDs(node)
        if let imdb = ids.imdb, imdb == other.imdb { return true }
        if let tmdb = ids.tmdb, tmdb == other.tmdb { return true }
        return false
    }

    /// The rating already given, or nil.
    static func rating(for item: MediaItem, episode: Episode? = nil) async -> Int? {
        guard TraktAPI.session != nil, let target = TraktTarget(item: item, episode: episode) else { return nil }
        let kind = bucket(target)
        let rows: [JSONValue]
        if let hit = await cache.rows(kind) {
            rows = hit
        } else {
            guard let fetched = (try? await TraktAPI.json("/sync/ratings/\(kind)"))?.array else { return nil }
            await cache.store(kind, fetched)
            rows = fetched
        }
        let row = rows.first { row in
            switch target {
            case .movie(let ids): return matches(ids, row["movie"]?["ids"])
            case .show(let ids): return matches(ids, row["show"]?["ids"])
            case .episode(let show, let season, let number):
                return matches(show, row["show"]?["ids"]) && row["episode"]?["season"]?.int == season && row["episode"]?["number"]?.int == number
            }
        }
        return row?["rating"]?.int
    }

    private static func body(_ target: TraktTarget, rating: Int?) -> [String: Any] {
        func rated(_ entry: [String: Any]) -> [String: Any] {
            var entry = entry
            if let rating { entry["rating"] = rating }
            return entry
        }
        switch target {
        case .movie(let ids): return ["movies": [rated(["ids": ids.body])]]
        case .show(let ids): return ["shows": [rated(["ids": ids.body])]]
        case .episode(let show, let season, let number):
            return ["shows": [["ids": show.body, "seasons": [["number": season, "episodes": [rated(["number": number])]]]]]]
        }
    }

    /// Rates 1…10. Returns false when Trakt refused or the title has no Trakt identity.
    static func rate(_ item: MediaItem, episode: Episode? = nil, rating: Int) async -> Bool {
        guard (1...10).contains(rating), let target = TraktTarget(item: item, episode: episode) else { return false }
        guard (try? await TraktAPI.json("/sync/ratings", method: "POST", body: body(target, rating: rating))) != nil else { return false }
        await cache.clear()
        return true
    }

    static func remove(_ item: MediaItem, episode: Episode? = nil) async -> Bool {
        guard let target = TraktTarget(item: item, episode: episode) else { return false }
        guard (try? await TraktAPI.json("/sync/ratings/remove", method: "POST", body: body(target, rating: nil))) != nil else { return false }
        await cache.clear()
        return true
    }
}

/// Short-lived memory of the rating lists, so opening the dialog for several episodes does not refetch each time.
private actor DetailRatingsCache {
    private var lists: [String: (at: Date, rows: [JSONValue], profile: String)] = [:]

    func rows(_ kind: String) -> [JSONValue]? {
        guard let hit = lists[kind], Date().timeIntervalSince(hit.at) < 120, hit.profile == AppSettings.shared.activeProfileID else { return nil }
        return hit.rows
    }
    func store(_ kind: String, _ rows: [JSONValue]) {
        lists[kind] = (Date(), rows, AppSettings.shared.activeProfileID)
    }
    func clear() { lists.removeAll() }
}
