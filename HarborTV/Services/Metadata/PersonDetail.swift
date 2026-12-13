import Foundation

/// One title in a person's filmography.
struct PersonFilmCredit: Codable, Hashable, Identifiable, Sendable {
    var item: MediaItem
    var character: String?
    var job: String?
    var department: String?
    var popularity: Double
    var voteCount: Int
    var voteAverage: Double
    var episodeCount: Int?
    /// Billing position in the cast.
    var order: Int?

    var id: String { "\(item.type.rawValue):\(item.tmdbID ?? 0):\(job ?? character ?? "")" }
    var isShow: Bool { item.type != .movie }
    /// What to print under the poster: the character, or the job for crew work.
    var roleText: String? { character?.nilIfEmpty ?? job?.nilIfEmpty }
}

/// A person as the Person view shows them.
struct PersonDetail: Codable, Hashable, Identifiable, Sendable {
    enum SectionID: String, Codable, CaseIterable, Sendable {
        case movies, shows, directing, writing, producing, otherCrew

        var title: String {
            switch self {
            case .movies: return "Movies"
            case .shows: return "Shows"
            case .directing: return "Directing"
            case .writing: return "Writing"
            case .producing: return "Producing"
            case .otherCrew: return "Other Work"
            }
        }
    }

    struct FilmSection: Codable, Hashable, Identifiable, Sendable {
        var id: SectionID
        var credits: [PersonFilmCredit]
    }

    enum FilmographySort: String, Codable, CaseIterable, Sendable { case popularity, rating, newest }

    var id: Int
    var name: String
    var biography: String
    var birthday: Date?
    var deathday: Date?
    var placeOfBirth: String?
    /// "Acting", "Directing", "Writing", …
    var knownForDepartment: String
    var photo: URL?
    var imdbID: String?
    var homepage: URL?
    /// Deduplicated acting credits, most popular first.
    var cast: [PersonFilmCredit]
    /// Crew credits, most popular first.
    var crew: [PersonFilmCredit]

    var age: Int? {
        guard let birthday else { return nil }
        return Calendar(identifier: .gregorian).dateComponents([.year], from: birthday, to: deathday ?? Date()).year
    }

    // Thresholds from upstream's Person view.
    private static let sectionCap = 48
    private static let knownForCount = 12
    private static let otherCrewMinimum = 4
    private static let otherCrewMaximum = 24
    private static let topPerformanceCount = 12
    private static let topPerformanceMinimum = 3
    private static let minimumVotesMovie = 200
    private static let minimumVotesShow = 100
    private static let directorJobs: Set<String> = ["Director"]
    private static let writerJobs: Set<String> = ["Writer", "Screenplay", "Story", "Teleplay", "Author", "Novel", "Original Story"]
    private static let producerJobs: Set<String> = ["Producer", "Executive Producer"]

    /// The work this person is best known for, in their main department.
    var knownFor: [PersonFilmCredit] {
        let pool: [PersonFilmCredit]
        if knownForDepartment == "Acting" || knownForDepartment.isEmpty {
            pool = cast.filter { !Self.isCameoOrGuest($0) }
        } else {
            pool = Self.dedupeByTitle(crew.filter { $0.department == knownForDepartment })
        }
        return Array(pool.sorted { Self.notableScore($0) > Self.notableScore($1) }.prefix(Self.knownForCount))
    }

    /// Best-rated performances; empty unless at least three qualify.
    var topRated: [PersonFilmCredit] {
        let ranked = Self.rankByRating(cast.filter { !Self.isCameoOrGuest($0) }, limit: Self.topPerformanceCount)
        return ranked.count >= Self.topPerformanceMinimum ? ranked : []
    }

    /// The filmography grouped as the Person view shows it; empty sections are dropped.
    func sections(sort: FilmographySort = .popularity, minimumRating: Double = 0) -> [FilmSection] {
        func crewIn(_ jobs: Set<String>) -> [PersonFilmCredit] { Self.dedupe(crew.filter { jobs.contains($0.job ?? "") }) }
        let other = Self.dedupe(crew.filter {
            !Self.directorJobs.contains($0.job ?? "") && !Self.writerJobs.contains($0.job ?? "") && !Self.producerJobs.contains($0.job ?? "")
        })
        let raw: [FilmSection] = [
            FilmSection(id: .movies, credits: cast.filter { !$0.isShow }),
            FilmSection(id: .shows, credits: cast.filter(\.isShow)),
            FilmSection(id: .directing, credits: crewIn(Self.directorJobs)),
            FilmSection(id: .writing, credits: crewIn(Self.writerJobs)),
            FilmSection(id: .producing, credits: crewIn(Self.producerJobs)),
            FilmSection(id: .otherCrew, credits: other.count > Self.otherCrewMinimum ? Array(other.prefix(Self.otherCrewMaximum)) : []),
        ]
        return raw.map { section in
            let filtered = minimumRating > 0 ? section.credits.filter { Self.meetsVoteFloor($0) && $0.voteAverage >= minimumRating } : section.credits
            return FilmSection(id: section.id, credits: Array(Self.sorted(filtered, by: sort).prefix(Self.sectionCap)))
        }.filter { !$0.credits.isEmpty }
    }

