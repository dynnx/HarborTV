import Foundation

/// Intro, recap and outro spans from the community databases upstream queries: AniSkip (anime, by MAL id),
/// SkipDB, TheIntroDB and IntroDB.app (by IMDb or TMDB id). Chapter-derived segments are the player's job.
enum SkipSegmentService {
    fileprivate enum Source: Int { case aniskip, skipdb, theintrodb, introdbApp }

    fileprivate struct Sourced {
        var segment: SkipSegment
        var source: Source
    }

    /// An outro may not start in the first half of the runtime, and no segment is shorter than 2 s or longer than 6 min.
    static let minOutroStartFraction = 0.5
    static let maxSegmentSeconds = 360.0

    /// The spans to offer for `request`. Empty for live streams, trailers and unknown durations.
    static func segments(for request: PlaybackRequest, duration: Double) async -> [SkipSegment] {
        guard request.kind == .video, let item = request.item, duration > 0 else { return [] }
        let identity = IntegrationIdentity(item: item, episode: request.episode)
        let settings = AppSettings.shared
        let episode = request.episode.map { (season: $0.season, number: $0.number) }

        async let aniskip: [Sourced] = settings[.skipUseAniSkip] ? aniSkip(identity: identity, duration: duration) : []
        async let skipdb: [Sourced] = settings[.skipUseSkipDB] ? skipDB(imdb: identity.imdb, episode: episode, duration: duration) : []
        async let introdb: [Sourced] = settings[.skipUseTheIntroDB]
            ? theIntroDB(item: item, identity: identity, episode: episode, duration: duration) : []
        async let introdbApp: [Sourced] = settings[.skipUseIntroDBApp] ? introDBApp(imdb: identity.imdb, episode: episode) : []

        // Priority order as upstream: AniSkip, SkipDB, TheIntroDB, IntroDB.app.
        let lists = await [aniskip, skipdb, introdb, introdbApp].map(dropSelfContradicting)
        let merged = merge(dropOutvoted(lists))
        let minOutroStart = duration * minOutroStartFraction
        return merged
            .filter { $0.start < duration }
            .map { $0.end > duration ? SkipSegment(kind: $0.kind, start: $0.start, end: duration) : $0 }
            .filter { segment in
                let length = segment.end - segment.start
                return length >= 2 && length <= maxSegmentSeconds
            }
            .filter { ($0.kind != .outro && $0.kind != .preview) || $0.start >= minOutroStart }
    }

    // MARK: Consensus

    /// A source that reports an intro and a recap over the same stretch contradicts itself; drop both.
    private static func dropSelfContradicting(_ list: [Sourced]) -> [Sourced] {
        func clash(_ a: SkipSegment, _ b: SkipSegment) -> Bool {
            a.kind != b.kind && (a.kind == .intro || a.kind == .recap) && (b.kind == .intro || b.kind == .recap)
                && min(a.end, b.end) - max(a.start, b.start) > 2
        }
        return list.filter { candidate in !list.contains { clash(candidate.segment, $0.segment) } }
    }

    /// A segment that overlaps one two other sources agree on (within 5 s) is dropped unless it is itself backed.
    private static func dropOutvoted(_ lists: [[Sourced]]) -> [[Sourced]] {
        let all = lists.flatMap { $0 }
        func agrees(_ a: Sourced, _ b: Sourced) -> Bool {
            a.segment.kind == b.segment.kind && a.source != b.source
                && abs(a.segment.start - b.segment.start) <= 5 && abs(a.segment.end - b.segment.end) <= 5
        }
        func backed(_ s: Sourced) -> Bool { all.contains { agrees(s, $0) } }
        return lists.map { list in
            list.filter { s in
                if backed(s) { return true }
                return !all.contains { o in
                    o.segment.kind == s.segment.kind && o.source != s.source
                        && s.segment.start < o.segment.end && s.segment.end > o.segment.start && backed(o)
                }
            }
        }
    }

    /// Earlier lists win: a later segment is kept only when it overlaps nothing already kept.
    private static func merge(_ lists: [[Sourced]]) -> [SkipSegment] {
        var merged: [SkipSegment] = []
        for list in lists {
            for candidate in list.map({ $0.segment }) where !merged.contains(where: { candidate.start < $0.end && candidate.end > $0.start }) {
                merged.append(candidate)
            }
        }
        return merged.sorted { $0.start < $1.start }
    }

