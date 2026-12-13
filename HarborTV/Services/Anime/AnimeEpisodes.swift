import Foundation

/// An episode while it is being assembled from the Kitsu addon, Kitsu, AniZip and MAL.
struct AnimeEpisodeDraft {
    var kitsuEpisodeID: Int?
    var number: Int
    var seasonNumber: Int
    var title: String
    var synopsis: String
    var thumbnail: URL?
    var thumbnailFallback: URL?
    var airdate: String?
    var length: Int?
    var streamID: String?
    var imdbID: String?
    var imdbSeason: Int?
    var imdbEpisode: Int?
    var filler = false
    var absoluteNumber: Int?
    var tvdbEpisodeID: Int?
    var rating: Double?
}

enum AnimeEpisodeBuilder {
    private static let episodeWords = [
        "episode", "ep", "الحلقة", "الحلقه", "حلقة", "حلقه", "قسمت", "اپیزود", "اپيسود", "قسط", "серия", "эпизод", "серія", "епізод",
        "епизод", "епизода", "серыя", "эпізод", "επεισόδιο", "एपिसोड", "भाग", "ตอน", "פרק", "פּרק", "에피소드", "episodio", "capítulo",
        "capitulo", "cap", "épisode", "folge", "puntata", "bölüm", "bolum", "odcinek", "aflevering", "avsnitt", "tập",
    ]
    private static let numberOnly = try! NSRegularExpression(pattern: #"^\d+[\s.,-]*$"#)
    private static let cjkNumber = try! NSRegularExpression(pattern: #"^(?:第\s*\d+\s*[話话集]|\d+\s*화)$"#)
    private static let placeholder = try! NSRegularExpression(pattern: #"^(?:tba|tbd|to be announced|to be determined)$"#, options: [.caseInsensitive])

    /// "Episode 12", "第12話", "12" and the like: a provider's stand-in for a title it does not have.
    static func isGenericName(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return true }
        if numberOnly.matches(t) || cjkNumber.matches(t) { return true }
        let lower = t.lowercased()
        let strip = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—:.,()[]'\"،"))
        for word in episodeWords {
            guard let range = lower.range(of: word) else { continue }
            let rest = lower.replacingCharacters(in: range, with: "").unicodeScalars.filter { !strip.contains($0) }
            if rest.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) { return true }
        }
        return false
    }

    private static func isRealTitle(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && !placeholder.matches(t) && !isGenericName(t)
    }

    /// The addon's video list decides which episodes exist and what their stream ids are; Kitsu fills in ids, lengths and dates.
    static func build(addon: AnimeKitsuAddonMeta?, kitsu: [KitsuEpisodeRecord]) -> [AnimeEpisodeDraft] {
        guard let addon, !addon.videos.isEmpty else {
            return kitsu.map {
                AnimeEpisodeDraft(kitsuEpisodeID: $0.id, number: $0.number, seasonNumber: $0.seasonNumber, title: $0.title,
                                  synopsis: $0.synopsis, thumbnail: $0.thumbnail, airdate: $0.airdate, length: $0.length)
            }
        }
        // The addon stamps every video of a season with the season's start date. When they all share one instant
        // it would mark unaired episodes as aired, so Kitsu's per-episode date is used instead.
        let released = addon.videos.map(\.released)
        let shared = released.count > 1 && released[0] != nil && released.allSatisfy { $0 == released[0] }
        let byNumber = Dictionary(kitsu.map { ($0.number, $0) }, uniquingKeysWith: { _, last in last })
        return addon.videos.map { video in
            let k = byNumber[video.episode]
            return AnimeEpisodeDraft(
                kitsuEpisodeID: k?.id, number: video.episode, seasonNumber: video.season ?? 1,
                title: video.title ?? k?.title ?? "Episode \(video.episode)", synopsis: video.overview ?? k?.synopsis ?? "",
                thumbnail: video.thumbnail ?? k?.thumbnail, airdate: shared ? k?.airdate : (video.released ?? k?.airdate),
                length: k?.length, streamID: video.id, imdbID: video.imdbID, imdbSeason: video.imdbSeason, imdbEpisode: video.imdbEpisode)
        }
    }

    // Hunter x Hunter (2011): AniZip keys 59-78 carry the right titles but another arc's identity
    // (absolute 117-136, its stills, dates and TVDB ids), which must not be copied onto those episodes.
    private static func isHunterXHunter2011(_ ids: AniZipIDs?) -> Bool {
        guard let ids else { return false }
        return ids.kitsu == 6448 || ids.mal == 11061 || ids.anilist == 11061 || ids.anidb == 8550 || ids.tvdb == 252322
            || ids.imdb == "tt2098220" || ids.tmdb == 46298
    }

    /// Adds AniZip's stills, air dates, runtimes, filler flags, ratings and TVDB/IMDb coordinates.
    /// `language` is the metadata language; anything but English also accepts a title in that language.
    static func merge(_ episodes: inout [AnimeEpisodeDraft], aniZip: AniZipMapping?, language: String) {
        guard let records = aniZip?.episodes else { return }
        let base = language.split(separator: "-").first.map { $0.lowercased() } ?? ""
        let localized = !base.isEmpty && base != "en"
        let seriesIMDb = aniZip?.mappings?.imdb
        // A corrupt mapping can repeat one TVDB id or absolute number on two keys; an id already owned is never applied twice.
        var tvdbOwned: [Int: Int] = [:]
        var absoluteOwned: [Int: Int] = [:]
        for episode in episodes {
            if let id = episode.tvdbEpisodeID { tvdbOwned[id, default: 0] += 1 }
            if let n = episode.absoluteNumber { absoluteOwned[n, default: 0] += 1 }
        }
        let guardHxH = isHunterXHunter2011(aniZip?.mappings)
        for index in episodes.indices {
            var ep = episodes[index]
            defer { episodes[index] = ep }
            guard let az = records[String(ep.number)] else { continue }
            let english = az.englishTitle
            if localized, let map = az.titleMap, let own = map[language] ?? map[base], !isGenericName(own) {
                ep.title = own
            } else if localized {
                if let english, !isGenericName(english) { ep.title = english }
            } else if let english, !isGenericName(english), ep.title.isEmpty || ep.title == "Episode \(ep.number)" {
                // English target: romaji or Japanese must not fill the row, so MAL can still supply an English name.
                ep.title = english
            }
            if let overview = az.overview?.nilIfEmpty, ep.synopsis.isEmpty, !localized { ep.synopsis = overview }
            if guardHxH, let absolute = az.absoluteEpisodeNumber, absolute != ep.number {
                if let runtime = az.runtime, runtime > 0, ep.length == nil { ep.length = runtime }
                if az.filler == true { ep.filler = true }
                continue
            }
            if let image = az.image.flatMap({ URL(string: $0) }) {
                if let current = ep.thumbnail, current != image, ep.thumbnailFallback == nil { ep.thumbnailFallback = current }
                ep.thumbnail = image
            }
            if let aired = az.airDay { ep.airdate = aired }
            if let runtime = az.runtime, runtime > 0, ep.length == nil { ep.length = runtime }
            if az.filler == true { ep.filler = true }
            // A same-season mismatch means this record belongs to another episode (a shifted mapping);
            // season-0 records never apply to regular episodes.
            let epSeason = ep.imdbSeason ?? ep.seasonNumber
            let epNumber = ep.imdbEpisode ?? ep.number
            var shifted = false
            if let azSeason = az.seasonNumber {
                if azSeason == 0, epSeason >= 1 { shifted = true }
                if azSeason >= 1, azSeason == epSeason, let azNumber = az.episodeNumber, azNumber != epNumber { shifted = true }
            }
            var applyIDs = !shifted
            if applyIDs, let tvdb = az.tvdbId, tvdb > 0, (tvdbOwned[tvdb] ?? 0) > (ep.tvdbEpisodeID == tvdb ? 1 : 0) { applyIDs = false }
            if applyIDs, let absolute = az.absoluteEpisodeNumber, absolute > 0,
               (absoluteOwned[absolute] ?? 0) > (ep.absoluteNumber == absolute ? 1 : 0) { applyIDs = false }
            if applyIDs {
                if let absolute = az.absoluteEpisodeNumber, absolute > 0 { ep.absoluteNumber = absolute; absoluteOwned[absolute, default: 0] += 1 }
                if let tvdb = az.tvdbId, tvdb > 0 { ep.tvdbEpisodeID = tvdb; tvdbOwned[tvdb, default: 0] += 1 }
            }
            if ep.rating == nil, let rating = az.rating.flatMap(Double.init), rating > 0 { ep.rating = rating }
            if let azSeason = az.seasonNumber, azSeason >= 0, let azNumber = az.episodeNumber {
                if let seriesIMDb { ep.imdbID = seriesIMDb }
                if !shifted {
                    if ep.imdbSeason == nil { ep.imdbSeason = azSeason }
                    if ep.imdbEpisode == nil { ep.imdbEpisode = azNumber }
                }
            }
        }
    }

    /// Stills from metahub for episodes mapped to IMDb, as the fallback image.
    static func addIMDbStills(_ episodes: inout [AnimeEpisodeDraft], seriesIMDb: String?) {
        guard let seriesIMDb, seriesIMDb.hasPrefix("tt") else { return }
        for index in episodes.indices where episodes[index].thumbnailFallback == nil {
            let ep = episodes[index]
            let season = ep.imdbSeason ?? 1
            let number = ep.imdbEpisode ?? ep.absoluteNumber ?? ep.number
            episodes[index].thumbnailFallback = URL(string: "https://episodes.metahub.space/\(seriesIMDb)/\(season)/\(number)/w780.jpg")
        }
    }

    static func hasUnnamed(_ episodes: [AnimeEpisodeDraft]) -> Bool { episodes.contains { !isRealTitle($0.title) } }

    /// Last resort: MAL names episodes the other providers leave unnamed. A title that is already real is never replaced.
    static func applyMALTitles(_ episodes: inout [AnimeEpisodeDraft], titles: [JikanEpisodeTitle]?, language: String) {
        guard let titles, !titles.isEmpty else { return }
        let byNumber = Dictionary(titles.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let japanese = language.lowercased().hasPrefix("ja")
        for index in episodes.indices where !isRealTitle(episodes[index].title) {
            guard let mal = byNumber[episodes[index].number] else { continue }
            let candidates = japanese ? [mal.japanese, mal.title, mal.romaji] : [mal.title, mal.romaji, mal.japanese]
            if let name = candidates.compactMap({ $0 }).first(where: isRealTitle) { episodes[index].title = name }
        }
    }

    /// The finished rows: `Episode.id` is the addon's video id when it has one, else "kitsu:<entry>:<number>".
    static func finish(_ drafts: [AnimeEpisodeDraft], kitsuID: Int) -> (episodes: [Episode], info: [String: AnimeEpisodeInfo]) {
        var episodes: [Episode] = []
        var info: [String: AnimeEpisodeInfo] = [:]
        for draft in drafts {
            let id = draft.streamID ?? "kitsu:\(kitsuID):\(draft.number)"
            guard info[id] == nil else { continue }
            episodes.append(Episode(id: id, title: draft.title, season: draft.seasonNumber, number: draft.number,
                                    overview: draft.synopsis.nilIfEmpty, thumbnail: draft.thumbnail ?? draft.thumbnailFallback,
                                    released: AnimeText.date(draft.airdate), runtimeMinutes: draft.length, rating: draft.rating))
            info[id] = AnimeEpisodeInfo(number: draft.number, kitsuEpisodeID: draft.kitsuEpisodeID, absoluteNumber: draft.absoluteNumber,
                                        imdbID: draft.imdbID, imdbSeason: draft.imdbSeason, imdbEpisode: draft.imdbEpisode,
                                        tvdbEpisodeID: draft.tvdbEpisodeID, isFiller: draft.filler,
                                        thumbnailFallback: draft.thumbnail == nil ? nil : draft.thumbnailFallback)
        }
        return (episodes, info)
    }
}
