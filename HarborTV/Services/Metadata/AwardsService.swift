import Foundation

/// One win or nomination attached to a title or a person.
struct AwardEntry: Codable, Hashable, Sendable {
    var type: AwardType
    /// "Academy Award for Best Picture"
    var awardName: String
    var category: String?
    var recipients: [String] = []
    var year: Int?
    var won: Bool
    var workTitle: String?
    var workIMDbID: String?
}

/// Wins and nominations of one award body: the "3 Oscars" laurel.
struct AwardTally: Codable, Hashable, Identifiable, Sendable {
    var type: AwardType
    var wins: Int
    var nominations: Int
    var id: AwardType { type }

    /// "3 Oscars" when there are wins, otherwise "5 Oscar nominations".
    var label: String {
        wins > 0 ? "\(wins) \(AwardsService.label(type, count: wins))"
                 : "\(nominations) \(AwardsService.label(type, count: 1)) nomination\(nominations == 1 ? "" : "s")"
    }
}

/// A nominated work in the award history.
struct AwardNominee: Codable, Hashable, Sendable {
    var title: String
    var imdbID: String?
    var recipients: [String]
    var won: Bool
    /// A card for the work, when its IMDb id is known. Artwork comes from Metahub, so no key is needed.
    var item: MediaItem?
}

/// One category in one ceremony year.
struct AwardYearResult: Codable, Hashable, Identifiable, Sendable {
    var category: AwardCategory
    var year: Int
    var winners: [AwardNominee]
    var nominees: [AwardNominee]
    var id: String { "\(category.key)-\(year)" }
}

/// Awards: per-title wins and nominations from Wikidata, and the year-by-year history of the major award bodies.
/// The history is the table upstream bundles (src/data/awards.json, ~4 MB); a TV app cannot ship it in UserDefaults,
/// so it is fetched from the project's public repository on first use and kept in Caches.
enum AwardsService {
    // MARK: Per-title awards (Wikidata)

    private static let wikidataStale: TimeInterval = 30 * 24 * 60 * 60

    private struct CachedAwards: Codable {
        var entries: [AwardEntry]
        var complete: Bool
    }

    private static func sparql(property: String, imdbID: String) -> String {
        """
        SELECT DISTINCT ?award ?awardLabel ?category ?categoryLabel ?recipient ?recipientLabel ?date ?work ?workLabel ?workImdb WHERE {
          ?film wdt:P345 "\(imdbID)".
          {
            ?film p:\(property) ?statement.
            ?statement ps:\(property) ?award.
            OPTIONAL { ?statement pq:P585 ?date. }
            OPTIONAL { ?statement pq:P642 ?category. }
            OPTIONAL { ?statement pq:P1686 ?work. OPTIONAL { ?work wdt:P345 ?workImdb. } }
          }
          UNION
          {
            ?recipient p:\(property) ?statement.
            ?statement pq:P1686 ?film.
            ?statement ps:\(property) ?award.
            OPTIONAL { ?statement pq:P585 ?date. }
            OPTIONAL { ?statement pq:P642 ?category. }
            BIND(?film AS ?work)
            OPTIONAL { ?film wdt:P345 ?workImdb. }
          }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "en,mul". }
        }
        LIMIT 400
        """
    }

    private static func runQuery(_ query: String) async -> JSONValue? {
        let url = "https://query.wikidata.org/sparql?query=\(MetadataSupport.percentEncode(query))&format=json"
        return try? await HTTP.json(JSONValue.self, url, headers: ["Accept": "application/sparql-results+json"], timeout: 15)
    }

    /// Wins and nominations of a title ("tt…") or a person ("nm…"). Kept for 30 days.
    /// When the award history is already in memory, bodies Wikidata missed are filled in from it by title and year.
    static func awards(imdbID: String, isSeries: Bool = false, title: String? = nil, year: Int? = nil) async -> [AwardEntry] {
        guard imdbID.hasPrefix("tt") || imdbID.hasPrefix("nm") else { return [] }
        let live = await wikidataAwards(imdbID: imdbID, isSeries: isSeries)
        guard !imdbID.hasPrefix("nm"), let title, let table = await AwardHistoryStore.shared.loaded() else { return live }
        let bundled = table.entries(forTitle: title, year: year)
        let liveTypes = Set(live.map(\.type))
        return live + bundled.filter { !liveTypes.contains($0.type) }
    }

