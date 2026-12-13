import Foundation

struct KitsuAnime: Codable, Hashable {
    var id: Int
    var slug: String
    var title: String
    var englishTitle: String?
    var romajiTitle: String?
    var nativeTitle: String?
    var altTitles: [String]
    var synopsis: String
    var poster: URL?
    var cover: URL?
    /// 0…10
    var rating: Double?
    var episodeCount: Int?
    var episodeLength: Int?
    /// "current", "finished", "tba", "unreleased", "upcoming"
    var status: String?
    /// "TV", "movie", "OVA", "ONA", "special", "music"
    var subtype: String?
    var startDate: String?
    var endDate: String?
    var ageRating: String?
    var ageRatingGuide: String?
    var trailerYouTubeID: String?
    var popularityRank: Int?
    var ratingRank: Int?
    var genres: [String] = []
    var genreSlugs: [String] = []
    var categories: [String] = []

    var year: Int? { AnimeText.year(startDate) }
    var isMovie: Bool { subtype?.lowercased() == "movie" }

    var mediaItem: MediaItem {
        AnimeFormatRegistry.mark("kitsu:\(id)", isMovie: isMovie)
        return MediaItem(id: "kitsu:\(id)", type: .anime, title: title, poster: poster, backdrop: cover,
                         overview: synopsis.nilIfEmpty, year: year, releaseDate: AnimeText.date(startDate),
                         rating: rating, genres: genres, runtimeMinutes: episodeLength, certification: ageRating,
                         kitsuID: id)
    }
}

struct KitsuEpisodeRecord: Codable, Hashable {
    var id: Int
    var number: Int
    var seasonNumber: Int
    var title: String
    var synopsis: String
    var thumbnail: URL?
    var airdate: String?
    var length: Int?
}

struct KitsuCharacter: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    /// "main" or "supporting"
    var role: String
    var image: URL?
    var voiceActor: String?
    var voiceActorID: Int?
    var voiceActorImage: URL?
    /// Locale of the chosen casting, "ja" when a Japanese one exists.
    var language: String?
}

struct KitsuStudio: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    /// "studio", "production" or "licensor"
    var role: String
}

struct KitsuStreamer: Codable, Hashable, Identifiable {
    var id: Int
    var url: String
    var service: String
    var subtitles: [String]
    var dubs: [String]
}

struct KitsuRelation: Codable, Hashable {
    /// "sequel", "prequel", "parent_story", "side_story", "spinoff", "other", …
    var role: String
    var anime: KitsuAnime
}

struct KitsuSearchHit: Codable, Hashable, Identifiable {
    var id: Int
    var title: String
    var year: Int?
    var subtype: String?
}

/// Kitsu's JSON:API (https://kitsu.io/api/edge): anime records, episodes, characters, relations and id mappings.
/// Every call is best effort: an outage answers nil or an empty list, never a throw.
enum KitsuClient {
    static let base = "https://kitsu.io/api/edge"
    private static let ttl: TimeInterval = 30 * 60
    private static let gate = AnimeRequestGate(concurrency: 4)
    private static let mainTVCache = AnimeMemoryCache<Int?>(limit: 800)

    enum Sort: String {
        case popularity = "-userCount"
        case rating = "-averageRating"
        case newest = "-startDate"
        case favorites = "-favoritesCount"
    }

    // MARK: Transport

