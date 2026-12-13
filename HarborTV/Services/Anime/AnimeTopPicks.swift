import Foundation

/// What the Top Picks rail is built from. Everything is plain data, so the caller decides where it comes from
/// (library, watch history, trackers).
struct AnimeTopPicksInput {
    /// Anime the viewer has finished (kitsu: or mal: ids). Their sequels rank first and their franchises are not suggested again.
    var finished: [MediaItem] = []
    /// What is in Continue Watching; never suggested.
    var continueWatching: [MediaItem] = []
    /// What the hero shows; never repeated in the rail.
    var hero: [MediaItem] = []
    /// Recommendations derived from watch history, best first (see `AnimeTopPicks.recommendations(from:)`).
    var recommendations: [MediaItem] = []
    /// Ids and titles played recently; never suggested.
    var watchedIDs: Set<String> = []
    var watchedTitles: Set<String> = []
    /// Titles the viewer has voted on (either way); never suggested.
    var votedIDs: Set<String> = []
    /// Taste weights by genre name ("Action": 12.5). Optional: with none, `SettingKey.animeFavoriteGenres` alone picks the genres.
    var genreAffinity: [String: Double] = [:]
    /// Fixes the order among equal scores. Defaults to a seed that changes every day and every call.
    var seed: Int?
}

/// The Anime room's "Top Picks for You" rail: sequels of what was finished, then watch-history recommendations,
/// favourite genres, new releases and what is airing, one title per franchise, rotated so the rail is not the same every visit.
enum AnimeTopPicks {
    static let cap = 24
    private static let sequelRoles: Set<String> = ["sequel", "side_story", "parent_story", "spinoff", "spin_off"]

    enum Source {
        case sequel, recommendation, genre, new, airing, top

        var base: Double {
            switch self {
            case .sequel: return 100
            case .recommendation: return 40
            case .genre: return 20
            case .new: return 5
            case .airing: return 3
            case .top: return 2
            }
        }
    }

    // MARK: Shown ring and visit counter (purgeable)

    private struct Shown: Codable {
        var t: Double
        var keys: [String]
    }
    private static let ringFile = "anime-toppicks-shown"
    private static let visitFile = "anime-toppicks-visit"
    private static let cacheFile = "anime-toppicks-cache"
    private static let ringTTL: TimeInterval = 72 * 3600
    private static let ringMax = 12

    private static func ring() -> [Shown] { Array((DiskCache.data.load([Shown].self, ringFile) ?? []).suffix(ringMax)) }

    /// Franchises shown in the last three days; they are rested so the rail rotates.
    static func recentlyShown() -> Set<String> {
        let now = Date().timeIntervalSince1970
        return Set(ring().filter { now - $0.t < ringTTL }.flatMap(\.keys))
    }

    private static func recordShown(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        DiskCache.data.save(ringFile, Array((ring() + [Shown(t: Date().timeIntervalSince1970, keys: keys)]).suffix(ringMax)))
    }

    private static func nextVisit() -> Int {
        let next = (DiskCache.data.load(Int.self, visitFile) ?? 0) + 1
        DiskCache.data.save(visitFile, next)
        return next
    }

    /// The last rail that was built, minus anything watched or voted on since: something to draw at once while `load` runs.
    static func cached(watchedIDs: Set<String> = [], watchedTitles: Set<String> = [], votedIDs: Set<String> = []) -> [MediaItem] {
        (DiskCache.data.load([MediaItem].self, cacheFile) ?? [])
            .filter { !votedIDs.contains($0.id) && !watchedIDs.contains($0.id) && !watchedTitles.contains(titleKey($0.title)) }
            .prefix(cap).map { $0 }
    }

    // MARK: Pieces

    /// The key `watchedTitles` is matched with: lowercased letters and digits only.
    static func titleKey(_ title: String) -> String { AnimeText.normalized(title) }

    static func isAdult(_ item: MediaItem) -> Bool {
        if item.certification?.lowercased().hasPrefix("rx") == true { return true }
        return item.genres.contains { ["hentai", "erotica"].contains($0.lowercased()) }
    }

