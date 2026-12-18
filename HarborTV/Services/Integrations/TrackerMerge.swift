import Foundation

/// One title as a tracker (Trakt or Simkl) knows it.
struct TrackedTitle: Codable, Hashable {
    struct Episode: Codable, Hashable {
        var season: Int
        var number: Int
        var at: Date?
    }
    struct Pause: Codable, Hashable {
        var season: Int?
        var number: Int?
        /// 0…1
        var fraction: Double
        var at: Date
    }

    /// Ids it may be kept under, the one for a new entry first. Never empty.
    var ids: [String]
    /// The anime entry ids among them ("kitsu:1"): those number their episodes from 1, without seasons.
    var animeIDs: [String] = []
    var isMovie: Bool
    var name: String
    var poster: String?
    /// When it was put on the tracker's watchlist; nil when it isn't on it.
    var listedAt: Date?
    /// A film that was seen, and when.
    var isSeen = false
    var seenAt: Date?
    var episodes: [Episode] = []
    var pause: Pause?

    /// The last thing played on the tracker.
    var lastAt: Date? { (episodes.compactMap(\.at) + [seenAt, pause?.at].compactMap { $0 }).max() }

    /// What one answer says about a title already known from another.
    mutating func add(_ other: TrackedTitle) {
        ids += other.ids.filter { !ids.contains($0) }
        animeIDs += other.animeIDs.filter { !animeIDs.contains($0) }
        if poster == nil { poster = other.poster }
        if let at = other.listedAt { listedAt = max(listedAt ?? at, at) }
        isSeen = isSeen || other.isSeen
        if let at = other.seenAt { seenAt = max(seenAt ?? at, at) }
        if episodes.isEmpty { episodes = other.episodes } else if !other.episodes.isEmpty {
            var held = Dictionary(episodes.map { ([$0.season, $0.number], $0) }, uniquingKeysWith: { a, _ in a })
            for e in other.episodes where held[[e.season, e.number]].map({ ($0.at ?? .distantPast) < (e.at ?? .distantPast) }) ?? true { held[[e.season, e.number]] = e }
            episodes = held.values.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        }
        if let p = other.pause, p.at > pause?.at ?? .distantPast { pause = p }
    }
}

/// Puts what the trackers know on top of a copy of the library, for the screens. The copy is never saved or sent anywhere.
///
/// It only ever adds: nothing here is taken off because a tracker lacks it, what was removed or unticked here stays so,
/// and a place saved on this Apple TV only gives way to one that was played later. Running it twice changes nothing.
enum TrackerMerge {
    /// Trakt and Simkl keep a percentage, so a typical running time stands in until the player knows the real one.
    static let movieSeconds = 6300.0, episodeSeconds = 2640.0
    /// Trackers stamp what this app sends them a little after it happened.
    private static let echo: TimeInterval = 90

    /// Returns whether anything changed. `aliases`: catalog id → the anime entries that are the same show.
    static func apply(_ titles: [TrackedTitle], aliases: [String: [String]] = [:], to mirror: inout StremioLibraryMirror) -> Bool {
        var changed = false
        for title in titles where apply(title, aliases: aliases, to: &mirror) { changed = true }
        return changed
    }

