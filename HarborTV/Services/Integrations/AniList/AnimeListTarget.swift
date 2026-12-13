import Foundation

/// The anime entry and episode a list tracker (AniList, MyAnimeList) moves its progress counter to.
/// Only titles opened from an anime catalog qualify (ids "kitsu:1", "mal:1", "anilist:1", "anidb:1"): their episode
/// numbers count from 1 within the entry, which is what both services store. A show opened by IMDb or TMDB id is
/// numbered by season and is left to Trakt and Simkl.
struct AnimeListTarget: Hashable {
    /// "kitsu", "mal", "anilist" or "anidb".
    var scheme: String
    var id: Int
    var title: String
    /// Entry-relative episode number; 1 for a film.
    var episode: Int

    init(scheme: String, id: Int, title: String, episode: Int) {
        self.scheme = scheme; self.id = id; self.title = title; self.episode = episode
    }

    init?(item: MediaItem, episode: Episode?) {
        guard item.isAnimeID, let (scheme, id) = AnimeListTarget.parse(item.id) else { return nil }
        let number = episode?.number ?? 1
        guard number > 0 else { return nil }
        self.init(scheme: scheme, id: id, title: item.title, episode: number)
    }

    static func parse(_ rawID: String) -> (scheme: String, id: Int)? {
        let parts = rawID.split(separator: ":")
        guard parts.count >= 2, let id = Int(parts[1]), id > 0 else { return nil }
        let scheme = String(parts[0])
        guard ["kitsu", "mal", "anilist", "anidb"].contains(scheme) else { return nil }
        return (scheme, id)
    }

    private func kitsuID() async -> Int? {
        scheme == "kitsu" ? id : await AnimeIDMapper.shared.kitsuID(for: "\(scheme):\(id)")
    }

    /// The AniList media id of this entry, or nil when no mapping is known.
    func anilistID() async -> Int? {
        switch scheme {
        case "anilist": return id
        case "mal": if let direct = await AnimeAniList.entryID(malID: id) { return direct }
        default: break
        }
        guard let kitsu = await kitsuID() else { return nil }
        return await AnimeIDMapper.shared.anilist(kitsu: kitsu)
    }

    /// The MyAnimeList id of this entry, or nil when no mapping is known.
    func malID() async -> Int? {
        switch scheme {
        case "mal": return id
        case "anilist": if let direct = await AnimeIDMapper.shared.mal(anilist: id) { return direct }
        default: break
        }
        guard let kitsu = await kitsuID() else { return nil }
        return await AnimeIDMapper.shared.mal(kitsu: kitsu)
    }

    /// The furthest watched episode of every anime-catalog title in the active profile's library,
    /// most recently changed first. Used by "Sync now".
    @MainActor
    static func libraryTargets(limit: Int) -> [AnimeListTarget] {
        var out: [AnimeListTarget] = []
        for record in LibraryStore.shared.items {
            guard out.count < limit, StremioLibraryIDs.isAnime(record.id), let (scheme, id) = parse(record.id) else { continue }
            let prefix = record.id + ":"
            let watched = LibraryStore.shared.watchedVideoIDs(for: record.mediaItem)
            // A film is its own single video.
            var furthest = watched.contains(record.id) ? 1 : 0
            for video in watched where video.hasPrefix(prefix) {
                // "kitsu:1:5" (episode 5); a "kitsu:1:1:5" form carries a season before the episode.
                if let number = video.split(separator: ":").last.flatMap({ Int($0) }) { furthest = max(furthest, number) }
            }
            if furthest == 0, record.type == "movie", record.isWatchedTitle { furthest = 1 }
            guard furthest > 0 else { continue }
            out.append(AnimeListTarget(scheme: scheme, id: id, title: record.name, episode: furthest))
        }
        return out
    }
}

/// What one progress write did.
enum AnimeListOutcome: Equatable {
    /// The list entry now stands at this episode.
    case updated(progress: Int, completed: Bool)
    /// The service already had this episode (or the entry is completed / being rewatched).
    case unchanged
    /// Nothing to write: no mapping to the service, or the episode belongs to another entry.
    case skipped
    case failed
}

struct AnimeListFailure: LocalizedError {
    var status: Int
    var message: String
    var errorDescription: String? { message }
}

/// Small text helpers shared by the AniList and MyAnimeList sign in.
enum AnimeListText {
    /// The value of a query or fragment parameter inside pasted text ("…?code=abc&state=def").
    static func parameter(_ name: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "[?&#]\(name)=([^&\\s#]+)"),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let raw = String(text[range])
        return (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleaned(_ pasted: String) -> String {
        pasted.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n\t"))
    }

    static func note(_ target: AnimeListTarget, progress: Int, completed: Bool) -> String {
        "\(target.title): episode \(progress)" + (completed ? " (completed)" : "")
    }
}
