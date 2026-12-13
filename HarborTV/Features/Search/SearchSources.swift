import Foundation

/// Title comparison without punctuation or case: "Bleach: Thousand-Year Blood War" equals "bleach thousand year blood war".
enum SearchText {
    static func key(_ value: String) -> String {
        let folded = value.precomposedStringWithCompatibilityMapping.lowercased()
        var out = ""
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    /// 3 exact, 2 prefix, 1 contains, 0 otherwise.
    static func matchScore(_ title: String, wanted: String) -> Int {
        guard !wanted.isEmpty else { return 0 }
        let name = key(title)
        if name == wanted { return 3 }
        if name.hasPrefix(wanted) { return 2 }
        return name.contains(wanted) ? 1 : 0
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        var current = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[y.count]
    }

    /// A person's name is "close" when one contains the other or they differ by a typo or two.
    static func nameIsClose(_ name: String, to query: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !q.isEmpty else { return false }
        if n.contains(q) || q.contains(n) { return true }
        return levenshtein(n, q) <= max(1, Int((Double(q.count) * 0.2).rounded()))
    }
}

/// Drops the same title arriving from several sources: by IMDb id, by TMDB id, then by name and year.
struct SearchDeduper {
    private var ids = Set<String>()
    private var titles: [String: [Int?]] = [:]

    private static func group(_ type: MediaType) -> String { type == .movie ? "movie" : "show" }

    private static func idKeys(_ item: MediaItem) -> [String] {
        var keys = ["id:\(item.id)"]
        if let imdb = item.imdbID?.nilIfEmpty { keys.append("imdb:\(imdb)") }
        if let tmdb = item.tmdbID { keys.append("tmdb:\(group(item.type)):\(tmdb)") }
        if let kitsu = item.kitsuID { keys.append("kitsu:\(kitsu)") }
        if let mal = item.malID { keys.append("mal:\(mal)") }
        return keys
    }

    func contains(_ item: MediaItem) -> Bool {
        if Self.idKeys(item).contains(where: ids.contains) { return true }
        let name = SearchText.key(item.title)
        guard !name.isEmpty, let years = titles["\(Self.group(item.type))|\(name)"] else { return false }
        // Two titles with one name are the same unless both carry a year and the years differ.
        return years.contains { $0 == nil || item.year == nil || $0 == item.year }
    }

    /// Registers `item`; false when it was already seen.
    @discardableResult
    mutating func insert(_ item: MediaItem) -> Bool {
        guard !contains(item) else { return false }
        Self.idKeys(item).forEach { ids.insert($0) }
        let name = SearchText.key(item.title)
        if !name.isEmpty { titles["\(Self.group(item.type))|\(name)", default: []].append(item.year) }
        return true
    }

    mutating func unique(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { insert($0) }
    }
}

/// What the title sources answered for one query.
struct SearchTitleAnswer: Sendable {
    var movies: [MediaItem] = []
    var shows: [MediaItem] = []
    var people: [Credit] = []
    /// TMDB popularity by item id, used to rank the top results.
    var popularity: [String: Double] = [:]
}

/// The network side of search. Stateless; every call is safe off the main actor.
enum SearchSources {
    /// Upstream gives each source 8 s before its row settles empty.
    static let sourceDeadline: Double = 8
    static let titleLimit = 12
    static let peopleLimit = 10
    static let animeLimit = 12
    static let channelLimit = 8
    static let minimumLength = 2

    /// Runs `operation`, giving up with `fallback` after `seconds`.
    static func withDeadline<T: Sendable>(_ seconds: Double = sourceDeadline, fallback: T,
                                          _ operation: @escaping @Sendable () async -> T) async -> T {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallback
        }
    }

    // MARK: TMDB

    /// TMDB multi search: movies and shows with a poster, people by popularity. Adult results are never requested.
    /// With `kidSafe`, only titles that pass the strict kid rules come back and people are left out.
    static func tmdb(_ query: String, kidSafe: Bool) async throws -> SearchTitleAnswer {
        let client = TMDBClient.shared
        var params = ["query": query, "include_adult": "false", "page": "1"]
        if let language = client.listLanguage { params["language"] = language }
        let page: TMDBRawPage<TMDBRawTitle> = try await client.get("search/multi", params, ttl: TMDBClient.TTL.search)
        let rows = page.results ?? []

        var answer = SearchTitleAnswer()
        var people: [(credit: Credit, popularity: Double)] = []
        for row in rows {
            if row.mediaType == "person" {
                if !kidSafe { people.append((client.credit(row), row.popularity ?? 0)) }
                continue
            }
            guard let kind = TMDBClient.kind(of: row), row.posterPath?.nilIfEmpty != nil, row.adult != true else { continue }
            let item = client.mediaItem(row, kind: kind, language: params["language"])
            if kidSafe {
                let genres = Set(row.genreIds ?? [])
                guard genres.isDisjoint(with: ParentalGate.excludedGenreIDs),
                      ParentalGate.isKidSafe(item), ParentalGate.hasKidGenres(item) else { continue }
            }
            answer.popularity[item.id] = row.popularity ?? 0
            if kind == .movie { answer.movies.append(item) } else { answer.shows.append(item) }
        }

        let words = query.split(whereSeparator: \.isWhitespace)
        if !kidSafe, words.count >= 2, !people.isEmpty || (answer.movies.isEmpty && answer.shows.isEmpty) {
            people.append(contentsOf: await fuzzyPeople(query, words: words.map(String.init), known: Set(people.map(\.credit.id))))
        }
        people.sort { $0.popularity > $1.popularity }

        answer.people = people.prefix(peopleLimit).map(\.credit)
        answer.movies = Array(answer.movies.prefix(titleLimit))
        answer.shows = Array(answer.shows.prefix(titleLimit))
        return answer
    }