    /// Up to three MAL genre ids to seed the rail: strongest taste genres first, then the viewer's favourites.
    static func seedGenres(affinity: [String: Double] = [:], favorites: [Int] = AppSettings.shared[.animeFavoriteGenres]) -> [Int] {
        var out: [Int] = []
        for (name, weight) in affinity.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(8) {
            guard out.count < 3, weight > 0, let id = AnimeGenre.id(named: name), !out.contains(id) else { continue }
            out.append(id)
        }
        for id in favorites where out.count < 3 && !out.contains(id) { out.append(id) }
        return out
    }

    /// Which of the first three pages of a source to read today, so the candidates change from day to day.
    static func page(for key: String, day: Int = AnimeRNG.dayIndex) -> Int {
        var rng = AnimeRNG(seed: AnimeRNG.mix(day, AnimeRNG.hash(key)))
        return 1 + Int(rng.next() * 3)
    }

    static func score(_ item: MediaItem, source: Source, index: Int = 0, count: Int = 0, affinity: [String: Double] = [:]) -> Double {
        var base = source.base
        if source == .recommendation, count > 0 { base += Double(max(0, count - index)) * 0.5 }
        if source == .genre { base += min(20, max(0, item.genres.map { affinity[$0] ?? 0 }.max() ?? 0)) }
        return base
    }

    /// Highest score first; equal scores are ordered by a per-franchise noise that depends on the seed.
    static func rank(_ entries: [String: (item: MediaItem, score: Double)], seed: Int, limit: Int = cap) -> [MediaItem] {
        func noise(_ key: String) -> Double {
            var rng = AnimeRNG(seed: AnimeRNG.mix(seed, AnimeRNG.hash(key)))
            return rng.next()
        }
        let noises = Dictionary(uniqueKeysWithValues: entries.keys.map { ($0, noise($0)) })
        return entries.sorted {
            if $0.value.score != $1.value.score { return $0.value.score > $1.value.score }
            return (noises[$0.key] ?? 0, $0.key) < (noises[$1.key] ?? 0, $1.key)
        }.prefix(limit).map(\.value.item)
    }

    /// Finished anime entries usable as sequel seeds, and their franchise keys.
    static func finishedFranchises(_ items: [MediaItem]) -> (keys: Set<String>, seeds: [MediaItem]) {
        let seeds = items.filter { $0.id.hasPrefix("kitsu:") || $0.id.hasPrefix("mal:") }
        return (Set(seeds.map { AnimeText.franchiseKey($0.title) }), seeds)
    }

    /// Sequels, side stories and spin-offs of up to six finished entries, from Kitsu's relations.
    static func sequels(of seeds: [MediaItem]) async -> [MediaItem] {
        await withTaskGroup(of: (Int, [MediaItem]).self) { group -> [MediaItem] in
            for (index, seed) in seeds.prefix(6).enumerated() {
                group.addTask {
                    guard let kitsuID = seed.kitsuID else { return (index, []) }
                    return (index, await KitsuClient.related(kitsuID).filter { sequelRoles.contains($0.role.lowercased()) }.map(\.anime.mediaItem))
                }
            }
            var lists: [Int: [MediaItem]] = [:]
            for await (index, list) in group { lists[index] = list }
            return lists.sorted { $0.key < $1.key }.flatMap(\.value)
        }
    }

