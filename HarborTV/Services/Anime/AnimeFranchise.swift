import Foundation

/// Builds the franchise of a title: Kitsu's sequel/prequel/parent chain merged with AniList's relation graph.
enum AnimeFranchise {
    private static let kitsuRoles: Set<String> = ["sequel", "prequel", "parent_story"]
    private static let maxDepth = 3

    private struct Candidate {
        var item: MediaItem
        var startDate: String?
        var episodeCount: Int?
        var subtype: String?
        var isCurrent: Bool
        var isUpcoming: Bool

        var score: Int {
            (isCurrent ? 1000 : 0) + (item.id.hasPrefix("kitsu:") ? 4 : 0) + (startDate != nil ? 2 : 0) + ((episodeCount ?? 0) > 0 ? 1 : 0)
        }
    }

    private static func isUpcoming(_ anime: KitsuAnime) -> Bool {
        if ["unreleased", "upcoming", "tba"].contains((anime.status ?? "").lowercased()) { return true }
        if let start = AnimeText.date(anime.startDate), start > Date() { return true }
        return false
    }

    private static func candidate(_ anime: KitsuAnime, current: Bool) -> Candidate {
        Candidate(item: anime.mediaItem, startDate: anime.startDate, episodeCount: anime.episodeCount, subtype: anime.subtype,
                  isCurrent: current, isUpcoming: isUpcoming(anime))
    }

    static func build(root: KitsuAnime, related rootRelated: [KitsuRelation], anilistID: Int?) async -> [AnimeFranchiseEntry] {
        async let anilistRoot: [AnimeAniListNode] = anilistID == nil ? [] : AnimeAniList.franchise(anilistID!)

        // Kitsu: follow sequel, prequel and parent links three hops out. Relations already carry the linked entry.
        var items: [Int: Candidate] = [root.id: candidate(root, current: true)]
        var order = [root.id]
        var wave: [KitsuRelation] = rootRelated
        var depth = 0
        while depth < maxDepth {
            var fresh: [Int] = []
            for relation in wave where kitsuRoles.contains(relation.role.lowercased()) && items[relation.anime.id] == nil {
                items[relation.anime.id] = candidate(relation.anime, current: false)
                order.append(relation.anime.id)
                fresh.append(relation.anime.id)
            }
            guard !fresh.isEmpty else { break }
            wave = await withTaskGroup(of: [KitsuRelation].self) { group -> [KitsuRelation] in
                for id in fresh { group.addTask { await KitsuClient.related(id) } }
                var out: [KitsuRelation] = []
                for await list in group { out += list }
                return out
            }
            depth += 1
        }

        // AniList: the root's graph plus the graphs of its two oldest siblings, which reach entries the root does not link.
        var nodes: [Int: AnimeAniListNode] = [:]
        var nodeOrder: [Int] = []
        func absorb(_ list: [AnimeAniListNode]) {
            for node in list where nodes[node.id] == nil { nodes[node.id] = node; nodeOrder.append(node.id) }
        }
        absorb(await anilistRoot)
        let siblings = order.compactMap { items[$0] }.filter { !$0.isCurrent }
            .sorted { ($0.item.year ?? 9999) < ($1.item.year ?? 9999) }.compactMap(\.item.kitsuID).prefix(2)
        for sibling in siblings {
            if let anilist = await AnimeIDMapper.shared.anilist(kitsu: sibling) { absorb(await AnimeAniList.franchise(anilist)) }
        }
        let anilistCandidates: [Candidate] = nodeOrder.compactMap { nodes[$0] }.filter { $0.id != anilistID }.map { node in
            AnimeFormatRegistry.mark("anilist:\(node.id)", isMovie: node.isMovie)
            return Candidate(item: MediaItem(id: "anilist:\(node.id)", type: .anime, title: node.name, poster: node.poster, backdrop: node.banner,
                                             overview: node.overview, year: node.year, rating: node.rating),
                             startDate: node.startDate, episodeCount: node.episodes, subtype: node.format, isCurrent: false, isUpcoming: node.upcoming)
        }

        // The two sources name the same entry differently; the normalised name decides which record survives.
        var byName: [String: Candidate] = [:]
        var nameOrder: [String] = []
        for entry in order.compactMap({ items[$0] }) + anilistCandidates {
            let key = normalizedName(entry.item.title)
            guard !key.isEmpty else { continue }
            if let held = byName[key] {
                if entry.score > held.score { byName[key] = entry }
            } else {
                byName[key] = entry
                nameOrder.append(key)
            }
        }
        var resolved: [AnimeFranchiseEntry] = []
        var seen = Set<String>()
        for entry in nameOrder.compactMap({ byName[$0] }) {
            guard entry.isCurrent || entry.isUpcoming || entry.startDate != nil || (entry.episodeCount ?? 0) > 0 else { continue }
            var item = entry.item
            if item.kitsuID == nil, let kitsu = await AnimeIDMapper.shared.kitsuID(for: item.id) {
                let movie = item.isAnimeMovie
                item.id = "kitsu:\(kitsu)"
                item.kitsuID = kitsu
                AnimeFormatRegistry.mark(item.id, isMovie: movie)
            }
            guard seen.insert(item.id).inserted else { continue }
            resolved.append(AnimeFranchiseEntry(item: item, startDate: entry.startDate, episodeCount: entry.episodeCount,
                                                subtype: entry.subtype, isCurrent: entry.isCurrent, isUpcoming: entry.isUpcoming))
        }
        resolved.sort { ($0.startDate ?? "9999") < ($1.startDate ?? "9999") }
        var season = 0
        for index in resolved.indices {
            if resolved[index].isExtra {
                resolved[index].tag = "MOV"
            } else {
                season += 1
                resolved[index].tag = "S\(season)"
                resolved[index].seasonNumber = season
            }
        }
        return resolved
    }

