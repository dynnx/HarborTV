import Foundation

/// A title as the public anime-kitsu Stremio addon describes it. Its video ids are what stream addons are queried with.
struct AnimeKitsuAddonMeta: Codable, Hashable {
    struct Video: Codable, Hashable {
        /// "kitsu:<entry>:<episode>"
        var id: String
        var title: String?
        var released: String?
        var season: Int?
        var episode: Int
        var thumbnail: URL?
        var overview: String?
        var imdbID: String?
        var imdbSeason: Int?
        var imdbEpisode: Int?
    }
    struct Link: Codable, Hashable {
        var name: String
        var category: String
        var url: String
    }

    var id: String
    var isMovie: Bool
    var name: String
    var poster: URL?
    var background: URL?
    var logo: URL?
    var description: String?
    var releaseInfo: String?
    var rating: Double?
    var imdbID: String?
    var videos: [Video]
    var links: [Link]

    var kitsuID: Int? { id.hasPrefix("kitsu:") ? Int(id.dropFirst(6).prefix { $0.isNumber }) : nil }

    /// The entry a franchise link ("Sequel", "Prequel") points at, e.g. "kitsu:123".
    func linkedEntry(_ relation: String) -> String? {
        guard let link = links.first(where: { $0.category.lowercased() == "franchise" && $0.name.lowercased().hasPrefix(relation.lowercased()) }),
              let range = link.url.range(of: #"/detail/series/([^/?#]+)"#, options: .regularExpression) else { return nil }
        return String(link.url[range]).replacingOccurrences(of: "/detail/series/", with: "").removingPercentEncoding?.nilIfEmpty
    }
}

/// https://anime-kitsu.strem.fun — accepts kitsu:, mal:, anilist: and anidb: ids and answers with the Kitsu entry.
/// It lists a newly announced cour before the id graphs link it, so it is asked before any mapping service.
enum AnimeKitsuAddon {
    static let host = "https://anime-kitsu.strem.fun"
    private static let positive = AnimeMemoryCache<AnimeKitsuAddonMeta>(limit: 300)
    private static let negative = AnimeMemoryCache<Bool>(limit: 300)
    private static let inflight = AnimeInflight<AnimeKitsuAddonMeta?>()

    static func meta(_ id: String, maxAge: TimeInterval? = nil) async -> AnimeKitsuAddonMeta? {
        guard ["kitsu:", "mal:", "anilist:", "anidb:"].contains(where: id.hasPrefix) else { return nil }
        if maxAge != 0, let hit = positive.get(id) { return hit }
        if negative.get(id) != nil { return nil }
        return try? await inflight.value(id) {
            let encoded = id.replacingOccurrences(of: ":", with: "%3A")
            var definitiveAbsence = true
            for kind in ["series", "movie"] {
                do {
                    let json = try await HTTP.json(JSONValue.self, "\(host)/meta/\(kind)/\(encoded).json", ttl: min(3600, maxAge ?? 3600))
                    if let meta = json["meta"], let parsed = parse(meta) {
                        // A show with a recent or future episode changes weekly; a finished one is kept six hours.
                        let latest = parsed.videos.compactMap { AnimeText.date($0.released) }.max()
                        let airing = latest.map { $0 > Date().addingTimeInterval(-14 * 86_400) } ?? false
                        positive.set(id, parsed, ttl: airing ? 3600 : 6 * 3600)
                        return parsed
                    }
                } catch {
                    let status = (error as? HTTP.Failure)?.statusCode
                    if status != 404, status != 410 { definitiveAbsence = false }
                }
            }
            if definitiveAbsence { negative.set(id, true, ttl: 30 * 60) }
            return nil
        }
    }

    private static func parse(_ m: JSONValue) -> AnimeKitsuAddonMeta? {
        guard let id = m["id"]?.string?.nilIfEmpty else { return nil }
        let videos: [AnimeKitsuAddonMeta.Video] = (m["videos"]?.array ?? []).compactMap { v in
            guard let vid = v["id"]?.string, let episode = v["episode"]?.int else { return nil }
            return .init(id: vid, title: v["title"]?.string?.nilIfEmpty, released: v["released"]?.string, season: v["season"]?.int,
                         episode: episode, thumbnail: v["thumbnail"]?.url, overview: v["overview"]?.string?.nilIfEmpty,
                         imdbID: v["imdb_id"]?.string?.nilIfEmpty, imdbSeason: v["imdbSeason"]?.int, imdbEpisode: v["imdbEpisode"]?.int)
        }
        let links: [AnimeKitsuAddonMeta.Link] = (m["links"]?.array ?? []).compactMap { l in
            guard let name = l["name"]?.string, let url = l["url"]?.string else { return nil }
            return .init(name: name, category: l["category"]?.string ?? "", url: url)
        }
        return AnimeKitsuAddonMeta(
            id: id, isMovie: m["type"]?.string == "movie", name: m["name"]?.string ?? "", poster: m["poster"]?.url,
            background: m["background"]?.url, logo: m["logo"]?.url, description: m["description"]?.string?.nilIfEmpty,
            releaseInfo: m["releaseInfo"]?.string?.nilIfEmpty, rating: m["imdbRating"]?.double, imdbID: m["imdb_id"]?.string?.nilIfEmpty,
            videos: videos, links: links)
    }
}
