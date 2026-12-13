import Foundation

/// What is known about the file being played, for hash and file-name matching by subtitle addons.
struct SubtitleStreamHints: Hashable {
    /// OpenSubtitles movie hash (Stremio `behaviorHints.videoHash`).
    var videoHash: String?
    var videoSize: Int64?
    var filename: String?

    init(videoHash: String? = nil, videoSize: Int64? = nil, filename: String? = nil) {
        self.videoHash = videoHash; self.videoSize = videoSize; self.filename = filename
    }
    init(stream: StreamOffer) {
        videoHash = stream.behaviorHints?.videoHash
        videoSize = stream.behaviorHints?.videoSize
        filename = stream.behaviorHints?.filename
    }
}

/// A subtitle found by `SubtitleService`, with the details the ranking used. `offer` is what the player loads.
struct SubtitleCandidate: Hashable, Identifiable {
    enum Source: String { case addon, opensubtitles, wyzie }

    var id: String
    var url: String
    /// Normalised code ("en", "pt-br").
    var language: String
    /// Provider or addon name ("OpenSubtitles V3 #2", "SubSource").
    var title: String
    var source: Source
    var release: String?
    var format: String?
    var downloads: Int?
    var hearingImpaired: Bool = false
    var machineTranslated: Bool = false
    /// An addon's own row label (for example a translating addon's "Make Hindi").
    var addonLabel: String?

    var offer: SubtitleOffer {
        var parts = [addonLabel ?? SubtitleLanguage.name(language), title]
        if let release = release?.nilIfEmpty, release != title { parts.append(release) }
        if hearingImpaired { parts.append("SDH") }
        if machineTranslated { parts.append("Auto-translated") }
        return SubtitleOffer(id: id, url: url, lang: language, label: parts.joined(separator: " · "))
    }
}

/// External subtitles for what is playing: subtitle addons, the public OpenSubtitles v3 addon and Wyzie,
/// de-duplicated and ordered by the user's subtitle languages.
enum SubtitleService {
    /// Per-provider budget (upstream SUBTITLE_PROVIDER_TIMEOUT_MS).
    static let providerTimeout: TimeInterval = 16
    static let openSubtitlesBase = "https://opensubtitles-v3.strem.io"
    static let wyzieEndpoint = "https://sub.wyzie.io/search"

    private struct Query {
        var imdb: String?
        var tmdb: Int?
        /// Ids to offer an addon, best first ("kitsu:1:5", "tt1:1:5").
        var candidateIDs: [String]
        var type: String
        var title: String
        var season: Int?
        var episode: Int?
        var hints: SubtitleStreamHints
    }

    static func subtitles(for request: PlaybackRequest, addons: [InstalledAddon]) async -> [SubtitleOffer] {
        await candidates(for: request, addons: addons).map { $0.offer }
    }

    /// As `subtitles(for:addons:)`, with the stream's hash, size and file name when the caller has them.
    static func subtitles(for request: PlaybackRequest, addons: [InstalledAddon], hints: SubtitleStreamHints) async -> [SubtitleOffer] {
        await candidates(for: request, addons: addons, hints: hints).map { $0.offer }
    }

    static func candidates(for request: PlaybackRequest, addons: [InstalledAddon], hints: SubtitleStreamHints? = nil) async -> [SubtitleCandidate] {
        guard request.kind == .video, let item = request.item else { return [] }
        let settings = AppSettings.shared
        let preferred = settings[.subtitleLanguages]
        let identity = IntegrationIdentity(item: item, episode: request.episode)
        var ids: [String] = []
        if let stream = request.streamID { ids.append(stream) }
        if let imdb = identity.imdb {
            ids.append(request.episode.map { "\(imdb):\($0.season):\($0.number)" } ?? imdb)
        }
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted }
        var streamHints = hints ?? SubtitleStreamHints()
        if streamHints.filename == nil { streamHints.filename = filename(from: request.url) }
        // An absolute anime episode is still a series episode.
        let query = Query(imdb: identity.imdb, tmdb: identity.tmdb, candidateIDs: ids, type: request.episode != nil ? "series" : identity.stremioType,
                          title: item.title, season: request.episode?.season, episode: request.episode?.number, hints: streamHints)

