import Foundation

/// SoundCloud through its public web API (api-v2) with the web app's own client id. Anonymous: search, editorial
/// selections, playlists, uploader pages and full-length streams of tracks the uploader allows.
struct MusicSoundCloudSource: MusicSource {
    let id = "soundcloud"
    let name = "SoundCloud"
    var isConfigured: Bool { true }
    var isPlayable: Bool { true }

    private static let playlistLimit = 100
    private static let topTracks = 20
    private static let typedLimit = 12
    private static let trendingTracks = 18
    private static let selections = 6
    private static let playlistsPerRow = 12
    static let systemPlaylistPrefix = "soundcloud:system-playlists:"

    // MARK: Wire models

    struct APICollection<T: Decodable>: Decodable {
        var collection: [T]
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            collection = (try? c.decode([MusicLossy<T>].self, forKey: .collection))?.compactMap(\.value) ?? []
        }
        enum CodingKeys: String, CodingKey { case collection }
    }
    struct APIUser: Decodable { var id: Int?; var username: String?; var avatar_url: String? }
    struct APIPublisher: Decodable { var artist: String?; var album_title: String? }
    struct APIFormat: Decodable { var `protocol`: String?; var mime_type: String? }
    struct APITranscoding: Decodable { var url: String?; var preset: String?; var snipped: Bool?; var format: APIFormat? }
    struct APIMedia: Decodable { var transcodings: [APITranscoding]? }
    struct APITrack: Decodable {
        var id: Int?
        var title: String?
        var duration: Int?
        var full_duration: Int?
        var artwork_url: String?
        var policy: String?
        var streamable: Bool?
        var track_authorization: String?
        var user: APIUser?
        var publisher_metadata: APIPublisher?
        var media: APIMedia?
    }
    struct APIPlaylist: Decodable {
        var id: Int?
        var urn: String?
        var title: String?
        var artwork_url: String?
        var calculated_artwork_url: String?
        var track_count: Int?
        var user: APIUser?
        var tracks: [APITrack]?
    }
    struct APISelection: Decodable {
        var urn: String?
        var title: String?
        var description: String?
        var items: APICollection<APIPlaylist>?
    }
    private struct SignedStream: Decodable { var url: String? }

    // MARK: MusicSource

    func home() async throws -> [MusicShelf] {
        let found = try await MusicSoundCloudAPI.get(APICollection<APISelection>.self, "/mixed-selections", ttl: 1800).collection
        var rows: [MusicShelf] = []
        if let row = try? await musicWithTimeout(3, "SoundCloud trending", { await trendingRow(found) }) {
            rows.append(row)
        }
        for selection in found.prefix(Self.selections) {
            guard let urn = selection.urn, let title = MusicText.nonEmpty(selection.title) else { continue }
            let items = (selection.items?.collection ?? []).compactMap(Self.playlist).prefix(Self.playlistsPerRow).map(MusicShelfItem.playlist)
            if items.isEmpty { continue }
            rows.append(MusicShelf(id: "soundcloud:selection:\(urn)", title: title, subtitle: MusicText.nonEmpty(selection.description),
                                   layout: .covers, source: id, items: Array(items)))
        }
        if rows.isEmpty { throw MusicFailure.message("SoundCloud did not return anything to browse") }
        return rows
    }

    private func trendingRow(_ selections: [APISelection]) async -> MusicShelf? {
        let preferred = selections.filter { ($0.urn ?? "").contains("trending") }
        let urn = (preferred + selections).flatMap { $0.items?.collection ?? [] }.compactMap(\.urn)
            .first { $0.hasPrefix(Self.systemPlaylistPrefix) }
        guard let urn, let playlist = try? await playlist(byID: urn), let title = MusicText.nonEmpty(playlist.title),
              let tracks = try? await hydrate(playlist.tracks ?? [], limit: Self.trendingTracks), !tracks.isEmpty else { return nil }
        return MusicShelf(id: "soundcloud:home:trending", title: title, subtitle: "SoundCloud", layout: .tracks, source: id,
                          items: tracks.map(MusicShelfItem.track))
    }

    func search(_ query: String, limit: Int) async throws -> MusicSearchResults {
        let side = min(limit, Self.typedLimit)
        async let tracks = collection(APITrack.self, "/search/tracks", query, limit)
        async let users = collection(APIUser.self, "/search/users", query, side)
        async let playlists = collection(APIPlaylist.self, "/search/playlists", query, side)
        let found = Array(Self.tracks(try await tracks).prefix(limit))
        return MusicSearchResults(tracks: found, albums: [],
                                  artists: ((try? await users) ?? []).compactMap(Self.artist),
                                  playlists: ((try? await playlists) ?? []).compactMap(Self.playlist))
    }

    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack] {
        Array(Self.tracks(try await collection(APITrack.self, "/search/tracks", query, limit)).prefix(limit))
    }

    func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] { throw unsupported("albums") }

    func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack] {
        guard let user = Self.numericID(artist.id) else { throw MusicFailure.message("SoundCloud artist id is invalid") }
        let page = try await MusicSoundCloudAPI.get(APICollection<APITrack>.self, "/users/\(user)/tracks",
                                                    [("limit", String(Self.topTracks)), ("linked_partitioning", "1")], ttl: 900)
        return Self.tracks(page.collection)
    }

    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] {
        try await hydrate(try await self.playlist(byID: playlist.id).tracks ?? [], limit: Self.playlistLimit)
    }

    func resolve(_ track: MusicTrack) async throws -> MusicStream {
        let source = try await apiTrack(for: track)
        guard Self.playable(source) else { throw MusicFailure.message("SoundCloud does not allow playback of this track") }
        guard let selected = Self.selectTranscoding(source.media?.transcodings ?? []) else {
            throw MusicFailure.message("SoundCloud did not offer a playable stream")
        }
        if selected.snipped == true { throw MusicFailure.message("SoundCloud only offers a preview of this track") }
        guard let endpoint = selected.url else { throw MusicFailure.message("SoundCloud did not offer a playable stream") }
        var params: [(String, String)] = []
        if let authorization = MusicText.nonEmpty(source.track_authorization) { params.append(("track_authorization", authorization)) }
        let signed = try await MusicSoundCloudAPI.getURL(SignedStream.self, endpoint, params)
        guard let raw = signed.url, let url = URL(string: raw), url.scheme == "https", let host = url.host?.lowercased(),
              host.hasSuffix(".sndcdn.com") || host.hasSuffix(".soundcloud.com") || host.hasSuffix(".soundcloud.cloud") else {
            throw MusicFailure.message("SoundCloud returned an unusable stream URL")
        }
        return MusicStream(url: url, mimeType: Self.mime(selected), track: track)
    }

    // MARK: Fetching

    private func collection<T: Decodable>(_ type: T.Type, _ path: String, _ query: String, _ limit: Int) async throws -> [T] {
        try await MusicSoundCloudAPI.get(APICollection<T>.self, path, [
            ("q", query.trimmingCharacters(in: .whitespaces)), ("limit", String(min(max(limit, 1), 50))),
            ("offset", "0"), ("linked_partitioning", "1"),
        ], ttl: 300).collection
    }

    private func tracks(byIDs ids: [Int]) async throws -> [APITrack] {
        if ids.isEmpty { return [] }
        return try await MusicSoundCloudAPI.get([MusicLossy<APITrack>].self, "/tracks", [("ids", ids.map(String.init).joined(separator: ","))])
            .compactMap(\.value)
    }

    private func playlist(byID id: String) async throws -> APIPlaylist {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(Self.systemPlaylistPrefix) {
            guard trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ":" || $0 == "-" || $0 == "_") }) else {
                throw MusicFailure.message("SoundCloud playlist id is invalid")
            }
            return try await MusicSoundCloudAPI.get(APIPlaylist.self, "/system-playlists/\(trimmed)", ttl: 900)
        }
        guard let numeric = Self.numericID(id) else { throw MusicFailure.message("SoundCloud playlist id is invalid") }
        return try await MusicSoundCloudAPI.get(APIPlaylist.self, "/playlists/\(numeric)", ttl: 900)
    }

    /// Fresh metadata for the track being played: the stream endpoint and its authorization expire.
    private func apiTrack(for track: MusicTrack) async throws -> APITrack {
        let source = track.sourceID ?? track.id
        // The numeric identity stays playable when an uploader renames the permalink.
        let stable = Int(track.id.hasPrefix("soundcloud:") ? String(track.id.dropFirst("soundcloud:".count)) : track.id) ?? Self.numericID(source)
        if let stable {
            guard let found = try await tracks(byIDs: [stable]).first else { throw MusicFailure.message("SoundCloud could not find this track") }
            return found
        }
        guard let link = URL(string: source), link.scheme == "https",
              ["soundcloud.com", "m.soundcloud.com"].contains((link.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")) else {
            throw MusicFailure.message("Invalid SoundCloud track URL")
        }
        return try await MusicSoundCloudAPI.get(APITrack.self, "/resolve", [("url", link.absoluteString)])
    }

    /// Playlist payloads list most tracks as bare ids; fetch the missing metadata 50 at a time.
    private func hydrate(_ entries: [APITrack], limit: Int) async throws -> [MusicTrack] {
        let entries = Array(entries.prefix(limit))
        let shallow = entries.filter { $0.title == nil || $0.media == nil }.compactMap(\.id)
        if shallow.isEmpty { return Self.tracks(entries) }
        var fetched: [Int: APITrack] = [:]
        for start in stride(from: 0, to: shallow.count, by: 50) {
            for track in try await tracks(byIDs: Array(shallow[start..<min(start + 50, shallow.count)])) {
                if let id = track.id { fetched[id] = track }
            }
        }
        return Self.tracks(entries.map { entry in entry.id.flatMap { fetched[$0] } ?? entry })
    }

    // MARK: Conversion

    static func playable(_ track: APITrack) -> Bool {
        let policy = (track.policy ?? "ALLOW").uppercased()
        return (track.streamable ?? true) && (policy == "ALLOW" || policy == "MONETIZE")
    }

    static func tracks(_ entries: [APITrack]) -> [MusicTrack] { entries.filter(playable).compactMap(track) }

    static func track(_ entry: APITrack) -> MusicTrack? {
        guard let sourceID = entry.id, let title = MusicText.nonEmpty(entry.title) else { return nil }
        let artist = MusicText.nonEmpty(entry.publisher_metadata?.artist) ?? MusicText.nonEmpty(entry.user?.username) ?? "Unknown artist"
        let art = entry.artwork_url ?? entry.user?.avatar_url
        return MusicTrack(id: "soundcloud:\(sourceID)", title: title, artist: artist,
                          album: MusicText.nonEmpty(entry.publisher_metadata?.album_title), artwork: art.map(upgrade) ?? "",
                          durationSeconds: (entry.full_duration ?? entry.duration ?? 0) / 1000, connectorID: "soundcloud", sourceID: String(sourceID))
    }

    static func artist(_ user: APIUser) -> MusicArtist? {
        guard let id = user.id, let name = MusicText.nonEmpty(user.username) else { return nil }
        return MusicArtist(id: String(id), connectorID: "soundcloud", name: name, artwork: MusicText.nonEmpty(user.avatar_url).map(upgrade), subtitle: nil)
    }

    static func playlist(_ entry: APIPlaylist) -> MusicPlaylist? {
        let identity: String
        if let urn = entry.urn, urn.hasPrefix(systemPlaylistPrefix) { identity = urn }
        else if let id = entry.id { identity = String(id) }
        else { return nil }
        guard let name = MusicText.nonEmpty(entry.title) else { return nil }
        var covers: [String] = []
        let candidates = [entry.artwork_url, entry.calculated_artwork_url] + (entry.tracks ?? []).map(\.artwork_url)
        for cover in candidates.compactMap(MusicText.nonEmpty).map(upgrade) where covers.count < 4 && !covers.contains(cover) { covers.append(cover) }
        return MusicPlaylist(id: identity, connectorID: "soundcloud", name: name, artwork: covers, trackCount: entry.track_count,
                             subtitle: MusicText.nonEmpty(entry.user?.username))
    }

    static func numericID(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return Int(trimmed.components(separatedBy: ":").last ?? trimmed)
    }

    private static func upgrade(_ url: String) -> String { url.replacingOccurrences(of: "-large.jpg", with: "-t500x500.jpg") }

    // MARK: Stream choice

    /// Progressive beats HLS, higher bitrate beats lower, previews lose. Encrypted and adaptive presets are skipped,
    /// and so is anything AVPlayer cannot decode (Opus), which the desktop mpv engine could play.
    static func selectTranscoding(_ transcodings: [APITranscoding]) -> APITranscoding? {
        var best: (Int, APITranscoding)?
        for transcoding in transcodings {
            guard let value = score(transcoding) else { continue }
            if best == nil || value > best!.0 { best = (value, transcoding) }
        }
        return best?.1
    }

    private static func score(_ transcoding: APITranscoding) -> Int? {
        guard MusicText.nonEmpty(transcoding.url) != nil else { return nil }
        let proto = (transcoding.format?.protocol ?? "").lowercased()
        if proto.hasPrefix("ctr-") || proto.hasPrefix("cbc-") || proto.contains("encrypted") { return nil }
        let preset = (transcoding.preset ?? "").lowercased()
        if preset.hasPrefix("abr") { return nil }
        let codec = (transcoding.format?.mime_type ?? "").lowercased()
        if codec.contains("opus") || codec.contains("ogg") || preset.hasPrefix("opus") { return nil }
        var score: Int
        switch proto {
        case "progressive": score = 4000
        case "hls": score = 2000
        default: return nil
        }
        score += presetBitrate(preset) / 1000
        if transcoding.snipped == true { score -= 8000 }
        return score
    }

    static func mime(_ transcoding: APITranscoding) -> String {
        if (transcoding.format?.protocol ?? "").lowercased() == "hls" { return "application/vnd.apple.mpegurl" }
        let mime = transcoding.format?.mime_type?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return mime.isEmpty ? "audio/mpeg" : mime
    }

    /// "mp3_1_0" has no rate; "aac_160k" and "mp3_128k" do.
    static func presetBitrate(_ preset: String) -> Int {
        for segment in preset.split(whereSeparator: { $0 == "_" || $0 == "-" }) where segment.hasSuffix("k") {
            if let value = Int(segment.dropLast()) { return value * 1000 }
        }
        return 0
    }
}

