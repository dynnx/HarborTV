import Foundation

/// The open catalog: Deezer charts and artist pages, iTunes search, ListenBrainz fresh releases, MusicBrainz releases.
/// It lists music but supplies no audio; playing one of its tracks matches it to a playable source.
struct MusicCatalogSource: MusicSource {
    let id = "catalog"
    let name = "Open catalog"
    var isConfigured: Bool { true }
    var isPlayable: Bool { false }

    private static let rowLimit = 20

    func home() async throws -> [MusicShelf] {
        async let releases = Self.settle("ListenBrainz") { try await MusicListenBrainz.freshReleases(limit: Self.rowLimit) }
        async let chartTracks = Self.settle("Deezer") { try await MusicDeezer.chartTracks(limit: Self.rowLimit) }
        async let chartAlbums = Self.settle("Deezer") { try await MusicDeezer.chartAlbums(limit: Self.rowLimit) }
        async let chartArtists = Self.settle("Deezer") { try await MusicDeezer.chartArtists(limit: Self.rowLimit) }
        async let editorial = Self.settle("Deezer") { try await MusicDeezer.editorialSelection(limit: Self.rowLimit) }
        async let popular = Self.settle("ListenBrainz") { try await MusicListenBrainz.topArtists(limit: Self.rowLimit) }

        var rows: [MusicShelf] = []
        var failures: [String] = []
        func take<T>(_ result: Result<[T], Error>) -> [T] {
            switch result {
            case .success(let items): return items
            case .failure(let error): failures.append(error.localizedDescription); return []
            }
        }
        let fresh = take(await releases)
        if !fresh.isEmpty {
            rows.append(MusicShelf(id: "catalog:new-releases", title: "New releases", subtitle: "Fresh releases from ListenBrainz",
                                   layout: .covers, source: id, items: fresh.map(MusicShelfItem.album)))
        }
        let tracks = take(await chartTracks)
        if !tracks.isEmpty {
            rows.append(MusicShelf(id: "catalog:charts:tracks", title: "Top tracks", subtitle: "Track chart from Deezer",
                                   layout: .tracks, source: id, items: tracks.map(MusicShelfItem.track)))
        }
        let albums = take(await chartAlbums)
        if !albums.isEmpty {
            rows.append(MusicShelf(id: "catalog:charts", title: "Charts", subtitle: "Album chart from Deezer",
                                   layout: .covers, source: id, items: albums.map(MusicShelfItem.album)))
        }
        let artists = take(await chartArtists)
        let listened = await popular
        if !artists.isEmpty {
            rows.append(MusicShelf(id: "catalog:charting-artists", title: "Charting artists", subtitle: "Artist chart from Deezer",
                                   layout: .circles, source: id, items: artists.map(MusicShelfItem.artist)))
        } else {
            let fallback = take(listened)
            if !fallback.isEmpty {
                rows.append(MusicShelf(id: "catalog:charting-artists", title: "Charting artists", subtitle: "Most played on ListenBrainz this month",
                                       layout: .circles, source: id, items: fallback.map(MusicShelfItem.artist)))
            }
        }
        let picks = take(await editorial)
        if !picks.isEmpty {
            rows.append(MusicShelf(id: "catalog:editorial", title: "Editorial selection", subtitle: "Selected by the Deezer editors",
                                   layout: .covers, source: id, items: picks.map(MusicShelfItem.album)))
        }
        if rows.isEmpty {
            let reasons = Array(Set(failures)).sorted()
            throw MusicFailure.message(reasons.isEmpty ? "The open catalog has nothing to show right now" : reasons.joined(separator: "; "))
        }
        return rows
    }

    func search(_ query: String, limit: Int) async throws -> MusicSearchResults {
        async let albums = Self.settle("iTunes") { try await MusicITunes.albums(query, limit: limit) }
        async let deezerArtists = Self.settle("Deezer") { try await MusicDeezer.searchArtists(query, limit: limit) }
        async let tracks = Self.settle("iTunes") { try await MusicITunes.songs(query, limit: limit) }
        var artists = await deezerArtists
        if ((try? artists.get()) ?? []).isEmpty {
            artists = await Self.settle("iTunes") { try await MusicITunes.artists(query, limit: limit) }
        }
        let (a, t) = (await albums, await tracks)
        if case .failure(let e1) = a, case .failure(let e2) = artists, case .failure(let e3) = t {
            throw MusicFailure.message([e1, e2, e3].map(\.localizedDescription).joined(separator: "; "))
        }
        return MusicSearchResults(tracks: (try? t.get()) ?? [], albums: (try? a.get()) ?? [], artists: (try? artists.get()) ?? [])
    }

