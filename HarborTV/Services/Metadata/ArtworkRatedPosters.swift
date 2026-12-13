import Foundation

/// Rated posters: RPDB by default, or any RPDB-compatible host / URL template set in `metadataPosterBaseURL`.
/// The URL scheme and the "keep the plain poster when the id cannot be expressed" rule follow upstream's `rpdb.ts`.
extension ArtworkService {
    enum RatedArtKind { case poster, backdrop }

    private struct RatedID {
        var imdb: String?
        var tmdb: String?
        var tvdb: String?
        /// "movie" or "series"
        var mediaType: String
    }

    /// The language poster services render their labels in: the first concrete artwork language, else the metadata language.
    private static var ratedPosterLanguage: String {
        for code in imageLanguagePriority() { if let code { return code } }
        return TMDBClient.shared.languageBase
    }

    /// The poster to show for an item: the rated poster when a key (or custom host) is set and the item has an id the
    /// service understands, otherwise `item.poster`.
    static func poster(for item: MediaItem) -> URL? { ratedArt(.poster, for: item, fallback: item.poster) }

    /// The 16:9 counterpart, for landscape cards.
    static func backdrop(for item: MediaItem) -> URL? { ratedArt(.backdrop, for: item, fallback: item.backdrop) }

    static func ratedArt(_ kind: RatedArtKind, for item: MediaItem, fallback: URL?) -> URL? {
        let type = item.type == .movie ? "movie" : "series"
        var id = RatedID(imdb: item.imdbID, tmdb: item.tmdbID.map(String.init), tvdb: nil, mediaType: type)
        if id.imdb == nil, id.tmdb == nil, item.id.hasPrefix("tvdb:"), Int(item.id.dropFirst(5)) != nil {
            id.tvdb = String(item.id.dropFirst(5))
            id.mediaType = "series"
        }
        guard id.imdb != nil || id.tmdb != nil || id.tvdb != nil else { return fallback }
        return ratedArt(kind, id: id, fallback: fallback,
                        key: AppSettings.shared[.rpdbKey].trimmingCharacters(in: .whitespaces),
                        base: AppSettings.shared[.metadataPosterBaseURL].trimmingCharacters(in: .whitespaces))
    }

    /// True when a rated poster needs an IMDb id this item does not have yet (resolve it with `TMDBIDResolver`).
    static func ratedPosterNeedsIMDbID(_ item: MediaItem) -> Bool {
        let key = AppSettings.shared[.rpdbKey].trimmingCharacters(in: .whitespaces)
        let base = AppSettings.shared[.metadataPosterBaseURL].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty || !base.isEmpty, item.imdbID == nil, item.tmdbID != nil else { return false }
        return ratedArt(.poster, for: item, fallback: nil) == nil
    }

    private static func ratedArt(_ kind: RatedArtKind, id: RatedID, fallback: URL?, key: String, base rawBase: String) -> URL? {
        var base = rawBase
        while base.hasSuffix("/") { base.removeLast() }
        guard !key.isEmpty || !base.isEmpty, AppSettings.shared[.metadataRatedPosters] else { return fallback }
        let host = base.lowercased()
        // Better Posters has no landscape endpoint.
        if kind == .backdrop, host.contains("btttr.cc") { return fallback }

        let string: String?
        if base.contains("{") {
            string = fillTemplate(base, id: id, kind: kind)
        } else if base.isEmpty {
            string = rpdbPath("https://api.ratingposterdb.com", key: key, id: id, kind: kind)
        } else if host.contains("ratingposterdb.com") {
            string = rpdbPath(base, key: key, id: id, kind: kind)
        } else if host.contains("btttr.cc") {
            string = id.imdb.map { withLanguage("\(base)/poster/imdb/poster-default/\($0).jpg") }
        } else if host.contains("pictorium") {
            string = nil
        } else if host.contains("postersplus") || host.contains("elfhosted") {
            string = postersPlusPath(base, id: id, kind: kind)
        } else {
            string = rpdbPath(base, key: key, id: id, kind: kind)
        }
        return string.flatMap { URL(string: $0) } ?? fallback
    }