    /// MAL's "users also liked" for the most recently watched anime (up to four seeds), interleaved, for `AnimeTopPicksInput.recommendations`.
    static func recommendations(from recentlyWatched: [MediaItem], limit: Int = 30) async -> [MediaItem] {
        var lists: [[MediaItem]] = []
        for seed in recentlyWatched.prefix(4) {
            var mal = seed.malID
            if mal == nil, let kitsu = seed.kitsuID { mal = await AnimeIDMapper.shared.mal(kitsu: kitsu) }
            guard let mal, let list = try? await JikanClient.recommendations(mal), !list.isEmpty else { continue }
            lists.append(list)
        }
        var out: [MediaItem] = []
        var seen = Set(recentlyWatched.map { AnimeText.franchiseKey($0.title) })
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where index < list.count && out.count < limit {
                if seen.insert(AnimeText.franchiseKey(list[index].title)).inserted { out.append(list[index]) }
            }
        }
        return out
    }

    // MARK: Build

    /// Builds the rail (up to 24 titles), remembers it for `cached()` and rests its franchises for the next visits.
    /// When MAL is unreachable and nothing can be scored, Harbor's hosted hero list stands in.
    static func load(_ input: AnimeTopPicksInput = AnimeTopPicksInput()) async -> [MediaItem] {
        let seed = input.seed ?? (AnimeRNG.dayIndex * 1000 + nextVisit())
        let genres = seedGenres(affinity: input.genreAffinity)
        let finished = finishedFranchises(input.finished)
        let day = AnimeRNG.dayIndex

        var blocked = recentlyShown()
        for item in input.hero + input.continueWatching { blocked.insert(AnimeText.franchiseKey(item.title)) }
        blocked.formUnion(finished.keys)
        let hideAdult = AnimePolicy.hideAdult
        func skip(_ item: MediaItem) -> Bool {
            (hideAdult && isAdult(item)) || blocked.contains(AnimeText.franchiseKey(item.title)) || input.watchedIDs.contains(item.id)
                || input.watchedTitles.contains(titleKey(item.title)) || input.votedIDs.contains(item.id)
                || AnimeCatalog.isFiltered(item, watchedIDs: input.watchedIDs)
        }
        var entries: [String: (item: MediaItem, score: Double)] = [:]
        func add(_ item: MediaItem, _ source: Source, index: Int = 0, count: Int = 0) {
            guard !skip(item) else { return }
            let key = AnimeText.franchiseKey(item.title)
            let points = score(item, source: source, index: index, count: count, affinity: input.genreAffinity)
            if entries[key] != nil {
                entries[key]!.score += points
            } else {
                var clean = item
                clean.title = AnimeText.stripFranchiseSuffix(item.title)
                entries[key] = (clean, points)
            }
        }

        async let airingTask = (try? await JikanClient.topAiring(page: page(for: "airing", day: day))) ?? []
        async let freshTask = (try? await JikanClient.newReleases(page: page(for: "new", day: day))) ?? []
        async let sequelTask = sequels(of: finished.seeds)
        let genreLists = await lists(genres.map { id in { (try? await JikanClient.byGenre(id, page: page(for: "g\(id)", day: day))) ?? [] } })
        let (airing, fresh) = await (airingTask, freshTask)

        for (index, item) in input.recommendations.enumerated() { add(item, .recommendation, index: index, count: input.recommendations.count) }
        for index in 0..<(genreLists.map(\.count).max() ?? 0) {
            for list in genreLists where index < list.count { add(list[index], .genre) }
        }
        for item in fresh { add(item, .new) }
        for item in airing { add(item, .airing) }
        for item in await sequelTask { add(item, .sequel) }

        var page = 2
        while entries.count < cap, page <= 5, !Task.isCancelled {
            let current = page
            var loaders: [@Sendable () async -> [MediaItem]] = genres.map { id in { (try? await JikanClient.byGenre(id, page: current)) ?? [] } }
            if page == 2 { loaders.append { (try? await JikanClient.topAnime(page: 1)) ?? [] } }
            if page == 3 { loaders.append { (try? await JikanClient.topPopular(page: 1)) ?? [] } }
            for list in await lists(loaders) { for item in list { add(item, .top) } }
            page += 1
        }

        if entries.count < cap {
            for item in (try? await JikanClient.topAiring(page: 1)) ?? [] {
                if entries.count >= cap { break }
                let key = AnimeText.franchiseKey(item.title)
                guard entries[key] == nil, !input.watchedIDs.contains(item.id), !input.watchedTitles.contains(titleKey(item.title)) else { continue }
                var clean = item
                clean.title = AnimeText.stripFranchiseSuffix(item.title)
                entries[key] = (clean, score(item, source: .airing))
            }
        }

        var ranked = rank(entries, seed: seed)
        if ranked.isEmpty {
            ranked = await AnimeHero.hosted().map(\.item).filter { !skip($0) }.prefix(20).map { $0 }
            return ranked
        }
        recordShown(ranked.map { AnimeText.franchiseKey($0.title) })
        DiskCache.data.save(cacheFile, ranked)
        return ranked
    }

    private static func lists(_ loaders: [@Sendable () async -> [MediaItem]]) async -> [[MediaItem]] {
        await withTaskGroup(of: (Int, [MediaItem]).self) { group -> [[MediaItem]] in
            for (index, loader) in loaders.enumerated() { group.addTask { (index, await loader()) } }
            var out = [[MediaItem]](repeating: [], count: loaders.count)
            for await (index, list) in group { out[index] = list }
            return out
        }
    }
}
