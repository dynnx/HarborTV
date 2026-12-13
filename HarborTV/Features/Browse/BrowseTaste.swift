import Foundation
import Observation

/// What the viewer leans towards, by genre and decade. Upstream builds this from interaction events; on the TV
/// the same weights are applied to the library: finished titles, titles in progress and the watchlist.
struct BrowseAffinity: Codable, Equatable {
    var genres: [String: Double] = [:]
    var decades: [String: Double] = [:]
    var totalEvents = 0
    /// Identifies the library state this was built from.
    var signature = ""

    var isEmpty: Bool { totalEvents == 0 }

    static func decade(of year: Int?) -> String? { year.map { "\($0 / 10 * 10)s" } }

    /// TMDB's television genres are pairs ("Sci-Fi & Fantasy"); score them under the single names the taste uses.
    static func genreKeys(_ genres: [String]) -> [String] {
        genres.flatMap { $0.components(separatedBy: " & ") }.map { $0 == "Science Fiction" ? "Sci-Fi" : $0 }
    }

    private static func maxAbs(_ map: [String: Double]) -> Double { map.values.map(abs).max() ?? 0 }

    /// 0…1 share of the strongest weight; negative weights read as zero.
    static func normalized(_ map: [String: Double], _ key: String) -> Double {
        let top = maxAbs(map)
        return top == 0 ? 0 : max(0, (map[key] ?? 0) / top)
    }

    func score(_ item: MediaItem) -> Double {
        guard !isEmpty else { return 0 }
        var score = 0.0
        let genreMax = Self.maxAbs(genres)
        if genreMax > 0 {
            for genre in Self.genreKeys(item.genres) { score += (genres[genre] ?? 0) / genreMax * 4 }
        }
        let decadeMax = Self.maxAbs(decades)
        if decadeMax > 0, let decade = Self.decade(of: item.year) { score += (decades[decade] ?? 0) / decadeMax * 1.5 }
        return score
    }

    /// Stable sort by taste; without any history the order is left alone.
    func ranked(_ items: [MediaItem]) -> [MediaItem] {
        guard !isEmpty else { return items }
        return items.enumerated()
            .map { (index: $0.offset, item: $0.element, score: score($0.element)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.item)
    }

    /// The viewer's strongest genres as TMDB movie genre ids.
    func topGenreIDs(_ count: Int = 3) -> [Int] {
        var out: [Int] = []
        for (name, weight) in genres.sorted(by: { $0.value > $1.value }).prefix(6) where weight > 0 {
            guard let id = BrowseGenres.movieID(name), !out.contains(id) else { continue }
            out.append(id)
            if out.count >= count { break }
        }
        return out
    }
}

@MainActor
@Observable
final class BrowseTasteStore {
    static let shared = BrowseTasteStore()

    private(set) var affinity = BrowseAffinity()
    @ObservationIgnored private var building: Task<BrowseAffinity, Never>?

    private static let halfLife: TimeInterval = 90 * 24 * 60 * 60
    private static let watchedWeight = 6.0, playWeight = 3.0, watchlistWeight = 4.0
    /// Library records carry no genres, so each one costs a (cached) Cinemeta lookup; the newest ones say enough.
    private static let maximumEvents = 48

    private struct Event {
        var item: MediaItem
        var weight: Double
    }

    private var cacheFile: String { AppSettings.shared.profileFile("browse-taste.json") }

    private init() {
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.building?.cancel()
                self?.building = nil
                self?.affinity = BrowseAffinity()
            }
        }
    }

    private func events(now: Date = Date()) -> [Event] {
        var out: [Event] = []
        var seen = Set<String>()
        for entry in LibraryStore.shared.history where seen.insert(entry.item.id).inserted {
            let recency = exp(-M_LN2 * max(0, now.timeIntervalSince(entry.lastWatched)) / Self.halfLife)
            out.append(Event(item: entry.item, weight: (entry.isWatched ? Self.watchedWeight : Self.playWeight) * recency))
            if out.count >= Self.maximumEvents { return out }
        }
        for item in LibraryStore.shared.watchlist where seen.insert(item.id).inserted {
            out.append(Event(item: item, weight: Self.watchlistWeight))
            if out.count >= Self.maximumEvents { break }
        }
        return out
    }

    /// The current taste, rebuilt only when the library changed since the last build.
    func current() async -> BrowseAffinity {
        let events = events()
        let signature = events.map { "\($0.item.id):\(Int($0.weight * 10))" }.joined(separator: "|")
        if affinity.signature == signature { return affinity }
        if let cached = DiskCache.data.load(BrowseAffinity.self, cacheFile), cached.signature == signature {
            affinity = cached
            return cached
        }
        if let building { return await building.value }
        let task = Task { await Self.build(events, signature: signature) }
        building = task
        let built = await task.value
        building = nil
        if !Task.isCancelled {
            affinity = built
            DiskCache.data.save(cacheFile, built)
        }
        return built
    }

    private static func build(_ events: [Event], signature: String) async -> BrowseAffinity {
        var affinity = BrowseAffinity(signature: signature)
        let hydrated = await withTaskGroup(of: (Int, MediaItem).self) { group -> [Int: MediaItem] in
            var next = 0
            func start() {
                guard next < events.count else { return }
                let index = next
                let item = events[index].item
                next += 1
                group.addTask { (index, await describe(item)) }
            }
            for _ in 0..<6 { start() }
            var out: [Int: MediaItem] = [:]
            for await (index, item) in group {
                out[index] = item
                start()
            }
            return out
        }
        for (index, event) in events.enumerated() {
            let item = hydrated[index] ?? event.item
            let genres = BrowseAffinity.genreKeys(item.genres)
            guard !genres.isEmpty || item.year != nil else { continue }
            for genre in genres { affinity.genres[genre, default: 0] += event.weight }
            if let decade = BrowseAffinity.decade(of: item.year) { affinity.decades[decade, default: 0] += event.weight }
            affinity.totalEvents += 1
        }
        return affinity
    }

    /// Genres and year for a library record, from Cinemeta (keyless) when the record does not carry them.
    private static func describe(_ item: MediaItem) async -> MediaItem {
        guard item.genres.isEmpty, let imdb = item.imdbID,
              let meta = try? await CinemetaClient.meta(item.type == .movie ? .movie : .series, imdbID: imdb) else { return item }
        return meta.item
    }
}