    // MARK: AniSkip

    private static func aniSkip(identity: IntegrationIdentity, duration: Double) async -> [Sourced] {
        guard let number = identity.number else { return [] }
        var mal = identity.mal
        if mal == nil, let kitsu = identity.kitsu { mal = await SkipSegmentCache.shared.malID(forKitsu: kitsu) }
        guard let mal else { return [] }
        let types = ["op", "ed", "mixed-op", "mixed-ed", "recap"].map { ("types", $0) }
        let query = IntegrationHTTP.query(types + [("episodeLength", String(Int(duration.rounded())))])
        let url = "https://api.aniskip.com/v2/skip-times/\(mal)/\(number)?\(query)"
        return await SkipSegmentCache.shared.cached(url, provider: nil) { answer in
            guard answer.isOK else { return [] }
            let json = answer.json
            guard json["found"]?.bool == true else { return [] }
            return (json["results"]?.array ?? []).compactMap { row in
                guard let start = row["interval"]?["startTime"]?.double, let end = row["interval"]?["endTime"]?.double, end > start else { return nil }
                let type = row["skipType"]?.string ?? ""
                let kind: SkipSegment.Kind = type == "ed" || type == "mixed-ed" ? .outro : (type == "recap" ? .recap : .intro)
                return Sourced(segment: SkipSegment(kind: kind, start: start, end: end), source: .aniskip)
            }
        }
    }

    // MARK: SkipDB

    private static func skipDB(imdb: String?, episode: (season: Int, number: Int)?, duration: Double) async -> [Sourced] {
        guard let imdb else { return [] }
        var pairs = [("imdb_id", imdb)]
        if let episode { pairs += [("season", String(episode.season)), ("episode", String(episode.number))] }
        pairs.append(("duration", String(Int(duration.rounded()))))
        return await SkipSegmentCache.shared.cached("https://api.skipdb.tv/api/segments?\(IntegrationHTTP.query(pairs))", provider: "skipdb") { answer in
            guard answer.isOK else { return answer.status == 404 ? [] : nil }
            let segments = answer.json["segments"]
            func segment(_ raw: JSONValue?, _ kind: SkipSegment.Kind) -> Sourced? {
                guard let raw, raw.object != nil, raw["match"]?.string != "out-of-range" else { return nil }
                if let confidence = raw["confidence"]?.double, confidence < 0.35 { return nil }
                // SkipDB blames a duration mismatch on the file's start, but WEB rips usually differ at the end.
                let shift = raw["adjusted"]?.bool == true ? (raw["offset_ms"]?.double ?? 0) : 0
                guard let start = raw["start_ms"]?.double, let end = raw["end_ms"]?.double, end > start else { return nil }
                return Sourced(segment: SkipSegment(kind: kind, start: (start - shift) / 1000, end: (end - shift) / 1000), source: .skipdb)
            }
            return [segment(segments?["intro"], .intro), segment(segments?["recap"], .recap),
                    segment(segments?["outro"], .outro), segment(segments?["preview"], .preview)].compactMap { $0 }
        }
    }

    // MARK: TheIntroDB

    private static func theIntroDB(item: MediaItem, identity: IntegrationIdentity, episode: (season: Int, number: Int)?, duration: Double) async -> [Sourced] {
        var pairs: [(String, String)] = []
        // The id the title was opened with decides, as upstream: a TMDB row asks by TMDB id, an IMDb row by IMDb id.
        if item.id.hasPrefix("tmdb:"), let tmdb = identity.tmdb { pairs.append(("tmdb_id", String(tmdb))) }
        else if let imdb = identity.imdb { pairs.append(("imdb_id", imdb)) }
        else if let tmdb = identity.tmdb { pairs.append(("tmdb_id", String(tmdb))) }
        else { return [] }
        if let episode { pairs += [("season", String(episode.season)), ("episode", String(episode.number))] }
        pairs.append(("duration_ms", String(Int((duration * 1000).rounded()))))
        let key = AppSettings.shared[.theIntroDbKey].trimmingCharacters(in: .whitespacesAndNewlines)
        let headers = key.isEmpty ? [:] : ["Authorization": "Bearer \(key)"]
        return await SkipSegmentCache.shared.cached("https://api.theintrodb.org/v4/media?\(IntegrationHTTP.query(pairs))",
                                                    headers: headers, provider: "theintrodb") { answer in
            guard answer.isOK else { return answer.status == 404 ? [] : nil }
            let json = answer.json
            var out: [Sourced] = []
            func collect(_ name: String, _ kind: SkipSegment.Kind) {
                for span in json[name]?.array ?? [] {
                    // An open start means "from the beginning", an open end "to the end of the file".
                    let start = span["start_ms"]?.double ?? 0
                    let end = span["end_ms"]?.double ?? (duration * 1000).rounded()
                    guard end > start else { continue }
                    out.append(Sourced(segment: SkipSegment(kind: kind, start: start / 1000, end: end / 1000), source: .theintrodb))
                }
            }
            collect("intro", .intro); collect("recap", .recap); collect("credits", .outro); collect("preview", .preview)
            return out
        }
    }