    private static func url(_ path: String, _ query: [(String, String)]) -> URL? {
        var components = URLComponents(string: base + path)
        if !query.isEmpty { components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return components?.url
    }

    static func request(_ path: String, _ query: [(String, String)] = [], maxAge: TimeInterval? = nil) async -> JSONValue? {
        guard let url = url(path, query) else { return nil }
        return await gate.run {
            do {
                let data = try await HTTP.data(url, headers: ["Accept": "application/vnd.api+json"],
                                               ttl: min(ttl, maxAge ?? ttl), timeout: 15)
                return try? JSONDecoder().decode(JSONValue.self, from: data)
            } catch {
                if (error as? HTTP.Failure)?.statusCode == 429 { await gate.pause(for: 1) }
                return nil
            }
        }
    }

    // MARK: Anime

    static func anime(_ id: Int, maxAge: TimeInterval? = nil) async -> KitsuAnime? {
        guard let doc = await request("/anime/\(id)", [("include", "genres,categories")], maxAge: maxAge),
              let data = doc["data"], var anime = parseAnime(data) else { return nil }
        for inc in doc["included"]?.array ?? [] {
            let attrs = inc["attributes"]
            switch inc["type"]?.string {
            case "genres":
                if let name = attrs?["name"]?.string { anime.genres.append(name) }
                if let slug = attrs?["slug"]?.string { anime.genreSlugs.append(slug) }
            case "categories":
                if let title = attrs?["title"]?.string { anime.categories.append(title) }
            default: break
            }
        }
        return anime
    }

    static func coverImage(_ id: Int) async -> URL? {
        let doc = await request("/anime/\(id)", [("fields[anime]", "coverImage")])
        return image(doc?["data"]?["attributes"]?["coverImage"])
    }

    /// Catalog browse on Kitsu's own index. `season` is "winter", "spring", "summer" or "fall".
    static func browse(sort: Sort = .popularity, genre: String? = nil, category: String? = nil, season: String? = nil,
                       year: Int? = nil, subtype: String? = nil, limit: Int = 20, offset: Int = 0) async -> [KitsuAnime] {
        var query: [(String, String)] = []
        if let genre { query.append(("filter[genres]", genre)) }
        if let category { query.append(("filter[categories]", category)) }
        if let season { query.append(("filter[season]", season)) }
        if let year { query.append(("filter[seasonYear]", String(year))) }
        if let subtype { query.append(("filter[subtype]", subtype)) }
        if AnimePolicy.hideAdult { query.append(("filter[ageRating]", "G,PG,R")) }
        query += [("sort", sort.rawValue), ("page[limit]", String(min(max(limit, 1), 20))), ("page[offset]", String(max(offset, 0)))]
        return await list("/anime", query)
    }

    static func trending() async -> [KitsuAnime] { await list("/trending/anime", []) }

    /// Kitsu rejects page[limit] above 20, so 20 is the most one call returns.
    static func similarByGenres(_ genreSlugs: [String], excluding id: Int, limit: Int = 18) async -> [KitsuAnime] {
        guard let slug = genreSlugs.first else { return [] }
        var query = [("filter[genres]", slug)]
        if AnimePolicy.hideAdult { query.append(("filter[ageRating]", "G,PG,R")) }
        query += [("sort", "-userCount"), ("page[limit]", String(min(limit + 6, 20)))]
        return Array(await list("/anime", query).filter { $0.id != id }.prefix(limit))
    }

    static func search(_ text: String, limit: Int = 8) async -> [KitsuAnime] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        return await list("/anime", [("filter[text]", q), ("page[limit]", String(min(limit, 20))), ("sort", "-userCount")])
    }

    static func searchHits(_ text: String, limit: Int = 8) async -> [KitsuSearchHit] {
        await search(text, limit: limit).map {
            KitsuSearchHit(id: $0.id, title: $0.englishTitle?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? $0.title,
                           year: $0.year, subtype: $0.subtype)
        }
    }

    private static func list(_ path: String, _ query: [(String, String)]) async -> [KitsuAnime] {
        guard let doc = await request(path, query) else { return [] }
        return (doc["data"]?.array ?? []).compactMap(parseAnime)
    }

    // MARK: Episodes

