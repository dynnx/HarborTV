import Foundation

/// A Jellyfin server's music library over its HTTP API.
struct MusicJellyfinSource: MusicSource {
    let id = "jellyfin"
    let name = "Jellyfin"
    var isConfigured: Bool { AppSettings.shared[.musicJellyfin] != nil }
    var isPlayable: Bool { true }

    private static let clientName = "Harbor"
    private static let deviceName = "Harbor Music"
    private static let version = "1.0.4"
    private static let albumFields = "ChildCount,ProductionYear,DateCreated"
    private static let searchKinds = "Audio,MusicAlbum,MusicArtist,Playlist"
    private static let artSize = "400"
    private static let transcodeBitrate = 320_000
    /// What AVPlayer plays as-is; desktop also lists Ogg, Opus, WebM, WavPack and Matroska for mpv.
    /// Everything else is transcoded to MP3 by the server.
    private static let universalContainers = "flac,mp3,aac,m4a|aac,alac,m4a|alac,m4b|aac,wav,aiff"

    // MARK: Wire models

    private struct Item: Decodable {
        var Id: String
        var Name: String?
        var `Type`: String?
        var CollectionType: String?
        var Album: String?
        var AlbumId: String?
        var AlbumArtist: String?
        var Artists: [String]?
        var AlbumPrimaryImageTag: String?
        var ParentPrimaryImageItemId: String?
        var ParentPrimaryImageTag: String?
        var ImageTags: [String: String]?
        var RunTimeTicks: Int64?
        var ProductionYear: Int?
        var ChildCount: Int?

        var named: String? { Id.isEmpty ? nil : MusicText.nonEmpty(Name) }
        var artist: String {
            (Artists ?? []).compactMap(MusicText.nonEmpty).first ?? MusicText.nonEmpty(AlbumArtist) ?? "Unknown artist"
        }
        var albumArtist: String { MusicText.nonEmpty(AlbumArtist) ?? artist }
        var seconds: Int { Int(max(RunTimeTicks ?? 0, 0) / 10_000_000) }
    }
    private struct ItemPage: Decodable { var Items: [Item]? }
    private struct PublicInfo: Decodable { var ServerName: String? }
    private struct AuthResult: Decodable {
        var AccessToken: String?
        var User: User?
        struct User: Decodable { var Id: String?; var Name: String? }
    }

    // MARK: Connecting

