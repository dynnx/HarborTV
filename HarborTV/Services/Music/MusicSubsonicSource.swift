import Foundation
import CryptoKit

/// A Subsonic-compatible music server (Navidrome, Airsonic, Gonic, Ampache …) over its REST API.
struct MusicSubsonicSource: MusicSource {
    let id = "subsonic"
    let name = "Music server"
    var isConfigured: Bool { AppSettings.shared[.musicSubsonic] != nil }
    var isPlayable: Bool { true }

    private static let apiVersion = "1.16.1"
    private static let clientName = "Harbor"
    private static let homeSize = 24
    private static let artistAlbumLimit = 4
    private static let artistTrackLimit = 30

    // MARK: Wire models

    private struct Envelope: Decodable {
        var response: Body
        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }
    private struct Body: Decodable {
        var status: String
        var error: APIError?
        var albumList2: AlbumList?
        var starred2: Starred?
        var artists: ArtistIndexes?
        var playlists: Playlists?
        var album: AlbumWithSongs?
        var artist: ArtistWithAlbums?
        var playlist: PlaylistWithEntries?
        var searchResult3: SearchResult?
    }
    private struct APIError: Decodable { var code: Int; var message: String? }
    private struct AlbumList: Decodable { var album: [Album]? }
    private struct Starred: Decodable { var song: [Song]? }
    private struct ArtistIndexes: Decodable { var index: [Index]?; struct Index: Decodable { var artist: [Artist]? } }
    private struct Playlists: Decodable { var playlist: [Playlist]? }
    private struct AlbumWithSongs: Decodable { var song: [Song]? }
    private struct ArtistWithAlbums: Decodable { var album: [Album]? }
    private struct PlaylistWithEntries: Decodable { var entry: [Song]? }
    private struct SearchResult: Decodable { var artist: [Artist]?; var album: [Album]?; var song: [Song]? }
    private struct Album: Decodable { var id: String; var name: String; var artist: String?; var coverArt: String?; var year: Int?; var songCount: Int? }
    private struct Artist: Decodable { var id: String; var name: String; var coverArt: String?; var artistImageUrl: String?; var albumCount: Int? }
    private struct Playlist: Decodable { var id: String; var name: String; var coverArt: String?; var songCount: Int?; var owner: String? }
    private struct Song: Decodable {
        var id: String
        var title: String
        var artist: String?
        var album: String?
        var coverArt: String?
        var duration: Int?
        var track: Int?
        var discNumber: Int?
    }
    private struct AuthLogin: Decodable { var username: String?; var subsonicSalt: String?; var subsonicToken: String? }

    // MARK: Connecting

    /// Try the address as typed, then https, http and Navidrome's default port, and keep the first that answers a ping.
    static func connect(address: String, username: String, password: String) async throws {
        let user = username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, !password.isEmpty else { throw MusicFailure.message("Enter your username and password") }
        var lastError: Error = MusicFailure.message("That music server address is not valid")
        for base in try baseCandidates(address) {
            let pairing = await exchange(base, user, password) ?? salted(base, user, password)
            do {
                _ = try await call(pairing, "ping")
                AppSettings.shared[.musicSubsonic] = pairing
                NotificationCenter.default.post(name: .harborMusicSourcesChanged, object: nil)
                return
            } catch { lastError = error }
        }
        throw lastError
    }

    static func disconnect() {
        AppSettings.shared[.musicSubsonic] = nil
        NotificationCenter.default.post(name: .harborMusicSourcesChanged, object: nil)
    }

    /// Navidrome hands out a ready salt and token from its own login, which survives a later password hash change.
    private static func exchange(_ base: String, _ username: String, _ password: String) async -> MusicSubsonicPairing? {
        guard let login = try? await HTTP.sendJSON(AuthLogin.self, "\(base)/auth/login", json: ["username": username, "password": password], timeout: 20),
              let salt = login.subsonicSalt, salt.count >= 6, let token = login.subsonicToken, token.count == 32 else { return nil }
        return MusicSubsonicPairing(baseURL: base, username: login.username ?? username, salt: salt, token: token)
    }

    private static func salted(_ base: String, _ username: String, _ password: String) -> MusicSubsonicPairing {
        let salt = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        return MusicSubsonicPairing(baseURL: base, username: username, salt: salt, token: token)
    }

    static func baseCandidates(_ raw: String) throws -> [String] {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { throw MusicFailure.message("Enter the address of your music server") }
        if trimmed.contains("://") { return [try normalize(trimmed)] }
        var candidates = [try normalize("https://\(trimmed)"), try normalize("http://\(trimmed)")]
        if !trimmed.contains(":") { candidates.append(try normalize("http://\(trimmed):4533")) }
        return candidates
    }

