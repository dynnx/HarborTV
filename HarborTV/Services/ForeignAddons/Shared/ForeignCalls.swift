import Foundation

/// An add-on that is started when it is first asked, and again after it had to be stopped.
actor ForeignPlugin {
    /// Seconds for one page of titles, one search or one chapter's pages.
    nonisolated let patience: TimeInterval
    /// Seconds without a question before it gives its memory back. What it had open is gone then.
    private let idle: TimeInterval
    private let make: @Sendable () async throws -> ForeignScript
    private var script: ForeignScript?
    private var starting: Task<ForeignScript, Error>?
    private var stuck: [ForeignScript] = []
    private var uses = 0

    init(patience: TimeInterval = 45, idle: TimeInterval = 90, make: @escaping @Sendable () async throws -> ForeignScript) {
        self.patience = patience
        self.idle = idle
        self.make = make
    }
    deinit { script?.close() }

    private func running() async throws -> ForeignScript {
        if let script, script.isUsable { return script }
        stuck.removeAll { !$0.isStuck }
        if let script, script.isStuck { stuck.append(script) }
        script = nil
        // Each one nothing can stop keeps a processor core to itself.
        guard stuck.count < 2 else { throw ForeignError(message: "stopped because it kept running without an end") }
        let task = starting ?? Task { try await make() }
        starting = task
        defer { starting = nil }
        let made = try await task.value
        script = made
        return made
    }

    /// What a method answers. `limit` covers starting the add-on too.
    func ask(_ method: String, limit: TimeInterval, _ arguments: @Sendable (_ left: TimeInterval) -> [ForeignJSON]) async throws -> ForeignJSON {
        let end = Date().addingTimeInterval(limit)
        uses += 1
        let script = try await running()
        defer { rest(uses) }
        let left = end.timeIntervalSinceNow
        guard left > 0.5 else { throw ForeignError(message: "took too long to start", timedOut: true) }
        return ForeignJSON.parse(try await script.call(method, arguments(left), timeout: left)) ?? .null
    }
    func has(_ method: String) async -> Bool { (try? await running().has(method)) ?? false }

    /// An add-on nobody asks for a while gives its memory back.
    private func rest(_ mine: Int) {
        Task { [weak self, idle] in
            try? await Task.sleep(nanoseconds: UInt64(idle) * 1_000_000_000)
            await self?.closeIfIdle(mine)
        }
    }
    private func closeIfIdle(_ mine: Int) {
        guard uses == mine else { return }
        script?.close()
        script = nil
    }
}

// MARK: Streams

/// What is being watched, as the add-ons want to hear it.
struct ForeignRequest: Sendable {
    /// The anime's own entry. Every season has one of its own, whose episodes count from 1.
    struct Anime: Sendable {
        var anilistId = 0, malId = 0, kitsuId = 0, anidbId = 0
        var english = "", romaji = "", native = ""
        var synonyms: [String] = []
        /// "TV", "MOVIE", "OVA", "ONA", "SPECIAL", "MUSIC" or "".
        var format = ""
        /// "FINISHED", "RELEASING", "NOT_YET_RELEASED" or "".
        var status = ""
        var episodeCount = 0
        /// Episodes that aired before this entry.
        var absoluteOffset = 0
        /// "2024-01-31"
        var startDate: String?
        var isAdult = false
        var episode = 1
        var anidbEpisodeId = 0
    }
    var isSeries: Bool
    var ids: [String]
    var imdbId: String?
    var tmdbId: Int?
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var absoluteEpisode: Int?
    /// Nil unless the entry is known for certain.
    var anime: Anime?

    /// Whether there is any sense in asking an add-on.
    func suits(_ entry: ForeignEntry) -> Bool {
        if entry.animeOnly || entry.format.hasPrefix("seanime-") { return anime != nil }
        return entry.types.isEmpty || entry.types.contains(isSeries ? "series" : "movie")
    }