    private static func apply(_ title: TrackedTitle, aliases: [String: [String]], to mirror: inout StremioLibraryMirror) -> Bool {
        guard let first = title.ids.first, !title.name.isEmpty else { return false }
        var id = first
        if let known = title.ids.first(where: { mirror.items[$0] != nil }) { id = known }
        else if let other = title.ids.lazy.flatMap({ aliases[$0] ?? [] }).first(where: { mirror.items[$0] != nil }) {
            // The show is here as anime, split by season; whole-show episode numbers would tick the wrong ones.
            guard title.isMovie else { return false }
            id = other
        }
        // An anime season kept under the whole show's id: its episode 1 is not the show's episode 1.
        let isFlat = title.animeIDs.contains(id)
        let numbersEpisodes = title.animeIDs.isEmpty || isFlat

        func cleared(_ key: String) -> Date { mirror.unticked?[key].map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast }
        let since = cleared(id)
        func counts(_ at: Date?) -> Bool { since == .distantPast || (at ?? .distantPast) > since }

        let old = mirror.items[id]
        var record = old ?? StremioLibraryItem(id: id, type: title.isMovie ? "movie" : "series", name: title.name, poster: title.poster,
                                               removed: true, temp: true, now: StremioDate.string(title.listedAt ?? title.lastAt ?? Date()))
        // Harbor's "movie" under a title kept as a series, or the other way round: not the same thing.
        guard old == nil || record.isSeries != title.isMovie else { return false }
        if record.poster == nil { record.poster = title.poster }
        var useful = old != nil

        // Watchlist
        if let listed = title.listedAt {
            let takenOff = mirror.declined?[id].map { Date(timeIntervalSince1970: $0 / 1000) } ?? (record.isDeleted ? record.modified ?? .distantFuture : .distantPast)
            if !record.isBookmarked, listed > takenOff {
                record.removed = false
                record.temp = false
                record.ctime = StremioDate.string(listed)
                useful = true
            }
        }

        // What was seen
        var ticked = mirror.watched[id] ?? []
        var pending: Set<String> = []
        var latest: (video: String, at: Date)?
        if title.isMovie {
            if title.isSeen, counts(title.seenAt) {
                record.state.timesWatched = max(1, record.state.timesWatched)
                useful = true
                latest = (id, title.seenAt ?? .distantPast)
            }
        } else if numbersEpisodes {
            let videos = mirror.videos[id]
            let known = Dictionary((videos ?? []).map { ([$0.season, $0.number], $0.id) }, uniquingKeysWith: { a, _ in a })
            for episode in title.episodes where counts(episode.at) {
                if isFlat, episode.season > 1 { continue }
                let video = known[[episode.season, episode.number]] ?? (isFlat ? "\(id):\(episode.number)" : "\(id):\(episode.season):\(episode.number)")
                if let off = mirror.unticked?[video], off / 1000 >= (episode.at ?? .distantPast).timeIntervalSince1970 { continue }
                if ticked.insert(video).inserted { pending.insert(video) }
                useful = true
                if let at = episode.at, episode.season > 0, at > latest?.at ?? .distantPast || at == latest?.at { latest = (video, at) }
            }
            if !pending.isEmpty, let videos {
                let listed = Set(videos.map(\.id))
                if let field = StremioWatchedBitfield.encode(ticked, videos: videos) { record.state.watched = field }
                pending.subtract(listed)
            }
        }

        // Where to go on
        var pause: (video: String, fraction: Double, at: Date)?
        if let p = title.pause, p.fraction >= 0.01, p.fraction < LibraryStore.finishedRatio, counts(p.at), numbersEpisodes || title.isMovie {
            if title.isMovie { pause = (id, p.fraction, p.at) }
            else if let season = p.season, let number = p.number, !isFlat || season <= 1 {
                let video = mirror.videos[id]?.first { $0.season == season && $0.number == number }?.id ?? (isFlat ? "\(id):\(number)" : "\(id):\(season):\(number)")
                pause = (video, p.fraction, p.at)
            }
        }
        if let l = latest, let p = pause, l.at >= p.at { pause = nil }
        // Cleared here since, or taken off Continue Watching.
        if let p = pause, max(mirror.unticked?[p.video] ?? 0, mirror.dismissed[id] ?? 0) / 1000 >= p.at.timeIntervalSince1970 { pause = nil }
        let here = max(record.state.lastWatchedDate ?? .distantPast, record.state.videoID.flatMap { mirror.resume[$0] }.map { Date(timeIntervalSince1970: $0.at) } ?? .distantPast)
        var point: (String, StremioResumePoint?)?
        if let p = pause {
            useful = true
            let same = (record.state.videoID ?? (title.isMovie ? id : "")) == p.video
            let saved = same ? record.state.ratio : nil
            if p.at > here.addingTimeInterval(old == nil ? 0 : echo), saved.map({ abs($0 - p.fraction) > 0.02 }) ?? true {
                let length = same && record.state.duration > 0 ? Double(record.state.duration) / 1000 : title.isMovie ? movieSeconds : episodeSeconds
                record.state.videoID = p.video
                record.state.duration = Int64(length * 1000)
                record.state.timeOffset = Int64(length * p.fraction * 1000)
                record.state.timeWatched = record.state.timeOffset
                record.state.flaggedWatched = 0
                record.state.lastWatched = StremioDate.string(p.at)
                point = (p.video, StremioResumePoint(position: length * p.fraction, duration: length, at: p.at.timeIntervalSince1970, isGuess: true))
            }
        } else if let l = latest, l.at > here.addingTimeInterval(old == nil ? 0 : echo) {
            record.state.videoID = l.video
            record.state.duration = 0
            record.state.timeOffset = 0
            record.state.timeWatched = 0
            record.state.flaggedWatched = 1
            if l.at > .distantPast { record.state.lastWatched = StremioDate.string(l.at) }
            point = (l.video, nil)
        } else if title.isMovie, title.isSeen, old == nil { record.state.flaggedWatched = 1; record.state.videoID = id }

        guard useful else { return false }
        let newTicks = ticked != (mirror.watched[id] ?? [])
        guard record != old || newTicks || point != nil else { return false }
        mirror.items[id] = record
        if newTicks { mirror.watched[id] = ticked }
        if !pending.isEmpty { mirror.pendingWatched[id, default: []].formUnion(pending) }
        if let (video, saved) = point { mirror.resume[video] = saved }
        return true
    }