        let wyzieKey = settings[.wyzieApiKey].trimmingCharacters(in: .whitespacesAndNewlines)
        let useOpenSubtitles = settings[.subtitlesUseOpenSubtitles]
        let useWyzie = settings[.subtitlesUseWyzie] && !wyzieKey.isEmpty
        let subtitleAddons = settings[.subtitlesUseAddons] ? addons.filter { $0.manifest.resources?.contains { $0.name == "subtitles" } == true } : []

        let results = await withTaskGroup(of: [SubtitleCandidate].self) { group -> [SubtitleCandidate] in
            if useOpenSubtitles {
                group.addTask { await IntegrationHTTP.withTimeout(providerTimeout, fallback: []) { await openSubtitles(query) } }
            }
            if useWyzie {
                group.addTask { await IntegrationHTTP.withTimeout(providerTimeout, fallback: []) { await wyzie(query, key: wyzieKey, languages: preferred) } }
            }
            for addon in subtitleAddons {
                group.addTask { await IntegrationHTTP.withTimeout(providerTimeout, fallback: []) { await search(addon, query) } }
            }
            var all: [SubtitleCandidate] = []
            for await list in group { all += list }
            return all
        }
        return rank(dedupe(results, filename: streamHints.filename), preferred: preferred, filename: streamHints.filename)
    }

    private static func filename(from url: URL) -> String? {
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let videoExtensions: Set<String> = ["mkv", "mp4", "avi", "mov", "m4v", "ts", "webm", "wmv", "mpg", "mpeg", "flv"]
        return videoExtensions.contains((name as NSString).pathExtension.lowercased()) ? name : nil
    }

    private static func fetch(_ url: String, timeout: TimeInterval) async -> [JSONValue] {
        guard let answer = try? await IntegrationHTTP.request(url, headers: ["Accept": "application/json"], timeout: timeout), answer.isOK else { return [] }
        return answer.json["subtitles"]?.array ?? []
    }

    private static func flag(_ raw: JSONValue, _ names: [String]) -> Bool? {
        for name in names {
            guard let value = raw[name] else { continue }
            if let bool = value.bool { return bool }
            if let text = value.string?.lowercased() { return ["1", "true", "yes"].contains(text) }
        }
        return nil
    }

    /// Hearing-impaired and machine-translation flags, from explicit fields or the usual words in the descriptor.
    private static func classify(_ raw: JSONValue, descriptor: [String?]) -> (hearingImpaired: Bool, machine: Bool) {
        let text = descriptor.compactMap { $0 }.joined(separator: " ").lowercased()
            .replacingOccurrences(of: #"[._\-\[\]()]+"#, with: " ", options: .regularExpression)
        let hearing = flag(raw, ["hearingImpaired", "hearing_impaired", "hi", "sdh"])
            ?? (text.range(of: #"(?:^|\s)(?:sdh|hearing impaired|closed captions?)(?:\s|$)"#, options: .regularExpression) != nil)
        let machine = flag(raw, ["machineTranslated", "machine_translated", "ai_translated"])
            ?? (text.range(of: #"(?:^|\s)(?:machine translated|auto translated|ai translated)(?:\s|$)"#, options: .regularExpression) != nil)
        return (hearing, machine)
    }

    // MARK: OpenSubtitles v3

    private static func openSubtitles(_ query: Query) async -> [SubtitleCandidate] {
        guard let imdb = query.imdb else { return [] }
        let id: String, type: String
        if let episode = query.episode {
            id = "\(imdb):\(query.season ?? 1):\(episode)"; type = "series"
        } else {
            id = imdb; type = query.type == "series" ? "series" : "movie"
        }
        var seen = Set<String>()
        var perLanguage: [String: Int] = [:]
        return await fetch("\(openSubtitlesBase)/subtitles/\(type)/\(id).json", timeout: providerTimeout).compactMap { raw in
            guard let url = raw["url"]?.string?.nilIfEmpty, seen.insert("\(raw["lang"]?.string ?? "")|\(url)").inserted else { return nil }
            let language = SubtitleLanguage.normalize(raw["lang"]?.string)
            let n = (perLanguage[language] ?? 0) + 1
            perLanguage[language] = n
            let flags = classify(raw, descriptor: [raw["m"]?.string, raw["id"]?.string, url])
            return SubtitleCandidate(id: "os3:\(raw["id"]?.string ?? url)", url: url, language: language, title: "OpenSubtitles V3 #\(n)",
                                     source: .opensubtitles, release: raw["m"]?.string?.nilIfEmpty, format: raw["SubFormat"]?.string?.lowercased(),
                                     hearingImpaired: flags.hearingImpaired, machineTranslated: flags.machine)
        }
    }

    // MARK: Wyzie

    private static func wyzie(_ query: Query, key: String, languages: [String]) async -> [SubtitleCandidate] {
        var pairs = [("key", key)]
        if let imdb = query.imdb { pairs.append(("id", imdb)) }
        else if let tmdb = query.tmdb { pairs.append(("id", String(tmdb))) }
        else if !query.title.isEmpty { pairs.append(("query", query.title)) }
        else { return [] }
        if let season = query.season { pairs.append(("season", String(season))) }
        if let episode = query.episode { pairs.append(("episode", String(episode))) }
        pairs.append(("source", "all"))
        if !languages.isEmpty { pairs.append(("language", languages.map { SubtitleLanguage.normalize($0) }.joined(separator: ","))) }
        guard let answer = try? await IntegrationHTTP.request("\(wyzieEndpoint)?\(IntegrationHTTP.query(pairs))",
                                                              headers: ["Accept": "application/json"], timeout: providerTimeout), answer.isOK else { return [] }
        var perLanguage: [String: Int] = [:]
        return (answer.json.array ?? []).compactMap { raw in
            guard let url = raw["url"]?.string?.nilIfEmpty else { return nil }
            let code = SubtitleLanguage.normalize(raw["language"]?.string)
            let language = code.count == 2 || code.contains("-") ? code : SubtitleLanguage.normalize(raw["display"]?.string)
            let n = (perLanguage[language] ?? 0) + 1
            perLanguage[language] = n
            let release = raw["release"]?.string?.nilIfEmpty
            return SubtitleCandidate(id: "wyzie:\(raw["id"]?.string ?? url)", url: url, language: language, title: release ?? "Wyzie #\(n)",
                                     source: .wyzie, release: release, format: raw["format"]?.string?.lowercased().nilIfEmpty,
                                     downloads: raw["downloadCount"]?.int, hearingImpaired: raw["isHearingImpaired"]?.bool ?? false,
                                     machineTranslated: raw["machine"]?.bool == true || raw["ai"]?.bool == true)
        }
    }

    // MARK: Subtitle addons

    private static let prefixPriority = ["kitsu", "mal", "anidb", "anilist", "tt", "tmdb"]

    /// The id to ask an addon with: the first candidate its manifest accepts, otherwise an IMDb id (asked anyway).
    private static func pickID(_ addon: InstalledAddon, _ query: Query) -> String? {
        let sorted = query.candidateIDs.sorted { a, b in
            (prefixPriority.firstIndex { a.hasPrefix($0) } ?? 999) < (prefixPriority.firstIndex { b.hasPrefix($0) } ?? 999)
        }
        if let accepted = sorted.first(where: { addon.provides("subtitles", type: query.type, id: $0) }) { return accepted }
        return sorted.first { $0.hasPrefix("tt") } ?? sorted.first
    }

    private static func extraSegment(_ hints: SubtitleStreamHints) -> String {
        var parts: [String] = []
        if let hash = hints.videoHash?.nilIfEmpty { parts.append("videoHash=\(IntegrationHTTP.escapePath(hash))") }
        if let size = hints.videoSize { parts.append("videoSize=\(size)") }
        if let name = hints.filename?.nilIfEmpty { parts.append("filename=\(IntegrationHTTP.escapePath(name))") }
        return parts.isEmpty ? "" : "/" + parts.joined(separator: "&")
    }

    private static func search(_ addon: InstalledAddon, _ query: Query) async -> [SubtitleCandidate] {
        guard let first = pickID(addon, query) else { return [] }
        let alternatives = ([first] + query.candidateIDs.filter { $0 != first && addon.provides("subtitles", type: query.type, id: $0) }).prefix(3)
        let extra = extraSegment(query.hints)
        let deadline = Date().addingTimeInterval(providerTimeout)
        var rows: [JSONValue] = []
        for id in alternatives {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let bare = "\(addon.baseURL)/subtitles/\(query.type)/\(id).json"
            if extra.isEmpty {
                rows = await fetch(bare, timeout: remaining)
            } else {
                // Addons that do not understand the extras can hang on them: give the enriched call a short budget, then ask plainly.
                let budget = min(4, max(1.5, providerTimeout / 3))
                rows = await fetch("\(addon.baseURL)/subtitles/\(query.type)/\(id)\(extra).json", timeout: budget)
                if rows.isEmpty { rows = await fetch(bare, timeout: max(1, deadline.timeIntervalSinceNow)) }
            }
            if !rows.isEmpty { break }
        }
        let name = addon.manifest.name
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return rows.enumerated().compactMap { index, raw in
            guard let url = raw["url"]?.string?.nilIfEmpty, let lang = raw["lang"]?.string, SubtitleLanguage.isPlausible(lang),
                  SubtitleURLPolicy.isLocalAddonURL(url, addonBase: addon.baseURL) || SubtitleURLPolicy.isSafeProviderURL(url) else { return nil }
            let flags = classify(raw, descriptor: [raw["m"]?.string, raw["name"]?.string, raw["id"]?.string, url])
            return SubtitleCandidate(id: "\(slug)-\(raw["id"]?.string ?? String(index))", url: url, language: SubtitleLanguage.normalize(lang),
                                     title: name, source: .addon, release: raw["m"]?.string?.nilIfEmpty, format: raw["SubFormat"]?.string?.lowercased(),
                                     hearingImpaired: flags.hearingImpaired, machineTranslated: flags.machine,
                                     addonLabel: raw["label"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
        }
    }

    // MARK: Dedupe and ranking

    private static func sourcePriority(_ source: SubtitleCandidate.Source) -> Int { source == .addon ? 3 : 2 }

    /// Release tokens shared between a subtitle's release text and the playing file: source, resolution and group weigh most.
    private static func affinity(_ candidate: SubtitleCandidate, filename: String?) -> Int {
        var score = candidate.hearingImpaired ? -25 : 0
        guard let filename = filename?.lowercased(), !filename.isEmpty else { return score }
        let text = "\(candidate.release ?? "") \(candidate.title) \(candidate.url)".lowercased()
        func tokens(_ value: String) -> Set<String> {
            Set(value.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).filter { $0.count > 1 })
        }
        let file = tokens((filename as NSString).deletingPathExtension), sub = tokens(text)
        let sources: [[String]] = [["bluray", "bdrip", "brrip", "bdremux", "remux"], ["webrip"], ["web", "webdl"], ["hdtv", "pdtv"], ["dvdrip", "dvd"]]
        for family in sources where family.contains(where: file.contains) {
            score += family.contains(where: sub.contains) ? 40 : -10
        }
        for resolution in ["2160p", "1080p", "720p", "480p"] where file.contains(resolution) && sub.contains(resolution) { score += 10 }
        // The release group is the last token of a scene name ("…x264-GROUP").
        if let group = (filename as NSString).deletingPathExtension.split(separator: "-").last.map(String.init),
           group.count > 1, !group.contains(" "), sub.contains(group) { score += 50 }
        if let release = candidate.release?.lowercased(), (release as NSString).deletingPathExtension == (filename as NSString).deletingPathExtension { score += 100 }
        return score
    }

    private static func better(_ a: SubtitleCandidate, _ b: SubtitleCandidate, filename: String?) -> Bool {
        let sa = affinity(a, filename: filename), sb = affinity(b, filename: filename)
        if sa != sb { return sa > sb }
        if (a.downloads ?? 0) != (b.downloads ?? 0) { return (a.downloads ?? 0) > (b.downloads ?? 0) }
        return a.title.localizedCompare(b.title) == .orderedAscending
    }

    /// One entry per language, URL, title and format; of duplicates the richer, higher-priority one is kept.
    private static func dedupe(_ results: [SubtitleCandidate], filename: String?) -> [SubtitleCandidate] {
        var order: [String] = []
        var groups: [String: SubtitleCandidate] = [:]
        for candidate in results {
            let key = "\(candidate.language)|\(candidate.url)|\(candidate.title)|\(candidate.format ?? "")"
            guard let existing = groups[key] else {
                groups[key] = candidate
                order.append(key)
                continue
            }
            let keepNew = better(candidate, existing, filename: filename)
                || (!better(existing, candidate, filename: filename) && sourcePriority(candidate.source) > sourcePriority(existing.source))
            if keepNew { groups[key] = candidate }
        }
        return order.compactMap { groups[$0] }
    }

    /// Upstream's interleave: the single best match first, then preferred-language results round-robin across
    /// sources (addons first), then everything else the same way.
    private static func rank(_ list: [SubtitleCandidate], preferred: [String], filename: String?) -> [SubtitleCandidate] {
        func compare(_ a: SubtitleCandidate, _ b: SubtitleCandidate) -> Bool {
            let la = SubtitleLanguage.score(a.language, preferred: preferred), lb = SubtitleLanguage.score(b.language, preferred: preferred)
            if la != lb { return la > lb }
            return better(a, b, filename: filename)
        }
        var buckets: [SubtitleCandidate.Source: [SubtitleCandidate]] = [:]
        for candidate in list { buckets[candidate.source, default: []].append(candidate) }
        for source in buckets.keys { buckets[source]?.sort(by: compare) }
        let sourceOrder = buckets.keys.sorted {
            sourcePriority($0) != sourcePriority($1) ? sourcePriority($0) > sourcePriority($1) : $0.rawValue < $1.rawValue
        }
        var out: [SubtitleCandidate] = []
        var seen = Set<String>()
        let wanted = list.filter { SubtitleLanguage.score($0.language, preferred: preferred) > 0 }
        if let best = (wanted.isEmpty ? list : wanted).sorted(by: compare).first {
            seen.insert(best.id + best.url)
            out.append(best)
        }
        func drain(_ accept: (SubtitleCandidate) -> Bool) {
            var depth = 0
            var more = true
            while more {
                more = false
                for source in sourceOrder {
                    guard let bucket = buckets[source], depth < bucket.count else { continue }
                    more = true
                    let candidate = bucket[depth]
                    if accept(candidate), seen.insert(candidate.id + candidate.url).inserted { out.append(candidate) }
                }
                depth += 1
            }
        }
        drain { SubtitleLanguage.score($0.language, preferred: preferred) > 0 }
        drain { _ in true }
        return out
    }
}

/// Which subtitle URLs may be fetched: provider results must point at the public internet; a subtitle on a private
/// address is accepted only from the same origin as the user-installed local addon that returned it.
enum SubtitleURLPolicy {
    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 != nil && $0! >= 0 && $0! <= 255 }) else { return nil }
        return parts.compactMap { $0 }
    }

    static func isPublicHost(_ hostname: String) -> Bool {
        var host = hostname.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || [".localhost", ".local", ".lan", ".internal", ".home.arpa"].contains(where: host.hasSuffix) { return false }
        if let ip = ipv4(host) {
            switch (ip[0], ip[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168), (198, 18), (198, 19): return false
            case (172, 16...31), (100, 64...127): return false
            case (224..., _): return false
            // 192.0.0.0/24 (protocol assignments) and 192.0.2.0/24 (documentation).
            case (192, 0): return ip[2] != 0 && ip[2] != 2
            default: return true
            }
        }
        if host.contains(":") {
            // IPv6 literal: only global unicast (2000::/3), minus documentation, 6to4 and special-purpose ranges.
            guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first, let head = Int(first, radix: 16),
                  head & 0xe000 == 0x2000, head != 0x2002 else { return false }
            let second = host.split(separator: ":", omittingEmptySubsequences: false).dropFirst().first.flatMap { Int($0, radix: 16) } ?? 0
            if head == 0x2001, second == 0x0db8 || second < 0x0200 { return false }
            return true
        }
        return true
    }

    static func isSafeProviderURL(_ raw: String) -> Bool {
        guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil, let host = parts.host else { return false }
        return isPublicHost(host)
    }

    static func isLocalAddonURL(_ raw: String, addonBase: String) -> Bool {
        guard let url = URLComponents(string: raw), let base = URLComponents(string: addonBase),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", scheme == base.scheme?.lowercased(),
              url.user == nil, url.password == nil, let host = url.host?.lowercased(), let baseHost = base.host?.lowercased() else { return false }
        // Only an address that is unambiguously local earns the exemption; a DNS name's locality depends on resolution.
        let baseIsLocal = baseHost == "localhost" || baseHost.hasSuffix(".localhost") || ((ipv4(baseHost) != nil || baseHost.contains(":")) && !isPublicHost(baseHost))
        guard baseIsLocal else { return false }
        func port(_ c: URLComponents) -> Int { c.port ?? (c.scheme?.lowercased() == "https" ? 443 : 80) }
        guard port(url) == port(base) else { return false }
        func loopback(_ h: String) -> Bool { h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || ipv4(h)?.first == 127 }
        return host == baseHost || (loopback(host) && loopback(baseHost))
    }
}
