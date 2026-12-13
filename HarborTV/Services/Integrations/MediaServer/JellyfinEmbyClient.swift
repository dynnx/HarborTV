import Foundation

/// Shared client for Jellyfin and Emby (the same MediaBrowser API). The two differ only in how they authenticate:
/// see `JellyfinClient` and `EmbyClient`.
class MediaBrowserClient: MediaServerClient, @unchecked Sendable {
    let connection: MediaServerConnection

    init(connection: MediaServerConnection) { self.connection = connection }

    static let fields = "ProviderIds,MediaSources,RunTimeTicks,DateCreated,UserData,ParentId,SeriesId,IndexNumber,ParentIndexNumber,ProductionYear,Path,ImageTags,Overview,BackdropImageTags,SeriesName,CommunityRating,ParentBackdropItemId,SeriesPrimaryImageTag"

    /// The identification string both servers expect, with the token when there is one.
    /// The device id is unique per install: these servers revoke a device's earlier session when the same id signs in again,
    /// so sharing upstream's fixed "harbor" id would sign the desktop app (or a second Apple TV) out.
    static func authorization(token: String?) -> String {
        "MediaBrowser Client=\"Harbor\", Device=\"Apple TV\", DeviceId=\"harbor-\(PlexClient.clientIdentifier)\", Version=\"1\"" + (token.map { ", Token=\"\($0)\"" } ?? "")
    }

    /// Headers for API calls. Overridden per server.
    class func apiHeaders(token: String?) -> [String: String] {
        ["Accept": "application/json", "Authorization": authorization(token: token)]
    }

    /// Headers the player sends with the stream request. Overridden per server.
    func playbackHeaders() -> [String: String] { [:] }

    private var headers: [String: String] { type(of: self).apiHeaders(token: connection.token) }
    private var user: String { IntegrationHTTP.escapePath(connection.userID) }

