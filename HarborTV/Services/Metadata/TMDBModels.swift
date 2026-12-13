import Foundation

// Raw TMDB payloads. Decoded with `.convertFromSnakeCase`, so `iso_639_1` arrives as `iso6391` and `iso_3166_1` as `iso31661`.
// Every field is optional: TMDB omits keys freely and one missing key must not sink a whole page.

enum TMDBKind: String, Codable, Hashable, Sendable {
    case movie, tv

    init(_ type: MediaType) { self = type == .movie ? .movie : .tv }
    var mediaType: MediaType { self == .movie ? .movie : .series }
}

struct TMDBRawPage<T: Decodable>: Decodable {
    var page: Int?
    var results: [T]?
    var totalPages: Int?
    var totalResults: Int?
}

/// One page of mapped results.
struct TMDBPaged<T> {
    var items: [T]
    var page: Int
    var totalPages: Int
    var totalResults: Int
    /// TMDB refuses pages beyond 500.
    var hasMore: Bool { page < min(totalPages, 500) }

    static var empty: TMDBPaged<T> { TMDBPaged(items: [], page: 1, totalPages: 0, totalResults: 0) }
}

extension TMDBPaged: Sendable where T: Sendable {}

/// A list entry: a movie, a show, a person (multi search) or a person's credit, depending on the endpoint.
struct TMDBRawTitle: Decodable, Hashable, Sendable {
    var id: Int
    var mediaType: String?
    var title: String?
    var name: String?
    var originalTitle: String?
    var originalName: String?
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var releaseDate: String?
    var firstAirDate: String?
    var voteAverage: Double?
    var voteCount: Int?
    var popularity: Double?
    var genreIds: [Int]?
    var adult: Bool?
    var originalLanguage: String?
    var originCountry: [String]?
    // person rows and credits
    var profilePath: String?
    var knownForDepartment: String?
    var character: String?
    var job: String?
    var department: String?
    var episodeCount: Int?
    var order: Int?

    var displayTitle: String { title ?? name ?? "" }
    var originalDisplayTitle: String { originalTitle ?? originalName ?? "" }
    var date: String? { (releaseDate?.nilIfEmpty) ?? (firstAirDate?.nilIfEmpty) }
}

struct TMDBRawNamed: Decodable, Hashable, Sendable {
    var id: Int?
    var name: String?
    var originalName: String?
    var logoPath: String?
    var profilePath: String?
    var posterPath: String?
    var backdropPath: String?
    var originCountry: String?
    var headquarters: String?
    var homepage: String?
    var description: String?
}

struct TMDBRawLanguage: Decodable, Hashable, Sendable {
    var iso6391: String?
    var englishName: String?
    var name: String?
}

struct TMDBRawCountry: Decodable, Hashable, Sendable {
    var iso31661: String?
    var name: String?
}

struct TMDBRawSeason: Decodable, Hashable, Sendable {
    var id: Int?
    var seasonNumber: Int?
    var name: String?
    var overview: String?
    var posterPath: String?
    var episodeCount: Int?
    var airDate: String?
    var episodes: [TMDBRawEpisode]?
}

struct TMDBRawEpisode: Decodable, Hashable, Sendable {
    var id: Int?
    var name: String?
    var overview: String?
    var episodeNumber: Int?
    var seasonNumber: Int?
    var airDate: String?
    var runtime: Int?
    var stillPath: String?
    var voteAverage: Double?
}

struct TMDBRawCredits: Decodable, Hashable, Sendable {
    var cast: [TMDBRawCastMember]?
    var crew: [TMDBRawCrewMember]?
}

struct TMDBRawCastMember: Decodable, Hashable, Sendable {
    struct Role: Decodable, Hashable, Sendable { var character: String?; var episodeCount: Int? }
    var id: Int
    var name: String?
    var originalName: String?
    var character: String?
    var profilePath: String?
    var order: Int?
    var roles: [Role]?
}

struct TMDBRawCrewMember: Decodable, Hashable, Sendable {
    struct Job: Decodable, Hashable, Sendable { var job: String?; var episodeCount: Int? }
    var id: Int
    var name: String?
    var originalName: String?
    var job: String?
    var department: String?
    var profilePath: String?
    var jobs: [Job]?