    /// Episodes in number order. Pages of 20 are fetched three at a time; a short or failed page ends the list.
    static func episodes(_ id: Int, limit: Int = 60, maxAge: TimeInterval? = nil) async -> [KitsuEpisodeRecord] {
        let pageSize = 20
        guard limit > 0 else { return [] }
        func page(_ offset: Int) async -> JSONValue? {
            await request("/anime/\(id)/episodes", [("page[limit]", String(min(pageSize, limit - offset))),
                                                     ("page[offset]", String(offset)), ("sort", "number")], maxAge: maxAge)
        }
        guard let first = await page(0), let firstRows = first["data"]?.array, !firstRows.isEmpty else { return [] }
        var pages = [firstRows]
        let total = first["meta"]?["count"]?.int.map { min(limit, max($0, 0)) } ?? limit
        if firstRows.count == min(pageSize, limit) {
            var offset = pageSize
            waves: while offset < total {
                let offsets = (0..<3).map { offset + $0 * pageSize }.filter { $0 < total }
                let batch = await withTaskGroup(of: (Int, JSONValue?).self) { group -> [Int: JSONValue?] in
                    for o in offsets { group.addTask { (o, await page(o)) } }
                    var out: [Int: JSONValue?] = [:]
                    for await (o, value) in group { out[o] = value }
                    return out
                }
                for o in offsets {
                    guard let rows = batch[o]??["data"]?.array else { break waves }
                    pages.append(rows)
                    if rows.count < min(pageSize, limit - o) { break waves }
                }
                offset += 3 * pageSize
            }
        }
        var out: [KitsuEpisodeRecord] = []
        for row in pages.joined() {
            guard let epID = row["id"]?.int else { continue }
            let a = row["attributes"]
            let number = a?["number"]?.int ?? 0
            out.append(KitsuEpisodeRecord(
                id: epID, number: number, seasonNumber: a?["seasonNumber"]?.int ?? 1,
                title: a?["canonicalTitle"]?.string?.nilIfEmpty ?? "Episode \(number)",
                synopsis: a?["synopsis"]?.string?.nilIfEmpty ?? a?["description"]?.string ?? "",
                thumbnail: image(a?["thumbnail"]), airdate: a?["airdate"]?.string, length: a?["length"]?.int))
        }
        return Array(out.sorted { $0.number < $1.number }.prefix(limit))
    }

    // MARK: People

    static func characters(_ id: Int, limit: Int = 30) async -> [KitsuCharacter] {
        guard let doc = await request("/anime/\(id)/anime-characters", [
            ("include", "character,castings.person"), ("page[limit]", String(min(limit, 20))), ("sort", "role"),
        ]) else { return [] }
        let included = index(doc["included"])
        var out: [KitsuCharacter] = []
        for row in doc["data"]?.array ?? [] {
            guard let charID = relatedID(row, "character"), let character = included["characters:\(charID)"] else { continue }
            var chosen: JSONValue?
            for ref in row["relationships"]?["castings"]?["data"]?.array ?? [] {
                guard let cid = ref["id"]?.string, let casting = included["animeCastings:\(cid)"] else { continue }
                if casting["attributes"]?["locale"]?.string?.lowercased() == "ja" { chosen = casting; break }
                if chosen == nil { chosen = casting }
            }
            let person = chosen.flatMap { relatedID($0, "person") }.flatMap { included["people:\($0)"] }
            let attrs = character["attributes"]
            out.append(KitsuCharacter(
                id: Int(charID) ?? 0,
                name: attrs?["canonicalName"]?.string?.nilIfEmpty ?? attrs?["names"]?["en"]?.string ?? "Character",
                role: row["attributes"]?["role"]?.string?.nilIfEmpty ?? "supporting",
                image: image(attrs?["image"]),
                voiceActor: person?["attributes"]?["name"]?.string,
                voiceActorID: person?["id"]?.int,
                voiceActorImage: image(person?["attributes"]?["image"]),
                language: chosen?["attributes"]?["locale"]?.string))
        }
        return out
    }