    func json(budget: TimeInterval) -> ForeignJSON {
        var o: [String: ForeignJSON] = [
            "type": .string(isSeries ? "series" : "movie"), "id": .string(ids.first ?? ""), "ids": .array(ids.map(ForeignJSON.string)),
            "imdbId": .text(imdbId), "title": .string(title), "year": .number(year), "season": .number(season), "episode": .number(episode),
            "absoluteEpisode": .number(absoluteEpisode), "settings": .object([:]), "budgetMs": .number(Int(budget * 1000)), "anime": .null,
            "tmdb": tmdbId.map { .object(["id": .number($0), "kind": .string(isSeries ? "tv" : "movie")]) } ?? .null,
        ]
        if let a = anime {
            let day = (a.startDate ?? "").prefix(10).split(separator: "-").compactMap { Int($0) }
            o["anime"] = .object([
                "anilistId": .number(a.anilistId), "malId": .number(a.malId), "kitsuId": .number(a.kitsuId), "anidbId": .number(a.anidbId),
                "titles": .object(["english": .string(a.english), "romaji": .string(a.romaji), "native": .string(a.native)]),
                "synonyms": .array(a.synonyms.map(ForeignJSON.string)), "format": .string(a.format), "status": .string(a.status),
                "episodeCount": .number(a.episodeCount), "absoluteOffset": .number(a.absoluteOffset),
                "startDate": day.count == 3 ? .object(["year": .number(day[0]), "month": .number(day[1]), "day": .number(day[2])]) : .null,
                "isAdult": .bool(a.isAdult), "episode": .number(a.episode), "anidbEpisodeId": .number(a.anidbEpisodeId),
            ])
        }
        return .object(o)
    }
}

/// One way to watch it: an address or a torrent.
struct ForeignStream: Sendable, Equatable {
    struct Subtitle: Sendable, Equatable { var url: String; var language: String?; var id: String? }
    var url: String?
    var infoHash: String?
    var trackers: [String] = []
    /// Which file of the torrent, when the add-on knows.
    var fileIndex: Int?
    var name: String
    var title: String?, description: String?, filename: String?, provider: String?, quality: String?, language: String?
    var bytes: Int64?
    var seeders: Int?
    var isBatch = false
    /// Needed to play `url`.
    var headers: [String: String] = [:]
    var subtitles: [Subtitle] = []
    var bingeGroup: String?

    /// Nil when there is nothing playable in the row, or it points into the home network.
    init?(_ row: ForeignJSON, web: ForeignWeb) {
        // Some scrapers hand a torrent over as a magnet link.
        let magnet = row["url"]?.text.flatMap { $0.lowercased().hasPrefix("magnet:") ? URLComponents(string: $0)?.queryItems : nil } ?? []
        let hash = row["infoHash"]?.text?.lowercased()
            ?? magnet.lazy.compactMap { $0.value?.lowercased() }.first { $0.hasPrefix("urn:btih:") }.map { String($0.dropFirst(9)) }
        if let hash, hash.count == 40, hash.allSatisfy(\.isHexDigit) { infoHash = hash }
        if infoHash == nil { url = row["url"]?.text.flatMap { web.mayReach($0) ? $0 : nil } }
        guard url != nil || infoHash != nil else { return nil }
        trackers = (row["sources"]?.array ?? []).compactMap(\.text).filter { $0.hasPrefix("tracker:") } + magnet.filter { $0.name == "tr" }.compactMap { $0.value.map { "tracker:" + $0 } }
        fileIndex = row["fileIdx"]?.number.flatMap { Int(exactly: $0) }.flatMap { $0 >= 0 ? $0 : nil }
        name = row["name"]?.text ?? row["provider"]?.text ?? ""
        title = row["title"]?.text
        description = row["description"]?.text
        filename = row["filename"]?.text
        provider = row["provider"]?.text
        quality = row["quality"]?.text
        language = row["language"]?.text
        bytes = row["size"].flatMap(Self.bytes)
        seeders = row["seeders"]?.number.flatMap { Int(exactly: $0.rounded()) }
        isBatch = row["isBatch"]?.isTrue ?? false
        headers = (row["headers"]?.object ?? [:]).compactMapValues(\.text).filter { !$0.key.isEmpty && !$0.key.contains { $0.isNewline } && !$0.value.contains { $0.isNewline } }
        subtitles = (row["subtitles"]?.array ?? []).compactMap { s in
            guard let url = s["url"]?.text, web.mayReach(url) else { return nil }
            return Subtitle(url: url, language: s["lang"]?.text, id: s["id"]?.text)
        }
        bingeGroup = row["bingeGroup"]?.text
    }