    private static func rpdbPath(_ base: String, key: String, id: RatedID, kind: RatedArtKind) -> String? {
        guard !key.isEmpty else { return nil }
        let type = kind == .backdrop ? "backdrop-default" : "poster-default"
        if let imdb = id.imdb { return withLanguage("\(base)/\(key)/imdb/\(type)/\(imdb).jpg?fallback=true") }
        if let tmdb = id.tmdb { return withLanguage("\(base)/\(key)/tmdb/\(type)/\(id.mediaType)-\(tmdb).jpg?fallback=true") }
        if let tvdb = id.tvdb { return withLanguage("\(base)/\(key)/tvdb/\(type)/series-\(tvdb).jpg?fallback=true") }
        return nil
    }

    private static func postersPlusPath(_ base: String, id: RatedID, kind: RatedArtKind) -> String? {
        guard let imdb = id.imdb, let tmdb = id.tmdb else { return nil }
        var root = base
        if root.lowercased().hasSuffix("/poster") { root.removeLast("/poster".count) }
        let shape = kind == .backdrop ? "&shape=landscape" : ""
        return withLanguage("\(root)/poster?tmdb_id=\(tmdb)&imdb_id=\(imdb)&type=\(id.mediaType)\(shape)")
    }

    private static func fillTemplate(_ template: String, id: RatedID, kind: RatedArtKind) -> String? {
        guard let idToken = id.imdb ?? id.tmdb.map({ "\(id.mediaType)-\($0)" }) else { return nil }
        var out = template
        let shape = kind == .backdrop ? "landscape" : "poster"
        let usesShape = out.contains("{shape}")
        let usesLanguage = out.contains("{lang}")
        let language = ratedPosterLanguage
        // A token the template uses but the item cannot supply voids the whole URL.
        func substitute(_ token: String, _ value: String?) -> Bool {
            guard out.contains(token) else { return true }
            guard let value, !value.isEmpty else { return false }
            out = out.replacingOccurrences(of: token, with: value)
            return true
        }
        guard substitute("{shape}", shape), substitute("{lang}", language),
              substitute("{imdbId}", id.imdb), substitute("{imdb_id}", id.imdb),
              substitute("{tmdbId}", id.tmdb), substitute("{tmdb_id}", id.tmdb),
              substitute("{tmdb_id|imdb_id}", id.tmdb ?? id.imdb) else { return nil }
        _ = substitute("{type}", id.mediaType)
        _ = substitute("{mediaType}", id.mediaType)
        guard substitute("{id}", idToken) else { return nil }
        if kind == .backdrop, !usesShape, isShapeAware(out) { out = withQuery(out, "shape", shape) }
        if !usesLanguage, !language.isEmpty, isShapeAware(out) || out.lowercased().contains("btttr.cc") {
            out = withQuery(out, "lang", language)
        }
        return out
    }

    private static func isShapeAware(_ template: String) -> Bool {
        let lower = template.lowercased()
        return lower.contains("pictorium") || lower.contains("postersplus") || lower.contains("/api/poster/")
            || (lower.contains("/poster?") && (lower.contains("?tmdb_id=") || lower.contains("&tmdb_id=")))
    }

    private static func withLanguage(_ url: String) -> String {
        let language = ratedPosterLanguage
        return language.isEmpty ? url : withQuery(url, "lang", language)
    }

    private static func withQuery(_ url: String, _ name: String, _ value: String) -> String {
        if let regex = try? NSRegularExpression(pattern: "([?&])\(name)=[^&#]*", options: [.caseInsensitive]) {
            let range = NSRange(url.startIndex..., in: url)
            if regex.firstMatch(in: url, range: range) != nil {
                return regex.stringByReplacingMatches(in: url, range: range, withTemplate: "$1\(name)=\(value)")
            }
        }
        return "\(url)\(url.contains("?") ? "&" : "?")\(name)=\(value)"
    }
}
