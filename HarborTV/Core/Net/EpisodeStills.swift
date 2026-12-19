import Foundation

/// Another picture for an episode whose own is missing: api.ani.zip for anime, TVmaze for the rest. Asked only then.
/// Cinemeta names a picture for every episode, whether it has one or not.
actor EpisodeStills {
    static let shared = EpisodeStills()

    struct Still: Sendable {
        var season: Int?, episode: Int?, aired: Date?, image: String?
    }
    private var mazeLists: [String: Task<[Still]?, Never>] = [:]

    func url(for episode: Episode) async -> URL? {
        let parts = episode.id.split(separator: ":").map(String.init)
        guard let source = parts.first else { return nil }
        if parts.count >= 2, let entry = Int(parts[1]), let found = await Self.animeEntry(source, entry) {
            let number = parts.count > 2 ? (Int(parts[2]) ?? episode.number) : episode.number
            return found.episode(number)?.image.flatMap(URL.init(string:))
        }
        guard source.hasPrefix("tt"), source.dropFirst(2).allSatisfy(\.isNumber) else { return nil }
        let inID = parts.count == 3
        let season = inID ? Int(parts[1]) ?? episode.season : episode.season
        let number = inID ? Int(parts[2]) ?? episode.number : episode.number
        if let image = Self.pick(await tvMaze(source), season: season, episode: number, aired: episode.released) { return URL(string: image) }
        let anime = await AniZipClient.shared.byIMDb(source)?.episodes ?? [:]
        let stills = anime.values.map {
            Still(season: $0.seasonNumber, episode: $0.episodeNumber, aired: AnimeText.date($0.airDateUtc ?? $0.airDay), image: $0.image)
        }
        return Self.pick(stills, season: season, episode: number, aired: episode.released).flatMap(URL.init(string:))
    }

    /// By number when the dates agree, else the only episode that came out then: sources cut long shows into different seasons.
    static func pick(_ stills: [Still], season: Int, episode: Int, aired: Date?) -> String? {
        func apart(_ still: Still) -> TimeInterval? { still.aired.flatMap { day in aired.map { abs(day.timeIntervalSince($0)) } } }
        let numbered = stills.first { still in
            guard still.season == season, still.episode == episode else { return false }
            // Specials are numbered differently everywhere, so theirs must match closely.
            return season == 0 ? (apart(still).map { $0 < 2 * 86_400 } ?? false) : (apart(still).map { $0 < 21 * 86_400 } ?? true)
        }
        if let numbered { return numbered.image }
        guard season > 0 else { return nil }
        let sameDay = stills.filter { ($0.season ?? 0) > 0 && (apart($0).map { $0 <= 86_400 } ?? false) }
        return sameDay.count == 1 ? sameDay[0].image : nil
    }

    private static func animeEntry(_ source: String, _ entry: Int) async -> AniZipMapping? {
        switch source {
        case "kitsu": await AniZipClient.shared.byKitsu(entry)
        case "mal": await AniZipClient.shared.byMAL(entry)
        case "anilist": await AniZipClient.shared.byAniList(entry)
        case "anidb": await AniZipClient.shared.byAniDB(entry)
        default: nil
        }
    }

    /// One list per show, however many of its pictures are missing.
    private func tvMaze(_ imdb: String) async -> [Still] {
        if let running = mazeLists[imdb] { return await running.value ?? [] }
        let task = Task<[Still]?, Never> {
            struct Show: Decodable { var id: Int }
            struct Entry: Decodable {
                struct Image: Decodable { var original: String?, medium: String? }
                var season: Int?, number: Int?, airstamp: String?, image: Image?
            }
            do {
                let show = try await HTTP.json(Show.self, "https://api.tvmaze.com/lookup/shows?imdb=\(imdb)", ttl: 7 * 86_400, timeout: 10)
                return try await HTTP.json([Entry].self, "https://api.tvmaze.com/shows/\(show.id)/episodes", ttl: 86_400, timeout: 10).map {
                    Still(season: $0.season, episode: $0.number, aired: AnimeText.date($0.airstamp), image: $0.image?.original ?? $0.image?.medium)
                }
            } catch let failure as HTTP.Failure where failure.statusCode == 404 {
                return []
            } catch {
                return nil
            }
        }
        mazeLists[imdb] = task
        let found = await task.value
        // Not reached: the next picture asks again.
        if found == nil { mazeLists[imdb] = nil }
        return found ?? []
    }
}
