import Foundation

/// A list on Trakt: one the person made, or somebody else's that they like.
struct TraktList: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var count: Int
    /// Who made it; nil for the person's own.
    var owner: String?

    init?(_ node: JSONValue?, isOwn: Bool) {
        guard let node, let id = node["ids"]?["trakt"]?.int, let name = node["name"]?.string?.nilIfEmpty else { return nil }
        self.id = id
        self.name = name
        count = node["item_count"]?.int ?? 0
        owner = isOwn ? nil : node["user"]?["name"]?.string?.nilIfEmpty ?? node["user"]?["username"]?.string ?? "Trakt"
    }
}

extension TraktService {
    nonisolated func lists() async throws -> [TraktList] {
        let own = try await TrackerLibrary.pages("/users/me/lists").compactMap { TraktList($0, isOwn: true) }
        let liked = ((try? await TrackerLibrary.pages("/users/likes/lists", limit: 100)) ?? []).compactMap { TraktList($0["list"], isOwn: false) }
        var seen = Set<Int>()
        return (own + liked).filter { seen.insert($0.id).inserted }
    }

    /// The films and shows on a list, in its own order. People, seasons and single episodes are left out.
    /// `page` reads one part of `limit` titles.
    nonisolated func items(of list: TraktList, limit: Int = 40, page: Int = 1) async throws -> [MediaItem] {
        let base = list.owner == nil ? "/users/me/lists/\(list.id)" : "/lists/\(list.id)"
        let rows = try await TraktAPI.json("\(base)/items/movies,shows?page=\(page)&limit=\(limit)").array ?? []
        return await Self.hydrate(rows.compactMap { row in
            switch row["type"]?.string {
            case "movie": return TraktTitle(kind: .movie, node: row["movie"])
            case "show": return TraktTitle(kind: .show, node: row["show"])
            default: return nil
            }
        }, limit: nil)
    }
}