    /// The name to read the quality and the episode from. An add-on that only says "Server 2" has looked the title up
    /// itself, so what was asked for stands in for a name.
    func fileName(for request: ForeignRequest) -> String? {
        func mentions(_ text: String) -> Bool {
            let words = request.title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 && !["the", "of", "and", "an"].contains($0) }
            let text = text.lowercased()
            return words.isEmpty || words.filter(text.contains).count * 10 >= words.count * 6
        }
        if let filename, mentions(filename) { return filename }
        let all = [name, title, filename, description].compactMap { $0 }.joined(separator: " ")
        if infoHash != nil || mentions(all) && all.range(of: #"\b(19|20)\d{2}\b|\bS\d{1,2}E\d{1,3}\b|\d{3,4}p"#, options: [.regularExpression, .caseInsensitive]) != nil { return filename }
        var parts = [request.title.replacingOccurrences(of: "/", with: " ")]
        if !request.isSeries, let year = request.year { parts.append("(\(year))") }
        if request.isSeries, let episode = request.episode { parts.append(String(format: "S%02dE%02d", request.season ?? 1, episode)) }
        return (parts + [quality, language].compactMap { $0 }).joined(separator: " ")
    }

    /// "1.4 GB" or a number of bytes.
    private static func bytes(_ size: ForeignJSON) -> Int64? {
        if let n = size.number { return n > 0 && n < 1e15 ? Int64(n) : nil }
        guard let text = size.text?.lowercased(), let n = Double(text.prefix { $0.isNumber || $0 == "." }) else { return nil }
        let power: Double = text.contains("t") ? 4 : text.contains("g") ? 3 : text.contains("m") ? 2 : text.contains("k") ? 1 : 0
        return Int64(min(n, 1e6) * pow(1024, power))
    }
}

extension ForeignWeb {
    /// The quick check, for addresses handed on to a player or an image loader.
    func mayReach(_ text: String) -> Bool {
        guard let url = Self.address(text), let host = url.host else { return false }
        return isAllowed(url) || Self.isPublic(host: host)
    }
}

extension ForeignPlugin {
    /// The Mac gives an add-on 22 seconds in all. It is told a little less, so it can still hand over what it has.
    static let streamLimit: TimeInterval = 22

    func streams(_ request: ForeignRequest, limit: TimeInterval = streamLimit, web: ForeignWeb) async throws -> [ForeignStream] {
        let answer = try await ask("streams", limit: limit) { [request.json(budget: max($0 - 2, 1))] }
        return answer.array.prefix(400).compactMap { ForeignStream($0, web: web) }
    }
}

// MARK: Manga and novels

struct ForeignTitle: Sendable, Equatable {
    var id: String
    var title: String
    var cover: String?, author: String?, description: String?, status: String?, altTitle: String?, siteUrl: String?
    var genres: [String] = []
    var year: Int?

    init?(_ row: ForeignJSON, web: ForeignWeb) {
        guard let id = row["id"]?.text else { return nil }
        self.id = id
        title = row["title"]?.text ?? ""
        cover = row["cover"]?.text.flatMap { web.mayReach($0) ? $0 : nil }
        author = row["author"]?.text
        description = row["description"]?.text
        status = row["status"]?.text
        altTitle = row["altTitle"]?.text
        siteUrl = row["siteUrl"]?.text
        genres = (row["genres"] ?? row["tags"])?.array.compactMap { ($0["name"] ?? $0).text } ?? []
        year = row["year"]?.number.flatMap { Int(exactly: $0) }
    }
}

