import Foundation

struct MangaDexError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// MangaDex's public API (api.mangadex.org/docs), read without an account.
/// Local ids are "mangadex~<manga uuid>" and "mangadex~<manga uuid>~<chapter uuid>", as in Harbor for iPhone.
actor MangaDexProvider: MangaSourceProvider {
    static let shared = MangaDexProvider()
    static let sourceID = "mangadex"

    private static let api: String = {
        #if DEBUG
        // `-debugMangaURL http://127.0.0.1:1` stands in for being offline.
        if let raw = UserDefaults.standard.string(forKey: "debugMangaURL") { return raw }
        #endif
        return "https://api.mangadex.org"
    }()
    private static let pageSize = 30
    /// Drawn minors in sexual contexts are never listed, whatever the adult setting says.
    private static let alwaysExcluded = ["2d1f5d56-a1e5-4d0d-a961-2193588b08ec", "ddefd648-5140-4e5f-ba18-4eca4071d19b"]
    private static let sexualViolence = "97893a4c-12af-4dac-b6be-0dffb353568e"

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        // MangaDex asks clients to name themselves honestly.
        c.httpAdditionalHeaders = ["User-Agent": HTTP.userAgent, "Accept": "application/json"]
        return URLSession(configuration: c)
    }()

    private var nextSlot = Date.distantPast
    private var genreTags: [MangaTag]?
    private var popular: (key: String, at: Date, items: [MangaSummary])?
    private var feeds: [String: (at: Date, rows: [MangaListedChapter])] = [:]
    private var byAniList: [Int: String] = [:]

    // MARK: Requests

    /// The API allows about five requests a second per address, so calls are spaced out.
    private func get(_ path: String, _ items: [URLQueryItem]) async throws -> [String: Any] {
        var comps = URLComponents(string: Self.api + path)!
        if !items.isEmpty { comps.queryItems = items }
        guard let url = comps.url else { throw HTTP.Failure.badURL(path) }
        for attempt in 0..<3 {
            let slot = max(nextSlot, Date())
            nextSlot = slot.addingTimeInterval(0.22)
            let wait = slot.timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let data: Data, resp: URLResponse
            do {
                (data, resp) = try await Self.session.data(from: url)
            } catch let e as URLError where e.code == .cancelled {
                throw CancellationError()
            } catch {
                throw MangaDexError(message: "Couldn't reach MangaDex. Check your connection.")
            }
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 429, attempt == 0 {
                let until = http?.value(forHTTPHeaderField: "X-RateLimit-Retry-After").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                try await Task.sleep(for: .seconds(min(max(until?.timeIntervalSinceNow ?? 2, 1), 10)))
                continue
            }
            // Its servers drop the odd request; the same one usually works a moment later.
            if [502, 503, 504].contains(status), attempt < 2 {
                try await Task.sleep(for: .seconds(attempt == 0 ? 0.7 : 1.8))
                continue
            }
            guard (200..<300).contains(status), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                switch status {
                case 404: throw MangaDexError(message: "MangaDex no longer has this title.")
                case 429: throw MangaDexError(message: "MangaDex is asking for a short break. Try again in a minute.")
                case 500...: throw MangaDexError(message: "MangaDex is having trouble right now (\(status)).")
                default: throw MangaDexError(message: "MangaDex answered with an error (\(status)).")
                }
            }
            return json
        }
        throw MangaDexError(message: "MangaDex is asking for a short break. Try again in a minute.")
    }

    private struct Scope { var language: String; var adult: Bool; var key: String { "\(language)|\(adult)" } }

    private func scope() -> Scope {
        Scope(language: AppSettings.shared[.mangaChapterLanguage], adult: ParentalGate.includeAdult)
    }

    private func listItems(_ scope: Scope, offset: Int, limit: Int) -> [URLQueryItem] {
        var q = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset)),
                 URLQueryItem(name: "includes[]", value: "cover_art"), URLQueryItem(name: "includes[]", value: "author"),
                 URLQueryItem(name: "contentRating[]", value: "safe"), URLQueryItem(name: "contentRating[]", value: "suggestive")]
        if scope.adult { q.append(URLQueryItem(name: "contentRating[]", value: "erotica")) }
        for tag in Self.alwaysExcluded + (scope.adult ? [] : [Self.sexualViolence]) {
            q.append(URLQueryItem(name: "excludedTags[]", value: tag))
        }
        return q
    }

    private func list(_ extra: [URLQueryItem], offset: Int, limit: Int = MangaDexProvider.pageSize, readable: Bool = true) async throws -> [MangaSummary] {
        guard offset + limit <= 10_000 else { return [] }
        let scope = scope()
        var q = listItems(scope, offset: offset, limit: limit)
        if readable {
            q += [URLQueryItem(name: "availableTranslatedLanguage[]", value: scope.language),
                  URLQueryItem(name: "hasAvailableChapters", value: "true")]
        }
        let json = try await get("/manga", q + extra)
        return (json["data"] as? [[String: Any]] ?? []).compactMap { map($0, language: scope.language) }
    }

    // MARK: Listings

    private static let sections: [(id: String, name: String, items: [URLQueryItem])] = [
        ("md:latest", "Latest updates", [URLQueryItem(name: "order[latestUploadedChapter]", value: "desc")]),
        ("md:rated", "Top rated", [URLQueryItem(name: "order[rating]", value: "desc")]),
        ("md:new", "New titles", [URLQueryItem(name: "order[createdAt]", value: "desc")]),
        ("md:done", "Completed", [URLQueryItem(name: "status[]", value: "completed"), URLQueryItem(name: "order[followedCount]", value: "desc")]),
    ]

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] {
        let fixed = Self.sections.map { MangaTag(id: $0.id, name: $0.name, group: "Sections") }
        if let genreTags { return fixed + genreTags }
        let json = try await get("/manga/tag", [])
        let genres = (json["data"] as? [[String: Any]] ?? []).compactMap { raw -> MangaTag? in
            guard let id = raw["id"] as? String, let a = raw["attributes"] as? [String: Any], a["group"] as? String == "genre",
                  let name = (a["name"] as? [String: String])?["en"] else { return nil }
            return MangaTag(id: "md:tag:" + id, name: name, group: "Genres")
        }.sorted { $0.name < $1.name }
        if !genres.isEmpty { genreTags = genres }
        return fixed + genres
    }

    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        var extra: [URLQueryItem]
        if let section = Self.sections.first(where: { $0.id == tag }) {
            extra = section.items
        } else {
            extra = [URLQueryItem(name: "order[followedCount]", value: "desc")]
            if tag.hasPrefix("md:tag:") { extra.append(URLQueryItem(name: "includedTags[]", value: String(tag.dropFirst(7)))) }
        }
        if !query.isEmpty { extra.append(URLQueryItem(name: "title", value: query)) }
        let items = try await list(extra, offset: (max(1, page) - 1) * Self.pageSize)
        return MangaCatalog.Page(items: items, hasNext: !items.isEmpty)
    }

    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        if kind == .latest { return try await browse(tag: "md:latest", kind: kind, page: 1, query: "").items }
        let key = scope().key
        if let popular, popular.key == key, Date().timeIntervalSince(popular.at) < 1800 { return popular.items }
        let items = try await browse(tag: "md:popular", kind: .popular, page: 1, query: "").items
        popular = (key, Date(), items)
        return items
    }

    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await search(query))
    }

    /// `readable` keeps only titles with chapters in the reading language.
    func search(_ query: String, limit: Int = MangaDexProvider.pageSize, readable: Bool = true) async throws -> [MangaSummary] {
        try await list([URLQueryItem(name: "title", value: query), URLQueryItem(name: "order[relevance]", value: "desc")],
                       offset: 0, limit: limit, readable: readable)
    }

    /// The MangaDex title that names this AniList entry as itself. MangaDex can't be asked by AniList id, so the
    /// names are searched and only a result carrying the same id counts.
    func find(anilistID: Int, titles: [String]) async throws -> MangaSummary? {
        if let uuid = byAniList[anilistID], let hit = try? await detail(local: MangaID.manga(source: Self.sourceID, manga: uuid)) { return hit }
        var tried = Set<String>(), asked = 0
        for title in titles where title.count > 1 && tried.insert(title.lowercased()).inserted {
            guard asked < 3 else { break }
            asked += 1
            let hits = try await search(title, limit: 20, readable: false)
            let same = hits.filter { $0.anilistID == anilistID }
            let language = scope().language
            if let hit = same.first(where: { $0.languages?.contains(language) == true }) ?? same.first {
                byAniList[anilistID] = MangaID.route(hit.id).flatMap { MangaID.decodeManga($0.local)?.manga }
                return hit
            }
        }
        return nil
    }

    // MARK: Title

    func detail(local id: String) async throws -> MangaSummary? {
        guard let uuid = MangaID.decodeManga(id)?.manga else { return nil }
        let json = try await get("/manga/\(uuid)", [URLQueryItem(name: "includes[]", value: "cover_art"),
                                                    URLQueryItem(name: "includes[]", value: "author")])
        let language = scope().language
        return (json["data"] as? [String: Any]).flatMap { map($0, language: language) }
    }

    private func map(_ raw: [String: Any], language: String) -> MangaSummary? {
        guard let uuid = raw["id"] as? String, let a = raw["attributes"] as? [String: Any] else { return nil }
        let names = a["title"] as? [String: String] ?? [:]
        let alts = (a["altTitles"] as? [[String: String]] ?? []).flatMap { $0.map { ($0.key, $0.value) } }
        let english = names["en"] ?? alts.first { $0.0 == "en" }?.1
        let title = english ?? names["ja-ro"] ?? names.values.sorted().first ?? alts.first?.1 ?? "Untitled"
        let rel = raw["relationships"] as? [[String: Any]] ?? []
        func attribute(_ type: String, _ key: String) -> String? {
            rel.first { $0["type"] as? String == type }.flatMap { ($0["attributes"] as? [String: Any])?[key] as? String }
        }
        let synopsis = a["description"] as? [String: String] ?? [:]
        let links = a["links"] as? [String: Any] ?? [:]
        let tags = (a["tags"] as? [[String: Any]] ?? []).compactMap { t -> String? in
            guard let ta = t["attributes"] as? [String: Any], ta["group"] as? String == "genre" else { return nil }
            return (ta["name"] as? [String: String])?["en"]
        }
        var m = MangaSummary(id: MangaID.qualify(Self.sourceID, MangaID.manga(source: Self.sourceID, manga: uuid)), title: title)
        m.cover = attribute("cover_art", "fileName").flatMap { URL(string: "https://uploads.mangadex.org/covers/\(uuid)/\($0).512.jpg") }
        m.author = attribute("author", "name")
        m.status = a["status"] as? String
        m.overview = Self.plain(synopsis[language] ?? synopsis["en"])
        m.sourceName = "MangaDex"
        m.year = a["year"] as? Int
        m.genres = tags
        m.languages = (a["availableTranslatedLanguages"] as? [Any])?.compactMap { $0 as? String }
        m.anilistID = (links["al"] as? String).flatMap(Int.init)
        m.malID = (links["mal"] as? String).flatMap(Int.init)
        let romanized = [names["ja-ro"], names["ko-ro"], names["zh-ro"]].compactMap { $0 }
        m.altTitles = Array((romanized + alts.filter { ["en", "ja-ro", "ko-ro", "zh-ro"].contains($0.0) }.map(\.1)).filter { $0 != title }.prefix(8))
        m.altTitle = m.altTitles?.first
        return m
    }

    /// Descriptions are Markdown with a links footer after a rule.
    private static func plain(_ text: String?) -> String? {
        guard var s = text?.components(separatedBy: "\n---").first else { return nil }
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    // MARK: Chapters

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let uuid = MangaID.decodeManga(id)?.manga else { return [] }
        let language = MangaCatalog.language(for: MangaID.qualify(Self.sourceID, id))
        let key = uuid + "|" + language
        var rows: [MangaListedChapter] = []
        if !refresh, let hit = feeds[key], Date().timeIntervalSince(hit.at) < 900 {
            rows = hit.rows
        } else {
            var offset = 0
            while offset < 5000 {
                let ratings = ["safe", "suggestive", "erotica"].map { URLQueryItem(name: "contentRating[]", value: $0) }
                let json = try await get("/manga/\(uuid)/feed", [
                    URLQueryItem(name: "limit", value: "500"), URLQueryItem(name: "offset", value: String(offset)),
                    URLQueryItem(name: "translatedLanguage[]", value: language),
                    URLQueryItem(name: "order[chapter]", value: "asc"), URLQueryItem(name: "includes[]", value: "scanlation_group"),
                ] + ratings)
                let data = json["data"] as? [[String: Any]] ?? []
                rows += data.compactMap(Self.chapter)
                offset += 500
                if data.isEmpty || offset >= (json["total"] as? Int ?? 0) { break }
            }
            feeds[key] = (Date(), rows)
        }
        return MangaListedChapter.onePerChapter(rows).map { c in
            MangaChapter(id: MangaID.qualify(Self.sourceID, MangaID.chapter(source: Self.sourceID, manga: uuid, key: c.id)), number: c.number,
                         title: c.title, pages: c.pages, language: c.language, group: c.group, published: c.published, externalURL: c.external)
        }
    }

    private static func chapter(_ raw: [String: Any]) -> MangaListedChapter? {
        guard let id = raw["id"] as? String, let a = raw["attributes"] as? [String: Any], a["isUnavailable"] as? Bool != true else { return nil }
        var pages = a["pages"] as? Int ?? 0
        var external = (a["externalUrl"] as? String)?.nilIfEmpty
        // Publisher chapters carry no pages, or a single "read it there" placeholder.
        if pages <= 1, external != nil { pages = 0 } else { external = nil }
        guard pages > 0 || external != nil else { return nil }
        let group = (raw["relationships"] as? [[String: Any]] ?? []).first { $0["type"] as? String == "scanlation_group" }
        return MangaListedChapter(id: id, number: (a["chapter"] as? String)?.nilIfEmpty, title: (a["title"] as? String)?.nilIfEmpty,
                               volume: (a["volume"] as? String)?.nilIfEmpty, language: a["translatedLanguage"] as? String ?? "en",
                               pages: pages, group: (group?["attributes"] as? [String: Any])?["name"] as? String,
                               groupId: group?["id"] as? String,
                               published: (a["readableAt"] as? String).flatMap { IntegrationDates.parse($0) },
                               external: external)
    }

    // MARK: Pages

    /// Page addresses are handed out per reading session and stop working after about 15 minutes.
    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let c = MangaID.decodeChapter(id) else { return [] }
        let json = try await get("/at-home/server/\(c.key)", [])
        let saver = AppSettings.shared[.mangaDataSaver]
        guard let base = json["baseUrl"] as? String, let chapter = json["chapter"] as? [String: Any], let hash = chapter["hash"] as? String else {
            throw MangaDexError(message: "MangaDex didn't send this chapter's pages.")
        }
        let files = chapter[saver ? "dataSaver" : "data"] as? [String] ?? []
        return files.compactMap { URL(string: "\(base)/\(saver ? "data-saver" : "data")/\(hash)/\($0)") }.map { MangaPageRef(url: $0) }
    }

    /// MangaDex's volunteer image servers are health-checked by the apps that use them.
    nonisolated static func reportImage(_ url: URL, ok: Bool, bytes: Int, ms: Int, cached: Bool) {
        guard isPage(url), let host = url.host, !host.hasSuffix("mangadex.org") else { return }
        var req = URLRequest(url: URL(string: "https://api.mangadex.network/report")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["url": url.absoluteString, "success": ok, "bytes": bytes,
                                                                   "duration": ms, "cached": cached])
        session.dataTask(with: req).resume()
    }

    nonisolated static func isPage(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return host.hasSuffix(".mangadex.network") || host.hasSuffix("mangadex.org")
    }
}
