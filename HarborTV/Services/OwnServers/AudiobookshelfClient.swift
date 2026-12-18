import Foundation

struct AudioLibrary: Codable, Hashable, Identifiable, Sendable { var id: String; var name: String; var isPodcasts: Bool }

struct AudioProgress: Codable, Hashable, Sendable {
    var position: Double
    var duration: Double
    var finished: Bool
    var updatedAt: Date?
    var fraction: Double { finished ? 1 : duration > 0 ? min(1, max(0, position / duration)) : 0 }
}

/// An audiobook or a podcast on the server.
struct AudioItem: Codable, Hashable, Identifiable, Sendable {
    /// The server's own id.
    var id: String
    var serverId: String
    var title: String
    var subtitle: String?
    var author: String?
    var narrator: String?
    var series: String?
    var about: String?
    var year: String?
    var duration: Double
    var isPodcast: Bool
    var cover: String
    var progress: AudioProgress?
    /// Set when the entry stands for one episode, as in the list of what is being listened to.
    var episode: AudioEpisode?
    var key: String { "\(serverId)~\(id)" + (episode.map { "~\($0.id)" } ?? "") }
}

struct AudioChapter: Codable, Hashable, Identifiable, Sendable { var id: Int; var title: String; var start: Double; var end: Double }

struct AudioEpisode: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var about: String?
    var published: Date?
    var duration: Double
    var season: String?
    var number: String?
    var progress: AudioProgress?
}

struct AudioDetail: Sendable { var item: AudioItem; var chapters: [AudioChapter]; var episodes: [AudioEpisode]; var files: Int }

/// What the player needs: the files in order on one time line.
struct AudioPlayback: Sendable {
    struct Part: Hashable, Sendable { var url: URL; var start: Double; var duration: Double; var title: String }
    var session: String
    var item: AudioItem
    var episode: AudioEpisode?
    var parts: [Part]
    var chapters: [AudioChapter]
    var duration: Double
    var startAt: Double
    var headers: [String: String]
}