    /// A misspelt full name finds nobody in multi search; retry people with the longest word and keep close names.
    private static func fuzzyPeople(_ query: String, words: [String], known: Set<Int>) async -> [(credit: Credit, popularity: Double)] {
        guard let token = words.filter({ $0.count >= 3 }).max(by: { $0.count < $1.count }) else { return [] }
        let client = TMDBClient.shared
        let params = ["query": token, "include_adult": "false", "language": "en-US"]
        guard let page: TMDBRawPage<TMDBRawTitle> = try? await client.get("search/person", params, ttl: TMDBClient.TTL.search) else { return [] }
        var seen = known
        return (page.results ?? []).compactMap { row in
            guard !seen.contains(row.id), SearchText.nameIsClose(row.displayTitle, to: query) else { return nil }
            seen.insert(row.id)
            return (client.credit(row), row.popularity ?? 0)
        }
    }

    // MARK: Cinemeta

    static func cinemeta(_ query: String, kidSafe: Bool) async -> SearchTitleAnswer {
        guard query.count >= minimumLength else { return SearchTitleAnswer() }
        async let movies = (try? CinemetaClient.search(.movie, query)) ?? []
        async let shows = (try? CinemetaClient.search(.series, query)) ?? []
        let keep: (MediaItem) -> Bool = { !kidSafe || (ParentalGate.isKidSafe($0) && ParentalGate.hasKidGenres($0)) }
        var answer = SearchTitleAnswer()
        answer.movies = Array(await movies.filter(keep).prefix(titleLimit))
        answer.shows = Array(await shows.filter(keep).prefix(titleLimit))
        return answer
    }

    // MARK: Anime

    /// Kitsu text search, most followed first. Adult-rated entries follow the "show adult" setting.
    static func anime(_ query: String) async -> [MediaItem] {
        guard query.count >= minimumLength else { return [] }
        let includeAdult = ParentalGate.includeAdult
        var seen = Set<String>()
        return await KitsuClient.search(query, limit: animeLimit)
            .filter { includeAdult || $0.ageRating?.uppercased() != "R18" }
            .map(\.mediaItem)
            .filter { seen.insert(SearchText.key($0.title)).inserted }
    }

    // MARK: Ranking

    /// The best matches across movies, shows and anime: exact titles first, then prefixes, then TMDB popularity.
    /// Anime only competes on a name match, as upstream's anime top match does.
    static func topResults(query: String, movies: [MediaItem], shows: [MediaItem], anime: [MediaItem],
                           popularity: [String: Double], limit: Int = 8) -> [MediaItem] {
        let wanted = SearchText.key(query)
        struct Candidate {
            let item: MediaItem
            let score: Int
            let popularity: Double
            let order: Int
        }
        var candidates: [Candidate] = []
        // Interleave so that sources without popularity (Cinemeta) still mix movies and shows.
        for index in 0..<max(movies.count, shows.count) {
            for list in [movies, shows] where index < list.count {
                let item = list[index]
                candidates.append(Candidate(item: item, score: SearchText.matchScore(item.title, wanted: wanted),
                                            popularity: popularity[item.id] ?? 0, order: candidates.count))
            }
        }
        for item in anime {
            let score = SearchText.matchScore(item.title, wanted: wanted)
            guard score == 3 || (score == 2 && wanted.count >= 4) else { continue }
            candidates.append(Candidate(item: item, score: score, popularity: 0, order: candidates.count))
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.popularity != $1.popularity { return $0.popularity > $1.popularity }
            return $0.order < $1.order
        }
        var deduper = SearchDeduper()
        return Array(deduper.unique(candidates.map(\.item)).prefix(limit))
    }

    /// Upstream promotes People above the title rows when the query is a person's name.
    static func queryNamesPerson(_ query: String, people: [Credit], topTitle: MediaItem?) -> Bool {
        let wanted = SearchText.key(query)
        guard let person = people.first, person.photo != nil, wanted.count >= 3 else { return false }
        let name = SearchText.key(person.name)
        if name == wanted { return true }
        if let topTitle, SearchText.key(topTitle.title) == wanted { return false }
        return name.hasPrefix(wanted)
    }
}
