import Foundation

/// ListenBrainz: fresh releases of the week and the sitewide artist chart.
enum MusicListenBrainz {
    private struct FreshBody: Decodable { var payload: Payload; struct Payload: Decodable { var releases: [Release] } }
    private struct Release: Decodable {
        var artist_credit_name: String?
        var caa_id: Int?
        var caa_release_mbid: String?
        var release_date: String?
        var release_group_mbid: String?
        var release_group_primary_type: String?
        var release_mbid: String?
        var release_name: String?
    }
    private struct SitewideBody: Decodable { var payload: Payload; struct Payload: Decodable { var artists: [Artist] } }
    private struct Artist: Decodable {
        var artist_mbid: String?
        var artist_name: String?
        var listen_count: Int?
    }

    private static let pacer = MusicPacer(interval: 1)

    private static func fetch(_ url: String) async throws -> Data {
        await pacer.wait()
        return try await HTTP.data(url, headers: MusicCatalogSource.headers, ttl: 3600, timeout: 6)
    }

    static func freshReleases(limit: Int) async throws -> [MusicAlbum] {
        let url = "https://api.listenbrainz.org/1/explore/fresh-releases/?days=7&sort=release_date&past=true&future=false"
        let data = try await fetch(url)
        if data.isEmpty { return [] }
        let releases = try HTTP.decode(FreshBody.self, data, url).payload.releases
            .filter { $0.release_group_primary_type == "Album" || $0.release_group_primary_type == "EP" }
            .sorted { ($0.release_date ?? "") > ($1.release_date ?? "") }
        return Array(releases.compactMap(album).prefix(limit))
    }

    static func topArtists(limit: Int) async throws -> [MusicArtist] {
        let url = "https://api.listenbrainz.org/1/stats/sitewide/artists?count=25&offset=0&range=month"
        let data = try await fetch(url)
        if data.isEmpty { return [] }
        return Array(try HTTP.decode(SitewideBody.self, data, url).payload.artists.compactMap { entry -> MusicArtist? in
            guard let name = MusicText.nonEmpty(entry.artist_name), let mbid = MusicCatalogSource.mbid(entry.artist_mbid) else { return nil }
            let listens = entry.listen_count.map { "\($0.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))) listens" }
            return MusicArtist(id: "musicbrainz:artist:\(mbid)", connectorID: "catalog", name: name, artwork: nil, subtitle: listens)
        }.prefix(limit))
    }

    private static func album(_ release: Release) -> MusicAlbum? {
        guard let title = MusicText.nonEmpty(release.release_name), let artist = MusicText.nonEmpty(release.artist_credit_name),
              let art = MusicCatalogSource.mbid(release.caa_release_mbid), let caa = release.caa_id else { return nil }
        let identity: String
        if let id = MusicCatalogSource.mbid(release.release_mbid) { identity = "musicbrainz:release:\(id)" }
        else if let id = MusicCatalogSource.mbid(release.release_group_mbid) { identity = "musicbrainz:release-group:\(id)" }
        else { return nil }
        return MusicAlbum(id: identity, connectorID: "catalog", title: title, artist: artist,
                          artwork: "https://archive.org/download/mbid-\(art)/mbid-\(art)-\(caa)_thumb500.jpg",
                          year: MusicText.year(release.release_date))
    }
}

/// MusicBrainz: track lists for ListenBrainz releases, and artist pages for ListenBrainz artists.
enum MusicBrainzCatalog {
    private static let pacer = MusicPacer(interval: 1)

    private static func fetch(_ path: String) async throws -> JSONValue {
        await pacer.wait()
        return try await HTTP.json(JSONValue.self, "https://musicbrainz.org/ws/2/\(path)&fmt=json", headers: MusicCatalogSource.headers, ttl: 86_400, timeout: 6)
    }

    private static func mbid(_ id: String, prefix: String) throws -> String {
        guard id.hasPrefix(prefix), let value = MusicCatalogSource.mbid(String(id.dropFirst(prefix.count))) else {
            throw MusicFailure.message("Invalid MusicBrainz identity")
        }
        return value
    }

    static func albumTracks(_ album: MusicAlbum) async throws -> [MusicTrack] {
        let release: String
        if album.id.hasPrefix("musicbrainz:release:") {
            release = try mbid(album.id, prefix: "musicbrainz:release:")
        } else {
            let group = try mbid(album.id, prefix: "musicbrainz:release-group:")
            let data = try await fetch("release?release-group=\(group)&status=official&limit=1")
            guard let found = MusicCatalogSource.mbid(data["releases"]?.array?.first?["id"]?.string) else {
                throw MusicFailure.message("MusicBrainz has no published edition for this release")
            }
            release = found
        }
        let data = try await fetch("release/\(release)?inc=recordings+artist-credits")
        var tracks: [MusicTrack] = []
        for medium in data["media"]?.array ?? [] {
            for entry in medium["tracks"]?.array ?? [] {
                guard let recording = entry["recording"], var track = recordingTrack(recording, fallbackArtist: album.artist) else { continue }
                // The release-track identity keeps repeated recordings on different discs distinct.
                if let id = MusicCatalogSource.mbid(entry["id"]?.string) { track.id = "musicbrainz:track:\(id)" }
                if let title = MusicText.nonEmpty(entry["title"]?.string) { track.title = title }
                track.album = album.title
                track.artwork = album.artwork
                tracks.append(track)
            }
        }
        return tracks
    }

    static func artistTracks(_ artist: MusicArtist) async throws -> [MusicTrack] {
        let id = try mbid(artist.id, prefix: "musicbrainz:artist:")
        let data = try await fetch("recording?artist=\(id)&limit=50&inc=artist-credits")
        return (data["recordings"]?.array ?? []).compactMap { recordingTrack($0, fallbackArtist: artist.name) }
    }

    static func artistAlbums(_ artist: MusicArtist) async throws -> [MusicAlbum] {
        let id = try mbid(artist.id, prefix: "musicbrainz:artist:")
        let data = try await fetch("release-group?artist=\(id)&type=album%7Cep&limit=50")
        return (data["release-groups"]?.array ?? []).compactMap { entry -> MusicAlbum? in
            guard let group = MusicCatalogSource.mbid(entry["id"]?.string), let title = entry["title"]?.string else { return nil }
            return MusicAlbum(id: "musicbrainz:release-group:\(group)", connectorID: "catalog", title: title, artist: artist.name,
                              artwork: "https://coverartarchive.org/release-group/\(group)/front-500",
                              year: MusicText.year(entry["first-release-date"]?.string))
        }
    }

    private static func artistCredit(_ entry: JSONValue, fallback: String) -> String {
        let credit = (entry["artist-credit"]?.array ?? []).map { part in
            (part["name"]?.string ?? part["artist"]?["name"]?.string ?? "") + (part["joinphrase"]?.string ?? "")
        }.joined()
        return credit.trimmingCharacters(in: .whitespaces).isEmpty ? fallback : credit
    }

    private static func recordingTrack(_ entry: JSONValue, fallbackArtist: String) -> MusicTrack? {
        guard let id = MusicCatalogSource.mbid(entry["id"]?.string), let title = MusicText.nonEmpty(entry["title"]?.string) else { return nil }
        let millis = entry["length"]?.double ?? 0
        return MusicTrack(id: "musicbrainz:recording:\(id)", title: title, artist: artistCredit(entry, fallback: fallbackArtist),
                          durationSeconds: Int(millis / 1000), connectorID: "catalog", sourceID: id)
    }
}