    /// The catalog never answers plain track search (it cannot play what it finds).
    func searchTracks(_ query: String, limit: Int) async throws -> [MusicTrack] { [] }

    func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] {
        if album.id.hasPrefix("deezer:album:") { return try await MusicDeezer.albumTracks(album.id) }
        if album.id.hasPrefix("itunes:album:") { return try await MusicITunes.tracks(album.id, prefix: "itunes:album:") }
        if album.id.hasPrefix("musicbrainz:") { return try await MusicBrainzCatalog.albumTracks(album) }
        throw MusicFailure.message("This catalog has not supplied a track list for this release")
    }

    func artistTop(_ artist: MusicArtist) async throws -> [MusicTrack] {
        if artist.id.hasPrefix("deezer:artist:") { return try await MusicDeezer.artistTop(artist.id) }
        if artist.id.hasPrefix("itunes:artist:") { return try await MusicITunes.tracks(artist.id, prefix: "itunes:artist:") }
        if artist.id.hasPrefix("musicbrainz:artist:") { return try await MusicBrainzCatalog.artistTracks(artist) }
        throw MusicFailure.message("This catalog has not supplied tracks for this artist")
    }

    func artistShelves(_ artist: MusicArtist) async throws -> [MusicShelf] {
        var rows: [MusicShelf] = []
        func albumsRow(_ albums: [MusicAlbum], _ provider: String) {
            guard !albums.isEmpty else { return }
            rows.append(MusicShelf(id: "artist:albums", title: "Albums", subtitle: provider, layout: .covers, source: id,
                                   items: albums.map(MusicShelfItem.album)))
        }
        if artist.id.hasPrefix("deezer:artist:") {
            async let albums = Self.settle("Deezer") { try await MusicDeezer.artistAlbums(artist) }
            async let related = Self.settle("Deezer") { try await MusicDeezer.relatedArtists(artist.id) }
            let (a, r) = (await albums, await related)
            if case .failure = a, case .failure = r { throw MusicFailure.message("Artist discovery could not load from Deezer") }
            albumsRow((try? a.get()) ?? [], "Deezer")
            let others = (try? r.get()) ?? []
            if !others.isEmpty {
                rows.append(MusicShelf(id: "artist:related", title: "Related artists", subtitle: "Deezer", layout: .circles, source: id,
                                       items: others.map(MusicShelfItem.artist)))
            }
        } else if artist.id.hasPrefix("itunes:artist:") {
            albumsRow(try await MusicITunes.artistAlbums(artist.id), "Apple Music")
        } else if artist.id.hasPrefix("musicbrainz:artist:") {
            albumsRow(try await MusicBrainzCatalog.artistAlbums(artist), "MusicBrainz")
        }
        return rows
    }

    func playlistTracks(_ playlist: MusicPlaylist) async throws -> [MusicTrack] {
        guard playlist.id.hasPrefix("deezer:playlist:") else { throw unsupported("playlists") }
        return try await MusicDeezer.playlistTracks(playlist.id)
    }

    func resolve(_ track: MusicTrack) async throws -> MusicStream { throw unsupported("playback") }

    /// Each provider gets 10 s; a slow one costs its own row only.
    private static func settle<T: Sendable>(_ provider: String, _ work: @escaping @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await musicWithTimeout(10, provider, work)) } catch { return .failure(error) }
    }

    static func numericID(_ value: String, prefix: String) throws -> Int {
        guard value.hasPrefix(prefix) else { throw MusicFailure.message("Invalid catalog identity") }
        let raw = value.dropFirst(prefix.count)
        guard !raw.isEmpty, raw.allSatisfy(\.isASCII), raw.allSatisfy(\.isNumber), let id = Int(raw), id > 0 else {
            throw MusicFailure.message("Invalid catalog identity")
        }
        return id
    }

    static func mbid(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespaces), trimmed.count == 36,
              trimmed.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return trimmed.lowercased()
    }

    /// Catalog requests identify Harbor with a contact, as the open-data providers ask.
    static let headers = ["User-Agent": "Harbor/1.0.4 ( https://github.com/HarborCommunity/Harbor )", "Accept": "application/json"]
}

