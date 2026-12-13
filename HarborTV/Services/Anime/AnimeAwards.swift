import Foundation

enum AnimeAwardSource: String, Codable, CaseIterable, Hashable {
    case crunchyroll, taaf, jmaf
    case rAnime = "r_anime"
    case animationKobe = "animation_kobe"

    var name: String {
        switch self {
        case .crunchyroll: return "Crunchyroll Anime Awards"
        case .taaf: return "Tokyo Anime Award Festival"
        case .jmaf: return "Japan Media Arts Festival"
        case .rAnime: return "r/anime Awards"
        case .animationKobe: return "Animation Kobe"
        }
    }
    var shortName: String {
        switch self {
        case .crunchyroll: return "CR"
        case .taaf: return "TAAF"
        case .jmaf: return "JMAF"
        case .rAnime: return "r/anime"
        case .animationKobe: return "Kobe"
        }
    }
    /// Higher wins a tie when one badge has to be picked.
    var prestige: Int {
        switch self {
        case .crunchyroll: return 100
        case .taaf: return 95
        case .jmaf: return 90
        case .rAnime: return 70
        case .animationKobe: return 60
        }
    }
    /// The categories that count as the award's top prize.
    var topCategoryKeys: Set<String> {
        switch self {
        case .crunchyroll, .taaf, .rAnime: return ["anime_of_the_year"]
        case .jmaf: return ["grand_prize"]
        case .animationKobe: return ["best_film", "best_tv"]
        }
    }
    fileprivate var json: String {
        switch self {
        case .crunchyroll: return AnimeAwardsData.crunchyroll
        case .taaf: return AnimeAwardsData.taaf
        case .jmaf: return AnimeAwardsData.jmaf
        case .rAnime: return AnimeAwardsData.rAnime
        case .animationKobe: return AnimeAwardsData.animationKobe
        }
    }
}

struct AnimeAwardWin: Codable, Hashable {
    var source: AnimeAwardSource
    var year: Int
    var categoryKey: String
    var categoryName: String
    /// The title as the award list writes it.
    var title: String
    /// Anime of the Year, Grand Prize or the equivalent top category.
    var isTopPrize: Bool

    /// A short badge label: "Winner", "Film", "Animation", …
    var shortCategory: String {
        if let short = AnimeAwards.categoryShortNames[categoryKey] { return short }
        return categoryName.replacingOccurrences(of: "^Best\\s+", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "Award$", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }
    var badge: String { "\(source.shortName) \(year) · \(shortCategory)" }
}

struct AnimeAwardCategory: Hashable {
    var key: String
    var name: String
    var isTopPrize: Bool
    /// Newest first.
    var winners: [(year: Int, title: String)]

    static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.name == b.name }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// A winner resolved to a playable title.
struct AnimeAwardWinner: Hashable, Identifiable {
    var item: MediaItem
    var win: AnimeAwardWin
    var id: String { item.id }
}

/// Anime award winners from the five lists Harbor bundles: Crunchyroll Anime Awards, Tokyo Anime Award Festival,
/// Japan Media Arts Festival, r/anime Awards and Animation Kobe. Titles are matched by franchise key.
enum AnimeAwards {
    private struct RawCategory: Decodable {
        var name: String
        var winners: [Winner]
        struct Winner: Decodable {
            var year: Int
            var title: String
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                year = try c.decode(Int.self)
                title = try c.decode(String.self)
            }
        }
    }

    private static let raw: [AnimeAwardSource: [String: RawCategory]] = {
        var out: [AnimeAwardSource: [String: RawCategory]] = [:]
        for source in AnimeAwardSource.allCases {
            out[source] = (try? JSONDecoder().decode([String: RawCategory].self, from: Data(source.json.utf8))) ?? [:]
        }
        return out
    }()

    private static let bundledIDs: [String: String] =
        (try? JSONDecoder().decode([String: String].self, from: Data(AnimeAwardsData.ids.utf8))) ?? [:]

    /// Franchise key -> wins, best badge first.
    private static let index: [String: [AnimeAwardWin]] = {
        var out: [String: [AnimeAwardWin]] = [:]
        for source in AnimeAwardSource.allCases {
            for (key, category) in (raw[source] ?? [:]).sorted(by: { $0.key < $1.key }) {
                for winner in category.winners {
                    out[AnimeText.awardFranchiseKey(winner.title), default: []].append(AnimeAwardWin(
                        source: source, year: winner.year, categoryKey: key, categoryName: category.name,
                        title: winner.title, isTopPrize: source.topCategoryKeys.contains(key)))
                }
            }
        }
        return out.mapValues { $0.sorted(by: badgeOrder) }
    }()

    private static func badgeOrder(_ a: AnimeAwardWin, _ b: AnimeAwardWin) -> Bool {
        if a.isTopPrize != b.isTopPrize { return a.isTopPrize }
        if a.year != b.year { return a.year > b.year }
        return a.source.prestige > b.source.prestige
    }

    private static let synonyms = AnimeAwardSynonyms()

    // MARK: Lookups