/// Decodes an array element, or nil when that one element is malformed, so one bad row does not void a page.
struct MusicLossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// api-v2 transport: every request carries the web client id; a 401/403 drops the id and retries once with a fresh one.
enum MusicSoundCloudAPI {
    private static let api = "https://api-v2.soundcloud.com"
    private static let browserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    private static let identity = MusicSoundCloudIdentity()

    static func get<T: Decodable>(_ type: T.Type, _ path: String, _ params: [(String, String)] = [], ttl: TimeInterval = 0) async throws -> T {
        try await getURL(type, api + path, params, ttl: ttl)
    }

    static func getURL<T: Decodable>(_ type: T.Type, _ url: String, _ params: [(String, String)] = [], ttl: TimeInterval = 0) async throws -> T {
        guard let parsed = URL(string: url.trimmingCharacters(in: .whitespaces)), parsed.scheme == "https",
              parsed.host?.lowercased() == "api-v2.soundcloud.com" else { throw MusicFailure.message("Invalid SoundCloud request") }
        let issued = try await identity.ensure()
        do {
            return try await request(type, url, params, issued, ttl)
        } catch let failure as HTTP.Failure where failure.statusCode == 401 || failure.statusCode == 403 {
            await identity.invalidate(issued)
            let renewed = try await identity.ensure()
            do { return try await request(type, url, params, renewed, ttl) }
            catch let failure as HTTP.Failure where failure.statusCode == 401 || failure.statusCode == 403 {
                throw MusicFailure.message("SoundCloud rejected the request")
            }
        }
    }

