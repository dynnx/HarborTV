import Foundation

/// Every database id known for one anime entry.
struct AnimeIDs: Codable, Hashable {
    var kitsu: Int?
    var mal: Int?
    var anilist: Int?
    var anidb: Int?
    var tvdb: Int?
    var tmdb: Int?
    var imdb: String?
}

/// Cross-database id resolution: ARM (relations.yuna.moe) first, then AniZip, Kitsu's own mappings and AniList.
/// Answers are remembered on disk for 30 days; a miss for 6 to 24 hours so a newly announced cour is picked up.
actor AnimeIDMapper {
    static let shared = AnimeIDMapper()

    private static let arm = "https://relations.yuna.moe/api/ids"
    private static let ttl: TimeInterval = 30 * 24 * 3600
    private static let catalogMissTTL: TimeInterval = 24 * 3600
    private static let missTTL: TimeInterval = 6 * 3600
    private static let file = "anime-id-map"

    private struct Entry: Codable {
        var kitsu: Int?
        var mal: Int?
        var anilist: Int?
        var anidb: Int?
        var at: Date
        var miss = false
    }

    private var entries: [String: Entry]
    private var inflight: [String: Task<Entry?, Never>] = [:]
    private var flush: Task<Void, Never>?
    private let catalogGate = AnimeRequestGate(concurrency: 8)

    private init() {
        entries = DiskCache.data.load([String: Entry].self, Self.file) ?? [:]
    }

    // MARK: ARM

    /// `source` is "kitsu", "myanimelist", "anilist" or "anidb". Nil when ARM is unreachable or has no record.
    private func armLookup(source: String, id: Int, timeout: TimeInterval, missTTL: TimeInterval, maxAge: TimeInterval? = nil) async -> Entry? {
        let key = "\(source):\(id)"
        if let hit = entries[key] {
            let life = hit.miss ? missTTL : Self.ttl
            if Date().timeIntervalSince(hit.at) < min(life, maxAge ?? life) { return hit.miss ? nil : hit }
        }
        if let existing = inflight[key] { return await existing.value }
        let task = Task<Entry?, Never> {
            do {
                let json = try await HTTP.json(JSONValue.self, "\(Self.arm)?source=\(source)&id=\(id)", timeout: timeout)
                return Entry(kitsu: json["kitsu"]?.int, mal: json["myanimelist"]?.int ?? json["mal"]?.int,
                             anilist: json["anilist"]?.int, anidb: json["anidb"]?.int, at: Date())
            } catch let failure as HTTP.Failure where failure.statusCode == 404 {
                return Entry(at: Date(), miss: true)
            } catch {
                return nil
            }
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        if let result {
            store(key, result)
            return result.miss ? nil : result
        }
        return nil
    }

    private func store(_ key: String, _ entry: Entry) {
        entries[key] = entry
        flush?.cancel()
        flush = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            let cutoff = Date().addingTimeInterval(-Self.ttl)
            self.entries = self.entries.filter { $0.value.at > cutoff }
            DiskCache.data.save(Self.file, self.entries)
        }
    }

    // MARK: Catalog batch

    /// Kitsu ids for a page of MAL ids, at most eight ARM requests at a time.
    /// An unreachable ARM is remembered for a day here so a catalog page never waits on it twice.
    func kitsuIDs(forMAL malIDs: [Int]) async -> [Int: Int] {
        var out: [Int: Int] = [:]
        var missing: [Int] = []
        for id in Set(malIDs) {
            if let hit = entries["myanimelist:\(id)"], Date().timeIntervalSince(hit.at) < (hit.miss ? Self.catalogMissTTL : Self.ttl) {
                if let kitsu = hit.kitsu { out[id] = kitsu }
            } else {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else { return out }
        let gate = catalogGate
        let found = await withTaskGroup(of: (Int, Entry?).self) { group -> [(Int, Entry?)] in
            for id in missing {
                group.addTask {
                    await gate.run {
                        (id, await self.armLookup(source: "myanimelist", id: id, timeout: 3.5, missTTL: Self.catalogMissTTL))
                    }
                }
            }
            var rows: [(Int, Entry?)] = []
            for await row in group { rows.append(row) }
            return rows
        }
        for (id, entry) in found {
            if let kitsu = entry?.kitsu {
                out[id] = kitsu
            } else if entries["myanimelist:\(id)"] == nil {
                store("myanimelist:\(id)", Entry(at: Date(), miss: true))
            }
        }
        return out
    }

    // MARK: To Kitsu

    /// The Kitsu id for "mal:1", "anilist:1" or "anidb:1" (also accepts "kitsu:1").
    /// ARM first; MAL and AniList ids then try Kitsu's own mapping table, and a MAL id finally bridges through AniList.
    func kitsuID(for id: String, maxAge: TimeInterval? = nil) async -> Int? {
        let parts = id.split(separator: ":")
        guard parts.count >= 2, let n = Int(parts[1]), n > 0 else { return nil }
        let source: String
        switch parts[0] {
        case "kitsu": return n
        case "mal": source = "myanimelist"
        case "anilist": source = "anilist"
        case "anidb": source = "anidb"
        default: return nil
        }
        if let kitsu = await armLookup(source: source, id: n, timeout: 8, missTTL: Self.missTTL, maxAge: maxAge)?.kitsu { return kitsu }
        guard source != "anidb" else { return nil }
        if let kitsu = await KitsuClient.kitsuID(externalSite: source == "myanimelist" ? "myanimelist/anime" : "anilist/anime", id: n) {
            return kitsu
        }
        if source == "myanimelist", let anilist = await AnimeAniList.entryID(malID: n) {
            return await KitsuClient.kitsuID(externalSite: "anilist/anime", id: anilist)
        }
        return nil
    }

    /// The Kitsu entry for a title opened by IMDb id, when AniZip maps it to exactly that id.
    func kitsuID(imdb: String) async -> Int? {
        guard let ids = await AniZipClient.shared.byIMDb(imdb)?.mappings, ids.imdb == imdb else { return nil }
        return ids.kitsu
    }

    func kitsuID(tmdbShow id: Int) async -> Int? {
        guard let ids = await AniZipClient.shared.byTMDBShow(id)?.mappings, ids.tmdb == id else { return nil }
        return ids.kitsu
    }

    // MARK: From Kitsu

    /// AniZip's record for a Kitsu entry, rejected when it names a different Kitsu id.
    func validatedAniZip(kitsu id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? {
        guard let mapping = await AniZipClient.shared.byKitsu(id, maxAge: maxAge) else { return nil }
        if let named = mapping.mappings?.kitsu, named != id { return nil }
        return mapping
    }

    /// AniZip's record for a Kitsu entry. When the direct record lacks the `required` ids (or carries nothing useful),
    /// the entry's AniList or MAL id is tried and the two records are merged, the direct one winning.
    func mapping(kitsu id: Int, required: [KeyPath<AniZipIDs, Int?>] = [], needsIMDb: Bool = false, maxAge: TimeInterval? = nil) async -> AniZipMapping? {
        let primary = await validatedAniZip(kitsu: id, maxAge: maxAge)
        if let primary {
            let satisfied = required.isEmpty && !needsIMDb
                ? primary.hasEnrichment
                : required.allSatisfy { primary.mappings?[keyPath: $0] != nil } && (!needsIMDb || primary.mappings?.imdb != nil)
            if satisfied { return primary }
        }
        guard let external = await KitsuClient.externalIDs(id) else { return primary }
        let alternate: AniZipMapping?
        if let anilist = external.anilist {
            alternate = await AniZipClient.shared.byAniList(anilist, maxAge: maxAge)
        } else if let mal = external.mal {
            alternate = await AniZipClient.shared.byMAL(mal, maxAge: maxAge)
        } else {
            alternate = nil
        }
        guard let alternate, let ids = alternate.mappings,
              ids.kitsu == nil || ids.kitsu == id,
              external.anilist == nil || ids.anilist == external.anilist,
              external.mal == nil || ids.mal == nil || ids.mal == external.mal,
              external.anilist != nil || ids.mal == external.mal else { return primary }
        guard var merged = primary else { return alternate }
        merged.mappings = (primary?.mappings ?? AniZipIDs()).filling(from: ids)
        if (merged.episodes ?? [:]).isEmpty { merged.episodes = alternate.episodes }
        merged.titles = merged.titles ?? alternate.titles
        return merged
    }

    func mal(kitsu id: Int) async -> Int? {
        if let mal = await armLookup(source: "kitsu", id: id, timeout: 8, missTTL: Self.missTTL)?.mal { return mal }
        if let mal = await validatedAniZip(kitsu: id)?.mappings?.mal { return mal }
        if let mal = await KitsuClient.externalIDs(id)?.mal { return mal }
        guard let anilist = await anilist(kitsu: id) else { return nil }
        return await mal(anilist: anilist)
    }

    func anilist(kitsu id: Int) async -> Int? {
        if let anilist = await armLookup(source: "kitsu", id: id, timeout: 8, missTTL: Self.missTTL)?.anilist { return anilist }
        if let anilist = await validatedAniZip(kitsu: id)?.mappings?.anilist { return anilist }
        return await KitsuClient.externalIDs(id)?.anilist
    }

    func anidb(kitsu id: Int) async -> Int? {
        if let anidb = await armLookup(source: "kitsu", id: id, timeout: 8, missTTL: Self.missTTL)?.anidb { return anidb }
        return await mapping(kitsu: id, required: [\.anidb])?.mappings?.anidb
    }

    func tvdb(kitsu id: Int) async -> Int? {
        if let tvdb = await validatedAniZip(kitsu: id)?.mappings?.tvdb { return tvdb }
        return await mapping(kitsu: id, required: [\.tvdb])?.mappings?.tvdb
    }

    func imdb(kitsu id: Int) async -> String? {
        if let imdb = await validatedAniZip(kitsu: id)?.mappings?.imdb { return imdb }
        return await mapping(kitsu: id, needsIMDb: true)?.mappings?.imdb
    }

    func mal(anilist id: Int) async -> Int? {
        if let mal = await armLookup(source: "anilist", id: id, timeout: 8, missTTL: Self.missTTL)?.mal { return mal }
        if let mal = await AniZipClient.shared.byAniList(id)?.mappings?.mal { return mal }
        return await AnimeAniList.malID(anilistID: id)
    }

    /// Every id that ARM and AniZip know for a Kitsu entry.
    func ids(kitsu id: Int, maxAge: TimeInterval? = nil) async -> AnimeIDs {
        async let armEntry = armLookup(source: "kitsu", id: id, timeout: 8, missTTL: Self.missTTL)
        async let zip = mapping(kitsu: id, required: [\.tmdb, \.mal], maxAge: maxAge)
        let (arm, mapped) = await (armEntry, zip)
        let m = mapped?.mappings
        return AnimeIDs(kitsu: id, mal: arm?.mal ?? m?.mal, anilist: arm?.anilist ?? m?.anilist, anidb: arm?.anidb ?? m?.anidb,
                        tvdb: m?.tvdb, tmdb: m?.tmdb, imdb: m?.imdb)
    }
}
