import Foundation

struct AniZipEpisode: Codable, Hashable {
    var seasonNumber: Int?
    var episodeNumber: Int?
    var absoluteEpisodeNumber: Int?
    var tvdbShowId: Int?
    var tvdbId: Int?
    var anidbEid: Int?
    var airDate: String?
    /// Newer entries publish the same date under a lowercase key.
    var airdate: String?
    var airDateUtc: String?
    var runtime: Int?
    var overview: String?
    var image: String?
    var rating: String?
    var finaleType: String?
    var filler: Bool?
    var titles: [String: String]?
    /// Older entries ship the same localized map under the singular key.
    var title: [String: String]?

    enum CodingKeys: String, CodingKey {
        case seasonNumber, episodeNumber, absoluteEpisodeNumber, tvdbShowId, tvdbId, anidbEid, airDate, airdate, airDateUtc
        case runtime, overview, image, rating, finaleType, filler, titles, title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ key: CodingKeys) -> Int? {
            if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return n }
            if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(d) }
            if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
            return nil
        }
        func string(_ key: CodingKeys) -> String? {
            if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
            if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return String(d) }
            return nil
        }
        func titleMap(_ key: CodingKeys) -> [String: String]? {
            guard let raw = try? c.decodeIfPresent([String: String?].self, forKey: key) else { return nil }
            return raw.compactMapValues { $0 }
        }
        seasonNumber = int(.seasonNumber); episodeNumber = int(.episodeNumber)
        absoluteEpisodeNumber = int(.absoluteEpisodeNumber); tvdbShowId = int(.tvdbShowId)
        tvdbId = int(.tvdbId); anidbEid = int(.anidbEid)
        airDate = string(.airDate); airdate = string(.airdate); airDateUtc = string(.airDateUtc)
        runtime = int(.runtime); overview = string(.overview); image = string(.image)
        rating = string(.rating); finaleType = string(.finaleType)
        filler = try? c.decodeIfPresent(Bool.self, forKey: .filler)
        titles = titleMap(.titles); title = titleMap(.title)
    }

    var titleMap: [String: String]? { titles ?? title }
    var englishTitle: String? { titleMap?["en"] }
    var airDay: String? { airDate ?? airdate }

    /// The title in `language` (exact code, then its base), else English, romaji, Japanese.
    func title(language: String? = nil) -> String? {
        guard let map = titleMap else { return nil }
        if let language = language?.trimmingCharacters(in: .whitespaces), !language.isEmpty {
            if let exact = map[language] { return exact }
            if let base = language.split(separator: "-").first.map({ $0.lowercased() }), let hit = map[base] { return hit }
        }
        return map["en"] ?? map["x-jat"] ?? map["ja"]
    }
}

struct AniZipIDs: Codable, Hashable {
    var anilist: Int?
    var kitsu: Int?
    var mal: Int?
    var anidb: Int?
    var tvdb: Int?
    var tmdb: Int?
    var imdb: String?

    enum CodingKeys: String, CodingKey {
        case anilist = "anilist_id", kitsu = "kitsu_id", mal = "mal_id", anidb = "anidb_id"
        case tvdb = "thetvdb_id", tmdb = "themoviedb_id", imdb = "imdb_id"
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // themoviedb_id arrives as a number or as a string.
        func int(_ key: CodingKeys) -> Int? {
            if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return n > 0 ? n : nil }
            if let s = try? c.decodeIfPresent(String.self, forKey: key), let n = Int(s) { return n > 0 ? n : nil }
            return nil
        }
        anilist = int(.anilist); kitsu = int(.kitsu); mal = int(.mal); anidb = int(.anidb)
        tvdb = int(.tvdb); tmdb = int(.tmdb)
        imdb = (try? c.decodeIfPresent(String.self, forKey: .imdb))?.nilIfEmpty
    }

    /// Fills the fields this value lacks from `other`.
    func filling(from other: AniZipIDs) -> AniZipIDs {
        var out = self
        out.anilist = anilist ?? other.anilist; out.kitsu = kitsu ?? other.kitsu; out.mal = mal ?? other.mal
        out.anidb = anidb ?? other.anidb; out.tvdb = tvdb ?? other.tvdb; out.tmdb = tmdb ?? other.tmdb
        out.imdb = imdb ?? other.imdb
        return out
    }
}

/// One api.ani.zip record: cross-database ids plus per-episode titles, stills, air dates and runtimes.
struct AniZipMapping: Codable, Hashable {
    var titles: [String: String]?
    /// Keyed by the entry's own episode number ("1", "2", … and "S1" style keys for specials).
    var episodes: [String: AniZipEpisode]?
    var mappings: AniZipIDs?

    enum CodingKeys: String, CodingKey { case titles, episodes, mappings }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        titles = (try? c.decodeIfPresent([String: String?].self, forKey: .titles))?.compactMapValues { $0 }
        episodes = try? c.decodeIfPresent([String: AniZipEpisode].self, forKey: .episodes)
        mappings = try? c.decodeIfPresent(AniZipIDs.self, forKey: .mappings)
    }

    func episode(_ number: Int) -> AniZipEpisode? { episodes?[String(number)] }
    var hasNumberedEpisodes: Bool { episodes?.keys.contains { Int($0) != nil } ?? false }
    /// True when the record carries more than a bare id.
    var hasEnrichment: Bool {
        !(episodes ?? [:]).isEmpty || mappings?.tvdb != nil || mappings?.anilist != nil || mappings?.mal != nil
    }
}

