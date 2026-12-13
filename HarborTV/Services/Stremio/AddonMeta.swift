import Foundation

/// A full Stremio meta: the title plus everything the protocol attaches to it.
struct AddonMeta: Hashable {
    struct Link: Codable, Hashable {
        var name: String
        /// "Cast", "Directors", "Writers", "Genres", "imdb", "share"…
        var category: String
        var url: String
    }
    struct Trailer: Codable, Hashable {
        var youtubeID: String
        var title: String?
    }

    var item: MediaItem
    /// Play order: seasons ascending with specials (season 0) last.
    var episodes: [Episode] = []
    var cast: [String] = []
    var directors: [String] = []
    var writers: [String] = []
    var links: [Link] = []
    var trailers: [Trailer] = []
    var country: String?
    var awards: String?
    var originalLanguage: String?
    /// The video a single-video title plays (`behaviorHints.defaultVideoId`).
    var defaultVideoID: String?
    /// Alternative titles from the same record, for stream matching.
    var alternateTitles: [String] = []

    var seasons: [Int] {
        var seen = Set<Int>()
        return episodes.map(\.season).filter { seen.insert($0).inserted }
    }
}

/// Search results of one catalog.
struct AddonSearchGroup: Identifiable, Hashable {
    var addon: InstalledAddon
    var catalog: AddonCatalog
    var items: [MediaItem]
    var id: String { "\(addon.transportUrl)|\(catalog.type)|\(catalog.id)" }
    var title: String { catalog.name?.nilIfEmpty.map { "\(addon.manifest.name) · \($0)" } ?? addon.manifest.name }
}