// MARK: - Deezer

enum MusicDeezer {
    private struct Envelope<T: Decodable>: Decodable {
        var data: [T]?
        var error: Failure?
        var total: Int?
        var next: String?
    }
    private struct Failure: Decodable { var code: Int?; var message: String? }
    private struct Album: Decodable {
        var id: Int?
        var title: String?
        var cover_big: String?
        var cover_medium: String?
        var release_date: String?
        var nb_tracks: Int?
        var explicit_lyrics: Bool?
        var artist: Artist?
        var tracks: Envelope<Track>?
        var error: Failure?
    }
    private struct Artist: Decodable {
        var id: Int?
        var name: String?
        var picture_big: String?
        var picture_medium: String?
        var position: Int?
    }
    private struct Track: Decodable {
        var id: Int?
        var title: String?
        var title_version: String?
        var duration: Int?
        var explicit_lyrics: Bool?
        var artist: Artist?
        var album: TrackAlbum?
    }
    private struct TrackAlbum: Decodable {
        var title: String?
        var cover_xl: String?
        var cover_big: String?
        var cover_medium: String?
    }

    private static let api = "https://api.deezer.com"

    private static func fetch<T: Decodable>(_ type: T.Type, _ path: String, ttl: TimeInterval) async throws -> T {
        try await HTTP.json(type, "\(api)/\(path)", headers: MusicCatalogSource.headers, ttl: ttl, timeout: 6)
    }

    private static func list<T: Decodable>(_ type: T.Type, _ path: String, ttl: TimeInterval = 1800) async throws -> [T] {
        let envelope = try await fetch(Envelope<T>.self, path, ttl: ttl)
        if let failure = envelope.error { throw describe(failure) }
        return envelope.data ?? []
    }

    private static func describe(_ failure: Failure) -> MusicFailure {
        .message("Deezer error \(failure.code ?? 0): \(failure.message ?? "Deezer rejected the request")")
    }

    static func chartAlbums(limit: Int) async throws -> [MusicAlbum] {
        Array(try await list(Album.self, "chart/0/albums?limit=25&index=0").compactMap { album($0) }.prefix(limit))
    }
    static func chartTracks(limit: Int) async throws -> [MusicTrack] {
        Array(try await list(Track.self, "chart/0/tracks?limit=25&index=0").compactMap(track).prefix(limit))
    }
    static func chartArtists(limit: Int) async throws -> [MusicArtist] {
        Array(try await list(Artist.self, "chart/0/artists?limit=25&index=0").compactMap(artist).prefix(limit))
    }
    static func editorialSelection(limit: Int) async throws -> [MusicAlbum] {
        Array(try await list(Album.self, "editorial/0/selection?limit=25").compactMap { album($0) }.prefix(limit))
    }

    static func searchArtists(_ query: String, limit: Int) async throws -> [MusicArtist] {
        let size = min(max(limit, 1), 50)
        let q = MusicText.query([("q", query.trimmingCharacters(in: .whitespaces)), ("limit", String(size))])
        return Array(try await list(Artist.self, "search/artist?\(q)", ttl: 600).compactMap(artist).prefix(size))
    }