    var allJobs: [String] {
        if let jobs, !jobs.isEmpty { return jobs.compactMap { $0.job?.nilIfEmpty } }
        return job.map { [$0] } ?? []
    }
}

struct TMDBRawVideo: Decodable, Hashable, Sendable {
    var key: String?
    var site: String?
    var type: String?
    var official: Bool?
    var name: String?
    var publishedAt: String?
}

struct TMDBRawVideos: Decodable, Hashable, Sendable { var results: [TMDBRawVideo]? }

struct TMDBRawImage: Decodable, Hashable, Sendable {
    var filePath: String?
    var iso6391: String?
    var voteAverage: Double?
    var aspectRatio: Double?
    var width: Int?
    var height: Int?
}

struct TMDBRawImages: Decodable, Hashable, Sendable {
    var backdrops: [TMDBRawImage]?
    var logos: [TMDBRawImage]?
    var posters: [TMDBRawImage]?
    var stills: [TMDBRawImage]?
    var profiles: [TMDBRawImage]?
}

struct TMDBRawExternalIDs: Decodable, Hashable, Sendable {
    var imdbId: String?
    var tvdbId: Int?
    var wikidataId: String?
}

struct TMDBRawReleaseDates: Decodable, Hashable, Sendable {
    struct Group: Decodable, Hashable, Sendable {
        var iso31661: String?
        var releaseDates: [Release]?
    }
    struct Release: Decodable, Hashable, Sendable {
        var certification: String?
        var type: Int?
        var releaseDate: String?
    }
    var results: [Group]?
}

struct TMDBRawContentRatings: Decodable, Hashable, Sendable {
    struct Entry: Decodable, Hashable, Sendable { var iso31661: String?; var rating: String? }
    var results: [Entry]?
}

struct TMDBRawKeywords: Decodable, Hashable, Sendable {
    var keywords: [TMDBRawNamed]?
    var results: [TMDBRawNamed]?
    var all: [TMDBRawNamed] { keywords ?? results ?? [] }
}

struct TMDBRawTranslations: Decodable, Hashable, Sendable {
    struct Entry: Decodable, Hashable, Sendable {
        struct Text: Decodable, Hashable, Sendable {
            var title: String?
            var name: String?
            var overview: String?
            var tagline: String?
        }
        var iso6391: String?
        var data: Text?
    }
    var translations: [Entry]?
    var english: Entry.Text? { translations?.first { $0.iso6391 == "en" }?.data }
}

struct TMDBRawWatchProviders: Decodable, Hashable, Sendable {
    struct Provider: Decodable, Hashable, Sendable {
        var providerId: Int?
        var providerName: String?
        var logoPath: String?
        var displayPriority: Int?
    }
    struct Region: Decodable, Hashable, Sendable {
        var link: String?
        var flatrate: [Provider]?
        var free: [Provider]?
        var ads: [Provider]?
        var rent: [Provider]?
        var buy: [Provider]?
    }
    var results: [String: Region]?
}

/// `movie/{id}` or `tv/{id}` with whatever was appended.
struct TMDBRawDetail: Decodable, Sendable {
    var id: Int
    var imdbId: String?
    var title: String?
    var name: String?
    var originalTitle: String?
    var originalName: String?
    var tagline: String?
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var releaseDate: String?
    var firstAirDate: String?
    var lastAirDate: String?
    var voteAverage: Double?
    var voteCount: Int?
    var runtime: Int?
    var episodeRunTime: [Int]?
    var status: String?
    var genres: [TMDBRawNamed]?
    var originalLanguage: String?
    var originCountry: [String]?
    var spokenLanguages: [TMDBRawLanguage]?
    var productionCountries: [TMDBRawCountry]?
    var productionCompanies: [TMDBRawNamed]?
    var networks: [TMDBRawNamed]?
    var createdBy: [TMDBRawNamed]?
    var belongsToCollection: TMDBRawNamed?
    var seasons: [TMDBRawSeason]?
    var numberOfSeasons: Int?
    var numberOfEpisodes: Int?
    var lastEpisodeToAir: TMDBRawEpisode?
    var nextEpisodeToAir: TMDBRawEpisode?
    var budget: Int?
    var revenue: Int?
    var homepage: String?
    var adult: Bool?

