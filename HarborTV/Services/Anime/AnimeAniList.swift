import Foundation

struct AnimeCharacter: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var nativeName: String?
    var image: URL?
    /// "Main", "Supporting" or "Background"
    var role: String?
    var voiceActor: String?
    var voiceActorImage: URL?
    var favourites: Int?
}

/// One node of AniList's relation graph.
struct AnimeAniListNode: Hashable {
    var id: Int
    var name: String
    var isMovie: Bool
    var format: String?
    var poster: URL?
    var banner: URL?
    var overview: String?
    var episodes: Int?
    var year: Int?
    var startDate: String?
    var rating: Double?
    var upcoming: Bool
}

/// AniList's own record of a title: the three titles, studios and the next airing episode.
struct AnimeAniListDetails: Hashable {
    var id: Int
    var nativeTitle: String?
    var romajiTitle: String?
    var englishTitle: String?
    var synonyms: [String]
    /// "Manga", "Light Novel", "Original", …
    var source: String?
    var studios: [String]
    var producers: [String]
    var nextEpisode: Int?
    var nextAiring: Date?
    var tags: [String]
}

/// AniList's public GraphQL API, read anonymously (no account features).
/// The anonymous rate-limit bucket is shared by every read, so after a 429 reads fail fast until Retry-After has passed.
enum AnimeAniList {
    static let endpoint = "https://graphql.anilist.co"

    struct RateLimited: Error { var retryAfter: TimeInterval }

    private static let cooldown = AnimeCooldown()
    private static let cache = AnimeMemoryCache<JSONValue>(limit: 400)
    private static let failures = AnimeMemoryCache<Bool>(limit: 250)
    private static let cacheTTL: TimeInterval = 30 * 60

    private struct Body: Encodable {
        var query: String
        var variables: [String: JSONValue]
    }

    // MARK: Transport

