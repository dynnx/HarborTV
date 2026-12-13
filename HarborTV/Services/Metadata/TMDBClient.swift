import Foundation

/// The Movie Database, authenticated with the user's own key (`SettingKey.tmdbKey`).
/// Upstream ships no shared key and Harbor's proxy does not front TMDB: without a key every call throws `missingTMDBKey`
/// and the app falls back to Cinemeta.
final class TMDBClient: @unchecked Sendable {
    static let shared = TMDBClient()

    static let apiBase = "https://api.themoviedb.org/3"
    static let imageBase = "https://image.tmdb.org/t/p"

    enum TTL {
        static let list: TimeInterval = 60 * 60
        static let detail: TimeInterval = 24 * 60 * 60
        static let search: TimeInterval = 10 * 60
        static let reference: TimeInterval = 7 * 24 * 60 * 60
    }

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
    private let lock = NSLock()
    /// URLs TMDB answered 404 for, remembered for a minute so repeated mounts do not re-ask.
    private var missing: [String: Date] = [:]

    // MARK: Configuration

    var key: String { AppSettings.shared[.tmdbKey].trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasKey: Bool { !key.isEmpty }

    /// v3 keys are 32 hex characters; a v4 read access token is a JWT and goes in the Authorization header.
    static func isBearerToken(_ key: String) -> Bool { key.hasPrefix("eyJ") || key.count > 64 }

    /// The `language` parameter: the metadata language as stored ("en", "pt-BR"), empty for TMDB's default.
    var language: String { AppSettings.shared[.metadataLanguage].trimmingCharacters(in: .whitespaces) }
    var languageBase: String { Self.languageBase(language) }
    var region: String {
        let r = AppSettings.shared[.region].trimmingCharacters(in: .whitespaces).uppercased()
        return r.isEmpty ? "US" : r
    }
    var translateTitles: Bool { AppSettings.shared[.metadataTranslateTitles] }
    var includeAdult: Bool { AppSettings.shared[.showAdult] }

    static func languageBase(_ language: String?) -> String {
        (language ?? "").trimmingCharacters(in: .whitespaces).lowercased().split(separator: "-").first.map(String.init) ?? ""
    }

    /// With "Translate titles" off, lists are requested in English so untranslated rows still read well.
    var listLanguage: String? { translateTitles ? nil : "en-US" }

    // MARK: Requests

    /// GET `path` under /3. `params` win over the default language. Retries 429 and 5xx with backoff, as upstream does.
    func get<T: Decodable>(_ path: String, _ params: [String: String] = [:], ttl: TimeInterval = TTL.list) async throws -> T {
        let key = self.key
        guard !key.isEmpty else { throw MetadataError.missingTMDBKey }
        var query = params
        if query["language"] == nil, !language.isEmpty { query["language"] = language }
        var headers = ["Accept": "application/json"]
        if Self.isBearerToken(key) { headers["Authorization"] = "Bearer \(key)" } else { query["api_key"] = key }

        var components = URLComponents(string: "\(Self.apiBase)/\(path)")
        components?.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        // URLComponents leaves "+" alone, which TMDB reads as a space inside dates and pipes.
        let encodedQuery = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = encodedQuery
        guard let url = components?.url else { throw HTTP.Failure.badURL(path) }
        let target = url.absoluteString

        if isMissing(target) { throw MetadataError.notFound }

        var lastError: Error = MetadataError.notFound
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do {
                let data = try await HTTP.data(url, headers: headers, ttl: ttl, timeout: 15)
                do { return try decoder.decode(T.self, from: data) }
                catch { throw HTTP.Failure.decoding("api.themoviedb.org \(path): \(error)") }
            } catch let failure as HTTP.Failure {
                lastError = failure
                guard let status = failure.statusCode else { throw failure }
                if status == 401 { throw MetadataError.invalidTMDBKey }
                if status == 404 { rememberMissing(target); throw MetadataError.notFound }
                guard status == 429 || (500..<600).contains(status) else { throw failure }
                let backoff = min(2000, 250 * (1 << attempt))
                try await Task.sleep(nanoseconds: UInt64(backoff) * 1_000_000)
            }
        }
        throw lastError
    }