    static func albumTracks(_ id: String) async throws -> [MusicTrack] {
        let number = try MusicCatalogSource.numericID(id, prefix: "deezer:album:")
        let album = try await fetch(Album.self, "album/\(number)", ttl: 3600)
        if let failure = album.error { throw describe(failure) }
        guard album.id == number else { throw MusicFailure.message("Deezer returned a different album identity") }
        var entries = album.tracks?.data ?? []
        // Album metadata can silently truncate at 25 tracks without a `next` link.
        if let expected = album.nb_tracks, expected > entries.count {
            entries = []
            for _ in 0..<100 {
                let batch = try await list(Track.self, "album/\(number)/tracks?limit=100&index=\(entries.count)", ttl: 3600)
                if batch.isEmpty { throw MusicFailure.message("Deezer returned an incomplete album. Please try again.") }
                entries.append(contentsOf: batch)
                if entries.count >= expected { break }
            }
        }
        let cover = album.cover_big ?? album.cover_medium ?? ""
        return entries.compactMap(track).map { parsed in
            var parsed = parsed
            if parsed.album == nil { parsed.album = album.title }
            if parsed.artwork.isEmpty { parsed.artwork = cover }
            return parsed
        }
    }

    static func playlistTracks(_ id: String) async throws -> [MusicTrack] {
        let number = try MusicCatalogSource.numericID(id, prefix: "deezer:playlist:")
        var tracks: [MusicTrack] = []
        var expected: Int?
        for _ in 0..<100 {
            let page = try await fetch(Envelope<Track>.self, "playlist/\(number)/tracks?limit=100&index=\(tracks.count)", ttl: 900)
            if let failure = page.error { throw describe(failure) }
            expected = expected ?? page.total
            guard let entries = page.data else { throw MusicFailure.message("Deezer returned no playlist tracks") }
            tracks.append(contentsOf: entries.compactMap(track))
            let more = (expected.map { tracks.count < $0 } ?? false) || !(page.next ?? "").isEmpty
            if !more || entries.isEmpty { return tracks }
        }
        return tracks
    }

    static func artistTop(_ id: String) async throws -> [MusicTrack] {
        let number = try MusicCatalogSource.numericID(id, prefix: "deezer:artist:")
        return try await list(Track.self, "artist/\(number)/top?limit=50").compactMap(track)
    }

    static func artistAlbums(_ credit: MusicArtist) async throws -> [MusicAlbum] {
        let number = try MusicCatalogSource.numericID(credit.id, prefix: "deezer:artist:")
        // This artist-scoped endpoint omits the artist field that chart albums include.
        return Array(try await list(Album.self, "artist/\(number)/albums?limit=50").compactMap { album($0, fallbackArtist: credit.name) }.prefix(50))
    }

    static func relatedArtists(_ id: String) async throws -> [MusicArtist] {
        let number = try MusicCatalogSource.numericID(id, prefix: "deezer:artist:")
        return Array(try await list(Artist.self, "artist/\(number)/related?limit=12").compactMap(artist).prefix(12))
    }

    private static func album(_ entry: Album, fallbackArtist: String? = nil) -> MusicAlbum? {
        guard let id = entry.id, let title = MusicText.nonEmpty(entry.title),
              let artist = MusicText.nonEmpty(entry.artist?.name) ?? fallbackArtist else { return nil }
        return MusicAlbum(id: "deezer:album:\(id)", connectorID: "catalog", title: title, artist: artist,
                          artwork: entry.cover_big ?? entry.cover_medium ?? "", year: MusicText.year(entry.release_date),
                          trackCount: entry.nb_tracks, explicit: entry.explicit_lyrics)
    }

    private static func track(_ entry: Track) -> MusicTrack? {
        guard let id = entry.id, let title = MusicText.nonEmpty(entry.title), let artist = MusicText.nonEmpty(entry.artist?.name) else { return nil }
        let art = entry.album?.cover_xl ?? entry.album?.cover_big ?? entry.album?.cover_medium ?? ""
        return MusicTrack(id: "deezer:track:\(id)", title: title, artist: artist, album: MusicText.nonEmpty(entry.album?.title), artwork: art,
                          durationSeconds: entry.duration ?? 0, connectorID: "catalog", sourceID: String(id),
                          explicit: entry.explicit_lyrics, version: MusicText.nonEmpty(entry.title_version))
    }

    private static func artist(_ entry: Artist) -> MusicArtist? {
        guard let id = entry.id, let name = MusicText.nonEmpty(entry.name) else { return nil }
        return MusicArtist(id: "deezer:artist:\(id)", connectorID: "catalog", name: name, artwork: entry.picture_big ?? entry.picture_medium,
                           subtitle: entry.position.map { "#\($0)" })
    }
}