    private static func wikidataAwards(imdbID: String, isSeries: Bool) async -> [AwardEntry] {
        let cacheKey = "awards-wikidata-\(imdbID)"
        if let hit = DiskCache.data.load(CachedAwards.self, cacheKey, maxAge: wikidataStale), hit.complete { return hit.entries }
        async let winsTask = runQuery(sparql(property: "P166", imdbID: imdbID))
        async let nominationsTask = runQuery(sparql(property: "P1411", imdbID: imdbID))
        let (wins, nominations) = await (winsTask, nominationsTask)
        let rows = (wins.map { parseRows($0, won: true) } ?? []) + (nominations.map { parseRows($0, won: false) } ?? [])
        let kind: CollapseKind = imdbID.hasPrefix("nm") ? .person : isSeries ? .series : .movie
        let entries = collapse(dropGenericDuplicates(rows), kind: kind)
        if !Task.isCancelled {
            DiskCache.data.save(cacheKey, CachedAwards(entries: entries, complete: wins != nil && nominations != nil))
        }
        return entries
    }

    private static let categoryPrefixes = [
        "Academy Award for ", "Primetime Creative Arts Emmy Award for ", "Primetime Emmy Award for ",
        "Creative Arts Emmy Award for ", "Daytime Emmy Award for ", "International Emmy Award for ",
        "Golden Globe Award for ", "British Academy Film Award for ", "BAFTA TV Award for ", "BAFTA Television Award for ",
        "BAFTA Award for ", "Screen Actors Guild Award for ", "Critics' Choice Movie Award for ",
        "Critics' Choice Television Award for ", "Critics' Choice Documentary Award for ", "Critics' Choice Real TV Award for ",
        "Critics' Choice Super Award for ", "Critics' Choice Award for ", "Annie Award for ", "Independent Spirit Award for ",
        "Saturn Award for ",
    ]

    private static let aggregateNames: Set<String> = [
        "golden globe awards", "academy awards", "bafta awards", "primetime emmy awards", "creative arts emmy awards",
        "international emmy awards", "emmy awards", "screen actors guild awards", "critics' choice awards", "tony awards",
        "grammy awards", "cannes film festival", "venice film festival", "berlin international film festival", "saturn awards",
    ]

    static func classify(_ name: String) -> AwardType {
        let n = name.lowercased()
        func has(_ s: String) -> Bool { n.contains(s) }
        if has("academy award") || has("oscar") { return .oscar }
        if has("emmy") { return .emmy }
        if has("golden globe") { return .goldenGlobe }
        if has("bafta tv") || has("bafta television") || has("british academy television") { return .baftaTv }
        if has("bafta") || has("british academy") { return .bafta }
        if has("annie award") { return .annie }
        if has("british independent film") { return .bifa }
        if has("independent spirit") { return .spirit }
        if has("saturn award") { return .saturn }
        if has("césar award") || has("cesar award") { return .cesar }
        if has("goya award") { return .goya }
        if has("blue dragon") { return .blueDragon }
        if has("baeksang") { return .baeksang }
        if has("screen actors guild") || has("sag award") { return .sag }
        if has("critics' choice") || has("critics choice") { return .criticsChoice }
        if has("palme") || has("cannes") { return .cannes }
        if has("golden lion") || has("venice") { return .venice }
        if has("golden bear") || has("berlin") { return .berlin }
        return .other
    }

    private static func parseRows(_ data: JSONValue, won: Bool) -> [AwardEntry] {
        var order: [String] = []
        var buckets: [String: AwardEntry] = [:]
        for row in data["results"]?["bindings"]?.array ?? [] {
            guard let awardName = row["awardLabel"]?["value"]?.string, !awardName.isEmpty else { continue }
            var category = row["categoryLabel"]?["value"]?.string?.nilIfEmpty
            if category == nil {
                category = awardName
                for prefix in categoryPrefixes where awardName.hasPrefix(prefix) {
                    category = String(awardName.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces).nilIfEmpty
                    break
                }
            }
            let year = MetadataDates.year(row["date"]?["value"]?.string)
            let workTitle = row["workLabel"]?["value"]?.string.flatMap { $0.hasPrefix("http") ? nil : $0 }
            let workIMDb = row["workImdb"]?["value"]?.string
            let key = "\(awardName)|\(category ?? "")|\(year.map(String.init) ?? "")|\(won)|\(workIMDb ?? workTitle ?? "")"
            var entry = buckets[key] ?? AwardEntry(type: classify(awardName), awardName: awardName, category: category,
                                                   year: year, won: won, workTitle: workTitle, workIMDbID: workIMDb)
            if buckets[key] == nil { order.append(key) }
            if entry.workTitle == nil { entry.workTitle = workTitle }
            if entry.workIMDbID == nil { entry.workIMDbID = workIMDb }
            if let recipient = row["recipientLabel"]?["value"]?.string, !entry.recipients.contains(recipient) {
                entry.recipients.append(recipient)
            }
            buckets[key] = entry
        }
        return order.compactMap { buckets[$0] }.filter { !isAggregate($0) }
    }