    private static func request<T: Decodable>(_ type: T.Type, _ url: String, _ params: [(String, String)], _ clientID: String, _ ttl: TimeInterval) async throws -> T {
        let query = MusicText.query(params + [("client_id", clientID)])
        let full = url + (url.contains("?") ? "&" : "?") + query
        return try await HTTP.json(type, full, headers: ["User-Agent": browserAgent], ttl: ttl, timeout: 8)
    }

    static func page(_ url: String, range: String? = nil, timeout: TimeInterval) async throws -> String {
        var headers = ["User-Agent": browserAgent]
        if let range { headers["Range"] = range }
        return try await HTTP.text(url, headers: headers, timeout: timeout)
    }
}

/// Finds the client id the SoundCloud web app publishes in its script bundles, and remembers it.
actor MusicSoundCloudIdentity {
    private var scraping: Task<String, Error>?

    func ensure() async throws -> String {
        let stored = AppSettings.shared[.musicSoundCloudClientID]
        if Self.usable(stored) { return stored }
        if let scraping { return try await scraping.value }
        let task = Task { try await musicWithTimeout(5, "SoundCloud") { try await Self.scrape() } }
        scraping = task
        defer { scraping = nil }
        let found = try await task.value
        AppSettings.shared[.musicSoundCloudClientID] = found
        return found
    }

    func invalidate(_ stale: String) {
        if AppSettings.shared[.musicSoundCloudClientID] == stale { AppSettings.shared[.musicSoundCloudClientID] = "" }
    }

    private static func usable(_ value: String) -> Bool { value.count == 32 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    private static func scrape() async throws -> String {
        let html = try await MusicSoundCloudAPI.page("https://soundcloud.com/", timeout: 2)
        let missing = MusicFailure.message("SoundCloud did not publish a usable client id")
        let scripts = try NSRegularExpression(pattern: #"https://a-v2\.sndcdn\.com/assets/[A-Za-z0-9._~/-]+\.js"#)
        var bundles: [String] = []
        for match in scripts.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let range = Range(match.range, in: html), !bundles.contains(String(html[range])) { bundles.append(String(html[range])) }
        }
        // The id lives in the app bundles, which the page lists last.
        bundles = Array(bundles.reversed().prefix(6))
        if bundles.isEmpty { throw missing }
        let pattern = try NSRegularExpression(pattern: #"client_id\s*:\s*"([0-9a-zA-Z]{32})""#)
        return try await withThrowingTaskGroup(of: String?.self) { group in
            for bundle in bundles {
                group.addTask {
                    guard let body = try? await MusicSoundCloudAPI.page(bundle, range: "bytes=0-50000", timeout: 2),
                          let match = pattern.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
                          let range = Range(match.range(at: 1), in: body) else { return nil }
                    return String(body[range])
                }
            }
            for try await found in group {
                if let found { group.cancelAll(); return found }
            }
            throw missing
        }
    }
}