struct ForeignChapter: Sendable, Equatable {
    var id: String
    var title: String?, chapter: String?, volume: String?, language: String?, group: String?
    var publishedAt: Date?

    init?(_ row: ForeignJSON) {
        guard let id = row["id"]?.text else { return nil }
        self.id = id
        title = row["title"]?.text
        chapter = row["chapter"]?.text
        volume = row["volume"]?.text
        language = row["language"]?.text
        group = row["group"]?.text
        publishedAt = row["publishAt"].flatMap(Self.date)
    }
    /// Milliseconds since 1970 as text, or a written date.
    private static func date(_ v: ForeignJSON) -> Date? {
        if let n = v.number { return n > 0 ? Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) : nil }
        guard let text = v.text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

struct ForeignPage: Sendable, Hashable {
    var url: String
    var headers: [String: String]
    /// Set when the picture has to go through `ForeignPlugin.finished` before it can be shown.
    var process: ForeignJSON?
}
struct ForeignTag: Sendable, Equatable { var id: String; var name: String; var group: String? }

extension ForeignPlugin {
    /// `longLimit` is for what some sites spread over hundreds of pages.
    private static let longLimit: TimeInterval = 120

    func popular(offset: Int, tag: String? = nil, web: ForeignWeb) async throws -> [ForeignTitle] {
        try await ask("popular", limit: patience) { _ in [.number(offset)] + (tag.map { [.string($0)] } ?? []) }.array.compactMap { ForeignTitle($0, web: web) }
    }
    func search(_ query: String, offset: Int, tag: String? = nil, web: ForeignWeb) async throws -> [ForeignTitle] {
        try await ask("search", limit: patience) { _ in [.string(query), .number(offset)] + (tag.map { [.string($0)] } ?? []) }.array.compactMap { ForeignTitle($0, web: web) }
    }
    func detail(_ id: String, web: ForeignWeb) async throws -> ForeignTitle? {
        ForeignTitle(try await ask("detail", limit: Self.longLimit) { _ in [.string(id)] }, web: web)
    }
    func chapters(_ id: String) async throws -> [ForeignChapter] {
        try await ask("chapters", limit: Self.longLimit) { _ in [.string(id)] }.array.compactMap(ForeignChapter.init)
    }
    func pages(_ chapter: String, web: ForeignWeb) async throws -> [ForeignPage] {
        try await ask("pageUrls", limit: patience) { _ in [.string(chapter)] }.array.compactMap { row in
            guard let url = (row["url"] ?? row).text, web.mayReach(url) else { return nil }
            return ForeignPage(url: url, headers: (row["headers"]?.object ?? [:]).compactMapValues(\.text), process: row["process"].flatMap { $0 == .null ? nil : $0["context"] ?? .null })
        }
    }
    func tags() async -> [ForeignTag] {
        guard await has("tags"), let answer = try? await ask("tags", limit: 20, { _ in [] }) else { return [] }
        return answer.array.compactMap { t in t["id"]?.text.map { ForeignTag(id: $0, name: t["name"]?.text ?? $0, group: t["group"]?.text) } }
    }
    /// A novel's chapter: paragraphs with an empty line between them, the pictures in it, and what their site wants to hear.
    func content(_ chapter: String, web: ForeignWeb) async throws -> (text: String, pictures: [String], headers: [String: String]) {
        let got = try await ask("content", limit: patience) { _ in [.string(chapter)] }
        return (got["text"]?.text ?? "", (got["images"]?.array ?? []).compactMap(\.text).filter(web.mayReach),
                (got["imageHeaders"]?.object ?? [:]).compactMapValues(\.text))
    }
}