/// Turns the loosely typed JSON addons send into Harbor's models.
enum StremioMetaMapping {
    static func url(_ value: JSONValue?) -> URL? {
        guard var text = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        guard text.lowercased().hasPrefix("http") else { return nil }
        return URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap { URL(string: $0) }
    }

    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    private static let dayOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func date(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if case .number(let n) = value { return n > 0 ? Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) : nil }
        guard let text = value.string?.nilIfEmpty else { return nil }
        return isoFraction.date(from: text) ?? isoPlain.date(from: text) ?? dayOnly.date(from: String(text.prefix(10)))
    }

    /// "148 min", "2h 28min", "2:28:00" or a bare number of minutes.
    static func runtimeMinutes(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        if case .number(let n) = value { return n > 0 ? Int(n) : nil }
        guard let text = value.string?.lowercased().nilIfEmpty else { return nil }
        let clock = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if text.contains(":"), clock.count >= 2 { return clock[0] * 60 + clock[1] }
        var hours = 0, minutes = 0, matched = false
        if let h = text.range(of: #"(\d+)\s*h"#, options: .regularExpression) {
            hours = Int(text[h].filter(\.isNumber)) ?? 0; matched = true
        }
        if let m = text.range(of: #"(\d+)\s*m"#, options: .regularExpression) {
            minutes = Int(text[m].filter(\.isNumber)) ?? 0; matched = true
        }
        if !matched, let first = text.range(of: #"\d+"#, options: .regularExpression) { minutes = Int(text[first]) ?? 0 }
        let total = hours * 60 + minutes
        return total > 0 ? total : nil
    }

    private static func year(_ texts: [String?]) -> Int? {
        for text in texts {
            guard let text, let range = text.range(of: #"(19|20)\d{2}"#, options: .regularExpression) else { continue }
            return Int(text[range])
        }
        return nil
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        if let list = value?.array { return list.compactMap { $0.string?.nilIfEmpty } }
        if let single = value?.string?.nilIfEmpty { return single.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        return []
    }

    /// Maps a meta preview (a catalog entry) or a full meta to a `MediaItem`. `fallbackType` is the catalog's type.
    static func item(_ meta: JSONValue, fallbackType: String, sourceAddon: String?) -> MediaItem? {
        guard let rawID = meta["id"]?.string?.nilIfEmpty else { return nil }
        let name = meta["name"]?.string?.nilIfEmpty ?? meta["title"]?.string?.nilIfEmpty
        guard let title = name else { return nil }
        let typeText = meta["type"]?.string?.nilIfEmpty ?? fallbackType
        var type = MediaType(stremio: typeText)
        let animeID = ["kitsu:", "mal:", "anilist:", "anidb:"].contains { rawID.hasPrefix($0) }
        if animeID, type == .series || type == .other { type = .anime }

        let imdb = [meta["imdb_id"]?.string, meta["_imdbId"]?.string].compactMap { $0 }.first { $0.hasPrefix("tt") }
            ?? (rawID.hasPrefix("tt") ? String(rawID.split(separator: ":")[0]) : nil)
        var tmdb = meta["moviedb_id"]?.int ?? meta["_tmdbId"]?.int
        if tmdb == nil, rawID.hasPrefix("tmdb:") { tmdb = rawID.split(separator: ":").last.flatMap { Int($0) } }

        let releaseInfo: String? = {
            guard let value = meta["releaseInfo"] else { return nil }
            return value.string?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        }()
        let released = date(meta["released"]) ?? date(meta["releaseDate"])
        let explicitYear = meta["year"]?.string
        let rating = meta["imdbRating"]?.double.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
        var genres = strings(meta["genres"])
        if genres.isEmpty { genres = strings(meta["genre"]) }
        if genres.isEmpty, let links = meta["links"]?.array {
            genres = links.filter { $0["category"]?.string == "Genres" }.compactMap { $0["name"]?.string?.nilIfEmpty }
        }

        var item = MediaItem(
            id: rawID, type: type, title: title,
            poster: url(meta["poster"]), backdrop: url(meta["background"]), logo: url(meta["logo"]),
            overview: (meta["description"]?.string ?? meta["overview"]?.string)?.nilIfEmpty,
            year: year([releaseInfo, explicitYear]) ?? released.map { Calendar(identifier: .gregorian).component(.year, from: $0) },
            releaseInfo: releaseInfo ?? explicitYear, releaseDate: released, rating: rating, genres: genres,
            runtimeMinutes: runtimeMinutes(meta["runtime"]),
            certification: meta["certification"]?.string?.nilIfEmpty,
            imdbID: imdb, tmdbID: tmdb, sourceAddon: sourceAddon)
        if let mal = meta["malId"]?.int ?? meta["mal_id"]?.int { item.malID = mal }
        if let kitsu = meta["kitsu_id"]?.int { item.kitsuID = kitsu }
        return item
    }

    /// An addon may list each episode of a show as its own catalog entry; show the series once instead.
    static func collapseEpisodeEntries(_ items: [MediaItem]) -> [MediaItem] {
        func baseID(_ item: MediaItem) -> String {
            guard item.type.isEpisodic else { return item.id }
            return item.id.replacingOccurrences(of: #":\d+:\d+$"#, with: "", options: .regularExpression)
        }
        var counts: [String: Int] = [:]
        for item in items { counts[baseID(item), default: 0] += 1 }
        guard counts.values.contains(where: { $0 > 1 }) else { return items }
        var seen = Set<String>(), out: [MediaItem] = []
        for item in items {
            let base = baseID(item)
            if (counts[base] ?? 0) < 2 { out.append(item); continue }
            guard seen.insert(base).inserted else { continue }
            var copy = item
            copy.id = base
            out.append(copy)
        }
        return out
    }

    static func episodes(_ videos: [JSONValue], metaID: String) -> [Episode] {
        var out: [Episode] = []
        var seen = Set<String>()
        for (index, video) in videos.enumerated() {
            let season = video["season"]?.int ?? 1
            let number = video["episode"]?.int ?? video["number"]?.int ?? index + 1
            let id = video["id"]?.string?.nilIfEmpty ?? "\(metaID):\(season):\(number)"
            guard seen.insert(id).inserted else { continue }
            let title = (video["title"]?.string ?? video["name"]?.string)?.nilIfEmpty ?? "Episode \(number)"
            out.append(Episode(
                id: id, title: title, season: season, number: number,
                overview: (video["overview"]?.string ?? video["description"]?.string)?.nilIfEmpty,
                thumbnail: url(video["thumbnail"]),
                released: date(video["released"]) ?? date(video["firstAired"]),
                runtimeMinutes: runtimeMinutes(video["runtime"]),
                rating: video["rating"]?.double.flatMap { $0 > 0 ? $0 : nil }))
        }
        return out.sorted { a, b in
            let sa = a.season == 0 ? Int.max : a.season, sb = b.season == 0 ? Int.max : b.season
            if sa != sb { return sa < sb }
            if a.number != b.number { return a.number < b.number }
            return (a.released ?? .distantPast) < (b.released ?? .distantPast)
        }
    }

    static func meta(_ raw: JSONValue, fallbackType: String, sourceAddon: String?) -> AddonMeta? {
        guard let item = item(raw, fallbackType: fallbackType, sourceAddon: sourceAddon) else { return nil }
        var meta = AddonMeta(item: item)
        meta.episodes = episodes(raw["videos"]?.array ?? [], metaID: item.id)
        meta.links = (raw["links"]?.array ?? []).compactMap { link in
            guard let name = link["name"]?.string?.nilIfEmpty, let category = link["category"]?.string, let url = link["url"]?.string else { return nil }
            return AddonMeta.Link(name: name, category: category, url: url)
        }
        func linked(_ category: String) -> [String] { meta.links.filter { $0.category == category }.map(\.name) }
        meta.cast = strings(raw["cast"])
        if meta.cast.isEmpty { meta.cast = linked("Cast") }
        meta.directors = strings(raw["director"])
        if meta.directors.isEmpty { meta.directors = linked("Directors") }
        meta.writers = strings(raw["writer"])
        if meta.writers.isEmpty { meta.writers = linked("Writers") }

        var trailers: [AddonMeta.Trailer] = (raw["trailerStreams"]?.array ?? []).compactMap { entry in
            entry["ytId"]?.string?.nilIfEmpty.map { AddonMeta.Trailer(youtubeID: $0, title: entry["title"]?.string?.nilIfEmpty) }
        }
        for entry in raw["trailers"]?.array ?? [] {
            guard let source = entry["source"]?.string?.nilIfEmpty, !trailers.contains(where: { $0.youtubeID == source }) else { continue }
            trailers.append(AddonMeta.Trailer(youtubeID: source, title: entry["type"]?.string?.nilIfEmpty))
        }
        meta.trailers = trailers
        meta.country = raw["country"]?.string?.nilIfEmpty
        meta.awards = raw["awards"]?.string?.nilIfEmpty
        meta.originalLanguage = (raw["originalLanguage"]?.string ?? raw["language"]?.string)?.nilIfEmpty
        meta.defaultVideoID = raw["behaviorHints"]?["defaultVideoId"]?.string?.nilIfEmpty
        meta.alternateTitles = strings(raw["alternateTitles"]) + strings(raw["aliases"])
        return meta
    }
}