    /// Shows that were last finished an episode of, whose episode lists are needed to say what comes next. Newest first.
    static func needsEpisodes(_ mirror: StremioLibraryMirror, within: TimeInterval, now: Date = Date()) -> [StremioLibraryItem] {
        mirror.items.values.filter { record in
            guard record.isSeries, !record.isDeleted, record.state.flaggedWatched > 0, let video = record.state.videoID, let at = record.state.lastWatchedDate,
                  now.timeIntervalSince(at) <= within else { return false }
            return mirror.videos[record.id].map { list in !list.contains { $0.id == video } } ?? true
        }.sorted { ($0.state.lastWatchedDate ?? .distantPast) > ($1.state.lastWatchedDate ?? .distantPast) }
    }
}

// MARK: - Reading the answers

extension TrackedTitle {
    /// A Trakt film or show. Trakt has no entries per anime season.
    init?(trakt node: JSONValue?, isMovie: Bool) {
        guard let node, let name = node["title"]?.string?.nilIfEmpty else { return nil }
        let ids = Self.catalog(node["ids"])
        guard !ids.isEmpty else { return nil }
        self.init(ids: ids, isMovie: isMovie, name: name, poster: Self.poster(ids.first))
    }

    static func trakt(watchlist: [JSONValue] = [], movies: [JSONValue] = [], shows: [JSONValue] = [], playback: [JSONValue] = []) -> [TrackedTitle] {
        var out = Gathering()
        for row in watchlist {
            let isMovie = row["type"]?.string == "movie"
            guard isMovie || row["type"]?.string == "show", var title = TrackedTitle(trakt: row[isMovie ? "movie" : "show"], isMovie: isMovie) else { continue }
            title.listedAt = StremioDate.parse(row["listed_at"]?.string) ?? .distantPast
            out.add(title)
        }
        for row in movies {
            guard var title = TrackedTitle(trakt: row["movie"], isMovie: true) else { continue }
            title.isSeen = true
            title.seenAt = StremioDate.parse(row["last_watched_at"]?.string)
            out.add(title)
        }
        for row in shows {
            guard var title = TrackedTitle(trakt: row["show"], isMovie: false) else { continue }
            title.episodes = episodes(row["seasons"], dateKey: "last_watched_at")
            out.add(title)
        }
        for row in playback {
            let episode = row["episode"].flatMap { $0.object == nil ? nil : $0 }, isMovie = episode == nil
            guard var title = TrackedTitle(trakt: row[isMovie ? "movie" : "show"], isMovie: isMovie), let at = StremioDate.parse(row["paused_at"]?.string),
                  let percent = row["progress"]?.double else { continue }
            if !isMovie, episode?["season"]?.int == nil || episode?["number"]?.int == nil { continue }
            title.pause = Pause(season: episode?["season"]?.int, number: episode?["number"]?.int, fraction: min(1, max(0, percent / 100)), at: at)
            out.add(title)
        }
        return out.titles
    }

