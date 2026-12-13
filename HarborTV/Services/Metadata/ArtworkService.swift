import Foundation

/// Artwork picked from Fanart.tv.
struct FanartArtwork: Codable, Hashable, Sendable {
    var logo: URL?
    var backdrop: URL?
    var backdrops: [URL] = []
    var poster: URL?
    var seasonPosters: [Int: URL] = [:]
    var banner: URL?
    var thumb: URL?
}

/// Artwork beyond what a list row carries: language-aware TMDB logos and posters, Fanart.tv art and RPDB rated posters.
enum ArtworkService {
    // MARK: Language priority

    /// The configured artwork languages; nil stands for "the title's original language".
    static func imageLanguagePriority() -> [String?] {
        var out: [String?] = []
        for name in AppSettings.shared[.metadataImageLanguages] {
            let trimmed = name.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed == "original" {
                if !out.contains(where: { $0 == nil }) { out.append(nil) }
            } else if let code = languageCode(trimmed), !out.contains(code) {
                out.append(code)
            }
        }
        return out.isEmpty ? ["en", nil] : out
    }

    /// Accepts an ISO 639-1 code, a locale ("pt-BR") or an English language name ("French").
    private static func languageCode(_ name: String) -> String? {
        let base = name.split(separator: "-").first.map(String.init) ?? name
        if base.count == 2 { return base }
        let english = Locale(identifier: "en_US")
        return Locale.LanguageCode.isoLanguageCodes.first {
            $0.identifier.count == 2 && english.localizedString(forLanguageCode: $0.identifier)?.lowercased() == name
        }?.identifier
    }

    private static func effectiveOrder(originalLanguage: String?) -> [String?] {
        let original = originalLanguage.flatMap { languageCode($0.lowercased()) ?? $0.nilIfEmpty }
        var order: [String?] = []
        func add(_ code: String?) { if !order.contains(where: { $0 == code }) { order.append(code) } }
        for code in imageLanguagePriority() {
            if code == nil {
                if let original { add(original) }
                add(nil)
            } else {
                add(code)
            }
        }
        if let original { add(original) }
        add(nil)
        return order
    }

    /// The `include_image_language` value for TMDB image requests ("en,ja,null").
    static func imageLanguageParameter(originalLanguage: String?) -> String {
        effectiveOrder(originalLanguage: originalLanguage).map { $0 ?? "null" }.joined(separator: ",")
    }

    /// Higher is better; -1 when the language is not wanted at all.
    static func imageLanguageRank(_ iso: String?, originalLanguage: String?) -> Int {
        let order = effectiveOrder(originalLanguage: originalLanguage)
        let wanted = iso?.nilIfEmpty
        guard let index = order.firstIndex(where: { $0 == wanted }) else { return -1 }
        return order.count - index
    }

    // MARK: TMDB selection

    /// The best logo for the language priority: language first, then PNG over SVG, then votes.
    static func pickLogo(_ logos: [TMDBRawImage]?, originalLanguage: String?) -> URL? {
        guard let logos, !logos.isEmpty else { return nil }
        func score(_ logo: TMDBRawImage) -> Double {
            let rank = imageLanguageRank(logo.iso6391, originalLanguage: originalLanguage)
            let base = rank >= 0 ? Double(rank) * 100 : 0
            let png: Double = logo.filePath?.lowercased().hasSuffix(".png") == true ? 5 : 0
            return base + png + (logo.voteAverage ?? 0)
        }
        let best = logos.enumerated().max { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa == sb ? a.offset > b.offset : sa < sb
        }?.element
        return TMDBClient.logo(best?.filePath)
    }

    /// The best poster for the language priority.
    static func pickPoster(_ posters: [TMDBRawImage]?, originalLanguage: String?) -> URL? {
        guard let posters, !posters.isEmpty else { return nil }
        let best = posters.enumerated().max { a, b in
            let ra = imageLanguageRank(a.element.iso6391, originalLanguage: originalLanguage)
            let rb = imageLanguageRank(b.element.iso6391, originalLanguage: originalLanguage)
            if ra != rb { return ra < rb }
            let va = a.element.voteAverage ?? 0, vb = b.element.voteAverage ?? 0
            return va == vb ? a.offset > b.offset : va < vb
        }?.element
        return TMDBClient.poster(best?.filePath)
    }

