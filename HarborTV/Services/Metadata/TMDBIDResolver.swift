import Foundation

/// IMDb ↔ TMDB id pairs, remembered across launches (in Caches: losing them only costs a request each).
/// Addons speak IMDb ids, TMDB speaks its own; every pair any provider reveals is recorded here.
final class TMDBIDResolver: @unchecked Sendable {
    static let shared = TMDBIDResolver()

    private struct Stored: Codable {
        var imdbByTMDB: [String: String] = [:]
        var tmdbByIMDB: [String: String] = [:]
    }

    private static let cacheKey = "metadata-tmdb-imdb-pairs-v1"
    private static let capacity = 3000

    private let lock = NSLock()
    private var stored: Stored
    /// Lookups that came back empty, kept for this launch only.
    private var noIMDb = Set<String>()
    private var noTMDB = Set<String>()
    private var saveScheduled = false

    private init() {
        stored = DiskCache.data.load(Stored.self, Self.cacheKey) ?? Stored()
    }

    private static func tmdbKey(_ kind: TMDBKind, _ id: Int) -> String { "\(kind.rawValue):\(id)" }

    private static func parse(_ value: String) -> (kind: TMDBKind, id: Int)? {
        let parts = value.split(separator: ":")
        guard parts.count == 2, let kind = TMDBKind(rawValue: String(parts[0])), let id = Int(parts[1]) else { return nil }
        return (kind, id)
    }

    // MARK: Cached

    func cachedIMDbID(kind: TMDBKind, tmdbID: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return stored.imdbByTMDB[Self.tmdbKey(kind, tmdbID)]
    }

    func cachedTMDBID(imdbID: String) -> (kind: TMDBKind, id: Int)? {
        lock.lock(); defer { lock.unlock() }
        return stored.tmdbByIMDB[imdbID].flatMap(Self.parse)
    }

    /// Records a pair supplied together by a metadata provider.
    func remember(kind: TMDBKind, tmdbID: Int, imdbID: String) {
        guard tmdbID > 0, imdbID.hasPrefix("tt"), imdbID.dropFirst(2).allSatisfy(\.isNumber), imdbID.count > 2 else { return }
        let key = Self.tmdbKey(kind, tmdbID)
        lock.lock()
        if stored.imdbByTMDB[key] == imdbID, stored.tmdbByIMDB[imdbID] == key { lock.unlock(); return }
        if stored.imdbByTMDB.count >= Self.capacity { Self.trim(&stored.imdbByTMDB) }
        if stored.tmdbByIMDB.count >= Self.capacity { Self.trim(&stored.tmdbByIMDB) }
        stored.imdbByTMDB[key] = imdbID
        stored.tmdbByIMDB[imdbID] = key
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule { scheduleSave() }
    }

    private static func trim(_ map: inout [String: String]) {
        for key in map.keys.prefix(capacity / 4) { map[key] = nil }
    }

    private func scheduleSave() {
        Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let snapshot = lock.withLock { () -> Stored in
                saveScheduled = false
                return stored
            }
            DiskCache.data.save(Self.cacheKey, snapshot)
        }
    }

    // MARK: Resolving

    /// TMDB → IMDb through `/{kind}/{id}/external_ids`.
    func imdbID(kind: TMDBKind, tmdbID: Int) async -> String? {
        if let hit = cachedIMDbID(kind: kind, tmdbID: tmdbID) { return hit }
        let key = Self.tmdbKey(kind, tmdbID)
        let known = lock.withLock { noIMDb.contains(key) }
        if known { return nil }
        guard let ids = try? await TMDBClient.shared.externalIDs(kind: kind, id: tmdbID) else { return nil }
        if let imdb = ids.imdbId, imdb.hasPrefix("tt") {
            remember(kind: kind, tmdbID: tmdbID, imdbID: imdb)
            return imdb
        }
        lock.withLock { _ = noIMDb.insert(key) }
        return nil
    }

    /// IMDb → TMDB through `/find`. `type` breaks the tie when an id matches both a movie and a show.
    func tmdbID(imdbID: String, type: MediaType? = nil) async -> (kind: TMDBKind, id: Int)? {
        guard imdbID.hasPrefix("tt") else { return nil }
        if let hit = cachedTMDBID(imdbID: imdbID) { return hit }
        let known = lock.withLock { noTMDB.contains(imdbID) }
        if known { return nil }
        guard let found = try? await TMDBClient.shared.findRaw(imdbID: imdbID) else { return nil }
        let movie = found.movieResults?.first?.id
        let tv = found.tvResults?.first?.id
        var resolved: (kind: TMDBKind, id: Int)?
        if let type, type != .movie, let tv { resolved = (.tv, tv) }
        else if type == .movie, let movie { resolved = (.movie, movie) }
        else if let tv, movie == nil { resolved = (.tv, tv) }
        else if let movie { resolved = (.movie, movie) }
        else if let tv { resolved = (.tv, tv) }
        if let resolved {
            remember(kind: resolved.kind, tmdbID: resolved.id, imdbID: imdbID)
        } else {
            lock.withLock { _ = noTMDB.insert(imdbID) }
        }
        return resolved
    }

    /// Fills in whichever of `imdbID` / `tmdbID` the item lacks, and promotes the id to the IMDb id when one is found.
    func resolved(_ item: MediaItem) async -> MediaItem {
        var item = item
        if item.tmdbID == nil, let parsed = TMDBClient.parseID(item.id) { item.tmdbID = parsed.id }
        let kind = TMDBClient.parseID(item.id)?.kind ?? TMDBKind(item.type)
        if item.imdbID == nil, let tmdb = item.tmdbID {
            item.imdbID = await imdbID(kind: kind, tmdbID: tmdb)
        } else if item.tmdbID == nil, let imdb = item.imdbID {
            item.tmdbID = await tmdbID(imdbID: imdb, type: item.type)?.id
        }
        if let imdb = item.imdbID, item.id.hasPrefix("tmdb:") { item.id = imdb }
        return item
    }
}