    private func call(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> JSONValue {
        try await MediaServerTransport.request(connection.origin, path, method: method, headers: headers, body: body)
    }

    /// Username and password sign in. Returns the pieces of a connection.
    class func authenticate(origin: String, username: String, password: String) async throws -> (userID: String, userName: String, token: String, serverName: String?) {
        let json = try await MediaServerTransport.request(origin, "/Users/AuthenticateByName", method: "POST",
                                                          headers: apiHeaders(token: nil), body: ["Username": username, "Pw": password], timeout: 10)
        guard let userID = json["User"]?["Id"]?.string, let token = json["AccessToken"]?.string else { throw MediaServerError.unauthorized }
        let info = try? await MediaServerTransport.request(origin, "/System/Info/Public", headers: apiHeaders(token: nil), timeout: 8)
        return (userID, json["User"]?["Name"]?.string ?? username, token, info?["ServerName"]?.string?.nilIfEmpty)
    }

    // MARK: Mapping

    private static func ticks(_ value: JSONValue?) -> Double? { value?.double.map { $0 / 10_000_000 } }

    private func image(_ itemID: String?, _ type: String, tag: String?, maxHeight: Int) -> URL? {
        guard let itemID, let tag, !tag.isEmpty else { return nil }
        let query = IntegrationHTTP.query([("tag", tag), ("maxHeight", String(maxHeight)), ("quality", "90")])
        return URL(string: MediaServerTransport.url(connection.origin, "Items/\(IntegrationHTTP.escapePath(itemID))/Images/\(type)?\(query)"))
    }

    /// The server reports the true pixel height (960 for a 2.00:1 1080p release); prefer the resolution named in the file.
    private static func resolution(_ name: String?, height: Int?) -> String? {
        if let name, let regex = try? NSRegularExpression(pattern: #"(?i)(?:^|[^0-9a-z])(2160p|1440p|1080p|1080i|720p|576p|480p|360p|240p|4k|8k|uhd)(?:[^0-9a-z]|$)"#),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), let range = Range(match.range(at: 1), in: name) {
            let token = name[range].lowercased()
            if token == "4k" || token == "uhd" { return "2160p" }
            if token == "8k" { return "4320p" }
            return token
        }
        return height.map { "\($0)p" }
    }

    private func versions(_ raw: JSONValue, itemID: String, filename: String?) -> [MediaServerVersion] {
        (raw["MediaSources"]?.array ?? []).map { source in
            let streams = (source["MediaStreams"] ?? raw["MediaStreams"])?.array ?? []
            let video = streams.first { $0["Type"]?.string == "Video" }
            let audio = streams.first { $0["Type"]?.string == "Audio" }
            let range = (video?["VideoRangeType"] ?? video?["VideoRange"])?.string ?? ""
            // Embedded tracks come with the file; only sidecar files need their own URL.
            let subtitles: [MediaServerSubtitle] = streams.filter { $0["Type"]?.string == "Subtitle" && $0["IsExternal"]?.bool != false }.map { stream in
                MediaServerSubtitle(id: stream["Index"]?.string ?? "0", language: stream["Language"]?.string,
                                    title: (stream["DisplayTitle"] ?? stream["Title"])?.string, url: stream["DeliveryUrl"]?.string,
                                    index: stream["Index"]?.int, codec: stream["Codec"]?.string)
            }
            let sourceFile = (source["Path"]?.string ?? filename)?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
            let isDolbyVision = range.range(of: #"dovi|dolby.?vision"#, options: [.regularExpression, .caseInsensitive]) != nil
            return MediaServerVersion(
                id: source["Id"]?.string ?? itemID, name: source["Name"]?.string, filename: sourceFile,
                container: source["Container"]?.string, videoCodec: video?["Codec"]?.string, audioCodec: audio?["Codec"]?.string,
                resolution: MediaBrowserClient.resolution(sourceFile, height: video?["Height"]?.int),
                width: video?["Width"]?.int, height: video?["Height"]?.int,
                hdr: range.lowercased().contains("hdr") ? range : nil,
                dolbyVision: isDolbyVision ? (video?["Profile"]?.string ?? range) : nil,
                atmos: "\(audio?["Title"]?.string ?? "") \(audio?["Profile"]?.string ?? "")".lowercased().contains("atmos"),
                channels: audio?["Channels"]?.int, bitrateKbps: source["Bitrate"]?.double.map { Int(($0 / 1000).rounded()) },
                sizeBytes: source["Size"]?.double.map { Int64($0) }, edition: (raw["EditionName"] ?? source["EditionName"])?.string,
                runtimeSeconds: MediaBrowserClient.ticks(source["RunTimeTicks"]),
                directPlayable: source["SupportsDirectPlay"]?.bool != false, subtitles: subtitles)
        }
    }

    private func entry(_ raw: JSONValue, libraryID: String? = nil) -> MediaServerEntry? {
        let kinds: [String: MediaServerEntry.Kind] = ["Movie": .movie, "Series": .series, "Season": .season, "Episode": .episode]
        guard let kind = kinds[raw["Type"]?.string ?? ""], let id = raw["Id"]?.string else { return nil }
        let filename = raw["Path"]?.string?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        let hint = kind == .episode ? MediaServerTransport.episodeHint(filename ?? raw["Name"]?.string ?? "") : nil
        // An episode's ProviderIds name the episode, not the show; the show ids are attached separately.
        let ids = kind == .movie || kind == .series ? raw["ProviderIds"] : nil
        let duration = MediaBrowserClient.ticks(raw["RunTimeTicks"])
        var progress: MediaServerProgress?
        if let data = raw["UserData"], data.object != nil {
            progress = MediaServerProgress(position: MediaBrowserClient.ticks(data["PlaybackPositionTicks"]) ?? 0, duration: duration,
                                           played: data["Played"]?.bool ?? false, updatedAt: IntegrationDates.parse(data["LastPlayedDate"]?.string))
        }
        let seriesID = raw["SeriesId"]?.string
        let primary = image(id, "Primary", tag: raw["ImageTags"]?["Primary"]?.string, maxHeight: 600)
        let seriesPoster = image(seriesID, "Primary", tag: raw["SeriesPrimaryImageTag"]?.string, maxHeight: 600)
        let backdrop = image(id, "Backdrop", tag: raw["BackdropImageTags"]?[0]?.string, maxHeight: 720)
            ?? image(raw["ParentBackdropItemId"]?.string, "Backdrop", tag: raw["ParentBackdropImageTags"]?[0]?.string, maxHeight: 720)
        return MediaServerEntry(
            serverID: id, connectionID: connection.id, libraryID: libraryID,
            parentID: kind == .episode ? (seriesID ?? raw["ParentId"]?.string) : (kind == .season ? (seriesID ?? raw["ParentId"]?.string) : raw["ParentId"]?.string),
            kind: kind, title: raw["Name"]?.string ?? "Untitled", seriesTitle: raw["SeriesName"]?.string,
            year: raw["ProductionYear"]?.int, overview: raw["Overview"]?.string?.nilIfEmpty,
            imdbID: ids?["Imdb"]?.string.flatMap { IntegrationIdentity.isIMDb($0) ? $0 : nil },
            tmdbID: ids?["Tmdb"]?.int, tvdbID: ids?["Tvdb"]?.int,
            season: kind == .episode ? (raw["ParentIndexNumber"]?.int ?? hint?.season) : (kind == .season ? raw["IndexNumber"]?.int : nil),
            episode: kind == .episode ? (raw["IndexNumber"]?.int ?? hint?.episode) : nil,
            poster: kind == .episode ? (seriesPoster ?? primary) : primary, backdrop: backdrop,
            thumbnail: kind == .episode ? image(id, "Primary", tag: raw["ImageTags"]?["Primary"]?.string, maxHeight: 360) : nil,
            rating: raw["CommunityRating"]?.double, runtimeSeconds: duration,
            versions: versions(raw, itemID: id, filename: filename), progress: progress,
            addedAt: IntegrationDates.parse(raw["DateCreated"]?.string))
    }

    private func entries(_ list: [JSONValue]?, libraryID: String? = nil) -> [MediaServerEntry] {
        (list ?? []).compactMap { entry($0, libraryID: libraryID) }
    }

    /// Copies the provider ids of each show onto its seasons and episodes.
    private func attachShowIdentity(_ list: [MediaServerEntry]) async -> [MediaServerEntry] {
        let showIDs = Array(Set(list.filter { $0.kind == .episode || $0.kind == .season }.compactMap { $0.parentID }))
        guard !showIDs.isEmpty else { return list }
        let query = IntegrationHTTP.query([("Ids", showIDs.joined(separator: ",")), ("Fields", "ProviderIds,ProductionYear")])
        guard let json = try? await call("/Users/\(user)/Items?\(query)") else { return list }
        var shows: [String: MediaServerEntry] = [:]
        for show in entries(json["Items"]?.array) { shows[show.serverID] = show }
        return list.map { item in
            guard let parent = item.parentID, let show = shows[parent] else { return item }
            var out = item
            out.imdbID = show.imdbID; out.tmdbID = show.tmdbID; out.tvdbID = show.tvdbID
            out.seriesTitle = out.seriesTitle ?? show.title
            out.poster = out.poster ?? show.poster
            return out
        }
    }

    // MARK: Browsing

    func libraries() async throws -> [MediaServerLibrary] {
        let json = try await call("/Users/\(user)/Views")
        return (json["Items"]?.array ?? []).compactMap { view in
            guard let id = view["Id"]?.string else { return nil }
            let kind: MediaServerLibrary.Kind
            switch view["CollectionType"]?.string {
            case "movies": kind = .movie
            case "tvshows": kind = .series
            case nil, "mixed", "homevideos": kind = .mixed
            // Music, books, photos and live TV are not video libraries.
            default: return nil
            }
            return MediaServerLibrary(id: id, connectionID: connection.id, name: view["Name"]?.string ?? "Library", kind: kind)
        }
    }

    func recentlyAdded(library: MediaServerLibrary?, limit: Int) async throws -> [MediaServerEntry] {
        var pairs = [("Limit", String(limit)), ("Fields", MediaBrowserClient.fields), ("IncludeItemTypes", "Movie,Series,Episode"), ("GroupItems", "true")]
        if let library { pairs.append(("ParentId", library.id)) }
        let json = try await call("/Users/\(user)/Items/Latest?\(IntegrationHTTP.query(pairs))")
        return await attachShowIdentity(entries(json.array, libraryID: library?.id))
    }

    func continueWatching(limit: Int) async throws -> [MediaServerEntry] {
        let query = IntegrationHTTP.query([("MediaTypes", "Video"), ("Limit", String(limit)), ("Recursive", "true"), ("Fields", MediaBrowserClient.fields)])
        let json = try await call("/Users/\(user)/Items/Resume?\(query)")
        return await attachShowIdentity(entries(json["Items"]?.array))
    }

    func items(in library: MediaServerLibrary, kind: MediaServerEntry.Kind, start: Int, limit: Int) async throws -> MediaServerPage {
        let query = IntegrationHTTP.query([
            ("ParentId", library.id), ("Recursive", "true"), ("IncludeItemTypes", kind == .series ? "Series" : "Movie"),
            // List individual titles even when the server groups them into collections.
            ("CollapseBoxSetItems", "false"), ("Fields", MediaBrowserClient.fields),
            ("StartIndex", String(start)), ("Limit", String(limit)), ("SortBy", "SortName"),
        ])
        let json = try await call("/Users/\(user)/Items?\(query)")
        let list = entries(json["Items"]?.array, libraryID: library.id)
        return MediaServerPage(entries: list, total: json["TotalRecordCount"]?.int ?? (start + list.count))
    }

    func seasons(ofShow showID: String) async throws -> [MediaServerEntry] {
        let query = IntegrationHTTP.query([("UserId", connection.userID), ("Fields", "ImageTags,Overview,UserData,ProductionYear")])
        let json = try await call("/Shows/\(IntegrationHTTP.escapePath(showID))/Seasons?\(query)")
        return entries(json["Items"]?.array).filter { $0.kind == .season }
    }

    func episodes(ofShow showID: String, season: Int?) async throws -> [MediaServerEntry] {
        var pairs = [("UserId", connection.userID), ("Fields", MediaBrowserClient.fields)]
        if let season { pairs.append(("Season", String(season))) }
        let json = try await call("/Shows/\(IntegrationHTTP.escapePath(showID))/Episodes?\(IntegrationHTTP.query(pairs))")
        let all = entries(json["Items"]?.array).filter { $0.kind == .episode }
        return season.map { wanted in all.filter { $0.season == wanted } } ?? all
    }

    func search(_ query: String, limit: Int) async throws -> [MediaServerEntry] {
        let pairs = IntegrationHTTP.query([("SearchTerm", query), ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Episode"),
                                           ("Fields", MediaBrowserClient.fields), ("Limit", String(limit))])
        let json = try await call("/Users/\(user)/Items?\(pairs)")
        return await attachShowIdentity(entries(json["Items"]?.array))
    }

    func detail(_ serverID: String) async throws -> MediaServerEntry? {
        let json = try await call("/Users/\(user)/Items/\(IntegrationHTTP.escapePath(serverID))?Fields=\(IntegrationHTTP.escapePath(MediaBrowserClient.fields))")
        guard let found = entry(json) else { return nil }
        return await attachShowIdentity([found]).first
    }

    /// Extra query for a provider-id lookup, for servers that support one. Overridden by Emby.
    func providerIDQuery(imdb: String?, tmdb: Int?) -> [(String, String)]? { nil }

    func find(imdb: String?, tmdb: Int?, title: String, year: Int?, kind: MediaServerEntry.Kind) async throws -> [MediaServerEntry] {
        let common = [("Recursive", "true"), ("IncludeItemTypes", kind == .series ? "Series" : "Movie"),
                      ("CollapseBoxSetItems", "false"), ("Fields", MediaBrowserClient.fields)]
        func fetch(_ extra: [(String, String)]) async -> [MediaServerEntry] {
            guard let json = try? await call("/Users/\(user)/Items?\(IntegrationHTTP.query(common + extra))") else { return [] }
            return entries(json["Items"]?.array)
        }
        if let lookup = providerIDQuery(imdb: imdb, tmdb: tmdb) {
            let hits = MediaServerMatching.filter(await fetch(lookup + [("Limit", "50")]), imdb: imdb, tmdb: tmdb, title: nil, year: nil)
            if !hits.isEmpty { return hits }
        }
        var hits = MediaServerMatching.filter(await fetch([("SearchTerm", title), ("Limit", "50")]), imdb: imdb, tmdb: tmdb, title: title, year: year)
        // A localized title may not match the server's; the release year narrows the library enough to compare ids.
        if hits.isEmpty, let year, imdb != nil || tmdb != nil {
            hits = MediaServerMatching.filter(await fetch([("Years", String(year)), ("Limit", "500")]), imdb: imdb, tmdb: tmdb, title: nil, year: nil)
        }
        return hits
    }

    // MARK: Playback

    func playback(entry: MediaServerEntry, versionID: String?, quality: MediaServerQuality, startAt: Double?) async throws -> MediaServerPlayback {
        var versions = entry.versions
        if (versions.first { $0.id == versionID } ?? versions.first)?.subtitles.isEmpty != false,
           let refreshed = try? await detail(entry.serverID), !refreshed.versions.isEmpty {
            versions = refreshed.versions
        }
        guard let version = versions.first(where: { $0.id == versionID }) ?? versions.first else { throw MediaServerError.noVersion }
        let item = IntegrationHTTP.escapePath(entry.serverID)
        let token = connection.token
        let subtitles: [SubtitleOffer] = version.subtitles.map { subtitle in
            let relative = subtitle.url
                ?? "Videos/\(item)/\(IntegrationHTTP.escapePath(version.id))/Subtitles/\(subtitle.index.map(String.init) ?? subtitle.id)/Stream.\(IntegrationHTTP.escapePath(subtitle.codec ?? "srt"))"
            var url = MediaServerTransport.url(connection.origin, relative)
            if !url.contains("api_key=") { url += (url.contains("?") ? "&" : "?") + IntegrationHTTP.query([("api_key", token)]) }
            return SubtitleOffer(id: "\(connection.provider.rawValue)-\(subtitle.id)", url: url, lang: subtitle.language, label: subtitle.title)
        }
        if version.directPlayable, connection.directPlay, quality.fits(version) {
            let query = IntegrationHTTP.query([("Static", "true"), ("MediaSourceId", version.id)])
            guard let url = URL(string: MediaServerTransport.url(connection.origin, "Videos/\(item)/stream?\(query)")) else { throw MediaServerError.noVersion }
            return MediaServerPlayback(url: url, headers: playbackHeaders(), direct: true, versionID: version.id,
                                       subtitles: subtitles, quality: quality, sessionID: nil)
        }
        guard connection.transcodeFallback else { throw MediaServerError.transcodingDisabled }
        let session = UUID().uuidString.lowercased()
        let maxBitrate = (quality.maxBitrateKbps ?? version.bitrateKbps ?? 100_000) * 1000
        let startTicks = Int(max(0, startAt ?? 0) * 10_000_000)
        let profile: [String: Any] = [
            "Name": "Harbor", "MaxStreamingBitrate": maxBitrate, "MaxStaticBitrate": maxBitrate,
            "MusicStreamingTranscodingBitrate": 192_000, "DirectPlayProfiles": [[String: Any]](),
            "TranscodingProfiles": [["Container": "ts", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac", "Protocol": "hls",
                                     "Context": "Streaming", "MaxAudioChannels": "8", "MinSegments": 1, "BreakOnNonKeyFrames": true] as [String: Any]],
            "CodecProfiles": [[String: Any]](),
            "SubtitleProfiles": [["Format": "srt", "Method": "External"], ["Format": "ass", "Method": "External"], ["Format": "vtt", "Method": "External"]],
        ]
        let body: [String: Any] = [
            "UserId": connection.userID, "MediaSourceId": version.id, "MaxStreamingBitrate": maxBitrate, "AutoOpenLiveStream": true,
            "EnableDirectPlay": false, "EnableDirectStream": false, "EnableTranscoding": true,
            "AllowVideoStreamCopy": false, "AllowAudioStreamCopy": false, "PlaySessionId": session, "DeviceProfile": profile,
        ]
        // Older releases reject a modern DeviceProfile but still accept the explicit HLS URL built below.
        let info = try? await call("/Items/\(item)/PlaybackInfo?\(IntegrationHTTP.query([("UserId", connection.userID), ("StartTimeTicks", String(startTicks))]))",
                                   method: "POST", body: body)
        let sources = info?["MediaSources"]?.array ?? []
        let source = sources.first { $0["Id"]?.string == version.id } ?? sources.first
        let playSession = info?["PlaySessionId"]?.string ?? session
        var address: String
        if let transcoding = source?["TranscodingUrl"]?.string?.nilIfEmpty {
            address = MediaServerTransport.url(connection.origin, transcoding)
            if !address.contains("api_key="), !token.isEmpty { address += (address.contains("?") ? "&" : "?") + IntegrationHTTP.query([("api_key", token)]) }
        } else {
            let query = IntegrationHTTP.query([
                ("MediaSourceId", version.id), ("VideoCodec", "h264"), ("AudioCodec", "aac"),
                ("MaxStreamingBitrate", String(maxBitrate)), ("VideoBitrate", String(max(1, maxBitrate - 192_000))), ("AudioBitrate", "192000"),
                ("MaxWidth", String(quality.maxWidth ?? 3840)), ("MaxHeight", String(quality.maxHeight ?? 2160)),
                ("SegmentContainer", "ts"), ("MinSegments", "1"), ("BreakOnNonKeyFrames", "true"),
                ("PlaySessionId", playSession), ("StartTimeTicks", String(startTicks)), ("api_key", token),
            ])
            address = MediaServerTransport.url(connection.origin, "Videos/\(item)/master.m3u8?\(query)")
        }
        guard let url = URL(string: address) else { throw MediaServerError.noVersion }
        return MediaServerPlayback(url: url, headers: playbackHeaders(), direct: false, versionID: version.id,
                                   subtitles: subtitles, quality: quality, sessionID: playSession)
    }

    func reportProgress(entry: MediaServerEntry, position: Double, duration: Double?, paused: Bool, sessionID: String?) async throws {
        var body: [String: Any] = ["ItemId": entry.serverID, "PositionTicks": Int(max(0, position) * 10_000_000), "IsPaused": paused]
        if let sessionID { body["PlaySessionId"] = sessionID }
        _ = try await call("/Sessions/Playing/Progress", method: "POST", body: body)
    }

    func reportStopped(entry: MediaServerEntry, position: Double, duration: Double?, sessionID: String?) async throws {
        var body: [String: Any] = ["ItemId": entry.serverID, "PositionTicks": Int(max(0, position) * 10_000_000)]
        if let source = entry.versions.first?.id { body["MediaSourceId"] = source }
        if let sessionID { body["PlaySessionId"] = sessionID }
        _ = try await call("/Sessions/Playing/Stopped", method: "POST", body: body)
    }

    func setWatched(entry: MediaServerEntry, watched: Bool) async throws {
        _ = try await call("/Users/\(user)/PlayedItems/\(IntegrationHTTP.escapePath(entry.serverID))", method: watched ? "POST" : "DELETE")
    }
}

/// Jellyfin authenticates with the standard Authorization header; some deployments answer 400 to the legacy
/// X-Emby-Authorization header and reject X-Emby-Token.
final class JellyfinClient: MediaBrowserClient, @unchecked Sendable {
    override func playbackHeaders() -> [String: String] {
        // Comma-free on purpose: mpv treats commas as header separators.
        connection.token.isEmpty ? [:] : ["Authorization": "MediaBrowser Token=\"\(connection.token)\""]
    }
}

/// Emby still reads the legacy X-Emby-Authorization and X-Emby-Token headers.
final class EmbyClient: MediaBrowserClient, @unchecked Sendable {
    override class func apiHeaders(token: String?) -> [String: String] {
        ["Accept": "application/json", "X-Emby-Authorization": authorization(token: token)]
    }

    override func playbackHeaders() -> [String: String] {
        connection.token.isEmpty ? [:] : ["X-Emby-Token": connection.token]
    }

    override func providerIDQuery(imdb: String?, tmdb: Int?) -> [(String, String)]? {
        let ids = [imdb.map { "imdb.\($0)" }, tmdb.map { "tmdb.\($0)" }].compactMap { $0 }
        return ids.isEmpty ? nil : [("AnyProviderIdEquals", ids.joined(separator: ","))]
    }
}