    /// Backdrops without baked-in title text (TMDB tags those with no language).
    static func textlessBackdrops(_ backdrops: [TMDBRawImage]?) -> [TMDBRawImage] {
        (backdrops ?? []).filter { $0.iso6391 == nil && $0.filePath?.isEmpty == false }
    }

    /// Unique image URLs, best voted first.
    static func urls(_ images: [TMDBRawImage]?, size: String, limit: Int) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        let sorted = (images ?? []).enumerated().sorted { a, b in
            let va = a.element.voteAverage ?? 0, vb = b.element.voteAverage ?? 0
            return va == vb ? a.offset < b.offset : va > vb
        }
        for (_, image) in sorted {
            guard let path = image.filePath, !path.isEmpty, seen.insert(path).inserted,
                  let url = TMDBClient.image(path, size: size) else { continue }
            out.append(url)
            if out.count >= limit { break }
        }
        return out
    }

    /// A title logo from TMDB in the preferred artwork language. Needs a TMDB key.
    static func tmdbLogo(kind: TMDBKind, id: Int, originalLanguage: String? = nil) async -> URL? {
        guard let images = try? await TMDBClient.shared.images(kind: kind, id: id, originalLanguage: originalLanguage) else { return nil }
        return pickLogo(images.logos, originalLanguage: originalLanguage)
    }

    /// Up to twelve backdrops for a title, textless ones first.
    static func tmdbBackdrops(kind: TMDBKind, id: Int) async -> [URL] {
        guard let images = try? await TMDBClient.shared.images(kind: kind, id: id) else { return [] }
        let sorted = (images.backdrops ?? []).enumerated().sorted { a, b in
            let ta = a.element.iso6391 == nil, tb = b.element.iso6391 == nil
            if ta != tb { return ta }
            let va = a.element.voteAverage ?? 0, vb = b.element.voteAverage ?? 0
            return va == vb ? a.offset < b.offset : va > vb
        }.map(\.element)
        var seen = Set<String>()
        var out: [URL] = []
        for image in sorted {
            guard let path = image.filePath, seen.insert(path).inserted, let url = TMDBClient.backdrop(path) else { continue }
            out.append(url)
            if out.count >= 12 { break }
        }
        return out
    }

    /// A season poster in the metadata language, then English, then textless.
    static func tmdbSeasonPoster(showID: Int, season: Int) async -> URL? {
        guard showID > 0, season >= 0 else { return nil }
        let base = TMDBClient.shared.languageBase.isEmpty ? "en" : TMDBClient.shared.languageBase
        let languages = [base, "en", "null"].metadataUniqued { $0 }
        let fetched: TMDBRawImages? = try? await TMDBClient.shared.get(
            "tv/\(showID)/season/\(season)/images",
            ["language": base, "include_image_language": languages.joined(separator: ",")], ttl: TMDBClient.TTL.detail)
        guard let images = fetched else { return nil }
        func rank(_ image: TMDBRawImage) -> Int { languages.firstIndex(of: image.iso6391?.nilIfEmpty ?? "null") ?? -1 }
        let best = (images.posters ?? []).filter { rank($0) >= 0 && $0.filePath?.isEmpty == false }.enumerated().min { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            let va = a.element.voteAverage ?? 0, vb = b.element.voteAverage ?? 0
            return va == vb ? a.offset < b.offset : va > vb
        }?.element
        return TMDBClient.poster(best?.filePath)
    }

    // MARK: Fanart.tv

    private static let fanartBase = "https://webservice.fanart.tv/v3"
    private static let fanartTTL: TimeInterval = 6 * 60 * 60

    private struct FanartItem: Decodable {
        var url: String?
        var lang: String?
        var likes: String?
        var season: String?

        enum CodingKeys: String, CodingKey { case url, lang, likes, season }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try? c.decodeIfPresent(String.self, forKey: .url)
            lang = try? c.decodeIfPresent(String.self, forKey: .lang)
            if let s = try? c.decodeIfPresent(String.self, forKey: .likes) { likes = s }
            else if let n = try? c.decodeIfPresent(Int.self, forKey: .likes) { likes = String(n) }
            if let s = try? c.decodeIfPresent(String.self, forKey: .season) { season = s }
            else if let n = try? c.decodeIfPresent(Int.self, forKey: .season) { season = String(n) }
        }
    }

    private struct FanartPayload: Decodable {
        var hdmovielogo, movielogo, movieposter, moviebackground, moviethumb, moviebanner: [FanartItem]?
        var hdtvlogo, clearlogo, tvthumb, showbackground, tvbanner, tvposter, seasonposter: [FanartItem]?
    }

    /// English first, then language-neutral ("00"), then by likes.
    private static func ranked(_ items: [FanartItem]?) -> [FanartItem] {
        func weight(_ item: FanartItem) -> Double { item.lang == "en" ? 1 : item.lang == "00" ? 0.5 : 0 }
        return (items ?? []).enumerated().sorted { a, b in
            let wa = weight(a.element), wb = weight(b.element)
            if wa != wb { return wa > wb }
            let la = Int(a.element.likes ?? "") ?? 0, lb = Int(b.element.likes ?? "") ?? 0
            return la == lb ? a.offset < b.offset : la > lb
        }.map(\.element)
    }

    private static func first(_ items: [FanartItem]?) -> URL? { ranked(items).first?.url.flatMap { URL(string: $0) } }
    private static func all(_ items: [FanartItem]?) -> [URL] { ranked(items).compactMap { $0.url.flatMap { URL(string: $0) } } }

    private static func fanart(_ path: String) async -> FanartPayload? {
        let key = AppSettings.shared[.fanartKey].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return try? await HTTP.json(FanartPayload.self, "\(fanartBase)\(path)?api_key=\(MetadataSupport.percentEncode(key))", ttl: fanartTTL)
    }

    /// Fanart.tv art for a movie, by TMDB id. Nil without a Fanart key or when Fanart has nothing.
    static func fanartMovie(tmdbID: Int) async -> FanartArtwork? {
        guard let j = await fanart("/movies/\(tmdbID)") else { return nil }
        let backdrops = all(j.moviebackground)
        return FanartArtwork(logo: first(j.hdmovielogo) ?? first(j.movielogo), backdrop: backdrops.first, backdrops: backdrops,
                             poster: first(j.movieposter), banner: first(j.moviebanner), thumb: first(j.moviethumb))
    }

    /// Fanart.tv art for a show, by TVDB id (TMDB's external ids carry it).
    static func fanartShow(tvdbID: Int) async -> FanartArtwork? {
        guard let j = await fanart("/tv/\(tvdbID)") else { return nil }
        let backdrops = all(j.showbackground)
        var seasons: [Int: URL] = [:]
        for item in ranked(j.seasonposter) {
            guard let n = item.season.flatMap(Int.init), n >= 0, seasons[n] == nil, let url = item.url.flatMap({ URL(string: $0) }) else { continue }
            seasons[n] = url
        }
        return FanartArtwork(logo: first(j.hdtvlogo) ?? first(j.clearlogo), backdrop: backdrops.first, backdrops: backdrops,
                             poster: first(j.tvposter), seasonPosters: seasons, banner: first(j.tvbanner), thumb: first(j.tvthumb))
    }

    /// Fanart.tv art for whatever ids are at hand: movies need a TMDB id, shows a TVDB id (looked up from TMDB when missing).
    static func fanart(kind: TMDBKind, tmdbID: Int?, tvdbID: Int? = nil) async -> FanartArtwork? {
        guard !AppSettings.shared[.fanartKey].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if kind == .movie { return tmdbID == nil ? nil : await fanartMovie(tmdbID: tmdbID!) }
        var tvdb = tvdbID
        if tvdb == nil, let tmdbID { tvdb = (try? await TMDBClient.shared.externalIDs(kind: .tv, id: tmdbID))?.tvdbId }
        guard let tvdb, tvdb > 0 else { return nil }
        return await fanartShow(tvdbID: tvdb)
    }
}
