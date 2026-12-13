import Foundation

/// Plex Media Server client. Requests carry the token in the `X-Plex-Token` header; image and subtitle URLs
/// carry it in the query because image and subtitle loaders cannot add headers.
struct PlexClient: MediaServerClient {
    let connection: MediaServerConnection

    static let product = "Harbor"

    /// A per-profile identifier Plex uses to tell devices apart (created on first use).
    static var clientIdentifier: String {
        let existing = AppSettings.shared[.plexClientIdentifier]
        if !existing.isEmpty { return existing }
        let created = UUID().uuidString.lowercased()
        AppSettings.shared[.plexClientIdentifier] = created
        return created
    }

    static func headers(token: String?) -> [String: String] {
        var out = ["Accept": "application/json", "X-Plex-Product": product, "X-Plex-Version": "1",
                   "X-Plex-Client-Identifier": clientIdentifier, "X-Plex-Platform": "tvOS", "X-Plex-Device-Name": "Harbor (Apple TV)"]
        if let token, !token.isEmpty { out["X-Plex-Token"] = token }
        return out
    }

    private var headers: [String: String] { PlexClient.headers(token: connection.token) }

    private func get(_ path: String, start: Int? = nil, size: Int? = nil) async throws -> JSONValue {
        var headers = self.headers
        if let start { headers["X-Plex-Container-Start"] = String(start) }
        if let size { headers["X-Plex-Container-Size"] = String(size) }
        return try await MediaServerTransport.request(connection.origin, path, headers: headers)["MediaContainer"] ?? .null
    }

    /// Checks a token against a server and returns its friendly name.
    static func serverName(origin: String, token: String) async throws -> String {
        let json = try await MediaServerTransport.request(origin, "/", headers: headers(token: token), timeout: 8)
        return json["MediaContainer"]?["friendlyName"]?.string ?? "Plex"
    }

    // MARK: Mapping