    // MARK: IntroDB.app

    private static func introDBApp(imdb: String?, episode: (season: Int, number: Int)?) async -> [Sourced] {
        guard let imdb, let episode else { return [] }
        let query = IntegrationHTTP.query([("imdb_id", imdb), ("season", String(episode.season)), ("episode", String(episode.number))])
        return await SkipSegmentCache.shared.cached("https://api.introdb.app/segments?\(query)", provider: "introdb-app") { answer in
            guard answer.isOK else { return answer.status == 404 ? [] : nil }
            let json = answer.json
            func segment(_ name: String, _ kind: SkipSegment.Kind) -> Sourced? {
                guard let start = json[name]?["start_ms"]?.double, let end = json[name]?["end_ms"]?.double, end > start else { return nil }
                return Sourced(segment: SkipSegment(kind: kind, start: start / 1000, end: end / 1000), source: .introdbApp)
            }
            return [segment("intro", .intro), segment("recap", .recap), segment("outro", .outro)].compactMap { $0 }
        }
    }
}

/// Session cache for skip lookups: answers per URL, a 10-minute cool-down per provider after a failure,
/// and Kitsu-to-MAL id mappings (persisted in the purgeable cache).
actor SkipSegmentCache {
    static let shared = SkipSegmentCache()

    private var answers: [String: [SkipSegmentService.Sourced]] = [:]
    private var coolingUntil: [String: Date] = [:]
    private var kitsuToMAL: [String: Int]?
    private static let mappingFile = "integrations-kitsu-mal.json"

    /// `parse` returns nil for a provider failure (which starts the cool-down) and a list for a definite answer.
    fileprivate func cached(_ url: String, headers: [String: String] = [:], provider: String?,
                            parse: @Sendable (IntegrationResponse) -> [SkipSegmentService.Sourced]?) async -> [SkipSegmentService.Sourced] {
        if let hit = answers[url] { return hit }
        if let provider, let until = coolingUntil[provider], until > Date() { return [] }
        guard let answer = try? await IntegrationHTTP.request(url, headers: headers, timeout: 10) else { return [] }
        guard let parsed = parse(answer) else {
            if let provider { coolingUntil[provider] = Date().addingTimeInterval(10 * 60) }
            return []
        }
        let sorted = parsed.sorted { $0.segment.start < $1.segment.start }
        answers[url] = sorted
        return sorted
    }

    /// The MyAnimeList id for a Kitsu id, from Kitsu's mappings endpoint. 0 is stored for "no mapping".
    func malID(forKitsu kitsu: Int) async -> Int? {
        if kitsuToMAL == nil { kitsuToMAL = DiskCache.data.load([String: Int].self, Self.mappingFile) ?? [:] }
        if let known = kitsuToMAL?[String(kitsu)] { return known > 0 ? known : nil }
        guard let answer = try? await IntegrationHTTP.request("https://kitsu.io/api/edge/anime/\(kitsu)/mappings", timeout: 10) else { return nil }
        var found = 0
        if answer.isOK {
            let entry = answer.json["data"]?.array?.first { $0["attributes"]?["externalSite"]?.string == "myanimelist/anime" }
            found = entry?["attributes"]?["externalId"]?.int ?? 0
        }
        kitsuToMAL?[String(kitsu)] = found
        if let map = kitsuToMAL { DiskCache.data.save(Self.mappingFile, map) }
        return found > 0 ? found : nil
    }
}