    /// "Academy Awards" with no category is the ceremony itself, not an award.
    private static func isAggregate(_ entry: AwardEntry) -> Bool {
        let name = entry.awardName.lowercased().trimmingCharacters(in: .whitespaces)
        guard name.hasSuffix(" awards") || name == "awards" || aggregateNames.contains(name) else { return false }
        if let category = entry.category?.lowercased().trimmingCharacters(in: .whitespaces), !category.isEmpty, category != name { return false }
        return true
    }

    private static func dropGenericDuplicates(_ entries: [AwardEntry]) -> [AwardEntry] {
        func key(_ e: AwardEntry) -> String { "\(e.awardName)|\(e.category ?? "")|\(e.year.map(String.init) ?? "")|\(e.won)" }
        let withWork = Set(entries.filter { $0.workIMDbID != nil || $0.workTitle != nil }.map(key))
        return entries.filter { $0.workIMDbID != nil || $0.workTitle != nil || !withWork.contains(key($0)) }
    }

    private enum CollapseKind { case movie, series, person }

    /// One entry per award and category (per year for shows, per work for people); a win beats a nomination.
    private static func collapse(_ entries: [AwardEntry], kind: CollapseKind) -> [AwardEntry] {
        var best: [String: AwardEntry] = [:]
        var order: [String] = []
        func key(_ e: AwardEntry) -> String {
            let base = "\(e.awardName.lowercased())|\((e.category ?? "").lowercased())"
            switch kind {
            case .person: return "\(base)|\(e.workIMDbID ?? e.workTitle ?? "")"
            case .series: return "\(base)|\(e.year.map(String.init) ?? "")"
            case .movie: return base
            }
        }
        func score(_ e: AwardEntry) -> Int { (e.won ? 1000 : 0) + e.recipients.count }
        for entry in entries {
            let k = key(entry)
            guard let previous = best[k] else { best[k] = entry; order.append(k); continue }
            var winner = score(entry) > score(previous) ? entry : previous
            let loser = score(entry) > score(previous) ? previous : entry
            let year = max(winner.year ?? 0, loser.year ?? 0)
            winner.year = year == 0 ? nil : year
            if winner.recipients.isEmpty { winner.recipients = loser.recipients }
            winner.workIMDbID = winner.workIMDbID ?? loser.workIMDbID
            winner.workTitle = winner.workTitle ?? loser.workTitle
            best[k] = winner
        }
        var collapsed = order.compactMap { best[$0] }
        guard kind == .movie else { return collapsed }
        // A film is honoured at one ceremony per body; statements dated by release year are aligned to it.
        var ceremony: [AwardType: Int] = [:]
        for entry in collapsed { if let y = entry.year { ceremony[entry.type] = max(ceremony[entry.type] ?? 0, y) } }
        for index in collapsed.indices { if let y = ceremony[collapsed[index].type] { collapsed[index].year = y } }
        return collapsed
    }

    // MARK: Laurels

    private static let tallyOrder: [AwardType] = [.oscar, .emmy, .bafta, .baftaTv, .goldenGlobe, .sag, .cannes, .venice, .berlin,
                                                  .criticsChoice, .spirit, .annie, .saturn, .cesar, .goya, .blueDragon, .baeksang, .bifa]
    private static let heroPrestige: [AwardType] = [.oscar, .cannes, .emmy, .goldenGlobe, .bafta, .venice, .berlin, .sag, .criticsChoice, .baftaTv]

    /// Wins and nominations per award body, bodies with a win first, then by prestige.
    static func tally(_ entries: [AwardEntry]) -> [AwardTally] {
        var counts: [AwardType: (wins: Int, nominations: Int)] = [:]
        for entry in entries where entry.type != .other {
            var c = counts[entry.type] ?? (0, 0)
            if entry.won { c.wins += 1 } else { c.nominations += 1 }
            counts[entry.type] = c
        }
        let ranked = tallyOrder.compactMap { type in counts[type].map { AwardTally(type: type, wins: $0.wins, nominations: $0.nominations) } }
        return ranked.filter { $0.wins > 0 } + ranked.filter { $0.wins == 0 }
    }

