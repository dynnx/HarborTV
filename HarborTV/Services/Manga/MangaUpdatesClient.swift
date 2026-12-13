import Foundation

/// MangaUpdates' public catalogue (no key). Harbor uses it for the "Top rated" list, for metadata on a title page
/// (genres, authors, rating, year) and as the identity of titles that are not tied to a source yet.
enum MangaUpdatesClient {
    struct Author: Codable, Hashable {
        var name: String
        var role: String
    }
    struct Related: Codable, Hashable, Identifiable {
        var id: Int
        var title: String
        var relation: String?
    }
    struct Info: Codable, Hashable, Identifiable {
        var seriesID: Int
        var url: String
        var title: String
        var altTitles: [String]
        var overview: String?
        var image: URL?
        var type: String?
        var year: String?
        var rating: Double?
        var ratingVotes: Int?
        var genres: [String]
        var categories: [String]
        var status: String?
        var completed: Bool?
        var licensed: Bool?
        var latestChapter: Int?
        var authors: [Author]
        var publishers: [String]
        var related: [Related]
        var recommendations: [Related]

        var id: Int { seriesID }
        var isNovel: Bool { (type ?? "").range(of: "novel", options: .caseInsensitive) != nil }

        var summary: MangaSummary {
            MangaSummary(id: MangaID.portable(seriesID), title: title, altTitle: altTitles.first, cover: image,
                         year: year.flatMap { $0.count == 4 ? Int($0) : nil },
                         status: completed == true ? "completed" : completed == false ? "ongoing" : nil,
                         overview: overview, author: authors.map(\.name).joined(separator: ", ").nilIfEmpty,
                         lastChapter: latestChapter.flatMap { $0 > 0 ? String($0) : nil },
                         genres: genres, rating: rating, sourceName: "MangaUpdates")
        }
    }

    private static let base = "https://api.mangaupdates.com/v1"
    private static let week: TimeInterval = 7 * 24 * 3600
    private static let gate = MangaRequestGate(milliseconds: 350)

    // MARK: Wire shapes

    private struct RawSeries: Decodable {
        struct Associated: Decodable { var title: String? }
        struct Image: Decodable {
            struct Links: Decodable { var original: String?; var thumb: String? }
            var url: Links?
        }
        struct Genre: Decodable { var genre: String? }
        struct Category: Decodable { var category: String?; var votes: Int? }
        struct Person: Decodable { var name: String?; var type: String? }
        struct Publisher: Decodable { var publisher_name: String? }
        struct RelatedSeries: Decodable { var related_series_id: Int?; var related_series_name: String?; var relation_type: String? }
        struct Recommendation: Decodable { var series_id: Int?; var series_name: String? }

        var series_id: Int?
        var title: String?
        var url: String?
        var associated: [Associated]?
        var description: String?
        var image: Image?
        var type: String?
        var year: String?
        var bayesian_rating: Double?
        var rating_votes: Int?
        var genres: [Genre]?
        var categories: [Category]?
        var status: String?
        var completed: Bool?
        var licensed: Bool?
        var latest_chapter: Int?
        var authors: [Person]?
        var publishers: [Publisher]?
        var related_series: [RelatedSeries]?
        var recommendations: [Recommendation]?

        var info: Info? {
            guard let series_id, let title, !title.isEmpty else { return nil }
            let cats = (categories ?? []).filter { $0.category != nil }.sorted { ($0.votes ?? 0) > ($1.votes ?? 0) }.prefix(12).compactMap(\.category)
            return Info(
                seriesID: series_id, url: url ?? "", title: MangaText.stripHTML(title) ?? title,
                altTitles: (associated ?? []).compactMap { $0.title?.nilIfEmpty },
                overview: MangaText.stripHTML(description),
                image: (image?.url?.original ?? image?.url?.thumb).flatMap { URL(string: $0) },
                type: type, year: year, rating: bayesian_rating, ratingVotes: rating_votes,
                genres: (genres ?? []).compactMap { $0.genre?.nilIfEmpty }, categories: Array(cats),
                status: MangaText.stripHTML(status), completed: completed, licensed: licensed, latestChapter: latest_chapter,
                authors: (authors ?? []).compactMap { p in p.name?.nilIfEmpty.map { Author(name: $0, role: p.type ?? "Author") } },
                publishers: (publishers ?? []).compactMap { $0.publisher_name?.nilIfEmpty },
                related: (related_series ?? []).compactMap { r in
                    guard let id = r.related_series_id, let name = r.related_series_name else { return nil }
                    return Related(id: id, title: name, relation: r.relation_type)
                },
                recommendations: (recommendations ?? []).compactMap { r in
                    guard let id = r.series_id, let name = r.series_name else { return nil }
                    return Related(id: id, title: name, relation: nil)
                })
        }
    }

