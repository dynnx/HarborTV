import Foundation

extension TMDBClient {
    enum TrendingScope: String, Sendable { case movie, tv, all }
    enum TrendingWindow: String, Sendable { case day, week }
    enum MovieList: String, Sendable { case popular, topRated = "top_rated", nowPlaying = "now_playing", upcoming }
    enum ShowList: String, Sendable { case popular, topRated = "top_rated", onTheAir = "on_the_air", airingToday = "airing_today" }

    /// What a detail request appends. `standard` is what the detail page needs in one round trip.
    struct Append: OptionSet, Sendable {
        let rawValue: Int
        static let credits = Append(rawValue: 1 << 0)
        static let aggregateCredits = Append(rawValue: 1 << 1)
        static let videos = Append(rawValue: 1 << 2)
        static let images = Append(rawValue: 1 << 3)
        static let recommendations = Append(rawValue: 1 << 4)
        static let similar = Append(rawValue: 1 << 5)
        static let externalIDs = Append(rawValue: 1 << 6)
        static let certifications = Append(rawValue: 1 << 7)
        static let watchProviders = Append(rawValue: 1 << 8)
        static let keywords = Append(rawValue: 1 << 9)
        static let translations = Append(rawValue: 1 << 10)

        static let standard: Append = [.credits, .aggregateCredits, .videos, .images, .recommendations, .similar,
                                       .externalIDs, .certifications, .watchProviders, .keywords, .translations]

        func value(_ kind: TMDBKind) -> String {
            var parts: [String] = []
            if contains(.credits) { parts.append("credits") }
            if contains(.aggregateCredits), kind == .tv { parts.append("aggregate_credits") }
            if contains(.recommendations) { parts.append("recommendations") }
            if contains(.similar) { parts.append("similar") }
            if contains(.videos) { parts.append("videos") }
            if contains(.externalIDs) { parts.append("external_ids") }
            if contains(.images) { parts.append("images") }
            if contains(.keywords) { parts.append("keywords") }
            if contains(.translations) { parts.append("translations") }
            if contains(.certifications) { parts.append(kind == .movie ? "release_dates" : "content_ratings") }
            if contains(.watchProviders) { parts.append("watch/providers") }
            return parts.joined(separator: ",")
        }
    }

    // MARK: Lists

    func trending(_ scope: TrendingScope = .all, window: TrendingWindow = .week, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        let kind: TMDBKind? = scope == .movie ? .movie : scope == .tv ? .tv : nil
        return try await mediaPage("trending/\(scope.rawValue)/\(window.rawValue)", ["page": String(page)], kind: kind)
    }

    func movies(_ list: MovieList, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        if list == .nowPlaying { return try await inCinemas(page: page) }
        return try await mediaPage("movie/\(list.rawValue)", ["region": region, "page": String(page)], kind: .movie)
    }

    /// Upstream's "now playing": theatrical releases from the last 75 days to a week ahead, features only.
    /// TMDB's own now_playing list is padded with re-releases and shorts.
    func inCinemas(page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        let day: TimeInterval = 24 * 60 * 60
        let now = Date()
        return try await mediaPage("discover/movie", [
            "region": region,
            "with_release_type": "3",
            "release_date.gte": MetadataDates.dayString(now.addingTimeInterval(-75 * day)),
            "release_date.lte": MetadataDates.dayString(now.addingTimeInterval(7 * day)),
            "with_runtime.gte": "60",
            "sort_by": "popularity.desc",
            "page": String(page),
        ], kind: .movie)
    }

    func shows(_ list: ShowList, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        try await mediaPage("tv/\(list.rawValue)", ["page": String(page)], kind: .tv)
    }

    func discover(_ kind: TMDBKind, _ query: TMDBDiscoverQuery = TMDBDiscoverQuery()) async throws -> TMDBPaged<MediaItem> {
        try await mediaPage("discover/\(kind.rawValue)",
                            query.parameters(kind: kind, defaultRegion: region, defaultAdult: includeAdult), kind: kind)
    }

    func recommendations(kind: TMDBKind, id: Int, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        try await mediaPage("\(kind.rawValue)/\(id)/recommendations", ["page": String(page)], kind: kind, ttl: TTL.detail)
    }