    private static let ordinals = ["first": "1", "second": "2", "third": "3", "fourth": "4", "fifth": "5", "sixth": "6", "seventh": "7", "eighth": "8"]

    private static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern),
              let match = rx.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        for group in 1..<match.numberOfRanges where match.range(at: group).location != NSNotFound {
            return (text as NSString).substring(with: match.range(at: group))
        }
        return nil
    }

    /// "Show: 2nd Season", "Show Season 2" and "Show 2" all become "show#2", so one entry is listed once.
    static func normalizedName(_ title: String) -> String {
        var x = title.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^[A-Z][A-Z0-9]{1,5}:\s*"#, with: "", options: .regularExpression).lowercased()
        for (word, digit) in ordinals { x = x.replacingOccurrences(of: "\\b\(word)\\b", with: digit, options: .regularExpression) }
        let season = firstGroup(#"(\d+)\s*(?:st|nd|rd|th)?\s*season|season\s*(\d+)"#, in: x) ?? ""
        let part = firstGroup(#"(\d+)\s*(?:st|nd|rd|th)?\s*(?:part|cour)|(?:part|cour)\s*(\d+)"#, in: x) ?? ""
        let trailing = season.isEmpty && part.isEmpty ? (firstGroup(#"\s(\d{1,2})\s*$"#, in: x) ?? "") : ""
        let joined = [season, part].filter { !$0.isEmpty }.joined(separator: "p")
        let number = joined.isEmpty ? trailing : joined
        let base = x
            .replacingOccurrences(of: #"\d+\s*(?:st|nd|rd|th)?\s*(?:season|part|cour)|(?:season|part|cour)\s*\d+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+\d{1,2}\s*$"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "ou", with: "o").replacingOccurrences(of: "oo", with: "o").replacingOccurrences(of: "uu", with: "u")
        return number.isEmpty ? base : "\(base)#\(number)"
    }
}