    private struct SearchAnswer: Decodable {
        struct Hit: Decodable { var record: RawSeries?; var hit_title: String? }
        var results: [Hit]?
    }

    private struct SearchBody: Encodable {
        var search: String?
        var orderby: String?
        var order: String?
        var perpage: Int
    }

    private static func search(_ body: SearchBody) async throws -> [SearchAnswer.Hit] {
        await gate.wait()
        let answer: SearchAnswer = try await HTTP.sendJSON(SearchAnswer.self, base + "/series/search", json: body, timeout: 8)
        return answer.results ?? []
    }

    // MARK: Calls

    /// The best rated series, novels excluded. Cached for a day.
    static func top(limit: Int = 30) async -> [Info] {
        let key = "manga-mu-top-\(limit)"
        if let hit: [Info] = DiskCache.data.load([Info].self, key, maxAge: 24 * 3600) { return hit }
        guard let hits = try? await search(SearchBody(orderby: "rating", order: "desc", perpage: min(limit, 100))) else {
            return DiskCache.data.load([Info].self, key) ?? []
        }
        let list = hits.compactMap { $0.record?.info }.filter { !$0.isNovel }
        if !list.isEmpty { DiskCache.data.save(key, list) }
        return list
    }

    /// Catalogue search for the room's search screen.
    static func search(_ query: String, limit: Int = 24) async -> [Info] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let hits = try? await search(SearchBody(search: q, perpage: limit)) else { return [] }
        return hits.compactMap { $0.record?.info }.filter { !$0.isNovel }
    }

    static func series(_ id: Int) async -> Info? {
        guard id > 0 else { return nil }
        let key = "manga-mu-\(id)"
        if let hit = DiskCache.data.load(Info.self, key, maxAge: week) { return hit }
        await gate.wait()
        guard let raw = try? await HTTP.json(RawSeries.self, base + "/series/\(id)", timeout: 8), raw.series_id == id, let info = raw.info else {
            return DiskCache.data.load(Info.self, key)
        }
        DiskCache.data.save(key, info)
        return info
    }

    /// The catalogue entry for a source title. `exact` accepts only an unambiguous same-name, non-novel series;
    /// otherwise a close name is enough.
    static func info(forTitle title: String, exact: Bool = false) async -> Info? {
        let name = MangaText.name(title)
        guard !name.isEmpty, let hits = try? await search(SearchBody(search: title, perpage: 6)) else { return nil }
        let id: Int?
        if exact {
            let ids = Set(hits.filter { hit in
                guard let record = hit.record, (record.type ?? "").range(of: "novel", options: .caseInsensitive) == nil else { return false }
                let names = [hit.hit_title, record.title] + (record.associated ?? []).map(\.title)
                return names.contains { $0.map(MangaText.name) == name }
            }.compactMap { $0.record?.series_id })
            id = ids.count == 1 ? ids.first : nil
        } else {
            id = pickLoose(hits, name)
        }
        guard let id, let info = await series(id) else { return nil }
        if exact, info.isNovel || !([info.title] + info.altTitles).contains(where: { MangaText.name($0) == name }) { return nil }
        return info
    }

    private static func pickLoose(_ hits: [SearchAnswer.Hit], _ q: String) -> Int? {
        func names(_ hit: SearchAnswer.Hit) -> [String] { [hit.hit_title, hit.record?.title].compactMap { $0 }.map(MangaText.name) }
        if let same = hits.first(where: { $0.record?.series_id != nil && names($0).contains(q) }) { return same.record?.series_id }
        return hits.first { hit in
            hit.record?.series_id != nil && names(hit).contains { n in
                guard !n.isEmpty else { return false }
                let long = n.count >= q.count ? n : q, short = n.count >= q.count ? q : n
                return long.contains(short) && Double(short.count) >= max(4, Double(long.count) * 0.6)
            }
        }?.record?.series_id
    }
}