    private func isMissing(_ target: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = missing[target] else { return false }
        if until > Date() { return true }
        missing[target] = nil
        return false
    }

    private func rememberMissing(_ target: String) {
        lock.lock(); defer { lock.unlock() }
        if missing.count >= 200 { missing.removeAll() }
        missing[target] = Date().addingTimeInterval(60)
    }

    // MARK: Images

    enum ImageSize {
        static let poster = "w500"
        static let posterThumb = "w342"
        static let backdrop = "w1280"
        static let original = "original"
        static let logo = "w500"
        static let profile = "w185"
        static let profileLarge = "h632"
        static let still = "w300"
        static let stillLarge = "w780"
    }

    static func image(_ path: String?, size: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "\(imageBase)/\(size)\(path.hasPrefix("/") ? path : "/" + path)")
    }
    static func poster(_ path: String?, size: String = ImageSize.poster) -> URL? { image(path, size: size) }
    static func backdrop(_ path: String?, size: String = ImageSize.backdrop) -> URL? { image(path, size: size) }
    static func logo(_ path: String?, size: String = ImageSize.logo) -> URL? { image(path, size: size) }
    static func profile(_ path: String?, size: String = ImageSize.profile) -> URL? { image(path, size: size) }
    static func still(_ path: String?, size: String = ImageSize.still) -> URL? { image(path, size: size) }

    // MARK: Titles

    /// TMDB returns the original-language title when the requested language has no translation. Only a value that still
    /// equals the original proves the translation is missing.
    static func shouldUseEnglishTitle(localized: String, original: String, originalLanguage: String?,
                                      targetLanguage: String?, translateTitles: Bool) -> Bool {
        guard translateTitles else { return false }
        let target = languageBase(targetLanguage)
        guard !target.isEmpty, target != "en" else { return false }
        let localized = localized.trimmingCharacters(in: .whitespaces)
        let original = original.trimmingCharacters(in: .whitespaces)
        guard !localized.isEmpty, !original.isEmpty, localized == original else { return false }
        let source = languageBase(originalLanguage)
        return !source.isEmpty && source != "en" && source != target
    }

    /// Japanese animation: upstream's test for "this TMDB row is anime".
    static func isAnime(genreIDs: [Int], originalLanguage: String?, originCountry: [String]?) -> Bool {
        genreIDs.contains(16) && (originalLanguage == "ja" || (originCountry ?? []).contains("JP"))
    }

    // MARK: Mapping

    /// "tmdb:123", the legacy "tmdb:movie:123" / "tmdb:tv:123", or nil.
    static func parseID(_ id: String) -> (kind: TMDBKind?, id: Int)? {
        guard id.hasPrefix("tmdb:") else { return nil }
        let parts = id.dropFirst(5).split(separator: ":")
        if parts.count == 2, let kind = TMDBKind(rawValue: String(parts[0])), let n = Int(parts[1]) { return (kind, n) }
        if parts.count == 1, let n = Int(parts[0]) { return (nil, n) }
        return nil
    }

    static func genreNames(_ ids: [Int]?, kind: TMDBKind) -> [String] {
        let table = kind == .movie ? TMDBGenreTable.movie : TMDBGenreTable.tv
        return (ids ?? []).compactMap { table[$0] }
    }

    /// Maps a list row. The id is the IMDb id when the pair is already known, otherwise "tmdb:<id>"; `tmdbID` is always set.
    func mediaItem(_ raw: TMDBRawTitle, kind: TMDBKind, englishTitle: String? = nil, language: String? = nil) -> MediaItem {
        let translate = translateTitles
        let genreIDs = raw.genreIds ?? []
        let anime = Self.isAnime(genreIDs: genreIDs, originalLanguage: raw.originalLanguage, originCountry: raw.originCountry)
        var title = raw.displayTitle
        if translate {
            if let english = englishTitle?.trimmingCharacters(in: .whitespaces), !english.isEmpty,
               Self.shouldUseEnglishTitle(localized: raw.displayTitle, original: raw.originalDisplayTitle,
                                          originalLanguage: raw.originalLanguage,
                                          targetLanguage: language ?? self.language, translateTitles: true) {
                title = english
            }
        } else if !anime, !raw.originalDisplayTitle.isEmpty {
            title = raw.originalDisplayTitle
        }
        let imdb = TMDBIDResolver.shared.cachedIMDbID(kind: kind, tmdbID: raw.id)
        let year = MetadataDates.year(raw.date)
        return MediaItem(
            id: imdb ?? "tmdb:\(raw.id)", type: kind.mediaType, title: title,
            poster: Self.poster(raw.posterPath), backdrop: Self.backdrop(raw.backdropPath),
            overview: raw.overview?.nilIfEmpty, year: year, releaseInfo: year.map(String.init),
            releaseDate: MetadataDates.day(raw.date), rating: MetadataSupport.validRating(raw.voteAverage),
            genres: Self.genreNames(genreIDs, kind: kind), imdbID: imdb, tmdbID: raw.id)
    }

    /// Kind of a row from a mixed endpoint (multi search, trending/all, person credits).
    static func kind(of raw: TMDBRawTitle) -> TMDBKind? {
        switch raw.mediaType {
        case "movie": return .movie
        case "tv": return .tv
        default: return nil
        }
    }

    func credit(_ raw: TMDBRawTitle) -> Credit {
        Credit(id: raw.id, name: raw.displayTitle, role: raw.knownForDepartment?.nilIfEmpty, photo: Self.profile(raw.profilePath))
    }

    /// Maps a page of rows of one kind. List endpoints never include translations, so when a row came back untranslated
    /// the same page is fetched once in English and the names are matched by id.
    func mediaPage(_ path: String, _ params: [String: String], kind: TMDBKind?, ttl: TimeInterval = TTL.list) async throws -> TMDBPaged<MediaItem> {
        var params = params
        if params["language"] == nil, let lang = listLanguage { params["language"] = lang }
        let raw: TMDBRawPage<TMDBRawTitle> = try await get(path, params, ttl: ttl)
        let rows = (raw.results ?? []).filter { kind != nil || Self.kind(of: $0) != nil }
        let target = params["language"] ?? language
        var english: [Int: String] = [:]
        let needsEnglish = translateTitles && rows.contains {
            Self.shouldUseEnglishTitle(localized: $0.displayTitle, original: $0.originalDisplayTitle,
                                       originalLanguage: $0.originalLanguage, targetLanguage: target, translateTitles: true)
        }
        if needsEnglish {
            var englishParams = params
            englishParams["language"] = "en-US"
            if let page: TMDBRawPage<TMDBRawTitle> = try? await get(path, englishParams, ttl: ttl) {
                for row in page.results ?? [] {
                    let name = row.displayTitle.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { english[row.id] = name }
                }
            }
        }
        let items = rows.compactMap { row -> MediaItem? in
            guard let k = kind ?? Self.kind(of: row) else { return nil }
            return mediaItem(row, kind: k, englishTitle: english[row.id], language: target)
        }
        return TMDBPaged(items: items, page: raw.page ?? 1, totalPages: raw.totalPages ?? 1, totalResults: raw.totalResults ?? items.count)
    }
}

/// TMDB's fixed genre ids, so list rows get genre names without a request. `TMDBClient.genres(kind:)` returns the localized list.
enum TMDBGenreTable {
    static let movie: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary", 18: "Drama",
        10751: "Family", 14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music", 9648: "Mystery", 10749: "Romance",
        878: "Sci-Fi", 10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western",
    ]
    static let tv: [Int: String] = [
        10759: "Action & Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary", 18: "Drama",
        10751: "Family", 10762: "Kids", 9648: "Mystery", 10763: "News", 10764: "Reality", 10765: "Sci-Fi & Fantasy",
        10766: "Soap", 10767: "Talk", 10768: "War & Politics", 37: "Western",
    ]
}