    private static func normalize(_ raw: String) throws -> String {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { throw MusicFailure.message("That music server address is not valid") }
        guard scheme == "http" || scheme == "https" else { throw MusicFailure.message("A music server address must start with http or https") }
        guard !(url.host ?? "").isEmpty else { throw MusicFailure.message("That music server address is missing a host") }
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    // MARK: Transport

    private static func auth(_ pairing: MusicSubsonicPairing) -> [(String, String)] {
        [("u", pairing.username), ("t", pairing.token), ("s", pairing.salt), ("v", apiVersion), ("c", clientName)]
    }

    private static func mediaURL(_ pairing: MusicSubsonicPairing, _ method: String, _ extra: [(String, String)]) -> String {
        "\(pairing.baseURL)/rest/\(method)?" + MusicText.query(auth(pairing) + extra)
    }

    private static func call(_ pairing: MusicSubsonicPairing, _ method: String, _ extra: [(String, String)] = [], ttl: TimeInterval = 0) async throws -> Body {
        let url = mediaURL(pairing, method, [("f", "json")] + extra)
        let envelope: Envelope
        do { envelope = try await HTTP.json(Envelope.self, url, ttl: ttl, timeout: 20) }
        catch let failure as HTTP.Failure {
            if case .decoding = failure { throw MusicFailure.message("Music server sent a response Harbor could not read") }
            throw MusicFailure.message("Music server request failed: \(failure.localizedDescription)")
        }
        let body = envelope.response
        guard body.status == "ok" else {
            guard let error = body.error else { throw MusicFailure.message("Music server rejected the request") }
            if error.code == 40 || error.code == 41 { throw MusicFailure.message("Your music server rejected this sign in. Connect it again.") }
            throw MusicFailure.message(MusicText.nonEmpty(error.message) ?? "Music server error \(error.code)")
        }
        return body
    }

    private func pairing() throws -> MusicSubsonicPairing {
        guard let pairing = AppSettings.shared[.musicSubsonic] else { throw MusicFailure.message("Connect a music server to play from it") }
        return pairing
    }

    // MARK: MusicSource

    func home() async throws -> [MusicShelf] {
        let p = try pairing()
        async let newest = albumRow(p, "newest", "subsonic:home:newest", "Recently added")
        async let frequent = albumRow(p, "frequent", "subsonic:home:frequent", "Most played")
        async let random = albumRow(p, "random", "subsonic:home:random", "Random albums")
        async let starred: Result<MusicShelf?, Error> = Self.attempt {
            let songs = try await Self.call(p, "getStarred2").starred2?.song ?? []
            return self.row("subsonic:home:starred", "Starred", .tracks, songs.prefix(Self.homeSize).map { .track(Self.track(p, $0)) })
        }
        async let artists: Result<MusicShelf?, Error> = Self.attempt {
            let all = (try await Self.call(p, "getArtists", ttl: 600).artists?.index ?? []).flatMap { $0.artist ?? [] }
            return self.row("subsonic:home:artists", "Artists", .circles, all.prefix(Self.homeSize).map { .artist(Self.artist(p, $0)) })
        }
        async let playlists: Result<MusicShelf?, Error> = Self.attempt {
            let all = try await Self.call(p, "getPlaylists").playlists?.playlist ?? []
            return self.row("subsonic:home:playlists", "Playlists", .covers, all.prefix(Self.homeSize).map { .playlist(Self.playlist(p, $0)) })
        }
        var rows: [MusicShelf] = []
        var failure: Error?
        for outcome in [await newest, await frequent, await random, await starred, await artists, await playlists] {
            switch outcome {
            case .success(let row): if let row { rows.append(row) }
            case .failure(let error): failure = error
            }
        }
        if rows.isEmpty, let failure { throw failure }
        return rows
    }

    private static func attempt<T>(_ work: () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private func albumRow(_ p: MusicSubsonicPairing, _ type: String, _ id: String, _ title: String) async -> Result<MusicShelf?, Error> {
        await Self.attempt {
            let albums = try await Self.call(p, "getAlbumList2", [("type", type), ("size", String(Self.homeSize))]).albumList2?.album ?? []
            return self.row(id, title, .covers, albums.map { .album(Self.album(p, $0)) })
        }
    }

    private func row(_ id: String, _ title: String, _ layout: MusicShelf.Layout, _ items: [MusicShelfItem]) -> MusicShelf? {
        items.isEmpty ? nil : MusicShelf(id: id, title: title, subtitle: name, layout: layout, source: self.id, items: items)
    }

    func search(_ query: String, limit: Int) async throws -> MusicSearchResults {
        let p = try pairing()
        let side = min(limit, 12)
        let found = try await Self.call(p, "search3", [("query", query), ("artistCount", String(side)), ("albumCount", String(side)), ("songCount", String(limit))]).searchResult3
        return MusicSearchResults(tracks: (found?.song ?? []).map { Self.track(p, $0) }, albums: (found?.album ?? []).map { Self.album(p, $0) },
                                  artists: (found?.artist ?? []).map { Self.artist(p, $0) })
    }

    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack] {
        let p = try pairing()
        let found = try await Self.call(p, "search3", [("query", query), ("artistCount", "0"), ("albumCount", "0"), ("songCount", String(limit))]).searchResult3
        return (found?.song ?? []).map { Self.track(p, $0) }
    }

    func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] { try await songs(try pairing(), album: try Self.safeID(album.id)) }