// MARK: - iTunes

enum MusicITunes {
    private struct Body: Decodable { var results: [Entry] }
    private struct Entry: Decodable {
        var kind: String?
        var trackId: Int?
        var trackName: String?
        var trackTimeMillis: Int?
        var artistId: Int?
        var artistName: String?
        var collectionId: Int?
        var collectionName: String?
        var artworkUrl100: String?
        var trackCount: Int?
        var releaseDate: String?
        var primaryGenreName: String?
    }

    private static func fetch(_ url: String, ttl: TimeInterval) async throws -> [Entry] {
        let data = try await HTTP.data(url, headers: MusicCatalogSource.headers, ttl: ttl, timeout: 6)
        if data.isEmpty { return [] }
        return try HTTP.decode(Body.self, data, url).results
    }

    private static func searchURL(_ query: String, entity: String, limit: Int) -> String {
        "https://itunes.apple.com/search?" + MusicText.query([
            ("term", query.trimmingCharacters(in: .whitespaces)), ("media", "music"), ("entity", entity),
            ("limit", String(min(max(limit, 1), 50))), ("country", "US"),
        ])
    }

    static func albums(_ query: String, limit: Int) async throws -> [MusicAlbum] {
        Array(try await fetch(searchURL(query, entity: "album", limit: limit), ttl: 600).compactMap(album).prefix(limit))
    }
    static func artists(_ query: String, limit: Int) async throws -> [MusicArtist] {
        Array(try await fetch(searchURL(query, entity: "musicArtist", limit: limit), ttl: 600).compactMap(artist).prefix(limit))
    }
    static func songs(_ query: String, limit: Int) async throws -> [MusicTrack] {
        Array(try await fetch(searchURL(query, entity: "song", limit: limit), ttl: 600).compactMap(track).prefix(min(max(limit, 1), 50)))
    }

    static func tracks(_ id: String, prefix: String) async throws -> [MusicTrack] {
        let number = try MusicCatalogSource.numericID(id, prefix: prefix)
        return Array(try await fetch("https://itunes.apple.com/lookup?id=\(number)&entity=song&limit=200", ttl: 3600).compactMap(track).prefix(200))
    }

    static func artistAlbums(_ id: String) async throws -> [MusicAlbum] {
        let number = try MusicCatalogSource.numericID(id, prefix: "itunes:artist:")
        return try await fetch("https://itunes.apple.com/lookup?id=\(number)&entity=album&limit=200", ttl: 3600).compactMap(album)
    }

    private static func artwork(_ url: String?) -> String { url?.replacingOccurrences(of: "100x100bb", with: "500x500bb") ?? "" }

    private static func track(_ entry: Entry) -> MusicTrack? {
        guard entry.kind == "song", let id = entry.trackId, let title = MusicText.nonEmpty(entry.trackName),
              let artist = MusicText.nonEmpty(entry.artistName) else { return nil }
        return MusicTrack(id: "itunes:track:\(id)", title: title, artist: artist, album: MusicText.nonEmpty(entry.collectionName),
                          artwork: artwork(entry.artworkUrl100), durationSeconds: (entry.trackTimeMillis ?? 0) / 1000,
                          connectorID: "catalog", sourceID: String(id))
    }

    private static func album(_ entry: Entry) -> MusicAlbum? {
        guard entry.kind != "song", let id = entry.collectionId, let title = MusicText.nonEmpty(entry.collectionName),
              let artist = MusicText.nonEmpty(entry.artistName) else { return nil }
        return MusicAlbum(id: "itunes:album:\(id)", connectorID: "catalog", title: title, artist: artist, artwork: artwork(entry.artworkUrl100),
                          year: MusicText.year(entry.releaseDate), trackCount: entry.trackCount)
    }

    private static func artist(_ entry: Entry) -> MusicArtist? {
        guard let id = entry.artistId, let name = MusicText.nonEmpty(entry.artistName) else { return nil }
        return MusicArtist(id: "itunes:artist:\(id)", connectorID: "catalog", name: name, artwork: nil, subtitle: MusicText.nonEmpty(entry.primaryGenreName))
    }
}