    // MARK: Ranking (upstream's filmography-rank and person-utils)

    private static func voteFloor(_ c: PersonFilmCredit) -> Int { c.isShow ? minimumVotesShow : minimumVotesMovie }
    private static func meetsVoteFloor(_ c: PersonFilmCredit) -> Bool { c.voteAverage > 0 && c.voteCount >= voteFloor(c) }

    private static func ratingPrior(_ credits: [PersonFilmCredit]) -> Double {
        let rated = credits.filter { $0.voteAverage > 0 && $0.voteCount > 0 }
        let votes = rated.reduce(0) { $0 + $1.voteCount }
        guard votes > 0 else { return 0 }
        return rated.reduce(0.0) { $0 + $1.voteAverage * Double($1.voteCount) } / Double(votes)
    }

    /// Bayesian average: few votes pull a score toward the person's own mean.
    private static func weightedRating(_ c: PersonFilmCredit, prior: Double) -> Double {
        let m = Double(voteFloor(c)), v = Double(max(0, c.voteCount))
        guard v + m > 0 else { return prior }
        return (v / (v + m)) * c.voteAverage + (m / (v + m)) * prior
    }

    private static func rankByRating(_ credits: [PersonFilmCredit], limit: Int) -> [PersonFilmCredit] {
        let eligible = credits.filter(meetsVoteFloor)
        guard !eligible.isEmpty else { return [] }
        let prior = ratingPrior(eligible)
        return Array(eligible.map { ($0, weightedRating($0, prior: prior)) }.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.0.voteCount != b.0.voteCount { return a.0.voteCount > b.0.voteCount }
            return a.0.item.title < b.0.item.title
        }.prefix(limit).map(\.0))
    }

    private static func sorted(_ credits: [PersonFilmCredit], by sort: FilmographySort) -> [PersonFilmCredit] {
        switch sort {
        case .popularity:
            return credits.sorted { $0.popularity > $1.popularity }
        case .newest:
            return credits.sorted { a, b in
                let ya = a.item.year ?? 0, yb = b.item.year ?? 0
                return ya == yb ? a.popularity > b.popularity : ya > yb
            }
        case .rating:
            let prior = ratingPrior(credits.filter(meetsVoteFloor))
            func rank(_ c: PersonFilmCredit) -> (Int, Double) { meetsVoteFloor(c) ? (1, weightedRating(c, prior: prior)) : (0, c.voteAverage) }
            return credits.sorted { a, b in
                let ra = rank(a), rb = rank(b)
                if ra.0 != rb.0 { return ra.0 > rb.0 }
                if ra.1 != rb.1 { return ra.1 > rb.1 }
                return a.popularity > b.popularity
            }
        }
    }

    /// Talk-show appearances, archive footage and uncredited bits do not belong in "known for".
    static func isCameoOrGuest(_ c: PersonFilmCredit) -> Bool {
        let ch = (c.character ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if ch.contains("(uncredited)") || ch.contains("archive footage") || ch.contains("archival footage") { return true }
        let isSelf = ["self", "himself", "herself", "themselves"].contains(ch)
            || ["self ", "self -", "himself ", "himself -", "herself ", "herself -"].contains(where: ch.hasPrefix)
        guard isSelf else { return false }
        return !(c.isShow && (c.episodeCount ?? 0) >= 8)
    }

    private static func notableScore(_ c: PersonFilmCredit) -> Double {
        let votes = Double(c.voteCount)
        if c.isShow {
            let episodes = Double(c.episodeCount ?? 0)
            if episodes < 3 { return votes * 0.25 }
            let boost = min(4.5, 1 + log2(episodes / 2))
            return votes * boost * ((c.order ?? 99) < 5 ? 1.4 : 1)
        }
        return votes * ((c.order ?? 99) < 5 ? 1.25 : 1)
    }

    private static func dedupe(_ credits: [PersonFilmCredit], key: (PersonFilmCredit) -> String) -> [PersonFilmCredit] {
        var best: [String: PersonFilmCredit] = [:]
        var order: [String] = []
        for credit in credits {
            let k = key(credit)
            if let existing = best[k] {
                if existing.popularity < credit.popularity { best[k] = credit }
            } else {
                best[k] = credit
                order.append(k)
            }
        }
        return order.compactMap { best[$0] }
    }

    private static func dedupe(_ credits: [PersonFilmCredit]) -> [PersonFilmCredit] {
        dedupe(credits) { "\($0.item.type.rawValue):\($0.item.tmdbID ?? 0):\($0.job ?? "")" }
    }

    private static func dedupeByTitle(_ credits: [PersonFilmCredit]) -> [PersonFilmCredit] {
        dedupe(credits) { "\($0.item.type.rawValue):\($0.item.tmdbID ?? 0)" }
    }

    // MARK: Loading

    /// Loads a person with their combined credits. Needs a TMDB key (Cinemeta has no people).
    static func load(id: Int) async throws -> PersonDetail {
        let client = TMDBClient.shared
        let language = client.language.isEmpty ? "en" : client.language
        let languageBase = TMDBClient.languageBase(language)
        let raw = try await client.person(id: id, language: language)
        let rawCast = raw.combinedCredits?.cast ?? []
        let rawCrew = raw.combinedCredits?.crew ?? []

        var name = raw.name ?? ""
        let needsEnglishName = !languageBase.isEmpty && languageBase != "en" && raw.originalName?.isEmpty == false && raw.name == raw.originalName
        let needsEnglishCredits = client.translateTitles && (rawCast + rawCrew).contains {
            TMDBClient.shouldUseEnglishTitle(localized: $0.displayTitle, original: $0.originalDisplayTitle,
                                             originalLanguage: $0.originalLanguage, targetLanguage: language, translateTitles: true)
        }
        var englishTitles: [String: String] = [:]
        if needsEnglishName || needsEnglishCredits,
           let english = try? await client.person(id: id, language: "en-US", withCredits: needsEnglishCredits) {
            if needsEnglishName, let englishName = english.name, !englishName.isEmpty { name = englishName }
            for credit in (english.combinedCredits?.cast ?? []) + (english.combinedCredits?.crew ?? []) {
                if let type = credit.mediaType, !credit.displayTitle.isEmpty { englishTitles["\(type):\(credit.id)"] = credit.displayTitle }
            }
        }

        func filmCredit(_ c: TMDBRawTitle) -> PersonFilmCredit? {
            guard let kind = TMDBClient.kind(of: c) else { return nil }
            let item = client.mediaItem(c, kind: kind, englishTitle: englishTitles["\(kind.rawValue):\(c.id)"], language: language)
            return PersonFilmCredit(item: item, character: c.character?.nilIfEmpty, job: c.job?.nilIfEmpty, department: c.department?.nilIfEmpty,
                                    popularity: c.popularity ?? 0, voteCount: c.voteCount ?? 0, voteAverage: c.voteAverage ?? 0,
                                    episodeCount: c.episodeCount, order: c.order)
        }
        let cast = dedupe(rawCast.compactMap(filmCredit)).sorted { $0.popularity > $1.popularity }
        let crew = rawCrew.compactMap(filmCredit).sorted { $0.popularity > $1.popularity }

        return PersonDetail(
            id: raw.id, name: name, biography: raw.biography ?? "", birthday: MetadataDates.day(raw.birthday),
            deathday: MetadataDates.day(raw.deathday), placeOfBirth: raw.placeOfBirth?.nilIfEmpty,
            knownForDepartment: raw.knownForDepartment ?? "",
            photo: TMDBClient.profile(raw.profilePath, size: TMDBClient.ImageSize.profileLarge),
            imdbID: (raw.externalIds?.imdbId ?? raw.imdbId)?.nilIfEmpty, homepage: raw.homepage.flatMap { URL(string: $0) },
            cast: cast, crew: crew)
    }

    /// The TMDB person id for a name (Cinemeta credits carry names only). `department` breaks ties between namesakes.
    static func findID(name: String, department: String? = nil) async -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let page = try? await TMDBClient.shared.searchPeople(trimmed) else { return nil }
        if let department {
            let wanted = department.lowercased()
            if let match = page.items.first(where: { ($0.role ?? "").lowercased() == wanted }) { return match.id }
        }
        return page.items.first?.id
    }

    /// This person's wins and nominations (Wikidata, by their IMDb "nm" id).
    func awards() async -> [AwardTally] {
        guard let imdbID, imdbID.hasPrefix("nm") else { return [] }
        return AwardsService.tally(await AwardsService.awards(imdbID: imdbID)).filter { $0.wins > 0 || $0.nominations > 0 }
    }
}

extension MetadataService {
    static func person(id: Int) async throws -> PersonDetail { try await PersonDetail.load(id: id) }
}
