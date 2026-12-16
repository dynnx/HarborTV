import Foundation

/// A parsed offer on its way through the pipeline.
struct StreamCandidate: Sendable {
    var offer: StreamOffer
    var facts: ParsedStreamFacts
    var addon: StreamAddonRef
    var returnIndex: Int
    var key: String
}

struct StreamTrustOptions: Sendable {
    enum Kind: Sendable { case movie, series }
    var kind: Kind?
    var expectedTitle: String?
    var expectedYear: Int?
    var expectedSeason: Int?
    var expectedEpisode: Int?
    var releaseDate: Date?
    /// Scam-score rejections are skipped when set.
    var allowCam = false
    var strict = true
    var disabled = false
    var isAnime = false
    /// Other names the title is released under (romaji, English, original, abbreviations). A release may match any
    /// of them; for an anime series, empty skips the title check.
    var expectedTitles: [String] = []
    var now = Date()
}

/// Stage two: drop offers that cannot be the requested title. A port of harbor-core's `trust.rs`;
/// reason codes are upstream's.
enum StreamTrust {
    private static let mib: Int64 = 1_048_576
    private static let gib: Int64 = 1_073_741_824
    private static let tinyStubFloor: Int64 = 5 * 1_048_576
    private static let filenameBlacklist = [".exe", ".zip", ".rar", ".lnk", ".scr", ".bat", ".iso", ".img"]
    private static let fakeGroups: Set<String> = ["LAMA", "DJT", "TELLY", "RUDE", "TELESYNC", "TELESYNCH", "DRAGONMONEY"]