    static func studios(_ id: Int) async -> [KitsuStudio] {
        guard let doc = await request("/anime/\(id)/anime-productions", [("include", "producer"), ("page[limit]", "20")]) else { return [] }
        let included = index(doc["included"])
        return (doc["data"]?.array ?? []).compactMap { row in
            guard let pid = relatedID(row, "producer"), let producer = included["producers:\(pid)"], let id = Int(pid) else { return nil }
            return KitsuStudio(id: id, name: producer["attributes"]?["name"]?.string?.nilIfEmpty ?? "Studio",
                               role: row["attributes"]?["role"]?.string?.nilIfEmpty ?? "production")
        }
    }

    static func streamingLinks(_ id: Int) async -> [KitsuStreamer] {
        guard let doc = await request("/anime/\(id)/streaming-links", [("include", "streamer"), ("page[limit]", "20")]) else { return [] }
        let included = index(doc["included"])
        return (doc["data"]?.array ?? []).compactMap { row in
            guard let sid = relatedID(row, "streamer"), let streamer = included["streamers:\(sid)"], let id = Int(sid),
                  let url = row["attributes"]?["url"]?.string?.nilIfEmpty else { return nil }
            return KitsuStreamer(id: id, url: url, service: streamer["attributes"]?["siteName"]?.string?.nilIfEmpty ?? "Streaming",
                                 subtitles: (row["attributes"]?["subs"]?.array ?? []).compactMap(\.string),
                                 dubs: (row["attributes"]?["dubs"]?.array ?? []).compactMap(\.string))
        }
    }

    // MARK: Relations

    static func related(_ id: Int, limit: Int = 12) async -> [KitsuRelation] {
        guard let doc = await request("/anime/\(id)/media-relationships", [("include", "destination"), ("page[limit]", String(limit))]) else { return [] }
        let included = index(doc["included"])
        return (doc["data"]?.array ?? []).compactMap { row in
            guard let destID = relatedID(row, "destination"), let dest = included["anime:\(destID)"],
                  let anime = parseAnime(dest) else { return nil }
            return KitsuRelation(role: row["attributes"]?["role"]?.string?.nilIfEmpty ?? "related", anime: anime)
        }
    }

    /// The TV series a one-off special or OVA belongs to: its parent/full story with the most episodes.
    static func mainTVSeries(_ id: Int) async -> Int? {
        if let hit = mainTVCache.get(String(id)) { return hit }
        var best: Int?
        var bestEpisodes = -1
        for relation in await related(id, limit: 20) {
            let role = relation.role.lowercased()
            guard role == "parent_story" || role == "full_story", relation.anime.subtype == "TV", relation.anime.id != id else { continue }
            let episodes = relation.anime.episodeCount ?? 0
            if episodes > bestEpisodes { bestEpisodes = episodes; best = relation.anime.id }
        }
        mainTVCache.set(String(id), best, ttl: 6 * 3600)
        return best
    }

    // MARK: Id mappings

    /// AniList and MAL ids Kitsu itself records for an entry. Nil when the answer is unusable.
    static func externalIDs(_ kitsuID: Int) async -> (anilist: Int?, mal: Int?)? {
        guard kitsuID > 0, let doc = await request("/anime/\(kitsuID)/mappings", [("page[limit]", "20")]),
              mappingsComplete(doc) else { return nil }
        var anilist: Int?
        var mal: Int?
        for row in doc["data"]?.array ?? [] {
            guard row["type"]?.string == "mappings", let attrs = row["attributes"] else { return nil }
            guard let value = positiveID(attrs["externalId"]) else { continue }
            switch attrs["externalSite"]?.string {
            case "anilist/anime":
                if let anilist, anilist != value { return nil }
                anilist = value
            case "myanimelist/anime":
                if let mal, mal != value { return nil }
                mal = value
            default: break
            }
        }
        return (anilist, mal)
    }