    /// The anime id Harbor bundles for an award title ("kitsu:11999"), when it has one.
    static func bundledID(for title: String) -> String? { bundledIDs[AnimeText.normalized(title)] }

    /// Every win of a title. With a release year, wins from before the title existed are discarded
    /// (a remake does not inherit the original's awards).
    static func wins(title: String, year: Int? = nil) -> [AnimeAwardWin] {
        guard !title.isEmpty else { return [] }
        let key = AnimeText.awardFranchiseKey(title)
        var wins = index[key] ?? []
        if wins.isEmpty, let alias = synonyms.dataKey(for: key) { wins = index[alias] ?? [] }
        guard let year, !wins.isEmpty else { return wins }
        return wins.contains { $0.year >= year - 1 } ? wins : []
    }

    static func wins(for item: MediaItem) -> [AnimeAwardWin] { wins(title: item.title, year: item.year) }
    static func topAward(title: String, year: Int? = nil) -> AnimeAwardWin? { wins(title: title, year: year).first }
    static func topAward(for item: MediaItem) -> AnimeAwardWin? { wins(for: item).first }
    static func isWinner(_ item: MediaItem) -> Bool { topAward(for: item) != nil }

    /// A title's wins grouped by award, most prestigious award first.
    static func winsBySource(title: String, year: Int? = nil) -> [(source: AnimeAwardSource, wins: [AnimeAwardWin])] {
        Dictionary(grouping: wins(title: title, year: year), by: \.source)
            .map { source, wins in
                (source, wins.sorted {
                    if $0.isTopPrize != $1.isTopPrize { return $0.isTopPrize }
                    if $0.year != $1.year { return $0.year > $1.year }
                    return $0.categoryName < $1.categoryName
                })
            }
            .sorted { $0.source.prestige > $1.source.prestige }
    }

    /// One award's categories (top prize first) and the years it covers, newest first.
    static func categories(_ source: AnimeAwardSource) -> (categories: [AnimeAwardCategory], years: [Int]) {
        var years = Set<Int>()
        var categories = (raw[source] ?? [:]).map { key, category -> AnimeAwardCategory in
            let winners = category.winners.sorted { $0.year > $1.year }.map { (year: $0.year, title: $0.title) }
            winners.forEach { years.insert($0.year) }
            return AnimeAwardCategory(key: key, name: category.name, isTopPrize: source.topCategoryKeys.contains(key), winners: winners)
        }
        categories.sort { $0.isTopPrize != $1.isTopPrize ? $0.isTopPrize : $0.name < $1.name }
        return (categories, years.sorted(by: >))
    }

    /// The best win of every winning franchise, keyed by franchise key.
    static var topWinByFranchise: [String: AnimeAwardWin] { index.compactMapValues(\.first) }

    // MARK: Winners as titles

    private static func query(_ title: String) -> String {
        AnimeText.stripAwardSequelNumber(AnimeText.stripFranchiseSuffix(title)).trimmingCharacters(in: .whitespaces).nilIfEmpty ?? title
    }

    private static let resolved = AnimeAwardResolved()

    /// Winners as titles, top prizes first and then newest first. A winner with a bundled id is returned at once
    /// (id and name only: the card hydrates its art); `source` nil merges all five awards.
    static func winners(source: AnimeAwardSource? = nil) async -> [AnimeAwardWinner] {
        let cache = await resolved.all()
        for (key, item) in cache { if let item { synonyms.record(resolvedTitle: item.title, dataKey: key) } }
        var byID: [String: AnimeAwardWinner] = [:]
        for (key, wins) in index {
            guard let win = source == nil ? wins.first : wins.first(where: { $0.source == source }) else { continue }
            let item: MediaItem
            if let hit = cache[key] {
                guard let hit else { continue }
                item = hit
            } else if let id = bundledID(for: win.title) {
                item = MediaItem(id: id, type: .anime, title: query(win.title))
            } else {
                continue
            }
            let entry = AnimeAwardWinner(item: item, win: win)
            if let held = byID[item.id], !beats(entry, held) { continue }
            byID[item.id] = entry
        }
        return byID.values.sorted {
            if $0.win.isTopPrize != $1.win.isTopPrize { return $0.win.isTopPrize }
            if $0.win.year != $1.win.year { return $0.win.year > $1.win.year }
            return $0.item.id < $1.item.id
        }
    }

    private static func beats(_ a: AnimeAwardWinner, _ b: AnimeAwardWinner) -> Bool {
        if (a.item.poster != nil) != (b.item.poster != nil) { return a.item.poster != nil }
        if a.win.isTopPrize != b.win.isTopPrize { return a.win.isTopPrize }
        return a.win.year > b.win.year
    }