    /// The laurels to show beside the title: the top `limit`, plus the most prestigious body if it was cut off.
    static func heroTallies(_ tallies: [AwardTally], limit: Int = 2) -> [AwardTally] {
        let top = Array(tallies.prefix(limit))
        if let prestige = heroPrestige.lazy.compactMap({ type in tallies.first { $0.type == type } }).first,
           !top.contains(where: { $0.type == prestige.type }) {
            return top + [prestige]
        }
        return top
    }

    /// Tallies from OMDb's counts, for when Wikidata has nothing yet.
    static func tally(_ omdb: OMDbAwards) -> [AwardTally] {
        [AwardTally(type: .oscar, wins: omdb.oscarsWon, nominations: omdb.oscarsNominated),
         AwardTally(type: .emmy, wins: omdb.emmysWon, nominations: omdb.emmysNominated),
         AwardTally(type: .bafta, wins: omdb.baftasWon, nominations: omdb.baftasNominated),
         AwardTally(type: .goldenGlobe, wins: omdb.globesWon, nominations: omdb.globesNominated)]
            .filter { $0.wins > 0 || $0.nominations > 0 }
    }

    static func label(_ type: AwardType, count: Int) -> String {
        let s = count == 1 ? "" : "s"
        switch type {
        case .oscar: return "Oscar\(s)"
        case .emmy: return "Emmy\(s)"
        case .goldenGlobe: return "Golden Globe\(s)"
        case .bafta: return "BAFTA\(s)"
        case .sag: return "SAG Award\(s)"
        case .criticsChoice: return "Critics' Choice Award\(s)"
        case .cannes: return "Cannes Award\(s)"
        case .venice: return "Venice Award\(s)"
        case .berlin: return "Berlin Award\(s)"
        case .other: return "Award\(s)"
        default:
            // "César Awards" → "César Award" / "César Awards"
            let title = AwardCatalog.info(type).title
            return (title.hasSuffix("s") ? String(title.dropLast()) : title) + s
        }
    }

    // MARK: History

    /// The award bodies that have a page.
    static var types: [AwardInfo] { AwardCatalog.featured.map(AwardCatalog.info) }

    /// Every ceremony year of one award body, newest first, each category with its winners and nominees.
    static func history(_ type: AwardType) async throws -> [AwardYearResult] {
        try await AwardHistoryStore.shared.table().results(type)
    }

    /// One ceremony year of an award body.
    static func results(_ type: AwardType, year: Int) async throws -> [AwardYearResult] {
        try await history(type).filter { $0.year == year }
    }

    /// The ceremony years on record, newest first.
    static func years(_ type: AwardType) async throws -> [Int] {
        Array(Set(try await history(type).map(\.year))).sorted(by: >)
    }

    /// Winning (and optionally nominated) titles of an award body as cards, newest first. Only the categories that
    /// honour titles are used; pass `category` to narrow to one.
    static func titles(_ type: AwardType, category: String? = nil, year: Int? = nil, includeNominees: Bool = false,
                       limit: Int = 800) async throws -> [MediaItem] {
        let keys = Set(category.map { [$0] } ?? AwardCatalog.titleCategories[type] ?? [])
        var seen = Set<String>()
        var out: [MediaItem] = []
        for result in try await history(type) where keys.contains(result.category.key) && (year == nil || result.year == year) {
            for nominee in result.winners + (includeNominees ? result.nominees : []) {
                guard let item = nominee.item, seen.insert(item.id).inserted else { continue }
                out.append(item)
                if out.count >= limit { return out }
            }
        }
        return out
    }

    /// Starts loading the history table in the background so title awards can be completed from it.
    static func warmHistory() {
        Task.detached(priority: .utility) { _ = try? await AwardHistoryStore.shared.table() }
    }
}

// MARK: - History table

/// The decoded award history.
struct AwardHistoryTable: Sendable {
    struct RawCategory: Decodable, Sendable {
        var name: String
        var entries: [RawEntry]
    }
    struct RawEntry: Decodable, Sendable {
        var year: Int
        var title: String?
        var recipients: [String]?
        var won: Bool?
        var imdb: String?
    }

    let raw: [String: [String: RawCategory]]
    private let titleIndex: [String: [AwardEntry]]

