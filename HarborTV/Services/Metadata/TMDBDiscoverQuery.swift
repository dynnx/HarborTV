import Foundation

/// A typed `/discover` query. Lists are OR-ed ("|") unless noted; build one and pass it to `TMDBClient.discover`.
struct TMDBDiscoverQuery: Hashable, Sendable {
    enum Sort: String, Hashable, Sendable, CaseIterable {
        case popularity, rating, voteCount, newest, oldest, revenue, title

        func parameter(_ kind: TMDBKind) -> String {
            switch self {
            case .popularity: return "popularity.desc"
            case .rating: return "vote_average.desc"
            case .voteCount: return "vote_count.desc"
            case .newest: return kind == .movie ? "primary_release_date.desc" : "first_air_date.desc"
            case .oldest: return kind == .movie ? "primary_release_date.asc" : "first_air_date.asc"
            case .revenue: return kind == .movie ? "revenue.desc" : "popularity.desc"
            case .title: return kind == .movie ? "title.asc" : "name.asc"
            }
        }
    }

    enum Monetization: String, Hashable, Sendable { case flatrate, free, ads, rent, buy }

    /// Genre ids. AND-ed by default (TMDB's ","), OR-ed when `matchAnyGenre` is set.
    var genres: [Int] = []
    var matchAnyGenre = false
    var excludedGenres: [Int] = []
    var year: Int?
    var releasedAfter: Date?
    var releasedBefore: Date?
    var minimumRating: Double?
    var maximumRating: Double?
    var minimumVotes: Int?
    var minimumRuntime: Int?
    var maximumRuntime: Int?
    /// TMDB watch-provider ids; `watchRegion` defaults to the user's region when providers are given.
    var providers: [Int] = []
    var watchRegion: String?
    var monetization: [Monetization] = []
    var networks: [Int] = []
    var companies: [Int] = []
    var keywords: [Int] = []
    var excludedKeywords: [Int] = []
    var originalLanguage: String?
    var originCountry: String?
    /// Movie release types (2 limited, 3 theatrical, 4 digital, 5 physical, 6 TV); used with `region`.
    var releaseTypes: [Int] = []
    var region: String?
    var sort: Sort = .popularity
    var page = 1
    /// Nil follows the "show adult" setting.
    var includeAdult: Bool?
    /// Escape hatch for parameters without a typed field; these win.
    var extra: [String: String] = [:]

    init() {}

    func parameters(kind: TMDBKind, defaultRegion: String, defaultAdult: Bool) -> [String: String] {
        var p: [String: String] = ["sort_by": sort.parameter(kind), "page": String(max(1, page))]
        let join: ([Int], String) -> String = { $0.map(String.init).joined(separator: $1) }
        if !genres.isEmpty { p["with_genres"] = join(genres, matchAnyGenre ? "|" : ",") }
        if !excludedGenres.isEmpty { p["without_genres"] = join(excludedGenres, ",") }
        if let year { p[kind == .movie ? "primary_release_year" : "first_air_date_year"] = String(year) }
        let datePrefix = kind == .movie ? "primary_release_date" : "first_air_date"
        if let releasedAfter { p["\(datePrefix).gte"] = MetadataDates.dayString(releasedAfter) }
        if let releasedBefore { p["\(datePrefix).lte"] = MetadataDates.dayString(releasedBefore) }
        if let minimumRating { p["vote_average.gte"] = String(minimumRating) }
        if let maximumRating { p["vote_average.lte"] = String(maximumRating) }
        if let minimumVotes { p["vote_count.gte"] = String(minimumVotes) }
        if let minimumRuntime { p["with_runtime.gte"] = String(minimumRuntime) }
        if let maximumRuntime { p["with_runtime.lte"] = String(maximumRuntime) }
        if !providers.isEmpty {
            p["with_watch_providers"] = join(providers, "|")
            p["watch_region"] = (watchRegion ?? defaultRegion).uppercased()
            if !monetization.isEmpty { p["with_watch_monetization_types"] = monetization.map(\.rawValue).joined(separator: "|") }
        } else if let watchRegion {
            p["watch_region"] = watchRegion.uppercased()
        }
        if !networks.isEmpty, kind == .tv { p["with_networks"] = join(networks, "|") }
        if !companies.isEmpty { p["with_companies"] = join(companies, "|") }
        if !keywords.isEmpty { p["with_keywords"] = join(keywords, "|") }
        if !excludedKeywords.isEmpty { p["without_keywords"] = join(excludedKeywords, ",") }
        if let originalLanguage, !originalLanguage.isEmpty { p["with_original_language"] = originalLanguage }
        if let originCountry, !originCountry.isEmpty { p["with_origin_country"] = originCountry.uppercased() }
        if kind == .movie {
            if !releaseTypes.isEmpty { p["with_release_type"] = join(releaseTypes, "|") }
            if let region { p["region"] = region.uppercased() }
            else if !releaseTypes.isEmpty { p["region"] = defaultRegion }
        }
        p["include_adult"] = (includeAdult ?? defaultAdult) ? "true" : "false"
        for (k, v) in extra { p[k] = v }
        return p
    }
}