    func similar(kind: TMDBKind, id: Int, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        try await mediaPage("\(kind.rawValue)/\(id)/similar", ["page": String(page)], kind: kind, ttl: TTL.detail)
    }

    // MARK: Search

    private func searchParams(_ query: String, page: Int) -> [String: String] {
        ["query": query, "include_adult": includeAdult ? "true" : "false", "page": String(page)]
    }

    /// Movies, shows and people in one call.
    func searchMulti(_ query: String, page: Int = 1) async throws -> TMDBSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return TMDBSearchResults(titles: [], people: [], page: 1, totalPages: 0) }
        var params = searchParams(trimmed, page: page)
        if let lang = listLanguage { params["language"] = lang }
        let raw: TMDBRawPage<TMDBRawTitle> = try await get("search/multi", params, ttl: TTL.search)
        let rows = raw.results ?? []
        let titles = rows.compactMap { row in Self.kind(of: row).map { mediaItem(row, kind: $0, language: params["language"]) } }
        let people = rows.filter { $0.mediaType == "person" }.map(credit)
        return TMDBSearchResults(titles: titles, people: people, page: raw.page ?? 1, totalPages: raw.totalPages ?? 1)
    }

    func searchMovies(_ query: String, year: Int? = nil, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        var params = searchParams(trimmed, page: page)
        if let year { params["year"] = String(year) }
        return try await mediaPage("search/movie", params, kind: .movie, ttl: TTL.search)
    }

    func searchShows(_ query: String, year: Int? = nil, page: Int = 1) async throws -> TMDBPaged<MediaItem> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        var params = searchParams(trimmed, page: page)
        if let year { params["first_air_date_year"] = String(year) }
        return try await mediaPage("search/tv", params, kind: .tv, ttl: TTL.search)
    }

    /// People, most popular first; `role` carries the department they are known for.
    func searchPeople(_ query: String, page: Int = 1) async throws -> TMDBPaged<Credit> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let raw: TMDBRawPage<TMDBRawTitle> = try await get("search/person", searchParams(trimmed, page: page), ttl: TTL.search)
        let rows = (raw.results ?? []).sorted { ($0.popularity ?? 0) > ($1.popularity ?? 0) }
        return TMDBPaged(items: rows.map(credit), page: raw.page ?? 1, totalPages: raw.totalPages ?? 1, totalResults: raw.totalResults ?? rows.count)
    }

    /// The best single match for a title, used to turn a name + year into a TMDB entry.
    func bestMatch(title: String, type: MediaType, year: Int? = nil) async throws -> MediaItem? {
        type == .movie ? try await searchMovies(title, year: year).items.first : try await searchShows(title, year: year).items.first
    }

    func searchKeywords(_ query: String) async throws -> [TMDBGenre] {
        let raw: TMDBRawPage<TMDBRawNamed> = try await get("search/keyword", ["query": query], ttl: TTL.reference)
        return (raw.results ?? []).compactMap { row in row.id.flatMap { id in row.name.map { TMDBGenre(id: id, name: $0) } } }
    }

    func searchCompanies(_ query: String) async throws -> [TMDBCompany] {
        let raw: TMDBRawPage<TMDBRawNamed> = try await get("search/company", ["query": query], ttl: TTL.reference)
        return (raw.results ?? []).compactMap(Self.company)
    }

    func searchCollections(_ query: String, page: Int = 1) async throws -> TMDBPaged<TMDBCollection> {
        let raw: TMDBRawPage<TMDBRawNamed> = try await get("search/collection", ["query": query, "page": String(page)], ttl: TTL.list)
        let items = (raw.results ?? []).compactMap { row -> TMDBCollection? in
            guard let id = row.id, let name = row.name?.nilIfEmpty else { return nil }
            return TMDBCollection(id: id, name: name, overview: "", poster: Self.poster(row.posterPath),
                                  backdrop: Self.backdrop(row.backdropPath), parts: [])
        }
        return TMDBPaged(items: items, page: raw.page ?? 1, totalPages: raw.totalPages ?? 1, totalResults: raw.totalResults ?? items.count)
    }

    // MARK: Details

    /// `language` overrides the metadata language; images follow the artwork language priority.
    func details(kind: TMDBKind, id: Int, append: Append = .standard, language: String? = nil) async throws -> TMDBRawDetail {
        var params: [String: String] = [:]
        let appended = append.value(kind)
        if !appended.isEmpty { params["append_to_response"] = appended }
        if append.contains(.images) { params["include_image_language"] = ArtworkService.imageLanguageParameter(originalLanguage: nil) }
        params["language"] = language ?? (self.language.isEmpty ? "en" : self.language)
        return try await get("\(kind.rawValue)/\(id)", params, ttl: TTL.detail)
    }

    func externalIDs(kind: TMDBKind, id: Int) async throws -> TMDBRawExternalIDs {
        try await get("\(kind.rawValue)/\(id)/external_ids", ttl: TTL.reference)
    }

    func images(kind: TMDBKind, id: Int, originalLanguage: String? = nil) async throws -> TMDBRawImages {
        try await get("\(kind.rawValue)/\(id)/images",
                      ["include_image_language": ArtworkService.imageLanguageParameter(originalLanguage: originalLanguage)],
                      ttl: TTL.detail)
    }

    func videos(kind: TMDBKind, id: Int, season: Int? = nil, language: String? = nil) async throws -> [TMDBRawVideo] {
        let path = season.map { "tv/\(id)/season/\($0)/videos" } ?? "\(kind.rawValue)/\(id)/videos"
        let raw: TMDBRawVideos = try await get(path, language.map { ["language": $0] } ?? [:], ttl: TTL.detail)
        return raw.results ?? []
    }

    func credits(kind: TMDBKind, id: Int, aggregate: Bool = false, language: String? = nil) async throws -> TMDBRawCredits {
        try await get("\(kind.rawValue)/\(id)/\(aggregate ? "aggregate_credits" : "credits")",
                      language.map { ["language": $0] } ?? [:], ttl: TTL.detail)
    }

    /// One season with its episodes, in the metadata language.
    func season(showID: Int, number: Int, language: String? = nil) async throws -> TMDBRawSeason {
        try await get("tv/\(showID)/season/\(number)", ["language": language ?? (self.language.isEmpty ? "en" : self.language)], ttl: TTL.list * 6)
    }

    func person(id: Int, language: String? = nil, withCredits: Bool = true) async throws -> TMDBRawPerson {
        var params = ["language": language ?? (self.language.isEmpty ? "en" : self.language)]
        if withCredits { params["append_to_response"] = "combined_credits,external_ids" }
        return try await get("person/\(id)", params, ttl: TTL.detail)
    }

    func collectionRaw(id: Int, language: String? = nil) async throws -> TMDBRawCollection {
        try await get("collection/\(id)", language.map { ["language": $0] } ?? [:], ttl: TTL.detail)
    }

    /// A collection with its parts in release order.
    func collection(id: Int) async throws -> TMDBCollection {
        let raw = try await collectionRaw(id: id)
        let parts = raw.parts ?? []
        var english: [Int: String] = [:]
        if translateTitles, parts.contains(where: {
            Self.shouldUseEnglishTitle(localized: $0.displayTitle, original: $0.originalDisplayTitle,
                                       originalLanguage: $0.originalLanguage, targetLanguage: language, translateTitles: true)
        }), let en = try? await collectionRaw(id: id, language: "en-US") {
            for part in en.parts ?? [] where !part.displayTitle.isEmpty { english[part.id] = part.displayTitle }
        }
        let items = parts.map { mediaItem($0, kind: .movie, englishTitle: english[$0.id]) }
            .sorted { ($0.releaseDate ?? .distantFuture) < ($1.releaseDate ?? .distantFuture) }
        return TMDBCollection(id: raw.id, name: raw.name ?? "", overview: raw.overview ?? "",
                              poster: Self.poster(raw.posterPath), backdrop: Self.backdrop(raw.backdropPath, size: ImageSize.original),
                              parts: items)
    }

    func findRaw(imdbID: String) async throws -> TMDBRawFind {
        try await get("find/\(imdbID)", ["external_source": "imdb_id"], ttl: TTL.reference)
    }

    /// The title behind an IMDb id, or nil when TMDB does not know it.
    func find(imdbID: String, type: MediaType? = nil) async throws -> MediaItem? {
        let found = try await findRaw(imdbID: imdbID)
        let movie = found.movieResults?.first
        let show = found.tvResults?.first
        let pick: (TMDBRawTitle, TMDBKind)?
        if let type, type != .movie, let show { pick = (show, .tv) }
        else if type == .movie, let movie { pick = (movie, .movie) }
        else if let movie { pick = (movie, .movie) }
        else if let show { pick = (show, .tv) }
        else { pick = nil }
        guard let (row, kind) = pick else { return nil }
        TMDBIDResolver.shared.remember(kind: kind, tmdbID: row.id, imdbID: imdbID)
        return mediaItem(row, kind: kind)
    }

    // MARK: Reference data

    /// The localized genre list for a kind.
    func genres(kind: TMDBKind) async throws -> [TMDBGenre] {
        let raw: TMDBRawGenreList = try await get("genre/\(kind.rawValue)/list", ttl: TTL.reference)
        return (raw.genres ?? []).compactMap { g in g.id.flatMap { id in g.name.map { TMDBGenre(id: id, name: $0) } } }
    }

    /// Every streaming provider available in a region, in TMDB's display order.
    func watchProviders(kind: TMDBKind, region: String? = nil) async throws -> [TMDBWatchProvider] {
        let raw: TMDBRawProviderList = try await get("watch/providers/\(kind.rawValue)", ["watch_region": (region ?? self.region).uppercased()], ttl: TTL.reference)
        return (raw.results ?? [])
            .sorted { ($0.displayPriority ?? 999) < ($1.displayPriority ?? 999) }
            .compactMap { p in
                guard let id = p.providerId, let name = p.providerName else { return nil }
                return TMDBWatchProvider(id: id, name: name, logo: Self.image(p.logoPath, size: ImageSize.original), link: nil)
            }
    }

    /// Where a title streams (subscription, free and ad-supported) in a region, falling back to the US. At most eight.
    func watchProviders(kind: TMDBKind, id: Int, region: String? = nil) async throws -> [TMDBWatchProvider] {
        let raw: TMDBRawWatchProviders = try await get("\(kind.rawValue)/\(id)/watch/providers", ttl: TTL.detail)
        return Self.watchProviders(from: raw, region: region ?? self.region)
    }

    static func watchProviders(from raw: TMDBRawWatchProviders?, region: String) -> [TMDBWatchProvider] {
        guard let results = raw?.results, let entry = results[region.uppercased()] ?? results["US"] else { return [] }
        let link = entry.link.flatMap { URL(string: $0) }
        let all = ((entry.flatrate ?? []) + (entry.free ?? []) + (entry.ads ?? []))
            .enumerated()
            .sorted { a, b in
                let pa = a.element.displayPriority ?? 99, pb = b.element.displayPriority ?? 99
                return pa == pb ? a.offset < b.offset : pa < pb
            }
            .map(\.element)
        var seen = Set<Int>()
        var out: [TMDBWatchProvider] = []
        for p in all {
            guard let id = p.providerId, let logoPath = p.logoPath, !logoPath.isEmpty, seen.insert(id).inserted else { continue }
            out.append(TMDBWatchProvider(id: id, name: p.providerName ?? "", logo: image(logoPath, size: ImageSize.original), link: link))
            if out.count >= 8 { break }
        }
        return out
    }

    func network(id: Int) async throws -> TMDBCompany {
        let raw: TMDBRawNamed = try await get("network/\(id)", ttl: TTL.reference)
        guard let company = Self.company(raw) else { throw MetadataError.notFound }
        return company
    }

    func company(id: Int) async throws -> TMDBCompany {
        let raw: TMDBRawNamed = try await get("company/\(id)", ttl: TTL.reference)
        guard let company = Self.company(raw) else { throw MetadataError.notFound }
        return company
    }

    static func company(_ raw: TMDBRawNamed) -> TMDBCompany? {
        guard let id = raw.id, let name = raw.name?.nilIfEmpty else { return nil }
        return TMDBCompany(id: id, name: name, logo: logo(raw.logoPath), originCountry: raw.originCountry?.nilIfEmpty,
                           headquarters: raw.headquarters?.nilIfEmpty, homepage: raw.homepage?.nilIfEmpty,
                           summary: raw.description?.nilIfEmpty)
    }
}