/// api.ani.zip lookups, one at a time with a short gap, remembered on disk.
/// Complete mappings of finished shows are kept 30 days; incomplete or currently airing ones a day; a miss six hours.
actor AniZipClient {
    static let shared = AniZipClient()

    enum Failure: Error { case unavailable }

    private static let endpoint = "https://api.ani.zip/mappings"
    private static let gap: TimeInterval = 0.09
    private static let timeout: TimeInterval = 4
    private static let failureTTL: TimeInterval = 120
    private static let missTTL: TimeInterval = 6 * 3600
    private static let incompleteTTL: TimeInterval = 24 * 3600
    private static let completeTTL: TimeInterval = 30 * 24 * 3600
    private static let memoryLimit = 512

    private struct Stored: Codable {
        var value: AniZipMapping?
        var fetchedAt: Date
        var expiresAt: Date
    }

    private var memory: [String: (value: AniZipMapping?, expires: Date)] = [:]
    private var failures: [String: Date] = [:]
    private var inflight: [String: Task<(AniZipMapping?, Bool), Never>] = [:]
    private var lastFinished = Date.distantPast
    private var tail: Task<Void, Never>?

    // MARK: Lookups

    func byKitsu(_ id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("kitsu_id=\(id)", maxAge) }
    func byAniList(_ id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("anilist_id=\(id)", maxAge) }
    func byMAL(_ id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("mal_id=\(id)", maxAge) }
    func byAniDB(_ id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("anidb_id=\(id)", maxAge) }
    func byIMDb(_ id: String, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("imdb_id=\(id)", maxAge) }
    func byTMDBShow(_ id: Int, maxAge: TimeInterval? = nil) async -> AniZipMapping? { await lookup("themoviedb_id=\(id)", maxAge) }

    /// Like `byKitsu`, but an outage throws instead of reading as "no mapping".
    func strictByKitsu(_ id: Int) async throws -> AniZipMapping? {
        let (value, unavailable) = await resolve("kitsu_id=\(id)", nil)
        if unavailable { throw Failure.unavailable }
        return value
    }

    private func lookup(_ query: String, _ maxAge: TimeInterval?) async -> AniZipMapping? {
        await resolve(query, maxAge).0
    }

    private func resolve(_ query: String, _ maxAge: TimeInterval?) async -> (AniZipMapping?, Bool) {
        let force = maxAge == 0
        if !force, let hit = memory[query], hit.expires > Date() { return (hit.value, false) }
        if !force, let failedAt = failures[query], Date().timeIntervalSince(failedAt) < Self.failureTTL { return (nil, true) }
        if let existing = inflight[query] { return await existing.value }
        let task = Task { await self.load(query, maxAge, force) }
        inflight[query] = task
        let result = await task.value
        inflight[query] = nil
        return result
    }

    private func load(_ query: String, _ maxAge: TimeInterval?, _ force: Bool) async -> (AniZipMapping?, Bool) {
        let file = "anizip-\(query)"
        let stored = DiskCache.data.load(Stored.self, file)
        if !force, let stored, stored.expiresAt > Date(),
           maxAge.map({ Date().timeIntervalSince(stored.fetchedAt) <= $0 }) ?? true {
            remember(query, stored.value, until: stored.expiresAt)
            return (stored.value, false)
        }
        do {
            let data = try await throttledFetch("\(Self.endpoint)?\(query)")
            let mapping = try JSONDecoder().decode(AniZipMapping.self, from: data)
            let now = Date()
            let complete = mapping.mappings?.kitsu != nil && mapping.mappings?.tvdb != nil && mapping.hasNumberedEpisodes
            // A show still airing gains episode records weekly even when its ids are settled.
            let airing = (mapping.episodes ?? [:]).values.contains { episode in
                guard let aired = AnimeText.date(episode.airDateUtc ?? episode.airDay) else { return false }
                return aired >= now.addingTimeInterval(-45 * 86_400)
            }
            let expires = now.addingTimeInterval(complete && !airing ? Self.completeTTL : Self.incompleteTTL)
            remember(query, mapping, until: expires)
            failures[query] = nil
            DiskCache.data.save(file, Stored(value: mapping, fetchedAt: now, expiresAt: expires))
            return (mapping, false)
        } catch let failure as HTTP.Failure where failure.statusCode == 404 {
            let now = Date()
            remember(query, nil, until: now.addingTimeInterval(Self.failureTTL))
            DiskCache.data.save(file, Stored(value: nil, fetchedAt: now, expiresAt: now.addingTimeInterval(Self.missTTL)))
            return (nil, false)
        } catch {
            // An outage must not make an already downloaded mapping disappear because its refresh time passed.
            if let value = stored?.value {
                remember(query, value, until: Date().addingTimeInterval(Self.failureTTL))
                return (value, false)
            }
            failures[query] = Date()
            if failures.count > Self.memoryLimit { failures = failures.filter { Date().timeIntervalSince($0.value) < Self.failureTTL } }
            return (nil, true)
        }
    }

    private func remember(_ query: String, _ value: AniZipMapping?, until: Date) {
        if memory.count >= Self.memoryLimit, memory[query] == nil {
            let now = Date()
            memory = memory.filter { $0.value.expires > now }
            if memory.count >= Self.memoryLimit, let oldest = memory.min(by: { $0.value.expires < $1.value.expires })?.key {
                memory[oldest] = nil
            }
        }
        memory[query] = (value, until)
    }

    /// Requests run one after another, 90 ms apart.
    private func throttledFetch(_ url: String) async throws -> Data {
        let previous = tail
        let task = Task<Data, Error> {
            await previous?.value
            let wait = Self.gap - Date().timeIntervalSince(self.lastFinished)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            defer { self.lastFinished = Date() }
            return try await HTTP.data(url, timeout: Self.timeout)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }
}