    private func songs(_ p: MusicSubsonicPairing, album: String) async throws -> [MusicTrack] {
        let songs = try await Self.call(p, "getAlbum", [("id", album)]).album?.song ?? []
        return songs.sorted { ($0.discNumber ?? 1, $0.track ?? 0) < ($1.discNumber ?? 1, $1.track ?? 0) }.map { Self.track(p, $0) }
    }

    /// Subsonic has no "top songs" without Last.fm, so an artist plays as the songs of their first albums.
    func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack] {
        let p = try pairing()
        let albums = try await Self.call(p, "getArtist", [("id", try Self.safeID(artist.id))]).artist?.album ?? []
        var tracks: [MusicTrack] = []
        var failure: Error?
        for album in albums.prefix(Self.artistAlbumLimit) {
            do { tracks.append(contentsOf: try await songs(p, album: album.id)) } catch { failure = error }
        }
        if tracks.isEmpty, let failure { throw failure }
        return Array(tracks.prefix(Self.artistTrackLimit))
    }

    func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf] {
        let p = try pairing()
        let albums = try await Self.call(p, "getArtist", [("id", try Self.safeID(artist.id))]).artist?.album ?? []
        return [row("artist:albums", "Albums", .covers, albums.map { .album(Self.album(p, $0)) })].compactMap { $0 }
    }

    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] {
        let p = try pairing()
        return (try await Self.call(p, "getPlaylist", [("id", try Self.safeID(playlist.id))]).playlist?.entry ?? []).map { Self.track(p, $0) }
    }

    /// `format=raw` asks for the original file. AVPlayer reads MP3, AAC, ALAC, FLAC and WAV; for anything else the
    /// server's own transcoding rules for the "Harbor" client decide what is sent.
    func resolve(_ track: MusicTrack) async throws -> MusicStream {
        let p = try pairing()
        let song = try Self.safeID(track.sourceID ?? track.id)
        guard let url = URL(string: Self.mediaURL(p, "stream", [("id", song), ("format", "raw")])) else {
            throw MusicFailure.message("That music server address is not valid")
        }
        return MusicStream(url: url, mimeType: "audio/mpeg", track: track)
    }

    /// Tell the server a song was played through (it forwards to its own scrobblers).
    static func scrobble(_ track: MusicTrack, startedAt: Date) async {
        guard track.connectorID == "subsonic", let p = AppSettings.shared[.musicSubsonic], let song = try? safeID(track.sourceID ?? track.id) else { return }
        _ = try? await call(p, "scrobble", [("id", song), ("submission", "true"), ("time", String(Int(startedAt.timeIntervalSince1970 * 1000)))])
    }

    // MARK: Conversion

    private static func safeID(_ raw: String) throws -> String {
        let id = raw.hasPrefix("subsonic:") ? String(raw.dropFirst("subsonic:".count)) : raw
        guard !id.isEmpty, id.count <= 128, !id.contains("/"), !id.contains("?"), !id.contains("&") else {
            throw MusicFailure.message("Music server item is not addressable")
        }
        return id
    }

    private static func cover(_ p: MusicSubsonicPairing, _ id: String?) -> String {
        guard let id = MusicText.nonEmpty(id) else { return "" }
        return mediaURL(p, "getCoverArt", [("id", id), ("size", "512")])
    }

    private static func track(_ p: MusicSubsonicPairing, _ song: Song) -> MusicTrack {
        MusicTrack(id: "subsonic:\(song.id)", title: song.title, artist: song.artist ?? "", album: song.album, artwork: cover(p, song.coverArt),
                   durationSeconds: song.duration ?? 0, connectorID: "subsonic", sourceID: song.id)
    }

    private static func album(_ p: MusicSubsonicPairing, _ album: Album) -> MusicAlbum {
        MusicAlbum(id: album.id, connectorID: "subsonic", title: album.name, artist: album.artist ?? "", artwork: cover(p, album.coverArt),
                   year: album.year, trackCount: album.songCount)
    }

    private static func artist(_ p: MusicSubsonicPairing, _ artist: Artist) -> MusicArtist {
        let art = MusicText.nonEmpty(artist.coverArt).map { cover(p, $0) } ?? MusicText.nonEmpty(artist.artistImageUrl)
        return MusicArtist(id: artist.id, connectorID: "subsonic", name: artist.name, artwork: art, subtitle: nil)
    }

    private static func playlist(_ p: MusicSubsonicPairing, _ playlist: Playlist) -> MusicPlaylist {
        let art = cover(p, playlist.coverArt)
        return MusicPlaylist(id: playlist.id, connectorID: "subsonic", name: playlist.name, artwork: art.isEmpty ? [] : [art],
                             trackCount: playlist.songCount, subtitle: MusicText.nonEmpty(playlist.owner))
    }
}
