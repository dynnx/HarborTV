import Foundation

/// Curated hero art for one anime id from Harbor's hosted table.
struct AnimeCuratedArt: Codable, Hashable {
    var bg: String?
    var logo: String?
    var name: String?
    var desc: String?
    var year: String?
    var genres: [String]?
    var country: String?
    var format: String?

    var isMovie: Bool { format?.uppercased() == "MOVIE" }
    var backdrop: URL? { bg.flatMap { URL(string: $0) } }
    var logoURL: URL? { logo.flatMap { URL(string: $0) } }
}

struct AnimeArt: Hashable {
    var backdrop: URL?
    var logo: URL?
    var tmdbID: Int?
}

/// Harbor's hosted table of 16:9 backdrops and clear logos keyed by kitsu:, mal:, anilist: and anidb: ids.
/// About 3 MB, refreshed daily; a refresh that lost more than a tenth of the entries is ignored.
actor AnimeCuratedArtTable {
    static let shared = AnimeCuratedArtTable()
    private static let url = "https://harborcommunity.site/anime-hero-art.json"

    private struct Payload: Decodable {
        var art: [String: AnimeCuratedArt]
    }

    private var table: [String: AnimeCuratedArt]?
    private var loading: Task<[String: AnimeCuratedArt], Never>?
    private var pool: [MediaItem]?

    private func ensure() async -> [String: AnimeCuratedArt] {
        if let table { return table }
        if let loading { return await loading.value }
        let task = Task<[String: AnimeCuratedArt], Never> {
            guard let data = try? await HTTP.data(Self.url, ttl: 24 * 3600, timeout: 30),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return [:] }
            return payload.art
        }
        loading = task
        let loaded = await task.value
        loading = nil
        // An empty answer is not kept, so the next caller retries.
        if !loaded.isEmpty, loaded.count >= Int(Double(table?.count ?? 0) * 0.9) { table = loaded; pool = nil }
        return table ?? loaded
    }

    /// Curated art for an id, only when its format matches what is being drawn (a film's art never fills a series).
    func art(_ id: String, isMovie: Bool) async -> AnimeCuratedArt? {
        guard let entry = await ensure()[id], entry.isMovie == isMovie else { return nil }
        return entry
    }

    /// Every curated title with real 16:9 art, one card per backdrop, as hero slide candidates.
    func heroPool() async -> [MediaItem] {
        if let pool { return pool }
        let table = await ensure()
        func rank(_ key: String) -> Int { key.hasPrefix("kitsu:") ? 0 : key.hasPrefix("mal:") ? 1 : key.hasPrefix("anilist:") ? 2 : 3 }
        var byBackdrop: [String: (keys: [String], art: AnimeCuratedArt)] = [:]
        for (key, art) in table {
            guard let bg = art.bg, !bg.contains("anilist.co"), art.logo != nil || art.name != nil else { continue }
            byBackdrop[bg, default: ([], art)].keys.append(key)
        }
        var out: [MediaItem] = []
        for (_, group) in byBackdrop.sorted(by: { $0.key < $1.key }) {
            guard let id = group.keys.min(by: { (rank($0), $0) < (rank($1), $1) }) else { continue }
            let art = group.art
            AnimeFormatRegistry.mark(id, isMovie: art.isMovie)
            if let country = art.country { AnimeOrigins.record(id, country) }
            out.append(MediaItem(id: id, type: .anime, title: art.name ?? "", poster: art.backdrop, backdrop: art.backdrop, logo: art.logoURL,
                                 overview: art.desc, year: AnimeText.year(art.year), genres: art.genres ?? []))
        }
        pool = out
        return out
    }
}

/// Artwork lookups for anime: TVDB art through Harbor's proxy, TMDB logos and backdrops, and the rule for which wins.
enum AnimeArtwork {
    private static let tvdbCache = AnimeMemoryCache<(backgrounds: [URL], logos: [URL], posters: [URL])>(limit: 120)
    private static let artCache = AnimeMemoryCache<AnimeArt>(limit: 600)

    // MARK: Quality rules

    static func isAniListBanner(_ url: URL?) -> Bool {
        url?.absoluteString.range(of: "anilistcdn/media/anime/banner/", options: .caseInsensitive) != nil
    }

    /// Real 16:9 art first (curated, TMDB, TVDB, then Kitsu's cover); an AniList banner is a 1900×400 strip and comes last.
    static func pickBackdrop(curated: URL? = nil, tvdb: URL? = nil, tmdb: URL? = nil, kitsu: URL? = nil, banner: URL? = nil) -> URL? {
        if let quality = [curated, tmdb, tvdb, kitsu].compactMap({ $0 }).first(where: { !isAniListBanner($0) }) { return quality }
        return banner ?? curated ?? kitsu ?? tmdb ?? tvdb
    }

    // MARK: TVDB (Harbor proxy)

