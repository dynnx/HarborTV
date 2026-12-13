import Foundation

/// Award counts parsed from OMDb's one-line "Awards" text.
struct OMDbAwards: Codable, Hashable, Sendable {
    var oscarsWon = 0, oscarsNominated = 0
    var emmysWon = 0, emmysNominated = 0
    var baftasWon = 0, baftasNominated = 0
    var globesWon = 0, globesNominated = 0
    var totalWins = 0, totalNominations = 0
}

struct OMDbScores: Codable, Hashable, Sendable {
    var imdbRating: Double?
    /// The certification ("PG-13"); nil for unrated.
    var rated: String?
    var imdbVotes: Int?
    /// Rotten Tomatoes critics, 0–100.
    var rtCritics: Int?
    var metascore: Int?
    var certifiedFresh = false
    var awards: OMDbAwards?
}

struct MDBListScores: Codable, Hashable, Sendable {
    /// MDBList's own aggregate, 0–100.
    var score: Double?
    var letterboxd: Double?
    var trakt: Double?
    var metacritic: Double?
    var rtAudience: Double?
    var simkl: Double?
    var isEmpty: Bool { score == nil && letterboxd == nil && trakt == nil && metacritic == nil && rtAudience == nil && simkl == nil }
}

/// Every score the detail page can show. All optional: which ones exist depends on the keys the user has.
struct TitleRatings: Codable, Hashable, Sendable {
    /// 0–10
    var imdb: Double?
    var imdbVotes: Int?
    /// Critics, 0–100
    var rottenTomatoes: Int?
    var certifiedFresh = false
    /// Audience, 0–100
    var rottenTomatoesAudience: Int?
    /// 0–100
    var metacritic: Int?
    /// 0–10
    var tmdb: Double?
    var tmdbVotes: Int?
    /// MyAnimeList, 0–10
    var mal: Double?
    /// 0–5
    var letterboxd: Double?
    /// 0–100
    var trakt: Int?
    /// 0–100
    var mdblist: Int?

    /// The headline score: IMDb when known, else TMDB.
    var primary: Double? { imdb ?? tmdb }
    var isEmpty: Bool { imdb == nil && rottenTomatoes == nil && metacritic == nil && tmdb == nil && mal == nil && letterboxd == nil && trakt == nil && mdblist == nil }
}

/// Rating sources beside TMDB: OMDb and MDBList with the user's keys, Harbor's IMDb mirror and Cinemeta without, Jikan for MAL.
enum MetadataRatingsService {
    // MARK: OMDb

    private static let omdbStale: TimeInterval = 90 * 24 * 60 * 60
    private static let omdbMissTTL: TimeInterval = 24 * 60 * 60
    private static let certifiedFreshMinVotes = 50_000
    private static let lock = NSLock()
    /// The key OMDb rejected, and when a spent daily quota resets.
    private static var omdbInvalidKey: String?
    private static var omdbExhaustedUntil: Date?

