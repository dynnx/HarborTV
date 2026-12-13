import Foundation

/// What surrounds a title on AniList.
struct MangaExtras: Codable {
    struct Relation: Codable, Hashable, Identifiable {
        var how: String
        var entry: AniListEntry
        var id: String { how + "\(entry.id)" }
        var label: String {
            switch how {
            case "ADAPTATION", "SOURCE": return entry.kind == .anime ? (entry.format == "MOVIE" ? "Film" : "Anime") : "Original"
            case "SIDE_STORY": return "Side story"
            case "SPIN_OFF": return "Spin-off"
            case "PARENT": return "Main story"
            case "ALTERNATIVE": return "Other version"
            default: return how.replacingOccurrences(of: "_", with: " ").capitalized
            }
        }
    }
    struct Character: Codable, Hashable, Identifiable {
        var id: Int
        var name: String
        var role: String
        var image: URL?
    }

    var relations: [Relation] = []
    var recommendations: [AniListEntry] = []
    var characters: [Character] = []
    var authors: [String] = []
    var tags: [String] = []
    var ratedRank: Int?
    var popularRank: Int?

    var anime: [Relation] { relations.filter { $0.entry.kind == .anime } }
    var manga: [Relation] { relations.filter { $0.entry.kind == .manga } }
    /// The anime made from it: the series before any film.
    var adaptation: AniListEntry? {
        let made = anime.filter { $0.how == "ADAPTATION" }
        return (made.first { $0.entry.format != "MOVIE" } ?? made.first)?.entry
    }
}

extension AniListAPI {
    /// Enough of a title for its card; its page asks for the rest.
    private static let cardFields = """
        id idMal type title { romaji english native } coverImage { extraLarge large } format status episodes chapters averageScore genres isAdult \
        countryOfOrigin startDate { year }
        """

    /// Related titles, the anime made from it, characters, and what its readers also liked.
    static func extras(_ id: Int) async throws -> MangaExtras {
        let key = "manga-extras-\(id)" + (ParentalGate.includeAdult ? "-all" : "")
        if let hit = DiskCache.data.load(MangaExtras.self, key, maxAge: 5 * 86_400) { return hit }
        let data = try await read("""
            query ($id: Int) { Media(id: $id, type: MANGA) {
              rankings { rank type allTime } tags { name rank isMediaSpoiler isAdult }
              relations { edges { relationType(version: 2) node { \(cardFields) } } }
              recommendations(sort: RATING_DESC, perPage: 16) { nodes { mediaRecommendation { \(cardFields) } } }
              characters(sort: [ROLE, RELEVANCE], perPage: 18) { edges { role node { id name { full } image { large } } } }
              staff(sort: RELEVANCE, perPage: 6) { edges { role node { name { full } } } }
            } }
            """, ["id": .number(Double(id))])
        guard let media = data["Media"], media != .null else { throw MangaError.notFound }
        var out = MangaExtras()
        for edge in media["relations"]?["edges"]?.array ?? [] {
            guard let node = edge["node"], let how = edge["relationType"]?.string, how != "CHARACTER",
                  !["NOVEL", "MUSIC"].contains(node["format"]?.string ?? ""),
                  let entry = entry(node, node["type"]?.string == "ANIME" ? .anime : .manga) else { continue }
            out.relations.append(.init(how: how, entry: entry))
        }
        out.recommendations = (media["recommendations"]?["nodes"]?.array ?? []).compactMap { row in
            guard let node = row["mediaRecommendation"], node["type"]?.string == "MANGA" else { return nil }
            return entry(node, .manga)
        }
        out.characters = (media["characters"]?["edges"]?.array ?? []).compactMap { edge in
            guard let id = edge["node"]?["id"]?.int, let name = edge["node"]?["name"]?["full"]?.string else { return nil }
            return .init(id: id, name: name, role: edge["role"]?.string?.capitalized ?? "", image: edge["node"]?["image"]?["large"]?.url)
        }
        for edge in media["staff"]?["edges"]?.array ?? [] {
            guard let role = edge["role"]?.string, ["Story", "Art", "Original Creator"].contains(where: role.contains), !role.contains("Assistant"),
                  let name = edge["node"]?["name"]?["full"]?.string, !out.authors.contains(name) else { continue }
            out.authors.append(name)
        }
        out.tags = Array((media["tags"]?.array ?? []).filter {
            $0["isMediaSpoiler"]?.bool != true && $0["isAdult"]?.bool != true && ($0["rank"]?.int ?? 0) >= 60
        }.compactMap { $0["name"]?.string }.prefix(8))
        let ranks = (media["rankings"]?.array ?? []).filter { $0["allTime"]?.bool == true }
        out.ratedRank = ranks.first { $0["type"]?.string == "RATED" }?["rank"]?.int
        out.popularRank = ranks.first { $0["type"]?.string == "POPULAR" }?["rank"]?.int
        DiskCache.data.save(key, out)
        return out
    }

    /// What readers of these titles also liked, the most often named first.
    static func recommended(from ids: [Int], leavingOut taken: Set<Int>) async throws -> [AniListEntry] {
        let data = try await read("""
            query ($ids: [Int]) { Page(perPage: 12) { media(id_in: $ids, type: MANGA) {
              recommendations(sort: RATING_DESC, perPage: 14) { nodes { mediaRecommendation { \(cardFields) } } }
            } } }
            """, ["ids": .array(ids.map { .number(Double($0)) })])
        var found: [Int: (entry: AniListEntry, votes: Double)] = [:]
        for media in data["Page"]?["media"]?.array ?? [] {
            for (i, row) in (media["recommendations"]?["nodes"]?.array ?? []).enumerated() {
                guard let node = row["mediaRecommendation"], node["type"]?.string == "MANGA", node["format"]?.string != "NOVEL",
                      let entry = entry(node, .manga), !taken.contains(entry.id) else { continue }
                // A title several of them lead to counts for more than one with many votes from a single title.
                found[entry.id] = (entry, (found[entry.id]?.votes ?? 0) + 1 / Double(i + 3) + 0.2)
            }
        }
        return found.values.sorted { ($0.votes, $0.entry.averageScore ?? 0) > ($1.votes, $1.entry.averageScore ?? 0) }.map(\.entry)
    }

    /// The manga an anime was made from.
    static func mangaSource(ofAnime id: Int) async throws -> AniListEntry? {
        let data = try await read("query ($id: Int) { Media(id: $id, type: ANIME) { relations { edges { relationType(version: 2) node { \(cardFields) } } } } }",
                                  ["id": .number(Double(id))])
        let books = (data["Media"]?["relations"]?["edges"]?.array ?? []).compactMap { edge -> (how: String, entry: AniListEntry)? in
            guard let node = edge["node"], node["type"]?.string == "MANGA", node["format"]?.string != "NOVEL",
                  let how = edge["relationType"]?.string, let entry = entry(node, .manga) else { return nil }
            return (how, entry)
        }
        return (books.first { $0.how == "SOURCE" } ?? books.first { $0.how == "ADAPTATION" })?.entry
    }
}