    /// Looks up winners that have no bundled id on MAL by title, a dozen per call, and remembers the answers
    /// (including "no such title"). Call it when the room is idle; `winners()` then includes them.
    @discardableResult
    static func resolveMissingWinners(budget: Int = 12) async -> Int {
        let cache = await resolved.all()
        var spent = 0
        for (key, wins) in index.sorted(by: { $0.key < $1.key }) {
            guard spent < budget, let win = wins.first, cache[key] == nil, bundledID(for: win.title) == nil else { continue }
            spent += 1
            let results = (try? await JikanClient.search(query(win.title), limit: 10)) ?? []
            let matches = results.filter { AnimeText.awardFranchiseKey($0.title) == key }
            let exact = matches.first { query($0.title) == $0.title.trimmingCharacters(in: .whitespaces) }
            let earliest = matches.min { ($0.year ?? 9999) < ($1.year ?? 9999) }
            let item = exact ?? earliest
            await resolved.set(key, item)
            if let item { synonyms.record(resolvedTitle: item.title, dataKey: key) }
        }
        return spent
    }

    /// Winners merged with the room's own rails: a winner already on a rail keeps that rail's card (it has art),
    /// the rest follow, newest win first.
    static func mergeWinners(rails: [[MediaItem]], winners: [AnimeAwardWinner]) -> [MediaItem] {
        let top = topWinByFranchise
        var resolvedByKey: [String: MediaItem] = [:]
        for entry in winners where entry.item.poster != nil { resolvedByKey[AnimeText.awardFranchiseKey(entry.item.title)] = entry.item }
        var seen = Set<String>()
        var out: [(item: MediaItem, year: Int)] = []
        for item in rails.joined() {
            let key = AnimeText.awardFranchiseKey(item.title)
            guard !seen.contains(key), let win = top[key] else { continue }
            seen.insert(key)
            var card = resolvedByKey[key] ?? item
            card.title = AnimeText.stripFranchiseSuffix(card.title)
            out.append((card, win.year))
        }
        for entry in winners {
            let key = AnimeText.awardFranchiseKey(entry.item.title)
            guard seen.insert(key).inserted else { continue }
            var card = entry.item
            card.title = AnimeText.stripFranchiseSuffix(card.title)
            out.append((card, entry.win.year))
        }
        return out.sorted { $0.year > $1.year }.map(\.item)
    }

    static let categoryShortNames: [String: String] = [
        "anime_of_the_year": "Winner", "best_continuing_series": "Continuing", "best_new_series": "New", "best_film": "Film",
        "best_original_anime": "Original", "best_animation": "Animation", "best_director": "Director", "best_action": "Action",
        "best_fantasy": "Fantasy", "best_isekai": "Isekai", "best_drama": "Drama", "best_comedy": "Comedy", "best_romance": "Romance",
        "best_slice_of_life": "Slice", "best_mystery": "Mystery", "best_horror": "Horror", "best_sports": "Sports",
        "best_supernatural": "Supernatural", "best_scifi": "Sci-Fi", "best_background_art": "BG Art",
        "best_character_design": "Char Design", "best_cinematography": "Cinematography", "best_art_direction": "Art Direction",
        "best_score": "Score", "best_song": "Song", "best_opening": "Opening", "best_ending": "Ending", "best_boy": "Boy",
        "best_girl": "Girl", "best_protagonist": "Hero", "best_antagonist": "Villain", "best_main_character": "Main Char",
        "best_supporting": "Supporting", "best_couple": "Couple", "best_fight": "Fight", "best_bromance": "Bromance",
        "best_girls_love": "GL", "best_boys_love": "BL", "must_protect": "Must Protect", "global_impact": "Global Impact",
        "best_cgi": "CGI", "heartwarming_scene": "Heartwarming", "best_tv": "TV", "best_ova": "OVA", "best_packaged": "Packaged",
        "best_network": "Network", "best_theme_song": "Song", "grand_prize": "Grand Prize", "excellence": "Excellence",
        "new_face": "New Face", "social_impact": "Social", "best_short": "Short", "best_va": "VA", "best_character": "Character",
        "best_adventure": "Adventure", "best_suspense": "Suspense", "best_psychological": "Psychological",
    ]
}

/// MAL lookups of winners without a bundled id, kept in Caches. A stored nil means MAL has no such title.
private actor AnimeAwardResolved {
    private static let file = "anime-award-items"
    private var entries: [String: MediaItem?]?

    func all() -> [String: MediaItem?] {
        if let entries { return entries }
        let loaded = DiskCache.data.load([String: MediaItem?].self, Self.file) ?? [:]
        entries = loaded
        return loaded
    }

    func set(_ key: String, _ item: MediaItem?) {
        var current = all()
        current[key] = .some(item)
        entries = current
        DiskCache.data.save(Self.file, current)
    }
}

/// Award lists use English names; MAL may know the same show under another title. Once a winner has been
/// resolved, its MAL title also finds the awards.
private final class AnimeAwardSynonyms: @unchecked Sendable {
    private var map: [String: String] = [:]
    private let lock = NSLock()

    func record(resolvedTitle: String, dataKey: String) {
        let key = AnimeText.awardFranchiseKey(resolvedTitle)
        guard !key.isEmpty, key != dataKey else { return }
        lock.lock(); defer { lock.unlock() }
        if map[key] == nil { map[key] = dataKey }
    }
    func dataKey(for key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return map[key]
    }
}