    var credits: TMDBRawCredits?
    var aggregateCredits: TMDBRawCredits?
    var videos: TMDBRawVideos?
    var images: TMDBRawImages?
    var recommendations: TMDBRawPage<TMDBRawTitle>?
    var similar: TMDBRawPage<TMDBRawTitle>?
    var externalIds: TMDBRawExternalIDs?
    var releaseDates: TMDBRawReleaseDates?
    var contentRatings: TMDBRawContentRatings?
    var keywords: TMDBRawKeywords?
    var translations: TMDBRawTranslations?
    var watchProviders: TMDBRawWatchProviders?

    // Spelled out because "watch/providers" is not a legal property name; the rest are the camel-cased JSON keys.
    enum CodingKeys: String, CodingKey {
        case id, imdbId, title, name, originalTitle, originalName, tagline, overview, posterPath, backdropPath
        case releaseDate, firstAirDate, lastAirDate, voteAverage, voteCount, runtime, episodeRunTime, status, genres
        case originalLanguage, originCountry, spokenLanguages, productionCountries, productionCompanies, networks
        case createdBy, belongsToCollection, seasons, numberOfSeasons, numberOfEpisodes, lastEpisodeToAir
        case nextEpisodeToAir, budget, revenue, homepage, adult
        case credits, aggregateCredits, videos, images, recommendations, similar, externalIds, releaseDates
        case contentRatings, keywords, translations
        case watchProviders = "watch/providers"
    }

    var displayTitle: String { (title?.nilIfEmpty) ?? name ?? "" }
    var originalDisplayTitle: String { (originalTitle?.nilIfEmpty) ?? originalName ?? "" }
    var date: String? { (releaseDate?.nilIfEmpty) ?? (firstAirDate?.nilIfEmpty) }
}

struct TMDBRawPerson: Decodable, Sendable {
    struct Credits: Decodable, Sendable {
        var cast: [TMDBRawTitle]?
        var crew: [TMDBRawTitle]?
    }
    var id: Int
    var name: String?
    var originalName: String?
    var biography: String?
    var birthday: String?
    var deathday: String?
    var placeOfBirth: String?
    var knownForDepartment: String?
    var profilePath: String?
    var homepage: String?
    var imdbId: String?
    var alsoKnownAs: [String]?
    var popularity: Double?
    var combinedCredits: Credits?
    var externalIds: TMDBRawExternalIDs?
    var images: TMDBRawImages?
}

struct TMDBRawCollection: Decodable, Sendable {
    var id: Int
    var name: String?
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var parts: [TMDBRawTitle]?
}

struct TMDBRawFind: Decodable, Sendable {
    var movieResults: [TMDBRawTitle]?
    var tvResults: [TMDBRawTitle]?
    var personResults: [TMDBRawTitle]?
}

struct TMDBRawGenreList: Decodable, Sendable { var genres: [TMDBRawNamed]? }

struct TMDBRawProviderList: Decodable, Sendable { var results: [TMDBRawWatchProviders.Provider]? }

// MARK: - Mapped value types

struct TMDBGenre: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var name: String
}

/// A streaming provider as TMDB (JustWatch) knows it.
struct TMDBWatchProvider: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var name: String
    var logo: URL?
    /// The JustWatch landing page for the title in the region; nil in provider lists.
    var link: URL?
}

/// A studio, network or production company.
struct TMDBCompany: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var name: String
    var logo: URL?
    var originCountry: String?
    var headquarters: String?
    var homepage: String?
    var summary: String?
}

struct TMDBCollection: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var name: String
    var overview: String
    var poster: URL?
    var backdrop: URL?
    /// In release order; unreleased parts last.
    var parts: [MediaItem]
}

struct TMDBSearchResults: Sendable {
    var titles: [MediaItem]
    var people: [Credit]
    var page: Int
    var totalPages: Int
    var hasMore: Bool { page < min(totalPages, 500) }
}