    private func image(_ path: String?, width: Int, height: Int) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let query = IntegrationHTTP.query([("width", String(width)), ("height", String(height)), ("minSize", "1"), ("upscale", "1"),
                                           ("url", path), ("X-Plex-Token", connection.token)])
        return URL(string: MediaServerTransport.url(connection.origin, "photo/:/transcode?\(query)"))
    }

    /// External ids from the new agents' `Guid` array or a legacy agent guid ("com.plexapp.agents.imdb://tt1?lang=en").
    private static func identity(_ raw: JSONValue) -> (imdb: String?, tmdb: Int?, tvdb: Int?) {
        var ids = raw["Guid"]?.array?.compactMap { $0["id"]?.string } ?? []
        if let legacy = raw["guid"]?.string { ids.append(legacy) }
        func pick(_ scheme: String) -> String? {
            for id in ids {
                if id.hasPrefix("\(scheme)://") { return String(id.dropFirst(scheme.count + 3)) }
                if let range = id.range(of: ".\(scheme == "tmdb" ? "themoviedb" : scheme == "tvdb" ? "thetvdb" : scheme)://") {
                    return String(id[range.upperBound...].prefix { $0 != "?" && $0 != "/" })
                }
            }
            return nil
        }
        return (pick("imdb").flatMap { IntegrationIdentity.isIMDb($0) ? $0 : nil }, pick("tmdb").flatMap { Int($0) }, pick("tvdb").flatMap { Int($0) })
    }

    private func versions(_ raw: JSONValue) -> [MediaServerVersion] {
        var out: [MediaServerVersion] = []
        for media in raw["Media"]?.array ?? [] {
            for part in media["Part"]?.array ?? [] {
                guard let key = part["key"]?.string else { continue }
                let filename = part["file"]?.string?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
                let range = media["videoDynamicRange"]?.string
                let profile = media["videoProfile"]?.string
                let isDolbyVision = "\(range ?? "") \(profile ?? "")".range(of: #"dolby.?vision|dovi"#, options: [.regularExpression, .caseInsensitive]) != nil
                let resolution = media["videoResolution"]?.string.map { $0.lowercased() == "4k" ? "2160p" : ($0.allSatisfy(\.isNumber) ? "\($0)p" : $0) }
                let subtitles: [MediaServerSubtitle] = (part["Stream"]?.array ?? []).compactMap { stream in
                    guard stream["streamType"]?.int == 3, let url = stream["key"]?.string else { return nil }
                    return MediaServerSubtitle(id: (stream["id"] ?? stream["index"])?.string ?? url,
                                               language: (stream["languageCode"] ?? stream["language"])?.string,
                                               title: (stream["title"] ?? stream["displayTitle"])?.string,
                                               url: url, index: stream["index"]?.int, codec: stream["codec"]?.string)
                }
                out.append(MediaServerVersion(
                    id: key, name: media["title"]?.string ?? filename, filename: filename,
                    container: (media["container"] ?? part["container"])?.string,
                    videoCodec: media["videoCodec"]?.string, audioCodec: media["audioCodec"]?.string,
                    resolution: resolution, width: media["width"]?.int, height: media["height"]?.int,
                    hdr: range.flatMap { $0 == "SDR" ? nil : $0 }, dolbyVision: isDolbyVision ? (profile ?? range) : nil,
                    atmos: "\(media["audioProfile"]?.string ?? "") \(media["audioCodec"]?.string ?? "")".lowercased().contains("atmos"),
                    channels: media["audioChannels"]?.int, bitrateKbps: media["bitrate"]?.int,
                    sizeBytes: part["size"]?.double.map { Int64($0) }, edition: (media["editionTitle"] ?? raw["editionTitle"])?.string,
                    runtimeSeconds: (media["duration"] ?? raw["duration"])?.double.map { $0 / 1000 },
                    directPlayable: true, subtitles: subtitles))
            }
        }
        return out
    }

    private func entry(_ raw: JSONValue, libraryID: String? = nil) -> MediaServerEntry? {
        let kinds: [String: MediaServerEntry.Kind] = ["movie": .movie, "show": .series, "season": .season, "episode": .episode]
        guard let kind = kinds[raw["type"]?.string ?? ""], let key = raw["ratingKey"]?.string else { return nil }
        // An episode's own Guid names the episode, not the show; the show ids are attached separately.
        let ids = kind == .movie || kind == .series ? PlexClient.identity(raw) : (nil, nil, nil)
        let duration = raw["duration"]?.double.map { $0 / 1000 }
        var progress: MediaServerProgress?
        if raw["viewOffset"] != nil || (raw["viewCount"]?.int ?? 0) > 0 {
            progress = MediaServerProgress(position: (raw["viewOffset"]?.double ?? 0) / 1000, duration: duration,
                                           played: (raw["viewCount"]?.int ?? 0) > 0,
                                           updatedAt: raw["lastViewedAt"]?.double.map { Date(timeIntervalSince1970: $0) })
        }
        let showArt = kind == .episode ? raw["grandparentThumb"]?.string : (kind == .season ? raw["parentThumb"]?.string : nil)
        return MediaServerEntry(
            serverID: key, connectionID: connection.id, libraryID: libraryID ?? raw["librarySectionID"]?.string,
            parentID: (kind == .episode ? raw["grandparentRatingKey"] : raw["parentRatingKey"])?.string,
            kind: kind, title: raw["title"]?.string ?? "Untitled",
            seriesTitle: (kind == .episode ? raw["grandparentTitle"] : (kind == .season ? raw["parentTitle"] : nil))?.string,
            year: raw["year"]?.int, overview: raw["summary"]?.string?.nilIfEmpty, imdbID: ids.0, tmdbID: ids.1, tvdbID: ids.2,
            season: kind == .episode ? raw["parentIndex"]?.int : (kind == .season ? raw["index"]?.int : nil),
            episode: kind == .episode ? raw["index"]?.int : nil,
            poster: image(showArt ?? raw["thumb"]?.string, width: 400, height: 600),
            backdrop: image((raw["art"] ?? raw["grandparentArt"])?.string, width: 1280, height: 720),
            thumbnail: kind == .episode ? image(raw["thumb"]?.string, width: 640, height: 360) : nil,
            rating: (raw["audienceRating"] ?? raw["rating"])?.double, runtimeSeconds: duration,
            versions: versions(raw), progress: progress,
            addedAt: raw["addedAt"]?.double.map { Date(timeIntervalSince1970: $0) })
    }

    private func entries(_ container: JSONValue, libraryID: String? = nil) -> [MediaServerEntry] {
        (container["Metadata"]?.array ?? []).compactMap { entry($0, libraryID: libraryID) }
    }

    /// Seasons and episodes only carry their own guid; copy the external ids of their shows onto them.
    private func attachShowIdentity(_ list: [MediaServerEntry]) async -> [MediaServerEntry] {
        let showIDs = Array(Set(list.filter { $0.kind == .episode || $0.kind == .season }.compactMap { $0.parentID }))
        guard !showIDs.isEmpty,
              let container = try? await get("/library/metadata/\(showIDs.joined(separator: ","))?includeGuids=1") else { return list }
        var shows: [String: MediaServerEntry] = [:]
        for show in entries(container) { shows[show.serverID] = show }
        return list.map { item in
            guard let parent = item.parentID, let show = shows[parent] else { return item }
            var out = item
            out.imdbID = show.imdbID; out.tmdbID = show.tmdbID; out.tvdbID = show.tvdbID
            out.seriesTitle = out.seriesTitle ?? show.title
            out.year = out.year ?? show.year
            return out
        }
    }

    // MARK: Browsing

    func libraries() async throws -> [MediaServerLibrary] {
        let container = try await get("/library/sections")
        return (container["Directory"]?.array ?? []).compactMap { dir in
            guard let type = dir["type"]?.string, type == "movie" || type == "show", let key = dir["key"]?.string else { return nil }
            return MediaServerLibrary(id: key, connectionID: connection.id, name: dir["title"]?.string ?? "Library",
                                      kind: type == "show" ? .series : .movie)
        }
    }

    func recentlyAdded(library: MediaServerLibrary?, limit: Int) async throws -> [MediaServerEntry] {
        let sections: [MediaServerLibrary]
        if let library { sections = [library] } else { sections = try await libraries() }
        var out: [MediaServerEntry] = []
        for section in sections {
            let type = section.kind == .series ? 2 : 1
            let path = "/library/sections/\(IntegrationHTTP.escapePath(section.id))/all?type=\(type)&sort=addedAt:desc&includeGuids=1"
            if let container = try? await get(path, start: 0, size: limit) { out += entries(container, libraryID: section.id) }
        }
        return Array(out.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }.prefix(limit))
    }

    func continueWatching(limit: Int) async throws -> [MediaServerEntry] {
        let container = try await get("/library/onDeck?includeGuids=1", start: 0, size: limit)
        return await attachShowIdentity(entries(container))
    }

    func items(in library: MediaServerLibrary, kind: MediaServerEntry.Kind, start: Int, limit: Int) async throws -> MediaServerPage {
        let type = kind == .series ? 2 : 1
        let path = "/library/sections/\(IntegrationHTTP.escapePath(library.id))/all?type=\(type)&sort=titleSort&includeGuids=1"
        let container = try await get(path, start: start, size: limit)
        let list = entries(container, libraryID: library.id)
        return MediaServerPage(entries: list, total: (container["totalSize"] ?? container["size"])?.int ?? (start + list.count))
    }

    func seasons(ofShow showID: String) async throws -> [MediaServerEntry] {
        let container = try await get("/library/metadata/\(IntegrationHTTP.escapePath(showID))/children")
        return entries(container).filter { $0.kind == .season }
    }

    func episodes(ofShow showID: String, season: Int?) async throws -> [MediaServerEntry] {
        let container = try await get("/library/metadata/\(IntegrationHTTP.escapePath(showID))/allLeaves?includeGuids=1")
        let all = entries(container).filter { $0.kind == .episode }
        return season.map { wanted in all.filter { $0.season == wanted } } ?? all
    }

    func search(_ query: String, limit: Int) async throws -> [MediaServerEntry] {
        let container = try await get("/hubs/search?query=\(IntegrationHTTP.escapePath(query))&limit=\(limit)&includeGuids=1")
        var out: [MediaServerEntry] = []
        for hub in container["Hub"]?.array ?? [] where ["movie", "show", "episode"].contains(hub["type"]?.string ?? "") {
            out += (hub["Metadata"]?.array ?? []).compactMap { entry($0) }
        }
        return await attachShowIdentity(out)
    }

    func detail(_ serverID: String) async throws -> MediaServerEntry? {
        let container = try await get("/library/metadata/\(IntegrationHTTP.escapePath(serverID))?includeGuids=1&includeMedia=1&includeExternalMedia=1")
        return await attachShowIdentity(entries(container)).first
    }

    func find(imdb: String?, tmdb: Int?, title: String, year: Int?, kind: MediaServerEntry.Kind) async throws -> [MediaServerEntry] {
        let wanted: MediaServerLibrary.Kind = kind == .series ? .series : .movie
        let type = kind == .series ? 2 : 1
        var matches: [MediaServerEntry] = []
        for section in try await libraries() where section.kind == wanted {
            let base = "/library/sections/\(IntegrationHTTP.escapePath(section.id))/all?type=\(type)&includeGuids=1"
            var candidates = (try? await get("\(base)&title=\(IntegrationHTTP.escapePath(title))", start: 0, size: 50)).map { entries($0, libraryID: section.id) } ?? []
            var hits = MediaServerMatching.filter(candidates, imdb: imdb, tmdb: tmdb, title: title, year: year)
            // A localized title may not match the server's; the release year narrows the library enough to compare ids.
            if hits.isEmpty, let year, imdb != nil || tmdb != nil {
                candidates = (try? await get("\(base)&year=\(year)", start: 0, size: 300)).map { entries($0, libraryID: section.id) } ?? []
                hits = MediaServerMatching.filter(candidates, imdb: imdb, tmdb: tmdb, title: nil, year: nil)
            }
            matches += hits
        }
        return matches
    }

    // MARK: Playback

    func playback(entry: MediaServerEntry, versionID: String?, quality: MediaServerQuality, startAt: Double?) async throws -> MediaServerPlayback {
        var versions = entry.versions
        // Listings omit the stream details; refresh when the picked file has no subtitle list yet.
        if (versions.first { $0.id == versionID } ?? versions.first)?.subtitles.isEmpty != false,
           let refreshed = try? await detail(entry.serverID), !refreshed.versions.isEmpty {
            versions = refreshed.versions
        }
        guard let version = versions.first(where: { $0.id == versionID }) ?? versions.first else { throw MediaServerError.noVersion }
        let token = connection.token
        let subtitles: [SubtitleOffer] = version.subtitles.compactMap { subtitle in
            guard let path = subtitle.url else { return nil }
            let url = MediaServerTransport.url(connection.origin, path)
            return SubtitleOffer(id: "plex-\(subtitle.id)", url: url + (url.contains("?") ? "&" : "?") + IntegrationHTTP.query([("X-Plex-Token", token)]),
                                 lang: subtitle.language, label: subtitle.title)
        }
        if version.directPlayable, connection.directPlay, quality.fits(version) {
            guard let url = URL(string: MediaServerTransport.url(connection.origin, version.id)) else { throw MediaServerError.noVersion }
            return MediaServerPlayback(url: url, headers: ["X-Plex-Token": token], direct: true, versionID: version.id,
                                       subtitles: subtitles, quality: quality, sessionID: nil)
        }
        guard connection.transcodeFallback else { throw MediaServerError.transcodingDisabled }
        let session = UUID().uuidString.lowercased()
        let profile = "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac&replace=true)"
        let mediaIndex = max(0, entry.versions.firstIndex { $0.id == version.id } ?? 0)
        let query = IntegrationHTTP.query([
            ("path", "/library/metadata/\(entry.serverID)"), ("mediaIndex", String(mediaIndex)), ("partIndex", "0"), ("protocol", "hls"),
            ("directPlay", "0"), ("directStream", "0"), ("hasMDE", "1"), ("fastSeek", "1"), ("subtitleSize", "100"),
            ("subtitles", "none"), ("audioBoost", "100"), ("location", "lan"), ("session", session),
            ("offset", String(Int(max(0, startAt ?? 0)))),
            ("maxVideoBitrate", String(quality.maxBitrateKbps ?? 100_000)),
            ("videoResolution", "\(quality.maxWidth ?? 3840)x\(quality.maxHeight ?? 2160)"),
            ("X-Plex-Client-Identifier", PlexClient.clientIdentifier), ("X-Plex-Product", PlexClient.product),
            ("X-Plex-Platform", "Generic"), ("X-Plex-Device", "Harbor"), ("X-Plex-Client-Profile-Name", "Generic"),
            ("X-Plex-Client-Profile-Extra", profile), ("X-Plex-Token", token),
        ])
        // Ask Plex to accept the profile first; the start endpoint otherwise fails inside the player.
        _ = try await MediaServerTransport.request(connection.origin, "video/:/transcode/universal/decision?\(query)", headers: headers)
        guard let url = URL(string: MediaServerTransport.url(connection.origin, "video/:/transcode/universal/start.m3u8?\(query)")) else {
            throw MediaServerError.noVersion
        }
        return MediaServerPlayback(url: url, headers: ["X-Plex-Token": token], direct: false, versionID: version.id,
                                   subtitles: subtitles, quality: quality, sessionID: session)
    }

    private func timeline(_ entry: MediaServerEntry, state: String, position: Double, duration: Double?) async throws {
        var pairs = [("ratingKey", entry.serverID), ("key", "/library/metadata/\(entry.serverID)"), ("state", state),
                     ("time", String(Int(max(0, position) * 1000)))]
        if let duration = duration ?? entry.runtimeSeconds, duration > 0 { pairs.append(("duration", String(Int(duration * 1000)))) }
        _ = try await MediaServerTransport.request(connection.origin, "/:/timeline?\(IntegrationHTTP.query(pairs))", headers: headers)
    }

    func reportProgress(entry: MediaServerEntry, position: Double, duration: Double?, paused: Bool, sessionID: String?) async throws {
        try await timeline(entry, state: paused ? "paused" : "playing", position: position, duration: duration)
    }

    func reportStopped(entry: MediaServerEntry, position: Double, duration: Double?, sessionID: String?) async throws {
        try? await timeline(entry, state: "stopped", position: position, duration: duration)
        if let sessionID {
            _ = try await MediaServerTransport.request(connection.origin, "/video/:/transcode/universal/stop?session=\(IntegrationHTTP.escapePath(sessionID))", headers: headers)
        }
    }

    func setWatched(entry: MediaServerEntry, watched: Bool) async throws {
        let query = IntegrationHTTP.query([("key", entry.serverID), ("identifier", "com.plexapp.plugins.library")])
        _ = try await MediaServerTransport.request(connection.origin, "/:/\(watched ? "scrobble" : "unscrobble")?\(query)", headers: headers)
    }
}

/// Shared matching rules for "is this server item the title we are looking for".
enum MediaServerMatching {
    static func normalized(_ title: String) -> String {
        title.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// Provider ids decide when the server has them; title plus year (±1) only identifies items without ids.
    static func filter(_ candidates: [MediaServerEntry], imdb: String?, tmdb: Int?, title: String?, year: Int?) -> [MediaServerEntry] {
        candidates.filter { entry in
            if let imdb, let other = entry.imdbID { return imdb == other }
            if let tmdb, let other = entry.tmdbID { return tmdb == other }
            guard entry.imdbID == nil, entry.tmdbID == nil, let title, normalized(entry.title) == normalized(title) else { return false }
            guard let year, let other = entry.year else { return year == nil }
            return abs(year - other) <= 1
        }
    }
}