    private static let shortFormat = StreamRx.i(#"\b(short|shorts|mini|mini[\s.\-_]?episode|ova|special|specials|skit|sketch|chibi|micro|webisode|vignette|interlude)\b"#)
    private static let placeholderBanner = StreamRx.i(#"(?:🚫|⚠️?|❗|ℹ️?)\s*(?:no\s+streams?\s+(?:found|available)|streams?\s+filtered|streams?\s+blocked|filtered)"#)
    private static let statusLine = StreamRx.i(#"\b(?:expires?\s+in|days?\s+left|premium\s+(?:active|expir(?:ed|ing))|api\s+limit|quota\s+used)\b"#)
    private static let videoExtension = StreamRx.i(#"\.(mkv|mp4|m4v|avi|webm|mov|ts)(\?|$)"#)
    private static let trailer = StreamRx.i(#"(?:^|[^a-z0-9])(?:trailer|teaser|tlr|trl|tra(?:iler)?|sneak[\s.\-_]?peek|preview|behind[\s.\-_]?the[\s.\-_]?scenes|featurette|making[\s.\-_]?of|deleted[\s.\-_]?scene|bloopers?|gag[\s.\-_]?reel|extras?|promo)(?:$|[^a-z0-9])"#)
    private static let fakeStudio = StreamRx.i(#"(?:^|[^a-z0-9])(?:dragon[\s._-]?money|telesynch)(?:$|[^a-z0-9])"#)
    private static let sequelTail = StreamRx.i(#"(?:\s|^)(\d{1,2}|[ivx]+)\s*$"#)
    private static let numberNameTail = StreamRx.i(#"(?:\bno\.?|\bnr\.?|\bnumber|#|n°|№)\s*(?:\d{1,2}|[ivx]+)\s*$"#)
    private static let yearParen = StreamRx(#"\(\d{4}\)"#)
    private static let partWord = StreamRx.i(#"\b(part|chapter|vol|volume)\b"#)
    private static let word = StreamRx(#"[a-z0-9]+"#)
    private static let stopwords: Set<String> = ["the", "a", "an", "of", "and", "in", "to", "for", "on", "at", "by", "is", "or", "as",
                                                 "from", "with", "into", "movie", "film"]
    private static let romans: [String: Int] = ["ii": 2, "iii": 3, "iv": 4, "v": 5, "vi": 6, "vii": 7, "viii": 8, "ix": 9, "x": 10]
    private static let numberWords: [Int: String] = [2: "two", 3: "three", 4: "four", 5: "five", 6: "six", 7: "seven", 8: "eight", 9: "nine", 10: "ten"]

    // (in cinemas, normal, older catalogue) minimum bytes per resolution.
    private static func floor(_ table: [StreamResolution: (Int64, Int64, Int64)], _ r: StreamResolution, inCinema: Bool, older: Bool) -> Int64 {
        let row = table[r] ?? (0, 0, 0)
        return older ? row.2 : inCinema ? row.0 : row.1
    }
    private static let movieMinimum: [StreamResolution: (Int64, Int64, Int64)] = [
        .uhd: (2560 * mib, 1536 * mib, 600 * mib), .p1080: ((gib * 6 + 4) / 5, 700 * mib, 250 * mib),
        .p720: (600 * mib, 400 * mib, 120 * mib), .p480: (250 * mib, 150 * mib, 50 * mib), .sd: (200 * mib, 100 * mib, 25 * mib),
    ]
    private static let episodeMinimum: [StreamResolution: (Int64, Int64, Int64)] = [
        .uhd: (1024 * mib, 600 * mib, 200 * mib), .p1080: (400 * mib, 250 * mib, 100 * mib),
        .p720: (200 * mib, 120 * mib, 40 * mib), .p480: (80 * mib, 50 * mib, 12 * mib), .sd: (50 * mib, 30 * mib, 8 * mib),
    ]
    private static let animeEpisodeMinimum: [StreamResolution: (Int64, Int64, Int64)] = [
        .uhd: (600 * mib, 400 * mib, 150 * mib), .p1080: (220 * mib, 150 * mib, 50 * mib),
        .p720: (100 * mib, 60 * mib, 20 * mib), .p480: (40 * mib, 28 * mib, 8 * mib), .sd: (25 * mib, 18 * mib, 5 * mib),
    ]

    static func apply(_ candidates: [StreamCandidate], _ options: StreamTrustOptions) -> (keep: [StreamCandidate], rejected: [(StreamCandidate, String)]) {
        if options.disabled { return (candidates, []) }
        let inCinema = isInCinemaWindow(options.releaseDate, now: options.now)
        let older = isOlderCatalog(options.releaseDate, expectedYear: options.expectedYear, now: options.now)
        var keep: [StreamCandidate] = []
        var rejected: [(StreamCandidate, String)] = []
        keep.reserveCapacity(candidates.count)
        for candidate in candidates {
            if let reason = check(candidate, options, inCinema: inCinema, older: older) { rejected.append((candidate, reason)) }
            else { keep.append(candidate) }
        }
        return (keep, rejected)
    }

    static func isInCinemaWindow(_ releaseDate: Date?, now: Date = Date()) -> Bool {
        guard let releaseDate else { return false }
        let days = now.timeIntervalSince(releaseDate) / 86_400
        return days > -90 && days < 60
    }

    static func isOlderCatalog(_ releaseDate: Date?, expectedYear: Int?, now: Date = Date()) -> Bool {
        if let releaseDate { return now.timeIntervalSince(releaseDate) / 86_400 > 730 }
        if let expectedYear { return currentYear(now) - expectedYear > 2 }
        return false
    }

    static func currentYear(_ now: Date = Date()) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.component(.year, from: now)
    }

    private static func check(_ c: StreamCandidate, _ o: StreamTrustOptions, inCinema: Bool, older: Bool) -> String? {
        let offer = c.offer
        let s = c.facts
        let strict = o.strict

        if offer.url == nil && offer.infoHash == nil && offer.ytId == nil && offer.externalUrl == nil { return "no-playable-source" }

        let titleNameDescription = "\(offer.title ?? "") \(offer.name ?? "") \(offer.description ?? "")"
        if placeholderBanner.test(titleNameDescription) { return "addon-placeholder-banner" }

        let hintFilename = offer.behaviorHints?.filename ?? ""
        let urlIsVideo = offer.url.map(videoExtension.test) ?? false
        if offer.infoHash == nil && !urlIsVideo && statusLine.test(titleNameDescription) {
            let hasVideoSize = (offer.behaviorHints?.videoSize ?? 0) != 0
            if !hasVideoSize && hintFilename.isEmpty { return "addon-status-card" }
        }

        let filename = hintFilename.lowercased()
        let haystack = "\(filename) \((offer.title ?? "").lowercased()) \((offer.name ?? "").lowercased())"
        for ext in filenameBlacklist where filename.hasSuffix(ext) { return "suspicious-extension:\(ext)" }
        if trailer.test(haystack) { return "trailer-or-extra" }
        if s.releaseGroupNormalized.map(fakeGroups.contains) == true || fakeStudio.test(haystack) { return "known-fake-group" }
        if let size = s.size, size < tinyStubFloor { return "size-stub" }

        let isMovie = o.kind == .movie
        let isSeries = o.kind == .series
        let theater = s.source.isTheater

        if isMovie, let size = s.size, size < floor(movieMinimum, s.resolution, inCinema: inCinema, older: older) {
            return "movie-stub-too-small-for-\(s.resolution.rawValue)"
        }
        if isMovie && inCinema && !theater, let size = s.size {
            let megabytes = Int((Double(size) / Double(mib)).rounded())
            if size < 250 * mib { return "new-release-virus-\(megabytes)mb" }
            if size < 500 * mib && !isShortFormat(offer) { return "new-release-stub-\(megabytes)mb" }
        }
        if isMovie && !o.isAnime && (s.seasonPack || s.season != nil || s.episode != nil) { return "series-result-for-movie" }
        if strict && isMovie && !o.isAnime && inCinema && o.expectedYear != nil && s.year == nil
            && s.source == .other && s.resolution == .sd {
            return "cinema-bare-untagged"
        }
        if strict && isMovie, !titlesToCheck(o).isEmpty, !s.parsedTitle.isEmpty,
           !titlesToCheck(o).contains(where: {
               titleMatches(expected: $0, parsed: s.parsedTitle, parsedYear: s.year, expectedYear: o.expectedYear, now: o.now)
           }) {
            return "title-mismatch"
        }
        if strict && isMovie && inCinema, let streamYear = s.year, let expectedYear = o.expectedYear, streamYear != expectedYear {
            return "cinema-year-mismatch:\(streamYear)-vs-\(expectedYear)"
        }
        if strict && isMovie, let expected = o.expectedTitle, let sequel = sequelMarker(expected), sequel >= 2 {
            let names = "\(filename) \(offer.title ?? "")".lowercased()
            if !hasSequelToken(names, sequel) { return "filename-missing-sequel" }
        }
        if strict && isMovie && inCinema {
            let web: Set<StreamSourceKind> = [.webDL, .webRip, .bdRip, .hdRip]
            if s.source == .bluRay || s.remux { return "fresh-cinema-fake-bluray" }
            if s.resolution == .uhd && web.contains(s.source) { return "fresh-cinema-fake-4k-web" }
            if (s.resolution == .p1080 || s.resolution == .p720) && web.contains(s.source) { return "fresh-cinema-fake-web" }
            if s.source == .hdtv && (s.resolution == .uhd || s.resolution == .p1080) { return "fresh-cinema-fake-hdtv" }
        }

        if isSeries, let size = s.size, !isShortFormat(offer) {
            let table = o.isAnime ? animeEpisodeMinimum : episodeMinimum
            if size < floor(table, s.resolution, inCinema: inCinema, older: older) {
                return "episode-stub-too-small-for-\(s.resolution.rawValue)"
            }
        }
        if strict && isSeries && !o.isAnime, !titlesToCheck(o).isEmpty, !s.parsedTitle.isEmpty,
           !titlesToCheck(o).contains(where: {
               titleMatches(expected: $0, parsed: s.parsedTitle, parsedYear: s.year, expectedYear: o.expectedYear, now: o.now)
           }) {
            return "title-mismatch"
        }
        if strict && isSeries && o.isAnime && !o.expectedTitles.isEmpty && !s.parsedTitle.isEmpty,
           !o.expectedTitles.contains(where: { titleTokensPresent(expected: $0, parsed: s.parsedTitle) }) {
            return "anime-title-mismatch"
        }

        // An addon that names the file inside the torrent has already matched the episode.
        let hasFileIndex = offer.fileIdx != nil
        if strict && !o.isAnime && !hasFileIndex && !s.seasonPack {
            if let expected = o.expectedSeason, let season = s.season, season != expected {
                return "season-mismatch:\(season)-vs-\(expected)"
            }
            if let expected = o.expectedEpisode, let episode = s.episode,
               expected < episode || expected > (s.episodeEnd ?? episode) {
                return "episode-mismatch:\(episode)-vs-\(expected)"
            }
        }
        if s.scamScore >= 5 && !o.allowCam && !older { return "scam-score-\(s.scamScore)" }
        return nil
    }

    private static func isShortFormat(_ offer: StreamOffer) -> Bool {
        shortFormat.test("\(offer.behaviorHints?.filename ?? "") \(offer.title ?? "") \(offer.name ?? "")")
    }

    private static func hasSequelToken(_ haystack: String, _ sequel: Int) -> Bool {
        let digit = String(sequel)
        let roman = romans.first { $0.value == sequel }?.key
        let name = numberWords[sequel]
        return word.all(haystack).contains { $0.text == digit || $0.text == roman || $0.text == name }
    }

    /// The trailing sequel number of a title ("Dune: Part Two" has none, "Cars 3" → 3, "Rocky IV" → 4).
    static func sequelMarker(_ title: String) -> Int? {
        let trimmed = partWord.replacing(yearParen.replacing(title)).trimmingCharacters(in: .whitespaces)
        if numberNameTail.test(trimmed) { return nil }
        guard let token = sequelTail.first(trimmed)?[1]?.lowercased() else { return nil }
        if token.allSatisfy(\.isNumber) {
            guard let n = Int(token), (2...20).contains(n) else { return nil }
            return n
        }
        return romans[token]
    }

    private static func yearTolerance(_ expectedYear: Int?, now: Date) -> Int {
        guard let expectedYear else { return 1 }
        let age = currentYear(now) - expectedYear
        return age >= 30 ? 4 : age >= 15 ? 3 : age >= 5 ? 2 : 1
    }

    static func titleMatches(expected: String, parsed: String, parsedYear: Int?, expectedYear: Int?, now: Date = Date()) -> Bool {
        let expectedSequel = sequelMarker(expected)
        let parsedSequel = sequelMarker(parsed)
        let tolerance = yearTolerance(expectedYear, now: now)
        func yearsAgree() -> Bool {
            guard let expectedYear, let parsedYear else { return false }
            return abs(parsedYear - expectedYear) <= tolerance
        }
        if let e = expectedSequel, let p = parsedSequel, e != p { return false }
        if expectedSequel != nil && parsedSequel == nil && !yearsAgree() { return false }
        if expectedSequel == nil, let p = parsedSequel, p >= 2, !yearsAgree() { return false }

        let expectedTokens = tokenize(expected)
        let parsedTokens = tokenize(parsed)
        if expectedTokens.isEmpty || parsedTokens.isEmpty { return true }
        let overlap = countOverlap(expectedTokens, Set(parsedTokens))
        let reverse = countOverlap(parsedTokens, Set(expectedTokens))
        if expectedTokens.count <= 2 && max(parsedTokens.count - overlap, 0) > 2 { return false }
        return Double(overlap) / Double(expectedTokens.count) >= 0.5
            || Double(reverse) / Double(parsedTokens.count) >= 0.5 || overlap >= 2
    }

    static func titleTokensPresent(expected: String, parsed: String) -> Bool {
        let expectedTokens = tokenize(expected)
        let parsedTokens = tokenize(parsed)
        if expectedTokens.isEmpty || parsedTokens.isEmpty { return true }
        let overlap = countOverlap(expectedTokens, Set(parsedTokens))
        let reverse = countOverlap(parsedTokens, Set(expectedTokens))
        return Double(overlap) / Double(expectedTokens.count) >= 0.5
            || Double(reverse) / Double(parsedTokens.count) >= 0.5 || overlap >= 2
    }

    private static func countOverlap(_ words: [String], _ lookup: Set<String>) -> Int {
        var hits = 0
        for w in words {
            if lookup.contains(w) { hits += 1; continue }
            if w.count >= 4, lookup.contains(where: { $0.count >= 4 && (w.hasPrefix($0) || $0.hasPrefix(w)) }) { hits += 1 }
        }
        return hits
    }

    /// Names that can be compared with a release name. One without Latin words ("千と千尋の神隠し") has no tokens
    /// and would match every release.
    static func comparableTitles(_ names: [String]) -> [String] { names.filter { !tokenize($0).isEmpty } }

    /// The names a release may carry. One written without any Latin letter cannot be compared, so it steps aside
    /// as soon as another name is known. Short ones ("Up") stay, although they match everything.
    private static func titlesToCheck(_ o: StreamTrustOptions) -> [String] {
        let all = [o.expectedTitle].compactMap { $0 } + o.expectedTitles
        let readable = all.filter { $0.unicodeScalars.contains { $0.isASCII && CharacterSet.alphanumerics.contains($0) } }
        return o.expectedTitles.isEmpty || readable.isEmpty ? all : readable
    }

    /// How many words of a name count when it is compared with a release.
    static func usableWords(_ name: String) -> Int { Set(tokenize(name)).count }

    private static func tokenize(_ text: String) -> [String] {
        let folded = String(String.UnicodeScalarView(
            text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !(0x0300...0x036F).contains($0.value) }))
        return word.all(folded).map(\.text).filter { $0.count >= 3 && !stopwords.contains($0) }
    }
}