    /// The Kitsu entry mapped to a MAL or AniList id ("myanimelist/anime" or "anilist/anime"). Nil when absent or ambiguous.
    static func kitsuID(externalSite site: String, id: Int) async -> Int? {
        guard id > 0, let doc = await request("/mappings", [
            ("filter[externalSite]", site), ("filter[externalId]", String(id)), ("include", "item"),
            ("fields[anime]", "canonicalTitle"), ("page[limit]", "20"),
        ]), mappingsComplete(doc) else { return nil }
        var candidates = Set<Int>()
        for row in doc["data"]?.array ?? [] {
            let item = row["relationships"]?["item"]?["data"]
            guard row["type"]?.string == "mappings", row["attributes"]?["externalSite"]?.string == site,
                  row["attributes"]?["externalId"]?.string == String(id), item?["type"]?.string == "anime",
                  let candidate = positiveID(item?["id"]) else { return nil }
            candidates.insert(candidate)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private static func mappingsComplete(_ doc: JSONValue) -> Bool {
        guard let rows = doc["data"]?.array else { return false }
        if let next = doc["links"]?["next"], next != .null { return false }
        if let count = doc["meta"]?["count"]?.int, count != rows.count { return false }
        return true
    }

    private static func positiveID(_ value: JSONValue?) -> Int? {
        guard let raw = value?.string, let id = Int(raw), id > 0, String(id) == raw else { return nil }
        return id
    }

    // MARK: Parsing

    private static func index(_ included: JSONValue?) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for inc in included?.array ?? [] {
            if let type = inc["type"]?.string, let id = inc["id"]?.string { out["\(type):\(id)"] = inc }
        }
        return out
    }

    private static func relatedID(_ resource: JSONValue, _ name: String) -> String? {
        resource["relationships"]?[name]?["data"]?["id"]?.string
    }

    private static func image(_ value: JSONValue?) -> URL? {
        for size in ["original", "large", "medium", "small"] {
            if let url = value?[size]?.url { return url }
        }
        return nil
    }

    /// Posters prefer the medium rendition (390×554), which is what a card needs.
    private static func poster(_ value: JSONValue?) -> URL? {
        for size in ["medium", "large", "original", "small"] {
            if let url = value?[size]?.url { return url }
        }
        return nil
    }

    private static func parseAnime(_ resource: JSONValue) -> KitsuAnime? {
        guard let id = resource["id"]?.int, let a = resource["attributes"] else { return nil }
        let titles = a["titles"]
        let english = titles?["en"]?.string?.nilIfEmpty
        let canonical = a["canonicalTitle"]?.string?.nilIfEmpty
        let romaji = titles?["en_jp"]?.string?.nilIfEmpty
        var alt: [String] = []
        let named = [canonical] + (titles?.object ?? [:]).sorted { $0.key < $1.key }.map { $0.value.string }
            + (a["abbreviatedTitles"]?.array ?? []).map(\.string)
        for title in named {
            if let title = title?.trimmingCharacters(in: .whitespaces).nilIfEmpty, !alt.contains(title) { alt.append(title) }
        }
        let rating = a["averageRating"]?.double.map { ($0 / 10 * 10).rounded() / 10 }
        return KitsuAnime(
            id: id, slug: a["slug"]?.string ?? "", title: english ?? canonical ?? romaji ?? "Unknown",
            englishTitle: english, romajiTitle: romaji, nativeTitle: titles?["ja_jp"]?.string?.nilIfEmpty, altTitles: alt,
            synopsis: a["synopsis"]?.string?.nilIfEmpty ?? a["description"]?.string ?? "",
            poster: poster(a["posterImage"]), cover: image(a["coverImage"]), rating: rating,
            episodeCount: a["episodeCount"]?.int, episodeLength: a["episodeLength"]?.int,
            status: a["status"]?.string, subtype: a["subtype"]?.string,
            startDate: a["startDate"]?.string, endDate: a["endDate"]?.string,
            ageRating: a["ageRating"]?.string, ageRatingGuide: a["ageRatingGuide"]?.string,
            trailerYouTubeID: a["youtubeVideoId"]?.string?.nilIfEmpty,
            popularityRank: a["popularityRank"]?.int, ratingRank: a["ratingRank"]?.int)
    }
}