    init(raw: [String: [String: RawCategory]]) {
        self.raw = raw
        var index: [String: [AwardEntry]] = [:]
        for (typeName, categories) in raw {
            guard let type = AwardType(rawValue: typeName) else { continue }
            let prefix = AwardCatalog.entryPrefix[type] ?? "Award"
            for category in categories.values {
                for entry in category.entries {
                    guard let title = entry.title, !title.isEmpty else { continue }
                    index[MetadataSupport.normalizedKey(title), default: []].append(
                        AwardEntry(type: type, awardName: "\(prefix): \(category.name)", category: category.name,
                                   recipients: entry.recipients ?? [], year: entry.year, won: entry.won != false,
                                   workTitle: title, workIMDbID: entry.imdb))
                }
            }
        }
        titleIndex = index
    }

    /// Entries for a work matched by title; `year` tolerates the one-year gap between release and ceremony.
    func entries(forTitle title: String, year: Int?) -> [AwardEntry] {
        let hits = titleIndex[MetadataSupport.normalizedKey(title)] ?? []
        guard let year else { return hits }
        return hits.filter { $0.year == nil || abs($0.year! - year) <= 1 }
    }

    private static func isSeriesCategory(_ name: String) -> Bool {
        let lower = " " + MetadataSupport.normalizedKey(name) + " "
        return lower.contains(" series ") || lower.contains("television") || lower.contains(" tv ")
    }

    func results(_ type: AwardType) -> [AwardYearResult] {
        let bucket = raw[type.rawValue] ?? [:]
        var out: [AwardYearResult] = []
        for category in AwardCatalog.info(type).categories {
            guard let rawCategory = bucket[category.key] else { continue }
            let mediaType: MediaType = Self.isSeriesCategory(rawCategory.name) ? .series : .movie
            let isTitleCategory = AwardCatalog.titleCategories[type]?.contains(category.key) == true
            var years: [Int: AwardYearResult] = [:]
            for entry in rawCategory.entries {
                let recipients = entry.recipients ?? []
                let title = entry.title?.nilIfEmpty ?? recipients.first ?? ""
                guard !title.isEmpty else { continue }
                var item: MediaItem?
                if let imdb = entry.imdb, imdb.hasPrefix("tt"), let workTitle = entry.title?.nilIfEmpty {
                    // People categories still point at the film or show the work was for.
                    item = MediaItem(id: imdb, type: isTitleCategory ? mediaType : .movie, title: workTitle,
                                     poster: MetadataSupport.metahubPoster(imdb), backdrop: MetadataSupport.metahubBackground(imdb),
                                     logo: MetadataSupport.metahubLogo(imdb), imdbID: imdb)
                }
                let nominee = AwardNominee(title: title, imdbID: entry.imdb, recipients: recipients, won: entry.won != false, item: item)
                var result = years[entry.year] ?? AwardYearResult(category: category, year: entry.year, winners: [], nominees: [])
                if nominee.won { result.winners.append(nominee) } else { result.nominees.append(nominee) }
                years[entry.year] = result
            }
            out.append(contentsOf: years.values)
        }
        let categoryOrder = Dictionary(uniqueKeysWithValues: AwardCatalog.info(type).categories.enumerated().map { ($1.key, $0) })
        return out.sorted { a, b in
            a.year == b.year ? (categoryOrder[a.category.key] ?? 0) < (categoryOrder[b.category.key] ?? 0) : a.year > b.year
        }
    }
}

/// Loads the history once per launch.
actor AwardHistoryStore {
    static let shared = AwardHistoryStore()

    /// Upstream's bundled table, served from its public repository.
    static let sourceURL = "https://raw.githubusercontent.com/HarborCommunity/Harbor/beta-branch/src/data/awards.json"
    private static let ttl: TimeInterval = 30 * 24 * 60 * 60

    private var cached: AwardHistoryTable?
    private var loading: Task<AwardHistoryTable, Error>?

    /// The table if it is already in memory; never triggers the download.
    func loaded() -> AwardHistoryTable? { cached }

    func table() async throws -> AwardHistoryTable {
        if let cached { return cached }
        if let loading { return try await loading.value }
        let task = Task.detached(priority: .utility) { () throws -> AwardHistoryTable in
            let data = try await HTTP.data(Self.sourceURL, ttl: Self.ttl, timeout: 60)
            let raw = try JSONDecoder().decode([String: [String: AwardHistoryTable.RawCategory]].self, from: data)
            return AwardHistoryTable(raw: raw)
        }
        loading = task
        defer { loading = nil }
        let table = try await task.value
        cached = table
        return table
    }
}