    /// The answer of Simkl's `/sync/all-items`, and its paused playbacks.
    static func simkl(_ data: JSONValue, playback: [JSONValue] = []) -> [TrackedTitle] {
        var out = Gathering()
        func add(_ rows: [JSONValue]?, _ node: String, anime: Bool) {
            for row in rows ?? [] {
                let isMovie = node == "movie" || row["anime_type"]?.string == "movie"
                guard var title = TrackedTitle(simkl: row[node], isMovie: isMovie, isAnime: anime) else { continue }
                let status = row["status"]?.string, last = StremioDate.parse(row["last_watched_at"]?.string)
                if status == "plantowatch" { title.listedAt = StremioDate.parse(row["added_to_watchlist_at"]?.string) ?? .distantPast }
                if isMovie, status == "completed" || last != nil && status != "plantowatch" {
                    title.isSeen = true
                    title.seenAt = last
                }
                if !isMovie { title.episodes = episodes(row["seasons"], dateKey: "watched_at") }
                guard title.listedAt != nil || title.isSeen || !title.episodes.isEmpty else { continue }
                // Without times per episode the last one seen still has one.
                if let last, !title.episodes.isEmpty, title.episodes.allSatisfy({ $0.at == nil }) { title.episodes[title.episodes.count - 1].at = last }
                out.add(title)
            }
        }
        add(data["movies"]?.array, "movie", anime: false)
        add(data["shows"]?.array, "show", anime: false)
        add(data["anime"]?.array, "show", anime: true)
        for row in playback {
            let episode = row["episode"].flatMap { $0.object == nil ? nil : $0 }, anime = row["anime"]?.object != nil
            let node = episode == nil && row["movie"]?.object != nil ? row["movie"] : row["show"]?.object != nil ? row["show"] : row["anime"]
            let isMovie = episode == nil
            guard var title = TrackedTitle(simkl: node, isMovie: isMovie, isAnime: anime), let at = StremioDate.parse((row["paused_at"] ?? row["watched_at"])?.string),
                  let percent = row["progress"]?.double else { continue }
            let number = (episode?["number"] ?? episode?["episode"])?.int
            if !isMovie, number == nil { continue }
            title.pause = Pause(season: isMovie ? nil : episode?["season"]?.int ?? 1, number: number, fraction: min(1, max(0, percent / 100)), at: at)
            out.add(title)
        }
        return out.titles
    }

    private init?(simkl node: JSONValue?, isMovie: Bool, isAnime: Bool) {
        guard let node, let name = node["title"]?.string?.nilIfEmpty else { return nil }
        let catalog = Self.catalog(node["ids"])
        let own = !isAnime ? [] : ["kitsu", "mal", "anilist", "anidb"].compactMap { name in node["ids"]?[name]?.int.flatMap { $0 > 0 ? "\(name):\($0)" : nil } }
        let ids = isMovie ? catalog + own : own + catalog
        guard !ids.isEmpty else { return nil }
        self.init(ids: ids, animeIDs: own, isMovie: isMovie, name: name, poster: node["poster"]?.string?.nilIfEmpty.map { "https://simkl.in/posters/\($0)_m.jpg" })
    }

    private static func catalog(_ ids: JSONValue?) -> [String] {
        let imdb = ids?["imdb"]?.string.flatMap { $0.range(of: #"^tt\d+$"#, options: .regularExpression) != nil ? $0 : nil }
        let tmdb = ids?["tmdb"]?.int.flatMap { $0 > 0 ? "tmdb:\($0)" : nil }
        return [imdb, tmdb].compactMap { $0 }
    }
    private static func poster(_ id: String?) -> String? {
        id.flatMap { $0.hasPrefix("tt") ? "https://images.metahub.space/poster/medium/\($0)/img" : nil }
    }
    private static func episodes(_ seasons: JSONValue?, dateKey: String) -> [Episode] {
        (seasons?.array ?? []).flatMap { season -> [Episode] in
            guard let s = season["number"]?.int else { return [] }
            return (season["episodes"]?.array ?? []).compactMap { e in
                e["number"]?.int.map { Episode(season: s, number: $0, at: StremioDate.parse(e[dateKey]?.string)) }
            }
        }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    }

    /// Titles by id, so that a film that is both planned and paused is one.
    struct Gathering {
        private(set) var titles: [TrackedTitle] = []
        private var at: [String: Int] = [:]
        init(_ titles: [TrackedTitle] = []) { for title in titles { add(title) } }
        private static func keys(_ title: TrackedTitle) -> [String] {
            // "tmdb:5" is one film and another show. Seasons of an anime share the show's ids, so those have keys of their own.
            (title.animeIDs.isEmpty ? title.ids : title.animeIDs).map { (title.isMovie ? "m|" : "s|") + $0 }
        }
        mutating func add(_ title: TrackedTitle) {
            let keys = Self.keys(title)
            let index: Int
            if let held = keys.compactMap({ at[$0] }).first { index = held; titles[held].add(title) } else { index = titles.count; titles.append(title) }
            for key in keys { at[key] = index }
        }
        /// Takes newer facts in place of what was known, as a tracker's "changed since" answer gives them.
        mutating func replace(_ title: TrackedTitle) {
            let keys = Self.keys(title)
            if let held = keys.compactMap({ at[$0] }).first { titles[held] = title; for key in keys { at[key] = held } } else { add(title) }
        }
    }
}
