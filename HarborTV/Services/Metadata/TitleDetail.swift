import Foundation

/// Everything the detail page shows for one title, from whichever sources were available.
struct TitleDetail: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// TMDB (the user has a key), completed with Cinemeta's episode ids.
        case tmdb
        /// Cinemeta only.
        case cinemeta
        /// Neither source knows the id; this is the card's own data.
        case item
    }

    struct Season: Codable, Hashable, Identifiable, Sendable {
        var number: Int
        var name: String
        var overview: String?
        var poster: URL?
        var episodeCount: Int
        var airDate: Date?
        var id: Int { number }
        var isSpecials: Bool { number == 0 }
    }

    struct Trailer: Codable, Hashable, Identifiable, Sendable {
        /// YouTube video id.
        var key: String
        var name: String
        /// "Trailer", "Teaser", "Featurette", …
        var type: String
        var publishedAt: Date?
        var id: String { key }
        var thumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(key)/hqdefault.jpg") }
        var watchURL: URL? { URL(string: "https://www.youtube.com/watch?v=\(key)") }
    }

    struct Gallery: Codable, Hashable, Sendable {
        var backdrops: [URL] = []
        var posters: [URL] = []
        var logos: [URL] = []
        var isEmpty: Bool { backdrops.isEmpty && posters.isEmpty && logos.isEmpty }
    }

    /// An episode about to air or last aired.
    struct AiringEpisode: Codable, Hashable, Sendable {
        var season: Int
        var number: Int
        var name: String?
        var airDate: Date?
    }

    struct Release: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable { case cinema, digital }
        var kind: Kind
        var date: Date
        var country: String
    }

    /// Fully hydrated: backdrop, logo, overview, genres, runtime, certification and both ids when they exist.
    var item: MediaItem
    var source: Source
    /// "movie" or "tv" on TMDB; nil when TMDB was not involved.
    var tmdbKind: TMDBKind?
    var tvdbID: Int?

    var originalTitle: String?
    var tagline: String?
    /// TMDB's status: "Released", "Returning Series", "Ended", "Canceled", "In Production", …
    var status: String?
    var originalLanguage: String?
    var spokenLanguages: [String] = []
    var countries: [String] = []
    var homepage: URL?
    var budget: Int?
    var revenue: Int?
    var releases: [Release] = []

    /// Regular seasons in order, specials (season 0) last.
    var seasons: [Season] = []
    /// Episodes already known (Cinemeta's full list). Use `MetadataService.episodes(for:season:)` for a season's
    /// complete, enriched list.
    var episodes: [Episode] = []
    var numberOfEpisodes: Int = 0
    var nextEpisode: AiringEpisode?
    var lastEpisode: AiringEpisode?

    /// Billing order. Ids are TMDB person ids; negative ids are Cinemeta names with no person page.
    var cast: [Credit] = []
    var crew: [Credit] = []
    var directors: [Credit] = []
    var creators: [Credit] = []
    var writers: [Credit] = []

    /// Best first: official trailers, then teasers.
    var trailers: [Trailer] = []
    /// Featurettes, clips and behind-the-scenes videos.
    var extraVideos: [Trailer] = []
    var gallery = Gallery()

    var recommendations: [MediaItem] = []
    var similar: [MediaItem] = []
    var collection: TMDBCollection?
    var studios: [TMDBCompany] = []
    var networks: [TMDBCompany] = []
    var keywords: [TMDBGenre] = []
    /// "Watch on" chips for the user's region.
    var watchProviders: [TMDBWatchProvider] = []

    var ratings = TitleRatings()
    /// Per-body wins and nominations, most notable first.
    var awards: [AwardTally] = []
    /// The two or three laurels to show in the hero.
    var heroAwards: [AwardTally] = []
    var totalWins: Int?
    var totalNominations: Int?

    var id: String { item.id }
    var isEpisodic: Bool { item.type.isEpisodic }
    var trailer: Trailer? { trailers.first }
    /// Whether a person in `cast`/`directors` can be opened in the Person view.
    static func hasPersonPage(_ credit: Credit) -> Bool { credit.id > 0 }

    func episodes(inSeason season: Int) -> [Episode] { episodes.filter { $0.season == season } }

    /// The first episode that has not aired yet, when the episode list knows one.
    var upcomingEpisode: Episode? { episodes.first { $0.season > 0 && !$0.isReleased } }
}
