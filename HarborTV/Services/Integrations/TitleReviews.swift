import Foundation

/// What other people wrote about a title: Trakt comments for films and series, AniList reviews for anime.
struct TitleReview: Identifiable, Hashable, Sendable {
    var id: Int
    var author: String
    var text: String
    /// 1 to 10.
    var score: Double?
    var likes: Int
    var date: Date?
    var isSpoiler: Bool

    /// Two facts for the line under the name: the score and the day.
    var facts: String {
        [score.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) of 10" }, date?.formatted(date: .abbreviated, time: .omitted),
         likes > 0 ? "\(likes) \(likes == 1 ? "like" : "likes")" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

enum TitleReviews {
    struct Unavailable: LocalizedError { var errorDescription: String? { "Reviews can't be reached right now." } }

    /// The most liked comments on Trakt. No account needed.
    static func trakt(for item: MediaItem, episode: Episode? = nil) async throws -> [TitleReview] {
        guard let target = TraktTarget(item: item, episode: episode) else { return [] }
        let path: String
        switch target {
        case .movie(let ids): path = "/movies/\(try slug(ids))"
        case .show(let ids): path = "/shows/\(try slug(ids))"
        case .episode(let show, let season, let number): path = "/shows/\(try slug(show))/seasons/\(season)/episodes/\(number)"
        }
        let rows: [JSONValue]
        do { rows = try await TraktAPI.json("\(path)/comments/likes?limit=40", authed: false).array ?? [] }
        catch let failure as TraktAPI.Failure where failure.status == 404 { return [] }
        return rows.compactMap { row in
            guard let id = row["id"]?.int, let raw = row["comment"]?.string else { return nil }
            let text = plain(raw)
            guard !text.isEmpty else { return nil }
            return TitleReview(id: id, author: row["user"]?["name"]?.string?.nilIfEmpty ?? row["user"]?["username"]?.string?.nilIfEmpty ?? "Trakt user", text: text,
                               score: row["user_stats"]?["rating"]?.double.flatMap { $0 > 0 ? $0 : nil }, likes: row["likes"]?.int ?? 0,
                               date: row["created_at"]?.string.flatMap(day), isSpoiler: row["spoiler"]?.bool == true || raw.lowercased().contains("[spoiler]"))
        }
    }

    /// Trakt takes an IMDb id or its own in these paths; a bare TMDB id would be read as one of its own.
    private static func slug(_ ids: TraktIDs) throws -> String {
        guard let imdb = ids.imdb else { throw Unavailable() }
        return imdb
    }

    /// The best rated reviews on AniList.
    static func anilist(_ id: Int) async throws -> [TitleReview] {
        guard let rows = await AnimeAniList.reviews(id) else { throw Unavailable() }
        return rows.compactMap { row in
            guard let id = row["id"]?.int, let text = row["body"]?.string.map(plain), !text.isEmpty else { return nil }
            return TitleReview(id: id, author: row["user"]?["name"]?.string?.nilIfEmpty ?? "AniList user", text: text,
                               score: row["score"]?.double.flatMap { $0 > 0 ? $0 / 10 : nil }, likes: row["rating"]?.int ?? 0,
                               date: row["createdAt"]?.double.map(Date.init(timeIntervalSince1970:)),
                               isSpoiler: row["body"]?.string?.contains("~!") == true)
        }
    }

    private static func day(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601.year().month().day())
    }

    /// Takes the markup of both sites out: spoiler tags, pictures, links, bold and centered text.
    static func plain(_ raw: String) -> String {
        var text = raw
        for (pattern, with) in [(#"(?i)\[/?spoiler\]|~!|!~|~~~|__|\*\*|</?[a-z][^>]*>"#, ""), (#"(?i)(img|youtube|webm)\d*%?\([^)]*\)"#, ""),
                                (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"(?m)^\s*#{1,6}\s*"#, ""), (#"\n{3,}"#, "\n\n")] {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        for (entity, character) in [("&quot;", "\""), ("&#039;", "'"), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
