import Foundation

struct AnimeTitles: Codable, Hashable {
    /// The title the page shows (English when Kitsu has one).
    var display: String
    var english: String?
    var romaji: String?
    var native: String?
    var alternatives: [String] = []
}

/// Provider coordinates of one episode, beyond what `Episode` carries. Keyed by `Episode.id` in `AnimeDetail.episodeInfo`.
struct AnimeEpisodeInfo: Codable, Hashable {
    /// Number within its own Kitsu entry (the "5" of "kitsu:123:5").
    var number: Int
    var kitsuEpisodeID: Int?
    var absoluteNumber: Int?
    /// The show's IMDb id and the season/episode the episode has there, for addons that only take tt ids.
    var imdbID: String?
    var imdbSeason: Int?
    var imdbEpisode: Int?
    var tvdbEpisodeID: Int?
    var isFiller = false
    /// A second still to try when the first fails to load.
    var thumbnailFallback: URL?

    /// "tt1234567:1:5", when the episode is mapped to IMDb.
    var imdbStreamID: String? {
        guard let imdbID, imdbID.hasPrefix("tt"), let imdbSeason, let imdbEpisode else { return nil }
        return "\(imdbID):\(imdbSeason):\(imdbEpisode)"
    }
}

struct AnimeRelatedEntry: Codable, Hashable, Identifiable {
    /// Kitsu's role: "sequel", "prequel", "parent_story", "side_story", "spinoff", "alternative_version", "other", …
    var role: String
    var item: MediaItem
    var id: String { item.id }

    var roleLabel: String { role.replacingOccurrences(of: "_", with: " ").capitalized }
}

/// One entry of the franchise the title belongs to (its seasons, films and specials), oldest first.
struct AnimeFranchiseEntry: Codable, Hashable, Identifiable {
    var item: MediaItem
    var startDate: String?
    var episodeCount: Int?
    /// "TV", "movie", "OVA", "ONA", "special", …
    var subtype: String?
    var isCurrent: Bool
    var isUpcoming: Bool
    /// "S1", "S2", … for seasons and "MOV" for films, OVAs and one-off specials.
    var tag: String = ""
    var seasonNumber: Int?
    var id: String { item.id }

    /// Films, short side entries and single-episode specials sit outside the season count.
    var isExtra: Bool {
        if item.isAnimeMovie { return true }
        let sub = (subtype ?? "").lowercased()
        if sub == "ona", (episodeCount ?? 0) > 1 { return false }
        if ["ona", "ova", "special", "music", "one_shot"].contains(sub) { return true }
        return (episodeCount ?? 0) == 1 && !(isCurrent || isUpcoming)
    }
}

/// A legal streaming service that carries the title, as a chip.
struct AnimeStreamingService: Codable, Hashable, Identifiable {
    var name: String
    var url: String
    var subtitles: [String]
    var dubs: [String]
    /// "#F47521"
    var brandColorHex: String
    var textColorHex: String?
    var id: String { name }

    init(name: String, url: String, subtitles: [String], dubs: [String]) {
        self.name = name; self.url = url; self.subtitles = subtitles; self.dubs = dubs
        let k = name.lowercased()
        let brand: (String, String?)
        if k.contains("crunchyroll") { brand = ("#F47521", nil) }
        else if k.contains("funimation") { brand = ("#5B0BB5", "#ffffff") }
        else if k.contains("netflix") { brand = ("#E50914", nil) }
        else if k.contains("hulu") { brand = ("#1CE783", nil) }
        else if k.contains("hidive") { brand = ("#00AEEF", nil) }
        else if k.contains("amazon") || k.contains("prime") { brand = ("#00A8E1", nil) }
        else if k.contains("disney") { brand = ("#0E47A1", nil) }
        else if k.contains("youtube") { brand = ("#FF0000", "#ffffff") }
        else if k.contains("vrv") { brand = ("#FFE800", "#000000") }
        else if k.contains("tubi") { brand = ("#FA382F", "#ffffff") }
        else if k.contains("hoopla") { brand = ("#005DAA", "#ffffff") }
        else if k.contains("kanopy") { brand = ("#000000", "#ffffff") }
        else if k.contains("apple") { brand = ("#FFFFFF", nil) }
        else if k.contains("max") { brand = ("#9B6CFF", nil) }
        else { brand = ("#a4906a", nil) }
        brandColorHex = brand.0; textColorHex = brand.1
    }
}

/// Everything the anime detail page shows.
struct AnimeDetail: Hashable {
    /// The hydrated title: id "kitsu:<id>", poster, backdrop, logo, overview, rating and every known id.
    var item: MediaItem
    /// The Kitsu entry the page is about. A one-off special opens its parent TV series, so this can differ from `requestedKitsuID`.
    var kitsuID: Int
    var requestedKitsuID: Int
    var ids: AnimeIDs
    var titles: AnimeTitles
    var synopsis: String
    /// "TV", "Movie", "OVA", "ONA", "Special", "Music"
    var format: String?
    var isMovie: Bool
    /// "Currently Airing", "Finished Airing", "Upcoming", "TBA", "Unreleased"
    var status: String
    /// "Spring 2024"
    var season: String?
    var year: Int?
    var startDate: Date?
    var endDate: Date?
    var episodeCount: Int?
    var episodeLength: Int?
    var studios: [String]
    var genres: [String]
    /// Kitsu's community rating, 0…10.
    var kitsuRating: Double?
    var kitsuPopularityRank: Int?
    /// MyAnimeList score, rank and popularity, when the entry maps to MAL.
    var mal: JikanScore?
    /// "PG", "R", … and the guide text ("Teens 13 or older").
    var ageRating: String?
    var ageRatingGuide: String?
    /// "Manga", "Light Novel", "Original", …
    var source: String?
    var trailerYouTubeID: String?
    /// Episodes in play order. `Episode.id` is the id sent to stream addons ("kitsu:<entry>:<episode>"). Empty for a film.
    var episodes: [Episode]
    var episodeInfo: [String: AnimeEpisodeInfo]
    var nextAiringEpisode: Int?
    var nextAiring: Date?
    var characters: [AnimeCharacter]
    /// Directly related entries with their role.
    var related: [AnimeRelatedEntry]
    /// The whole franchise in release order (sequels, prequels, films, side stories), the current entry flagged.
    var franchise: [AnimeFranchiseEntry]
    /// "More like this" (up to 14) and "You might like" (the next 14).
    var recommendations: [MediaItem]
    var similar: [MediaItem]
    var streaming: [AnimeStreamingService]
    /// Award wins, best badge first.
    var awards: [AnimeAwardWin]
    /// Extra backdrops for a gallery, the hero backdrop first.
    var backdrops: [URL]

    /// The id to request streams with for a film ("kitsu:<id>"); episodes carry their own.
    var movieStreamID: String { "kitsu:\(kitsuID)" }
    /// "movie" for a film, "series" otherwise.
    var streamType: String { isMovie ? "movie" : "series" }
    var topAward: AnimeAwardWin? { awards.first }

    /// The ids to try for one episode, best first: the Kitsu id, then the IMDb form for addons that only index tt ids.
    func streamIDs(for episode: Episode) -> [String] {
        [episode.id] + [episodeInfo[episode.id]?.imdbStreamID].compactMap { $0 }
    }

    /// Franchise entries that count as seasons, and the rest (films, OVAs, specials).
    var seasons: [AnimeFranchiseEntry] { franchise.filter { !$0.isExtra } }
    var extras: [AnimeFranchiseEntry] { franchise.filter(\.isExtra) }
}