    static func connect(address: String, username: String, password: String) async throws {
        let user = username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { throw MusicFailure.message("Enter your Jellyfin username") }
        var origin = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while origin.hasSuffix("/") { origin.removeLast() }
        guard !origin.isEmpty else { throw MusicFailure.message("Enter the address of your Jellyfin server") }
        if !origin.contains("://") { origin = "http://\(origin)" }
        guard let parsed = URL(string: origin), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""), !(parsed.host ?? "").isEmpty else {
            throw MusicFailure.message("Jellyfin address is unusable")
        }
        let deviceID = "harbor-music-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        let auth = authorization(deviceID: deviceID, token: nil)
        let info = try? await HTTP.json(PublicInfo.self, "\(origin)/System/Info/Public", headers: ["Authorization": auth], timeout: 20)
        let result: AuthResult
        do {
            result = try await HTTP.sendJSON(AuthResult.self, "\(origin)/Users/AuthenticateByName", headers: ["Authorization": auth],
                                             json: ["Username": user, "Pw": password], timeout: 20)
        } catch let failure as HTTP.Failure where failure.statusCode == 401 {
            throw MusicFailure.message("Jellyfin rejected that username or password")
        }
        guard let token = MusicText.nonEmpty(result.AccessToken) else { throw MusicFailure.message("Jellyfin did not issue an access token") }
        guard let userID = MusicText.nonEmpty(result.User?.Id) else { throw MusicFailure.message("Jellyfin did not return the signed in account") }
        var config = MusicJellyfinConfig(origin: origin, userID: userID, userName: result.User?.Name ?? user, token: token,
                                         deviceID: deviceID, serverName: info?.ServerName ?? "", libraryID: nil)
        let views = try await list(config, "/UserViews", [("userId", userID), ("includeExternalContent", "false")])
        config.libraryID = views.first { $0.CollectionType == "music" }?.Id
        AppSettings.shared[.musicJellyfin] = config
        NotificationCenter.default.post(name: .harborMusicSourcesChanged, object: nil)
    }

    static func disconnect() {
        AppSettings.shared[.musicJellyfin] = nil
        NotificationCenter.default.post(name: .harborMusicSourcesChanged, object: nil)
    }

    // MARK: Transport

    private static func authorization(deviceID: String, token: String?) -> String {
        var value = "MediaBrowser Client=\"\(clientName)\", Device=\"\(deviceName)\", DeviceId=\"\(deviceID)\", Version=\"\(version)\""
        if let token, !token.isEmpty { value += ", Token=\"\(token)\"" }
        return value
    }

    private static func list(_ config: MusicJellyfinConfig, _ path: String, _ params: [(String, String)], ttl: TimeInterval = 0) async throws -> [Item] {
        let url = "\(config.origin)\(path)?" + MusicText.query(params)
        let headers = ["Authorization": authorization(deviceID: config.deviceID, token: config.token)]
        do { return try await HTTP.json(ItemPage.self, url, headers: headers, ttl: ttl, timeout: 20).Items ?? [] }
        catch let failure as HTTP.Failure where failure.statusCode == 401 {
            throw MusicFailure.message("Jellyfin signed this device out. Connect it again.")
        }
    }

    private func config() throws -> MusicJellyfinConfig {
        guard let config = AppSettings.shared[.musicJellyfin] else { throw MusicFailure.message("Connect a Jellyfin server to play from it") }
        return config
    }

    private static func base(_ config: MusicJellyfinConfig, scoped: Bool = false) -> [(String, String)] {
        var params = [("userId", config.userID), ("recursive", "true"), ("enableTotalRecordCount", "false")]
        if scoped, let library = config.libraryID { params.append(("parentId", library)) }
        return params
    }

    // MARK: MusicSource

    func home() async throws -> [MusicShelf] {
        let c = try config()
        async let recent = Self.list(c, "/Items", Self.base(c, scoped: true) + [
            ("includeItemTypes", "MusicAlbum"), ("sortBy", "DateCreated"), ("sortOrder", "Descending"), ("limit", "24"), ("fields", Self.albumFields)])
        async let lists = Self.list(c, "/Items", Self.base(c) + [
            ("includeItemTypes", "Playlist"), ("mediaTypes", "Audio"), ("sortBy", "SortName"), ("limit", "24"), ("fields", "ChildCount")])
        async let favourites = Self.list(c, "/Items", Self.base(c, scoped: true) + [
            ("includeItemTypes", "Audio"), ("filters", "IsFavorite"), ("sortBy", "SortName"), ("limit", "18")])
        async let artists = Self.list(c, "/Items", Self.base(c, scoped: true) + [
            ("includeItemTypes", "MusicArtist"), ("filters", "IsFavorite"), ("sortBy", "SortName"), ("limit", "12")])
        let albums = try await recent
        let subtitle = c.serverName.isEmpty ? name : c.serverName
        var rows: [MusicShelf] = []
        func push(_ id: String, _ title: String, _ layout: MusicShelf.Layout, _ items: [MusicShelfItem]) {
            if !items.isEmpty { rows.append(MusicShelf(id: id, title: title, subtitle: subtitle, layout: layout, source: self.id, items: items)) }
        }
        push("jellyfin:home:recent", "From your server", .covers, albums.compactMap { Self.album(c, $0) }.map(MusicShelfItem.album))
        push("jellyfin:home:artists", "Favourite artists", .circles, ((try? await artists) ?? []).compactMap { Self.artist(c, $0) }.map(MusicShelfItem.artist))
        push("jellyfin:home:playlists", "Playlists", .covers, ((try? await lists) ?? []).compactMap { Self.playlist(c, $0) }.map(MusicShelfItem.playlist))
        push("jellyfin:home:favourites", "Liked on your server", .tracks, ((try? await favourites) ?? []).compactMap { Self.track(c, $0) }.map(MusicShelfItem.track))
        return rows
    }

    func search(_ query: String, limit: Int) async throws -> MusicSearchResults {
        let c = try config()
        let found = try await search(c, query, limit: limit * 3, kinds: Self.searchKinds)
        func bucket<T>(_ kind: String, _ build: (Item) -> T?) -> [T] { Array(found.filter { $0.Type == kind }.compactMap(build).prefix(limit)) }
        return MusicSearchResults(tracks: bucket("Audio") { Self.track(c, $0) }, albums: bucket("MusicAlbum") { Self.album(c, $0) },
                                  artists: bucket("MusicArtist") { Self.artist(c, $0) }, playlists: bucket("Playlist") { Self.playlist(c, $0) })
    }

    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack] {
        let c = try config()
        return try await search(c, query, limit: limit, kinds: "Audio").compactMap { Self.track(c, $0) }
    }

    private func search(_ c: MusicJellyfinConfig, _ query: String, limit: Int, kinds: String) async throws -> [Item] {
        try await Self.list(c, "/Items", Self.base(c) + [
            ("searchTerm", query), ("includeItemTypes", kinds), ("limit", String(min(limit, 60))), ("fields", Self.albumFields)])
    }

    func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] {
        let c = try config()
        return try await Self.list(c, "/Items", Self.base(c) + [
            ("parentId", try Self.safeID(album.id)), ("includeItemTypes", "Audio"), ("sortBy", "ParentIndexNumber,IndexNumber,SortName"),
            ("sortOrder", "Ascending"), ("limit", "200")]).compactMap { Self.track(c, $0) }
    }

    func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack] {
        let c = try config()
        return try await Self.list(c, "/Items", Self.base(c) + [
            ("artistIds", try Self.safeID(artist.id)), ("includeItemTypes", "Audio"), ("sortBy", "PlayCount"),
            ("sortOrder", "Descending"), ("limit", "30")]).compactMap { Self.track(c, $0) }
    }

    func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf] {
        let c = try config()
        let albums = try await Self.list(c, "/Items", Self.base(c) + [
            ("albumArtistIds", try Self.safeID(artist.id)), ("includeItemTypes", "MusicAlbum"), ("sortBy", "ProductionYear,SortName"),
            ("sortOrder", "Descending"), ("limit", "60"), ("fields", Self.albumFields)]).compactMap { Self.album(c, $0) }
        return albums.isEmpty ? [] : [MusicShelf(id: "artist:albums", title: "Albums", subtitle: name, layout: .covers, source: id,
                                                 items: albums.map(MusicShelfItem.album))]
    }

    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] {
        let c = try config()
        return try await Self.list(c, "/Playlists/\(try Self.safeID(playlist.id))/Items", [("userId", c.userID), ("limit", "200")])
            .compactMap { Self.track(c, $0) }
    }

    /// The universal audio endpoint: the server sends the file untouched when its container is in the list,
    /// otherwise an MP3 transcode at 320 kbps.
    func resolve(_ track: MusicTrack) async throws -> MusicStream {
        let c = try config()
        let item = try Self.safeID(track.sourceID ?? track.id)
        let query = MusicText.query([
            ("userId", c.userID), ("deviceId", c.deviceID), ("container", Self.universalContainers), ("transcodingContainer", "mp3"),
            ("transcodingProtocol", "http"), ("audioCodec", "mp3"), ("maxStreamingBitrate", String(Self.transcodeBitrate)),
            ("startTimeTicks", "0"), ("enableRedirection", "true"), ("enableRemoteMedia", "false"), ("enableAudioVbrEncoding", "true"),
            ("playSessionId", UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()), ("ApiKey", c.token),
        ])
        guard let url = URL(string: "\(c.origin)/Audio/\(item)/universal?\(query)") else { throw MusicFailure.message("Jellyfin stream address is unusable") }
        return MusicStream(url: url, mimeType: "audio/mpeg", track: track)
    }

    // MARK: Conversion

    private static func safeID(_ value: String) throws -> String {
        let trimmed = (value.hasPrefix("jellyfin:") ? String(value.dropFirst("jellyfin:".count)) : value).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 64, trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw MusicFailure.message("Jellyfin item is not addressable")
        }
        return trimmed
    }

    private static func artwork(_ c: MusicJellyfinConfig, _ item: Item) -> String {
        let image: (String, String)?
        if let tag = item.ImageTags?["Primary"] { image = (item.Id, tag) }
        else if let id = item.AlbumId, let tag = item.AlbumPrimaryImageTag { image = (id, tag) }
        else if let id = item.ParentPrimaryImageItemId, let tag = item.ParentPrimaryImageTag { image = (id, tag) }
        else { image = nil }
        guard let (id, tag) = image else { return "" }
        return "\(c.origin)/Items/\(id)/Images/Primary?" + MusicText.query([
            ("fillHeight", artSize), ("fillWidth", artSize), ("quality", "90"), ("format", "Jpg"), ("tag", tag)])
    }

    private static func track(_ c: MusicJellyfinConfig, _ item: Item) -> MusicTrack? {
        guard let title = item.named else { return nil }
        return MusicTrack(id: "jellyfin:\(item.Id)", title: title, artist: item.artist, album: MusicText.nonEmpty(item.Album),
                          artwork: artwork(c, item), durationSeconds: item.seconds, connectorID: "jellyfin", sourceID: item.Id)
    }

    private static func album(_ c: MusicJellyfinConfig, _ item: Item) -> MusicAlbum? {
        guard let title = item.named else { return nil }
        return MusicAlbum(id: item.Id, connectorID: "jellyfin", title: title, artist: item.albumArtist, artwork: artwork(c, item),
                          year: item.ProductionYear, trackCount: (item.ChildCount ?? 0) > 0 ? item.ChildCount : nil)
    }

    private static func artist(_ c: MusicJellyfinConfig, _ item: Item) -> MusicArtist? {
        guard let name = item.named else { return nil }
        let art = artwork(c, item)
        return MusicArtist(id: item.Id, connectorID: "jellyfin", name: name, artwork: art.isEmpty ? nil : art, subtitle: nil)
    }

    private static func playlist(_ c: MusicJellyfinConfig, _ item: Item) -> MusicPlaylist? {
        guard let name = item.named else { return nil }
        let art = artwork(c, item)
        return MusicPlaylist(id: item.Id, connectorID: "jellyfin", name: name, artwork: art.isEmpty ? [] : [art],
                             trackCount: (item.ChildCount ?? 0) > 0 ? item.ChildCount : nil, subtitle: nil)
    }
}