    static func tvdbArt(series tvdbID: Int) async -> (backgrounds: [URL], logos: [URL], posters: [URL]) {
        let key = String(tvdbID)
        if let hit = tvdbCache.get(key) { return hit }
        guard let json = try? await HTTP.json(JSONValue.self, "https://harborcommunity.site/api/tvdb/artwork?series=\(tvdbID)", timeout: 15) else {
            return ([], [], [])
        }
        func urls(_ name: String) -> [URL] { (json[name]?.array ?? []).compactMap(\.url) }
        let art = (urls("backgrounds"), urls("clearLogos"), urls("posters"))
        tvdbCache.set(key, art, ttl: 30 * 60)
        return art
    }

    // MARK: TMDB

    private static func tmdb(_ path: String, _ params: [String: String]) async -> JSONValue? {
        let key = AnimePolicy.tmdbKey
        guard !key.isEmpty, var components = URLComponents(string: "https://api.themoviedb.org/3/\(path)") else { return nil }
        var items = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var headers: [String: String] = [:]
        // A v4 read token is a JWT and goes in the Authorization header; a v3 key is a query parameter.
        if key.count > 60 { headers["Authorization"] = "Bearer \(key)" } else { items.append(URLQueryItem(name: "api_key", value: key)) }
        components.queryItems = items
        guard let url = components.url, let data = try? await HTTP.data(url, headers: headers, ttl: 24 * 3600, timeout: 12) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private struct TMDBHit {
        var id: Int
        var name: String
        var year: Int?
        var isJapanese: Bool
        var isAnimation: Bool
        var popularity: Double
    }

    private static func compact(_ s: String) -> String { s.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    private static let stopwords: Set<String> = ["the", "a", "an", "of", "to", "and", "no", "wa", "ga", "wo", "season", "part"]
    private static func tokens(_ s: String) -> Set<String> {
        Set(s.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : " " }.split(separator: " ")
            .map { String($0) }.filter { $0.count > 1 && !stopwords.contains($0) })
    }

    private static func tmdbSearch(_ name: String, year: Int?, movie: Bool) async -> [TMDBHit] {
        var params = ["query": name, "include_adult": "false"]
        if let year { params[movie ? "year" : "first_air_date_year"] = String(year) }
        let json = await tmdb(movie ? "search/movie" : "search/tv", params)
        return (json?["results"]?.array ?? []).compactMap { h in
            guard let id = h["id"]?.int else { return nil }
            let title = movie ? (h["title"]?.string?.nilIfEmpty ?? h["original_title"]?.string) : (h["name"]?.string?.nilIfEmpty ?? h["original_name"]?.string)
            let japanese = movie ? h["original_language"]?.string == "ja"
                : ((h["origin_country"]?.array?.first?.string).map { $0 == "JP" } ?? (h["original_language"]?.string == "ja"))
            return TMDBHit(id: id, name: title ?? "", year: AnimeText.year(h[movie ? "release_date" : "first_air_date"]?.string),
                           isJapanese: japanese, isAnimation: (h["genre_ids"]?.array ?? []).contains { $0.int == 16 },
                           popularity: h["popularity"]?.double ?? 0)
        }
    }

    /// The TMDB id for an anime title: Japanese animation preferred, the year within one, and for films an exact title.
    static func tmdbMatch(_ name: String, year: Int?, movie: Bool, exact: Bool = false) async -> Int? {
        guard !name.isEmpty else { return nil }
        var hits = await tmdbSearch(name, year: year, movie: movie)
        if hits.isEmpty, year != nil { hits = await tmdbSearch(name, year: nil, movie: movie) }
        let query = compact(name), queryTokens = tokens(name), lowered = name.lowercased().trimmingCharacters(in: .whitespaces)
        func accept(_ hit: TMDBHit) -> Bool {
            let title = compact(hit.name)
            guard !query.isEmpty, !title.isEmpty else { return false }
            let exactTitle = query == title
            let yearMatch = year != nil && hit.year != nil && abs(hit.year! - year!) <= 1
            if exact { return exactTitle && (year == nil || hit.year == nil || yearMatch) }
            let hitTokens = tokens(hit.name)
            if !queryTokens.isSubset(of: hitTokens), !yearMatch, !exactTitle { return false }
            return exactTitle || title.contains(query) || query.contains(title) || !queryTokens.isDisjoint(with: hitTokens)
        }
        func score(_ hit: TMDBHit) -> Double {
            var s = 0.0
            let title = hit.name.lowercased().trimmingCharacters(in: .whitespaces)
            if lowered == title { s += 60 } else if title.hasPrefix(lowered) || lowered.hasPrefix(title) { s += 30 } else if title.contains(lowered) { s += 18 }
            if hit.isJapanese { s += 25 }
            if hit.isAnimation { s += 15 }
            if let year, let hitYear = hit.year { s += year == hitYear ? 20 : abs(year - hitYear) <= 1 ? 8 : 0 }
            return s + min(10, log1p(hit.popularity))
        }
        return hits.filter(accept).max { score($0) < score($1) }?.id
    }

    /// Logo and backdrop from TMDB's image set. English logos first, then Japanese, then textless; textless backdrops first.
    static func tmdbArt(tmdbID: Int, movie: Bool) async -> AnimeArt? {
        guard let images = await tmdb("\(movie ? "movie" : "tv")/\(tmdbID)/images", ["include_image_language": "en,ja,null"]) else { return nil }
        let order: [String?] = ["en", "ja", nil]
        func score(_ logo: JSONValue) -> Double {
            let language = logo["iso_639_1"]?.string
            let rank = order.firstIndex(of: language).map { Double(order.count - $0) * 100 } ?? 0
            let png = logo["file_path"]?.string?.lowercased().hasSuffix(".png") == true ? 5.0 : 0
            return rank + png + (logo["vote_average"]?.double ?? 0)
        }
        let logoPath = (images["logos"]?.array ?? []).max { score($0) < score($1) }?["file_path"]?.string
        let backdrops = images["backdrops"]?.array ?? []
        let textless = backdrops.first { $0["iso_639_1"]?.string == nil && $0["file_path"]?.string != nil }
        let backdropPath = (textless ?? backdrops.first { $0["file_path"]?.string != nil })?["file_path"]?.string
        return AnimeArt(backdrop: backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/original\($0)") },
                        logo: logoPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") }, tmdbID: tmdbID)
    }

    static func tmdbArt(title: String, year: Int?, movie: Bool, tmdbID: Int? = nil) async -> AnimeArt? {
        guard !AnimePolicy.tmdbKey.isEmpty else { return nil }
        var id = tmdbID
        if id == nil { id = await tmdbMatch(title, year: year, movie: movie, exact: movie) }
        guard let id else { return nil }
        return await tmdbArt(tmdbID: id, movie: movie)
    }

    // MARK: Hero art for a card

    /// Backdrop and logo for a hero slide: curated art, else TVDB, TMDB, Kitsu's cover, and an AniList banner last.
    static func heroArt(for item: MediaItem) async -> AnimeArt {
        guard item.isAnimeID else { return AnimeArt(backdrop: item.backdrop ?? item.poster, logo: item.logo) }
        let movie = item.isAnimeMovie
        let key = "\(movie ? "movie" : "tv"):\(item.id)"
        if let hit = artCache.get(key) { return hit }
        let curated = await AnimeCuratedArtTable.shared.art(item.id, isMovie: movie)
        var art: AnimeArt
        if let backdrop = curated?.backdrop {
            art = AnimeArt(backdrop: backdrop, logo: curated?.logoURL ?? item.logo)
        } else {
            art = await computeHeroArt(item, movie: movie)
            if let logo = curated?.logoURL { art.logo = logo }
        }
        artCache.set(key, art, ttl: 6 * 3600)
        return art
    }

    private static func computeHeroArt(_ item: MediaItem, movie: Bool) async -> AnimeArt {
        let addon = await AnimeKitsuAddon.meta(item.id)
        let year = AnimeText.year(addon?.releaseInfo) ?? item.year
        var names: [String] = []
        for name in [movie ? item.title : AnimeText.stripFranchiseSuffix(item.title),
                     movie ? "" : AnimeText.stripFranchiseSuffix(addon?.name ?? ""), addon?.name ?? ""] where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        var kitsuID = item.kitsuID ?? addon?.kitsuID
        if kitsuID == nil, let mal = item.malID { kitsuID = await AnimeIDMapper.shared.kitsuID(for: "mal:\(mal)") }

        var tvdb: (backgrounds: [URL], logos: [URL], posters: [URL]) = ([], [], [])
        if !movie, let kitsuID, let tvdbID = await AnimeIDMapper.shared.tvdb(kitsu: kitsuID) { tvdb = await tvdbArt(series: tvdbID) }
        var logo = tvdb.logos.first ?? addon?.logo
        if let background = tvdb.backgrounds.first { return AnimeArt(backdrop: background, logo: logo) }

        for name in names {
            if let hit = await tmdbArt(title: name, year: year, movie: movie), let backdrop = hit.backdrop {
                return AnimeArt(backdrop: backdrop, logo: logo ?? hit.logo, tmdbID: hit.tmdbID)
            }
        }
        if logo == nil, let name = addon?.name.nilIfEmpty ?? names.first, let hit = await tmdbArt(title: name, year: year, movie: movie) { logo = hit.logo }

        if let kitsuID, let cover = await KitsuClient.coverImage(kitsuID) { return AnimeArt(backdrop: cover, logo: logo) }
        var anilistID = item.id.hasPrefix("anilist:") ? Int(item.id.dropFirst(8)) : nil
        if anilistID == nil, let kitsuID { anilistID = await AnimeIDMapper.shared.anilist(kitsu: kitsuID) }
        if anilistID == nil, let mal = item.malID {
            let art = await AnimeAniList.art(malID: mal)
            if let banner = art.banner { return AnimeArt(backdrop: banner, logo: logo) }
            anilistID = art.id
        }
        if let anilistID, let banner = await AnimeAniList.art(anilistID).banner { return AnimeArt(backdrop: banner, logo: logo) }
        return AnimeArt(backdrop: addon?.background ?? item.backdrop ?? item.poster, logo: logo)
    }
}