    static func request(_ query: String, _ variables: [String: JSONValue] = [:]) async throws -> JSONValue {
        let wait = await cooldown.remaining
        if wait > 0 { throw RateLimited(retryAfter: wait) }
        guard let url = URL(string: endpoint) else { throw HTTP.Failure.badURL(endpoint) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Body(query: query, variables: variables))
        let (data, response) = try await HTTP.session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 {
                let raw = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "60") ?? 60
                let seconds = min(max(raw, 1), 60)
                await cooldown.start(seconds)
                throw RateLimited(retryAfter: seconds)
            }
            guard (200..<300).contains(http.statusCode) else { throw HTTP.Failure.status(http.statusCode, "graphql.anilist.co") }
        }
        let json = try HTTP.decode(JSONValue.self, data, endpoint)
        if let errors = json["errors"]?.array, !errors.isEmpty {
            throw HTTP.Failure.decoding("AniList: " + errors.compactMap { $0["message"]?.string }.joined(separator: "; "))
        }
        guard let payload = json["data"], payload != .null else { throw HTTP.Failure.decoding("AniList: missing data") }
        return payload
    }

    /// A cached read. A failure is not an answer: it is remembered for a minute and then retried.
    private static func cached(_ key: String, _ query: String, _ variables: [String: JSONValue]) async -> JSONValue? {
        if let hit = cache.get(key) { return hit }
        if failures.get(key) != nil { return nil }
        do {
            let value = try await request(query, variables)
            cache.set(key, value, ttl: cacheTTL)
            return value
        } catch {
            failures.set(key, true, ttl: 60)
            return nil
        }
    }

    private static let mediaFields = """
    id idMal title { romaji english native userPreferred } coverImage { extraLarge large medium } bannerImage \
    format episodes averageScore seasonYear countryOfOrigin description status
    """

    // MARK: Browse

    static func trending(count: Int = 40) async throws -> [MediaItem] { try await browse(sort: "TRENDING_DESC", count: count) }
    static func top(count: Int = 100) async throws -> [MediaItem] { try await browse(sort: "SCORE_DESC", count: count) }

    private static func browse(sort: String, count: Int) async throws -> [MediaItem] {
        let query = """
        query ($page: Int, $perPage: Int, $sort: [MediaSort], $isAdult: Boolean) {
          Page(page: $page, perPage: $perPage) { media(type: ANIME, sort: $sort, isAdult: $isAdult) { \(mediaFields) } }
        }
        """
        let perPage = min(50, count)
        let pages = Int((Double(count) / Double(perPage)).rounded(.up))
        var responses: [JSONValue?] = Array(repeating: nil, count: pages)
        await withTaskGroup(of: (Int, JSONValue?).self) { group in
            for page in 0..<pages {
                group.addTask {
                    (page, await cached("browse:\(sort):\(page):\(perPage)", query, [
                        "page": .number(Double(page + 1)), "perPage": .number(Double(perPage)),
                        "sort": .array([.string(sort)]), "isAdult": .bool(false),
                    ]))
                }
            }
            for await (page, value) in group { responses[page] = value }
        }
        guard responses.contains(where: { $0?["Page"] != nil }) else { throw HTTP.Failure.decoding("AniList discovery unavailable") }
        var seen = Set<Int>()
        var media: [JSONValue] = []
        for response in responses {
            for m in response?["Page"]?["media"]?.array ?? [] {
                guard let id = m["id"]?.int, !seen.contains(id), m["status"]?.string != "NOT_YET_RELEASED" else { continue }
                seen.insert(id)
                media.append(m)
            }
        }
        return Array(rowItems(media).prefix(count))
    }

    /// Recommendations AniList users voted for this title, best rated first.
    static func recommendations(_ anilistID: Int) async -> [MediaItem] {
        let query = """
        query ($id: Int) { Media(id: $id, type: ANIME) { recommendations(sort: RATING_DESC, perPage: 24) {
          nodes { mediaRecommendation { \(mediaFields) } } } } }
        """
        guard let data = await cached("recs:\(anilistID)", query, ["id": .number(Double(anilistID))]) else { return [] }
        var seen = Set<Int>()
        var media: [JSONValue] = []
        for node in data["Media"]?["recommendations"]?["nodes"]?.array ?? [] {
            guard let rec = node["mediaRecommendation"], let id = rec["id"]?.int, !seen.contains(id) else { continue }
            seen.insert(id)
            media.append(rec)
        }
        return rowItems(media)
    }

    // MARK: Reviews

    /// The raw reviews of a title, best rated first. Nil when AniList did not answer.
    static func reviews(_ anilistID: Int) async -> [JSONValue]? {
        let query = """
        query ($id: Int) { Media(id: $id) { reviews(sort: RATING_DESC, perPage: 25) { nodes {
          id body(asHtml: false) score rating createdAt user { name }
        } } } }
        """
        let data = await cached("reviews:\(anilistID)", query, ["id": .number(Double(anilistID))])
        return data?["Media"]?["reviews"]?["nodes"]?.array
    }

    // MARK: Characters

    static func characters(_ anilistID: Int) async -> [AnimeCharacter] {
        let query = """
        query ($id: Int) { Media(id: $id) { characters(sort: [ROLE, FAVOURITES_DESC], perPage: 25, page: 1) { edges {
          role node { id name { full native } image { large medium } favourites }
          voiceActors(language: JAPANESE) { name { full } image { medium } }
        } } } }
        """
        guard let data = await cached("chars:\(anilistID)", query, ["id": .number(Double(anilistID))]) else { return [] }
        let labels = ["MAIN": "Main", "SUPPORTING": "Supporting", "BACKGROUND": "Background"]
        return (data["Media"]?["characters"]?["edges"]?.array ?? []).compactMap { edge in
            guard let node = edge["node"], let id = node["id"]?.int,
                  let name = node["name"]?["full"]?.string?.trimmingCharacters(in: .whitespaces).nilIfEmpty else { return nil }
            let actor = edge["voiceActors"]?[0]
            return AnimeCharacter(id: id, name: name, nativeName: node["name"]?["native"]?.string,
                                  image: node["image"]?["medium"]?.url ?? node["image"]?["large"]?.url,
                                  role: edge["role"]?.string.flatMap { labels[$0] },
                                  voiceActor: actor?["name"]?["full"]?.string, voiceActorImage: actor?["image"]?["medium"]?.url,
                                  favourites: node["favourites"]?.int.flatMap { $0 > 0 ? $0 : nil })
        }
    }

    // MARK: Relations

    private static let franchiseRelations: Set<String> = ["SEQUEL", "PREQUEL", "PARENT", "SIDE_STORY"]

    private static func relationEdges(_ anilistID: Int) async -> [JSONValue] {
        let query = """
        query ($id: Int) { Media(id: $id, type: ANIME) { relations { edges { relationType(version: 2) node {
          id format episodes status averageScore seasonYear title { english romaji userPreferred }
          coverImage { large } bannerImage description(asHtml: false) startDate { year month day }
        } } } } }
        """
        let data = await cached("rel:\(anilistID)", query, ["id": .number(Double(anilistID))])
        return data?["Media"]?["relations"]?["edges"]?.array ?? []
    }

    private static func node(_ n: JSONValue) -> AnimeAniListNode? {
        guard let id = n["id"]?.int else { return nil }
        let title = n["title"]
        let name = (title?["english"]?.string ?? title?["romaji"]?.string ?? title?["userPreferred"]?.string ?? "")
            .trimmingCharacters(in: .whitespaces)
        var startDate: String?
        if let year = n["startDate"]?["year"]?.int {
            startDate = String(format: "%04d-%02d-%02d", year, n["startDate"]?["month"]?.int ?? 1, n["startDate"]?["day"]?.int ?? 1)
        }
        return AnimeAniListNode(
            id: id, name: name, isMovie: n["format"]?.string == "MOVIE", format: n["format"]?.string,
            poster: n["coverImage"]?["large"]?.url, banner: n["bannerImage"]?.url,
            overview: n["description"]?.string.map(AnimeText.stripHTML)?.nilIfEmpty, episodes: n["episodes"]?.int,
            year: n["seasonYear"]?.int ?? n["startDate"]?["year"]?.int, startDate: startDate,
            rating: n["averageScore"]?.double.flatMap { $0 > 0 ? ($0).rounded() / 10 : nil },
            upcoming: n["status"]?.string == "NOT_YET_RELEASED")
    }

    /// Sequels, prequels, parent and side stories reachable from one title: at most 6 hops and 40 entries.
    static func franchise(_ anilistID: Int) async -> [AnimeAniListNode] {
        var out: [Int: AnimeAniListNode] = [:]
        var order: [Int] = []
        var visited: Set<Int> = [anilistID]
        var frontier = [anilistID]
        var depth = 0
        while !frontier.isEmpty, depth < 6, out.count < 40 {
            let batches = await withTaskGroup(of: (Int, [JSONValue]).self) { group -> [[JSONValue]] in
                for (index, id) in frontier.enumerated() { group.addTask { (index, await relationEdges(id)) } }
                var rows = Array(repeating: [JSONValue](), count: frontier.count)
                for await (index, edges) in group { rows[index] = edges }
                return rows
            }
            var next: [Int] = []
            for edge in batches.joined() {
                guard let type = edge["relationType"]?.string, franchiseRelations.contains(type),
                      let raw = edge["node"], let n = node(raw), !visited.contains(n.id) else { continue }
                visited.insert(n.id)
                if !n.name.isEmpty { out[n.id] = n; order.append(n.id) }
                next.append(n.id)
            }
            frontier = next
            depth += 1
        }
        return order.compactMap { out[$0] }
    }

    // MARK: Art and ids

    static func art(_ anilistID: Int) async -> (banner: URL?, cover: URL?) {
        let query = "query ($id: Int) { Media(id: $id, type: ANIME) { bannerImage coverImage { extraLarge } } }"
        let data = await cached("art:\(anilistID)", query, ["id": .number(Double(anilistID))])
        return (data?["Media"]?["bannerImage"]?.url, data?["Media"]?["coverImage"]?["extraLarge"]?.url)
    }

    static func art(malID: Int) async -> (id: Int?, banner: URL?, cover: URL?) {
        let query = "query ($mal: Int) { Media(idMal: $mal, type: ANIME) { id bannerImage coverImage { extraLarge } } }"
        let data = await cached("artmal:\(malID)", query, ["mal": .number(Double(malID))])
        return (data?["Media"]?["id"]?.int, data?["Media"]?["bannerImage"]?.url, data?["Media"]?["coverImage"]?["extraLarge"]?.url)
    }

    /// The AniList id of a MAL entry, only when AniList confirms it names that MAL id.
    static func entryID(malID: Int) async -> Int? {
        let query = "query ($idMal: Int) { Media(idMal: $idMal, type: ANIME) { id idMal type } }"
        guard let media = await cached("entry:\(malID)", query, ["idMal": .number(Double(malID))])?["Media"],
              media["type"]?.string == "ANIME", media["idMal"]?.int == malID, let id = media["id"]?.int, id > 0 else { return nil }
        return id
    }

    static func malID(anilistID: Int) async -> Int? {
        let query = "query ($id: Int) { Media(id: $id, type: ANIME) { idMal } }"
        return await cached("idmal:\(anilistID)", query, ["id": .number(Double(anilistID))])?["Media"]?["idMal"]?.int
    }

    /// Country of origin ("JP", "CN", "KR", …) per MAL id, 50 ids a request.
    static func countries(malIDs: [Int]) async -> [Int: String] {
        let query = "query ($ids: [Int]) { Page(perPage: 50) { media(idMal_in: $ids, type: ANIME) { idMal countryOfOrigin } } }"
        var out: [Int: String] = [:]
        let unique = Array(Set(malIDs)).sorted()
        for start in stride(from: 0, to: unique.count, by: 50) {
            let batch = Array(unique[start..<min(start + 50, unique.count)])
            let key = "country:" + batch.map(String.init).joined(separator: ",")
            guard let data = await cached(key, query, ["ids": .array(batch.map { .number(Double($0)) })]) else { continue }
            for m in data["Page"]?["media"]?.array ?? [] {
                if let mal = m["idMal"]?.int, let country = m["countryOfOrigin"]?.string { out[mal] = country }
            }
        }
        return out
    }

    static func details(_ anilistID: Int) async -> AnimeAniListDetails? {
        let query = """
        query ($id: Int) { Media(id: $id) { id title { native romaji english } synonyms source(version: 3)
          nextAiringEpisode { airingAt episode } tags { name rank isMediaSpoiler isGeneralSpoiler }
          studios { nodes { name isAnimationStudio } } } }
        """
        guard let media = await cached("details:\(anilistID)", query, ["id": .number(Double(anilistID))])?["Media"],
              let id = media["id"]?.int else { return nil }
        let sources = ["ORIGINAL": "Original", "MANGA": "Manga", "LIGHT_NOVEL": "Light Novel", "WEB_NOVEL": "Web Novel",
                       "NOVEL": "Novel", "VISUAL_NOVEL": "Visual Novel", "VIDEO_GAME": "Video Game", "DOUJINSHI": "Doujinshi",
                       "ANIME": "Anime", "PICTURE_BOOK": "Picture Book", "COMIC": "Comic", "GAME": "Game",
                       "LIVE_ACTION": "Live Action", "MULTIMEDIA_PROJECT": "Multimedia Project", "OTHER": "Other"]
        let studios = media["studios"]?["nodes"]?.array ?? []
        let tags = (media["tags"]?.array ?? []).filter { $0["isMediaSpoiler"]?.bool != true && $0["isGeneralSpoiler"]?.bool != true }
            .sorted { ($0["rank"]?.int ?? 0) > ($1["rank"]?.int ?? 0) }
        return AnimeAniListDetails(
            id: id, nativeTitle: media["title"]?["native"]?.string?.nilIfEmpty,
            romajiTitle: media["title"]?["romaji"]?.string?.nilIfEmpty, englishTitle: media["title"]?["english"]?.string?.nilIfEmpty,
            synonyms: (media["synonyms"]?.array ?? []).compactMap(\.string),
            source: media["source"]?.string.flatMap { sources[$0] },
            studios: studios.filter { $0["isAnimationStudio"]?.bool == true }.compactMap { $0["name"]?.string },
            producers: studios.filter { $0["isAnimationStudio"]?.bool != true }.compactMap { $0["name"]?.string },
            nextEpisode: media["nextAiringEpisode"]?["episode"]?.int,
            nextAiring: media["nextAiringEpisode"]?["airingAt"]?.double.map { Date(timeIntervalSince1970: $0) },
            tags: tags.compactMap { $0["name"]?.string })
    }

    // MARK: Row building

    private static let formatRank = ["TV": 0, "TV_SHORT": 1, "ONA": 2, "OVA": 3, "MOVIE": 4]

    private static func baseTitle(_ raw: String) -> String {
        var s = raw.lowercased()
        let cuts = [#":\s+.*$"#, #"\b(season|cour|part)\b.*$"#, #"\b\d+(st|nd|rd|th)\b.*$"#, #"\bfinal(\s+season)?\b.*$"#,
                    #"\b(the\s+)?movie\b.*$"#, #"\s+(ii|iii|iv|v|vi|vii)\s*$"#, #"[°'.]+"#, "[^a-z0-9]+", #"\s+"#]
        for pattern in cuts { s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression) }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// "Show Season 2" -> "Show", for a row that lists one card per franchise.
    static func cleanShowName(_ name: String) -> String {
        var cut = name
        for pattern in [#"\s+(the\s+)?final\s+season\b.*$"#, #"\s+(season|cour)\s+\d+.*$"#, #"\s+\d+(st|nd|rd|th)\s+season\b.*$"#, #"\s+part\s+\d+\b.*$"#] {
            cut = cut.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        cut = cut.trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? name : cut
    }

    /// One card per franchise (its TV entry, earliest first), music videos and specials dropped.
    private static func rowItems(_ media: [JSONValue]) -> [MediaItem] {
        var groups: [String: [(JSONValue, Int)]] = [:]
        var groupOrder: [String] = []
        for (index, m) in media.enumerated() {
            if let format = m["format"]?.string, format == "MUSIC" || format == "SPECIAL" { continue }
            let title = m["title"]
            let raw = (title?["romaji"]?.string?.nilIfEmpty ?? title?["english"]?.string?.nilIfEmpty ?? title?["userPreferred"]?.string ?? "")
                .trimmingCharacters(in: .whitespaces)
            let base = baseTitle(raw)
            let key = base.isEmpty ? raw.lowercased() : base
            guard !key.isEmpty else { continue }
            if groups[key] == nil { groupOrder.append(key) }
            groups[key, default: []].append((m, index))
        }
        var seen = Set<String>()
        var out: [MediaItem] = []
        for key in groupOrder {
            guard let representative = groups[key]?.min(by: { a, b in
                let ra = formatRank[a.0["format"]?.string ?? ""] ?? 5, rb = formatRank[b.0["format"]?.string ?? ""] ?? 5
                if ra != rb { return ra < rb }
                let ya = a.0["seasonYear"]?.int ?? 9999, yb = b.0["seasonYear"]?.int ?? 9999
                return ya != yb ? ya < yb : a.1 < b.1
            })?.0, var item = mediaItem(representative), !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            item.title = cleanShowName(item.title)
            out.append(item)
        }
        return out
    }

    /// An AniList media object as a card. The id is "mal:<id>" when AniList knows the MAL id, else "anilist:<id>".
    static func mediaItem(_ m: JSONValue) -> MediaItem? {
        let title = m["title"]
        guard let anilistID = m["id"]?.int,
              let name = title?["english"]?.string?.nilIfEmpty ?? title?["userPreferred"]?.string?.nilIfEmpty ?? title?["romaji"]?.string?.nilIfEmpty
        else { return nil }
        let mal = m["idMal"]?.int
        let id = mal.map { "mal:\($0)" } ?? "anilist:\(anilistID)"
        AnimeFormatRegistry.mark(id, isMovie: m["format"]?.string == "MOVIE")
        if let country = m["countryOfOrigin"]?.string { AnimeOrigins.record(id, country) }
        return MediaItem(id: id, type: .anime, title: name,
                         poster: m["coverImage"]?["large"]?.url ?? m["coverImage"]?["extraLarge"]?.url,
                         backdrop: m["bannerImage"]?.url, overview: m["description"]?.string.map(AnimeText.stripHTML)?.nilIfEmpty,
                         year: m["seasonYear"]?.int, rating: m["averageScore"]?.double.map { $0.rounded() / 10 }, malID: mal)
    }
}

actor AnimeCooldown {
    private var until = Date.distantPast
    var remaining: TimeInterval { max(0, until.timeIntervalSinceNow) }
    func start(_ seconds: TimeInterval) { until = max(until, Date().addingTimeInterval(seconds)) }
}

/// Country of origin per catalog id, for the "exclude origins" filter (donghua, aeni).
enum AnimeOrigins {
    private static var countries: [String: String] = [:]
    private static let lock = NSLock()

    static func record(_ id: String, _ country: String) {
        lock.lock(); defer { lock.unlock() }
        countries[id] = country
    }
    static func country(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return countries[id]
    }

    /// Looks up the origin of items that have a MAL id and none recorded yet (4 second budget).
    static func enrich(_ items: [MediaItem]) async {
        let need = items.filter { country($0.id) == nil }.compactMap { item in item.malID.map { (item.id, $0) } }
        guard !need.isEmpty else { return }
        let lookup = Task { await AnimeAniList.countries(malIDs: need.map(\.1)) }
        let timeout = Task { try? await Task.sleep(nanoseconds: 4_000_000_000); lookup.cancel() }
        let found = await lookup.value
        timeout.cancel()
        for (id, mal) in need { if let c = found[mal] { record(id, c) } }
    }
}