/// Audiobookshelf (audiobookshelf.org), through its REST API.
actor AudiobookshelfClient: OwnServerFiles {
    private static let pageSize = 60
    nonisolated let serverId: String
    private let http: OwnServerHTTP
    private let username: String?
    private let password: String?
    private var token: String?
    private let hasKey: Bool
    private var signingIn: Task<String, Error>?
    /// Progress by item, and by "item/episode".
    private var progress: [String: AudioProgress] = [:]

    init(serverId: String, base: URL, username: String?, secret: OwnServerSecret) {
        self.serverId = serverId
        http = OwnServerHTTP(base: base)
        self.username = username
        password = secret.password
        token = secret.key?.nilIfEmpty
        hasKey = token != nil
    }

    // MARK: Signing in

    private func bearer(fresh: Bool = false) async throws -> String {
        if hasKey { return token ?? "" }
        if fresh { token = nil }
        if let token { return token }
        if let signingIn { return try await signingIn.value }
        let task = Task { try await self.signIn() }
        signingIn = task
        defer { signingIn = nil }
        let made = try await task.value
        token = made
        return made
    }

    private func signIn() async throws -> String {
        let r = try await http.send(http.url("/login"), method: "POST", body: .json(["username": username ?? "", "password": password ?? ""]))
        if [400, 401, 403].contains(r.http.statusCode) { throw OwnServerError.signIn }
        guard (200..<300).contains(r.http.statusCode) else { throw r.http.statusCode == 404 ? OwnServerError.wrongServer(.audiobookshelf) : OwnServerError.status(r.http.statusCode) }
        let user = J.object(J.object(try? JSONSerialization.jsonObject(with: r.data))["user"])
        // Versions from 2.26 also hand out a token that only lasts an hour. The old one doesn't run out during a book.
        guard let token = J.text(user["token"]) ?? J.text(user["accessToken"]) else { throw OwnServerError.wrongServer(.audiobookshelf) }
        return token
    }

    private func send(_ url: URL?, method: String = "GET", body: OwnServerHTTP.Body = .none, headers: [String: String] = [:]) async throws -> (data: Data, http: HTTPURLResponse) {
        var h = headers
        h["Authorization"] = "Bearer " + (try await bearer())
        var r = try await http.send(url, method: method, headers: h, body: body, timeout: 40)
        if r.http.statusCode == 401, !hasKey {
            h["Authorization"] = "Bearer " + (try await bearer(fresh: true))
            r = try await http.send(url, method: method, headers: h, body: body, timeout: 40)
        }
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        return r
    }

    private func json(_ path: String, _ query: [(String, String)] = [], method: String = "GET", body: OwnServerHTTP.Body = .none) async throws -> JSONObject {
        let r = try await send(http.url(path, query), method: method, body: body)
        // Progress updates answer with the word "OK".
        if r.data.isEmpty || r.data.first != UInt8(ascii: "{") && r.data.first != UInt8(ascii: "[") {
            if method != "GET" { return [:] }
            throw OwnServerError.wrongServer(.audiobookshelf)
        }
        guard let any = try? JSONSerialization.jsonObject(with: r.data) else { throw OwnServerError.odd }
        return any as? JSONObject ?? ["list": any]
    }

    static func answers(at base: URL) async -> Bool {
        let http = OwnServerHTTP(base: base)
        guard let r = try? await http.send(http.url("/status"), timeout: 8), r.http.statusCode == 200 else { return false }
        let status = J.object(try? JSONSerialization.jsonObject(with: r.data))
        return J.text(status["app"]) == "audiobookshelf" || status["isInit"] != nil
    }

    func test() async throws -> (name: String?, summary: String) {
        _ = try await bearer(fresh: true)
        let me = try await json("/api/me")
        guard let name = J.text(me["username"]) else { throw OwnServerError.wrongServer(.audiobookshelf) }
        let count = try await libraries().count
        return (name, count == 1 ? "1 library" : "\(count) libraries")
    }

    // MARK: Listings

    func libraries() async throws -> [AudioLibrary] {
        let answer = try await json("/api/libraries")
        return J.list(answer["libraries"] ?? answer["list"]).compactMap { l in
            J.text(l["id"]).map { AudioLibrary(id: $0, name: J.text(l["name"]) ?? "Library", isPodcasts: J.text(l["mediaType"]) == "podcast") }
        }
    }

    private func refreshProgress() async {
        guard let me = try? await json("/api/me") else { return }
        progress = Dictionary(J.list(me["mediaProgress"]).compactMap { p in
            J.text(p["libraryItemId"]).map { ($0 + (J.text(p["episodeId"]).map { "/\($0)" } ?? ""), Self.progress(p)) }
        }) { a, _ in a }
    }

    private static func progress(_ p: JSONObject) -> AudioProgress {
        AudioProgress(position: J.double(p["currentTime"]) ?? 0, duration: J.double(p["duration"]) ?? 0, finished: J.bool(p["isFinished"]),
                      updatedAt: J.double(p["lastUpdate"]).map { Date(timeIntervalSince1970: $0 / 1000) })
    }

    /// One page (from 0) of a library, by title.
    func items(_ library: AudioLibrary, page: Int) async throws -> (items: [AudioItem], more: Bool) {
        if page == 0 || progress.isEmpty { await refreshProgress() }
        let answer = try await json("/api/libraries/\(OwnServerHTTP.encode(library.id))/items",
                                    [("limit", String(Self.pageSize)), ("page", String(page)), ("sort", "media.metadata.title"), ("desc", "0"), ("minified", "1")])
        let rows = J.list(answer["results"])
        return (rows.compactMap(item), (page + 1) * Self.pageSize < J.int(answer["total"]) ?? 0 && !rows.isEmpty)
    }

    /// What was started and not finished, newest first.
    func inProgress() async throws -> [AudioItem] {
        await refreshProgress()
        let answer = try await json("/api/me/items-in-progress", [("limit", "25")])
        return J.list(answer["libraryItems"]).compactMap { raw in
            guard var made = item(raw) else { return nil }
            let recent = J.object(raw["recentEpisode"])
            if made.isPodcast {
                guard let episode = episode(recent, item: made.id) else { return nil }
                made.episode = episode
                made.progress = episode.progress
            }
            return made.progress?.finished == true ? nil : made
        }
    }

    func search(_ query: String, in library: AudioLibrary) async throws -> [AudioItem] {
        let answer = try await json("/api/libraries/\(OwnServerHTTP.encode(library.id))/search", [("q", query), ("limit", "30")])
        return (J.list(answer["book"]) + J.list(answer["podcast"])).compactMap { item(J.object($0["libraryItem"])) }
    }

    private func item(_ raw: JSONObject) -> AudioItem? {
        guard let id = J.text(raw["id"]) else { return nil }
        let media = J.object(raw["media"]), meta = J.object(media["metadata"]), isPodcast = J.text(raw["mediaType"]) == "podcast"
        // A library may also hold e-books without any sound.
        if !isPodcast, (J.int(media["numTracks"]) ?? J.int(media["numAudioFiles"]) ?? (media["tracks"] as? [Any])?.count) == 0 { return nil }
        let authors = J.list(meta["authors"]).compactMap { J.text($0["name"]) }.joined(separator: ", ").nilIfEmpty
        let narrators = (meta["narrators"] as? [String])?.joined(separator: ", ").nilIfEmpty
        let series = (meta["series"] as? JSONObject).map { [$0] } ?? J.list(meta["series"])
        let seriesName = series.first.flatMap { s in J.text(s["name"]).map { $0 + (J.text(s["sequence"]).map { " #\($0)" } ?? "") } }
        return AudioItem(id: id, serverId: serverId, title: J.text(meta["title"]) ?? "Untitled", subtitle: J.text(meta["subtitle"]),
                         author: authors ?? J.text(meta["authorName"]) ?? J.text(meta["author"]), narrator: narrators ?? J.text(meta["narratorName"]),
                         series: seriesName ?? J.text(meta["seriesName"]), about: J.plain(J.text(meta["description"])),
                         year: J.text(meta["publishedYear"]), duration: J.double(media["duration"]) ?? 0, isPodcast: isPodcast,
                         cover: OwnServerImage.url(serverId, "/api/items/\(id)/cover?width=600"), progress: isPodcast ? nil : progress[id])
    }

    private func episode(_ raw: JSONObject, item: String) -> AudioEpisode? {
        guard let id = J.text(raw["id"]) else { return nil }
        let date = J.double(raw["publishedAt"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        return AudioEpisode(id: id, title: J.text(raw["title"]) ?? "Episode", about: J.plain(J.text(raw["description"]) ?? J.text(raw["subtitle"])), published: date,
                            duration: J.double(raw["duration"]) ?? J.double(J.object(raw["audioFile"])["duration"]) ?? J.double(J.object(raw["audioTrack"])["duration"]) ?? 0,
                            season: J.text(raw["season"]), number: J.text(raw["episode"]), progress: progress["\(item)/\(id)"])
    }

    func detail(_ id: String) async throws -> AudioDetail {
        await refreshProgress()
        let raw = try await json("/api/items/\(OwnServerHTTP.encode(id))", [("expanded", "1")])
        guard let item = item(raw) else { throw OwnServerError.missing }
        let media = J.object(raw["media"])
        let episodes = J.list(media["episodes"]).compactMap { episode($0, item: id) }.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        return AudioDetail(item: item, chapters: Self.chapters(media["chapters"]), episodes: episodes, files: J.list(media["tracks"]).count)
    }

    private static func chapters(_ raw: Any?) -> [AudioChapter] {
        J.list(raw).enumerated().compactMap { i, c in
            guard let start = J.double(c["start"]) else { return nil }
            return AudioChapter(id: i, title: J.text(c["title"]) ?? "Chapter \(i + 1)", start: start, end: J.double(c["end"]) ?? start)
        }
    }

    // MARK: Listening

    /// Opens a listening session: the server says which files to play and where it was left.
    func play(_ item: AudioItem, episode: AudioEpisode?) async throws -> AudioPlayback {
        let path = "/api/items/\(OwnServerHTTP.encode(item.id))/play" + (episode.map { "/" + OwnServerHTTP.encode($0.id) } ?? "")
        let raw = try await json(path, method: "POST", body: .json([
            "deviceInfo": ["deviceId": Self.device, "clientName": "Harbor", "clientVersion": "1"],
            "mediaPlayer": "mpv", "forceDirectPlay": true, "forceTranscode": false,
            "supportedMimeTypes": ["audio/mpeg", "audio/mp4", "audio/aac", "audio/flac", "audio/ogg", "audio/opus", "audio/webm", "audio/x-aiff", "audio/x-m4b", "audio/wav"],
        ]))
        guard let session = J.text(raw["id"]) else { throw OwnServerError.odd }
        var at = 0.0
        let parts = try J.list(raw["audioTracks"]).sorted { (J.int($0["index"]) ?? 0) < (J.int($1["index"]) ?? 0) }.compactMap { t -> AudioPlayback.Part? in
            guard let link = J.text(t["contentUrl"]), let made = link.hasPrefix("http") ? URL(string: link) : http.url(link) else { return nil }
            guard let url = http.own(made) else { throw OwnServerError.elsewhere }
            let length = J.double(t["duration"]) ?? 0, start = J.double(t["startOffset"]) ?? at
            at = start + length
            return AudioPlayback.Part(url: url, start: start, duration: length, title: J.text(t["title"]) ?? "")
        }
        guard !parts.isEmpty else { throw OwnServerError.plain("There is nothing to listen to in this one.") }
        let duration = J.double(raw["duration"]).flatMap { $0 > 0 ? $0 : nil } ?? at
        var start = J.double(raw["currentTime"]) ?? 0
        // Finished before: from the beginning again.
        if duration > 0, start >= duration - 5 { start = 0 }
        return AudioPlayback(session: session, item: item, episode: episode, parts: parts, chapters: Self.chapters(raw["chapters"]), duration: duration,
                             startAt: start, headers: ["Authorization": "Bearer " + (try await bearer())])
    }

    /// A made-up id, so the server can tell this player from others. It says nothing about the person.
    private static let device: String = {
        let key = "harbor.own-servers.device"
        if let held = UserDefaults.standard.string(forKey: key) { return held }
        let made = "harbor-tv-" + UUID().uuidString.prefix(8).lowercased()
        UserDefaults.standard.set(made, forKey: key)
        return made
    }()

    /// Tells the server where the listener is. `listened` is the time played since the last call.
    func report(_ play: AudioPlayback, position: Double, listened: Double, closing: Bool) async {
        let body: [String: Any] = ["currentTime": position, "timeListened": max(0, listened), "duration": play.duration]
        do {
            _ = try await json("/api/session/\(OwnServerHTTP.encode(play.session))/" + (closing ? "close" : "sync"), method: "POST", body: .json(body))
        } catch {
            // The server forgets its sessions when it restarts; the place itself can still be kept.
            await mark(play.item, episode: play.episode, position: position, duration: play.duration, finished: nil)
        }
        let key = play.item.id + (play.episode.map { "/\($0.id)" } ?? "")
        progress[key] = AudioProgress(position: position, duration: play.duration, finished: play.duration > 0 && position >= play.duration - 10, updatedAt: Date())
    }

    @discardableResult
    func mark(_ item: AudioItem, episode: AudioEpisode?, position: Double, duration: Double, finished: Bool?) async -> Bool {
        var body: [String: Any] = ["currentTime": position, "duration": duration]
        if duration > 0 { body["progress"] = min(1, position / duration) }
        if let finished { body["isFinished"] = finished }
        let path = "/api/me/progress/\(OwnServerHTTP.encode(item.id))" + (episode.map { "/" + OwnServerHTTP.encode($0.id) } ?? "")
        return (try? await json(path, method: "PATCH", body: .json(body))) != nil
    }

    func file(_ path: String) async throws -> Data { try await send(http.url(path), headers: ["Accept": "image/*,*/*"]).data }
}