    private static func nextUTCMidnight() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.startOfDay(for: Date()).addingTimeInterval(24 * 60 * 60)
    }

    /// OMDb scores for an IMDb id; nil without a key, when the key is rejected or the daily quota is spent.
    /// Hits are kept for 90 days and misses for a day, because the free tier allows 1,000 requests a day.
    static func omdb(imdbID: String, type: MediaType? = nil) async -> OMDbScores? {
        let key = AppSettings.shared[.omdbKey].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, imdbID.hasPrefix("tt") else { return nil }
        if let hit = DiskCache.data.load(OMDbScores.self, "omdb-\(imdbID)", maxAge: omdbStale) { return hit }
        if DiskCache.data.read("omdb-miss-\(imdbID)", maxAge: omdbMissTTL) != nil { return nil }
        let blocked = lock.withLock { omdbInvalidKey == key || (omdbExhaustedUntil.map { $0 > Date() } ?? false) }
        if blocked { return nil }

        var url = "https://www.omdbapi.com/?i=\(MetadataSupport.percentEncode(imdbID))&apikey=\(MetadataSupport.percentEncode(key))"
        if let type { url += "&type=\(type == .movie ? "movie" : "series")" }
        let json: JSONValue
        do {
            json = try await HTTP.json(JSONValue.self, url, timeout: 10)
        } catch {
            if (error as? HTTP.Failure)?.statusCode == 401 { lock.withLock { omdbInvalidKey = key } }
            return nil
        }
        if json["Response"]?.string == "False" {
            let message = (json["Error"]?.string ?? "").lowercased()
            if message.contains("invalid api key") || message.contains("no api key") || message.contains("not activated") {
                lock.withLock { omdbInvalidKey = key }
            } else if ["limit", "exceeded", "daily", "reached"].contains(where: message.contains) {
                lock.withLock { omdbExhaustedUntil = nextUTCMidnight() }
            } else {
                DiskCache.data.write("omdb-miss-\(imdbID)", Data())
            }
            return nil
        }
        let ratings = json["Ratings"]?.array ?? []
        func source(_ name: String) -> String? { ratings.first { $0["Source"]?.string == name }?["Value"]?.string }
        var scores = OMDbScores()
        scores.imdbRating = MetadataSupport.validRating(json["imdbRating"]?.string.flatMap(Double.init))
        if let rated = json["Rated"]?.string?.trimmingCharacters(in: .whitespaces), !rated.isEmpty,
           !["n/a", "not rated", "unrated", "nr"].contains(rated.lowercased()) {
            scores.rated = rated
        }
        scores.imdbVotes = json["imdbVotes"]?.string.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
        scores.rtCritics = leadingInt(source("Rotten Tomatoes"))
        scores.metascore = leadingInt(source("Metacritic"))
        scores.certifiedFresh = (scores.rtCritics ?? 0) >= 75 && (scores.imdbVotes ?? 0) >= certifiedFreshMinVotes
        scores.awards = parseAwards(json["Awards"]?.string)
        DiskCache.data.save("omdb-\(imdbID)", scores)
        return scores
    }

    private static func leadingInt(_ text: String?) -> Int? {
        guard let text else { return nil }
        let digits = text.drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    /// "Won 3 Oscars. 45 wins & 60 nominations total."
    static func parseAwards(_ text: String?) -> OMDbAwards? {
        guard let text, text != "N/A", !text.isEmpty else { return nil }
        let lower = text.lowercased()
        func grab(_ pattern: String) -> Int {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(match.range(at: 1), in: lower) else { return 0 }
            return Int(lower[range]) ?? 0
        }
        var a = OMDbAwards()
        a.oscarsWon = grab(#"won\s+(\d+)\s+oscar"#)
        a.oscarsNominated = grab(#"nominated for\s+(\d+)\s+oscar"#)
        a.emmysWon = grab(#"won\s+(\d+)\s+(?:primetime\s+)?emmy"#)
        a.emmysNominated = grab(#"nominated for\s+(\d+)\s+(?:primetime\s+)?emmy"#)
        a.baftasWon = grab(#"won\s+(\d+)\s+bafta"#)
        a.baftasNominated = grab(#"nominated for\s+(\d+)\s+bafta"#)
        a.globesWon = grab(#"won\s+(\d+)\s+golden globe"#)
        a.globesNominated = grab(#"nominated for\s+(\d+)\s+golden globe"#)
        a.totalWins = grab(#"(\d+)\s+wins?(?:\s+&|\.|\s|$)"#)
        a.totalNominations = grab(#"(\d+)\s+nominations?"#)
        return a == OMDbAwards() ? nil : a
    }

    // MARK: MDBList

    /// MDBList scores for an IMDb id; nil without a key. Kept for a day.
    static func mdblist(imdbID: String, type: MediaType) async -> MDBListScores? {
        let key = AppSettings.shared[.mdblistKey].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, imdbID.hasPrefix("tt") else { return nil }
        let kind = type == .movie ? "movie" : "show"
        let cacheKey = "mdblist-\(kind)-\(imdbID)"
        if let hit = DiskCache.data.load(MDBListScores.self, cacheKey, maxAge: 24 * 60 * 60) { return hit }
        let encodedKey = MetadataSupport.percentEncode(key)
        let urls = ["https://api.mdblist.com/imdb/\(kind)/\(MetadataSupport.percentEncode(imdbID))?apikey=\(encodedKey)",
                    "https://mdblist.com/api/?apikey=\(encodedKey)&i=\(MetadataSupport.percentEncode(imdbID))"]
        for url in urls {
            guard let json = try? await HTTP.json(JSONValue.self, url, timeout: 10), let rows = json["ratings"]?.array else { continue }
            func value(_ source: String) -> Double? {
                rows.first { $0["source"]?.string == source }?["value"]?.double.flatMap { $0 > 0 ? $0 : nil }
            }
            var scores = MDBListScores()
            scores.score = [json["score_average"]?.double, json["scoreaverage"]?.double, json["score"]?.double].compactMap { $0 }.first { $0 > 0 }
            scores.letterboxd = value("letterboxd")
            scores.trakt = value("trakt")
            scores.metacritic = value("metacritic")
            scores.rtAudience = value("tomatoesaudience") ?? value("audience") ?? value("popcorn")
            scores.simkl = value("simkl").map { $0 > 10 ? $0 / 10 : $0 }
            if !scores.isEmpty { DiskCache.data.save(cacheKey, scores) }
            return scores
        }
        return nil
    }

    // MARK: Harbor's IMDb mirror

    private static let harborIMDb = "https://harborcommunity.site/api/imdb"

    /// The IMDb rating of a title from Harbor's keyless mirror.
    static func harborIMDbRating(_ imdbID: String) async -> Double? {
        guard imdbID.hasPrefix("tt"),
              let json = try? await HTTP.json(JSONValue.self, "\(harborIMDb)/title/\(imdbID)", ttl: 24 * 60 * 60, timeout: 8) else { return nil }
        return MetadataSupport.validRating(json["rating"]?.double)
    }

    /// IMDb ratings of a show's episodes, keyed "season:episode".
    static func harborEpisodeRatings(_ imdbID: String) async -> [String: Double] {
        guard imdbID.hasPrefix("tt"),
              let json = try? await HTTP.json(JSONValue.self, "\(harborIMDb)/episodes/\(imdbID)", ttl: 60 * 60, timeout: 5) else { return [:] }
        var out: [String: Double] = [:]
        for (key, value) in json["ratings"]?.object ?? [:] {
            if let rating = value.double, rating > 0, rating <= 10 { out[key] = rating }
        }
        return out
    }

    // MARK: MyAnimeList

    private static let animeCatalogBases = ["https://api.tenrai.org/v1", "https://jikanfortheweebs.midnightignite.me/v4"]

    /// The MyAnimeList score through the Jikan-compatible catalogs upstream uses. Kept for a week.
    static func malScore(malID: Int) async -> Double? {
        for base in animeCatalogBases {
            guard let json = try? await HTTP.json(JSONValue.self, "\(base)/anime/\(malID)", ttl: 7 * 24 * 60 * 60, timeout: 8) else { continue }
            return MetadataSupport.validRating(json["data"]?["score"]?.double)
        }
        return nil
    }

    // MARK: Combined

    /// Gathers every score available for a title. `known` carries what the caller already has (TMDB votes, Cinemeta's IMDb rating).
    static func ratings(imdbID: String?, type: MediaType, malID: Int? = nil, known: TitleRatings = TitleRatings()) async -> (ratings: TitleRatings, omdb: OMDbScores?) {
        var out = known
        async let malTask: Double? = malID == nil ? nil : malScore(malID: malID!)
        guard let imdbID, imdbID.hasPrefix("tt") else {
            out.mal = await malTask
            return (out, nil)
        }
        async let omdbTask = omdb(imdbID: imdbID, type: type)
        async let mdbTask = mdblist(imdbID: imdbID, type: type)
        let (omdbScores, mdb, mal) = await (omdbTask, mdbTask, malTask)
        out.mal = mal
        if let omdbScores {
            out.imdb = omdbScores.imdbRating ?? out.imdb
            out.imdbVotes = omdbScores.imdbVotes
            out.rottenTomatoes = omdbScores.rtCritics
            out.certifiedFresh = omdbScores.certifiedFresh
            out.metacritic = omdbScores.metascore
        }
        if let mdb {
            if out.metacritic == nil { out.metacritic = mdb.metacritic.map { Int($0.rounded()) } }
            out.rottenTomatoesAudience = mdb.rtAudience.map { Int($0.rounded()) }
            out.letterboxd = mdb.letterboxd
            out.trakt = mdb.trakt.map { Int($0.rounded()) }
            out.mdblist = mdb.score.map { Int($0.rounded()) }
        }
        // Keyless fallbacks for the IMDb score: Cinemeta, then Harbor's mirror.
        if out.imdb == nil { out.imdb = await CinemetaClient.imdbRating(type, imdbID: imdbID) }
        if out.imdb == nil { out.imdb = await harborIMDbRating(imdbID) }
        return (out, omdbScores)
    }
}
